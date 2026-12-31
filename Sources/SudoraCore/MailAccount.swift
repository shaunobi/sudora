import Foundation

public struct AccountSettings: Codable, Equatable, Sendable {
    public var name: String
    public var email: String
    public var user: String
    public var incoming: Server
    public var outgoing: Server

    public init(name: String, email: String, user: String, incoming: Server, outgoing: Server) {
        self.name = name
        self.email = email
        self.user = user
        self.incoming = incoming
        self.outgoing = outgoing
    }

    public static func find(email: String) async -> (incoming: Server?, outgoing: Server?) {
        guard let domain = email.split(separator: "@").last.map(String.init), domain.contains(".") else { return (nil, nil) }
        async let incoming = first(["imap.", "mail.", ""].flatMap { prefix in
            [Server(host: prefix + domain, port: 993, security: .tls), Server(host: prefix + domain, port: 143, security: .startTLS)]
        }, greeting: "* OK")
        async let outgoing = first(["smtp.", "mail.", ""].flatMap { prefix in
            [Server(host: prefix + domain, port: 465, security: .tls), Server(host: prefix + domain, port: 587, security: .startTLS)]
        }, greeting: "220")
        return await (incoming, outgoing)
    }

    private static func first(_ servers: [Server], greeting: String) async -> Server? {
        await withTaskGroup(of: (Int, Bool).self) { group in
            for (i, server) in servers.enumerated() {
                group.addTask {
                    guard let wire = try? Wire(server) else { return (i, false) }
                    let timeout = Task { try await Task.sleep(for: .seconds(8)); await wire.close() }
                    defer { timeout.cancel() }
                    let line = try? await wire.line()
                    await wire.close()
                    return (i, line.map { String(decoding: $0, as: UTF8.self).hasPrefix(greeting) } ?? false)
                }
            }
            var working: [Int] = []
            for await (i, works) in group where works { working.append(i) }
            return working.min().map { servers[$0] }
        }
    }
}

public actor MailAccount {
    public enum Event: Sendable {
        case changed
        case arrived([MailMessage.ID: String])
        case progress(folder: String, done: Int, total: Int)
        case idle
        case failed(String)
    }

    public struct Outcome: Sendable {
        public var applied = 0
        public var problems: [String] = []
    }

    public nonisolated let settings: AccountSettings
    private let password: String
    private let db: MailDatabase
    private let report: @Sendable (Event) -> Void
    private var client: IMAPClient?
    private var tail: Task<Void, Never>?
    private var watcher: IMAPClient?
    private var unpacked: (message: String, section: String, files: [Winmail.File])?
    private var refreshing = false
    private var refreshAgain = false

    public init(settings: AccountSettings, password: String, database: MailDatabase,
                report: @escaping @Sendable (Event) -> Void) {
        self.settings = settings
        self.password = password
        db = database
        self.report = report
    }

    public static func check(_ settings: AccountSettings, password: String) async throws {
        let client = try await IMAPClient(server: settings.incoming, user: settings.user, password: password)
        await client.close()
        #if CHANGES
        try await SMTPClient.check(settings.outgoing, user: settings.user, password: password)
        #endif
    }

    private func exclusive<T: Sendable>(_ work: @escaping @Sendable (IMAPClient) async throws -> T) async throws -> T {
        let previous = tail
        let task = Task { () throws -> T in
            await previous?.value
            let client = try await connection()
            return try await work(client)
        }
        tail = Task { _ = try? await task.value }
        return try await task.value
    }

    private func connection() async throws -> IMAPClient {
        if let client {
            if await client.alive, (try? await client.command("NOOP")) != nil { return client }
            await client.close()
        }
        client = nil
        let fresh = try await IMAPClient(server: settings.incoming, user: settings.user, password: password)
        client = fresh
        return fresh
    }

    public func close() async {
        await client?.close()
        await watcher?.close()
        client = nil
        watcher = nil
    }

    public func watch(renewing limit: Duration = .seconds(300)) async {
        var pause = 5
        while !Task.isCancelled {
            do {
                let client = try await IMAPClient(server: settings.incoming, user: settings.user, password: password)
                watcher = client
                guard await client.capabilities.contains("IDLE") else { return await client.close() }
                try await client.select("INBOX")
                await refresh()
                while !Task.isCancelled {
                    if try await client.idle(for: limit) { await refresh() }
                    pause = 5
                }
                await client.close()
            } catch {
                await watcher?.close()
                try? await Task.sleep(for: .seconds(pause))
                pause = min(pause * 2, 300)
            }
        }
    }

    public func refresh() async {
        guard !refreshing else { refreshAgain = true; return }
        refreshing = true
        defer { refreshing = false }
        repeat {
            refreshAgain = false
            do {
                let found = try await exclusive { try await $0.folders() }
                try await db.setFolders(Self.roles(found))
                let folders = try await db.folders()
                for folder in folders { try await sync(folder) }
                try await unpackSavedMail(folders)
                report(.idle)
            } catch {
                report(.failed(error.localizedDescription))
            }
        } while refreshAgain && !Task.isCancelled
    }

    static func roles(_ found: [IMAPClient.Listing]) -> [(path: String, name: String, role: MailFolder.Role)] {
        let marked: [(MailFolder.Role, String)] = [(.sent, "\\sent"), (.drafts, "\\drafts"), (.archive, "\\archive"),
                                                   (.junk, "\\junk"), (.trash, "\\trash")]
        let named: [MailFolder.Role: Set<String>] = [
            .sent: ["sent", "sent items", "sent messages", "sent mail"], .drafts: ["drafts", "draft"],
            .archive: ["archive", "archives"], .junk: ["junk", "spam", "junk e-mail", "junk email", "bulk mail"],
            .trash: ["trash", "deleted items", "deleted messages", "bin"]
        ]
        func leaf(_ item: IMAPClient.Listing) -> String {
            String(item.delimiter.isEmpty ? Substring(item.name) : item.name.components(separatedBy: item.delimiter).last?[...] ?? "")
        }
        var roles: [String: MailFolder.Role] = [:]
        for item in found where item.path.uppercased() == "INBOX" { roles[item.path] = .inbox }
        for (role, attribute) in marked {
            let match = found.first { $0.attributes.contains(attribute) }
                ?? found.sorted { $0.path.count < $1.path.count }
                    .first { roles[$0.path] == nil && named[role]!.contains(leaf($0).lowercased()) }
            if let match { roles[match.path] = role }
        }
        return found.map { item in
            let role = roles[item.path] ?? .other
            var name = item.name
            let prefix = "INBOX" + item.delimiter
            if role != .inbox, !item.delimiter.isEmpty, name.uppercased().hasPrefix(prefix) { name = String(name.dropFirst(prefix.count)) }
            return (item.path, role == .inbox ? "Inbox" : name, role)
        }
    }

    private func sync(_ folder: MailFolder) async throws {
        let status = try await exclusive { try await $0.status(folder.path) }
        let known = try await db.state(of: folder.id)
        if known.validity != status.validity {
            try await db.reset(folder.id, validity: status.validity)
        } else if known.signature == status.signature { return }

        let server = try await exclusive { client in
            let validity = try await client.select(folder.path, again: true)
            guard validity == nil || validity == status.validity else {
                throw MailError.unexpected("The folder “\(folder.name)” was replaced while it was being read.")
            }
            return try await client.fetch("1:*", "FLAGS")
        }
        let flags = Dictionary(server.map { ($0.uid, $0.flags) }, uniquingKeysWith: { $1 })
        let (missing, changed) = try await db.reconcile(folder.id, server: flags)
        if changed { report(.changed) }
        let fresh = known.seeded ? .distantPast : Date.now.addingTimeInterval(-7 * 86400)
        for start in stride(from: 0, to: missing.count, by: 50) {
            report(.progress(folder: folder.name, done: start, total: missing.count))
            let batch = Array(missing[start..<min(start + 50, missing.count)])
            let own = settings.email
            let arrivals = try await exclusive { client in
                try await client.select(folder.path)
                return try await Self.download(batch, from: client, own: own, role: folder.role)
            }
            try await db.insert(arrivals, into: folder.id,
                                freshSince: folder.role == .inbox || folder.role == .other ? fresh : .distantFuture)
            let unread = arrivals.filter { $0.unread && !$0.deleted }
            if folder.role == .inbox, known.seeded, known.validity == status.validity, !unread.isEmpty {
                report(.arrived(Dictionary(unread.map { ($0.key, $0.name) }, uniquingKeysWith: { $1 })))
            }
            report(.changed)
        }
        try await db.finish(folder.id, signature: status.signature)
    }

    private func unpackSavedMail(_ folders: [MailFolder]) async throws {
        guard try await db.value("winmail", as: Int.self) != 1 else { return }
        let saved = try await db.packed()
        for folder in folders {
            guard let uids = saved[folder.id] else { continue }
            for start in stride(from: 0, to: uids.count, by: 50) {
                let batch = Array(uids[start..<min(start + 50, uids.count)])
                let own = settings.email
                try await db.update(exclusive { client in
                    try await client.select(folder.path)
                    return try await Self.download(batch, from: client, own: own, role: folder.role)
                }, in: folder.id)
                report(.changed)
            }
        }
        try await db.set("winmail", 1)
    }

    private static func download(_ uids: [UInt32], from client: IMAPClient, own: String, role: MailFolder.Role) async throws -> [Arrival] {
        let heads = try await client.fetch(IMAPClient.set(uids), "FLAGS INTERNALDATE BODYSTRUCTURE BODY.PEEK[HEADER]")
            .filter { $0.sections["HEADER"] != nil }
        var groups: [[String]: [UInt32]] = [:]
        for head in heads {
            let sections = head.structure?.texts.map(\.section) ?? []
            if !sections.isEmpty { groups[sections, default: []].append(head.uid) }
        }
        var bodies: [UInt32: [String: Data]] = [:]
        for (sections, uids) in groups {
            let items = sections.map { "BODY.PEEK[\($0)]<0.1000000>" }.joined(separator: " ")
            for item in try await client.fetch(IMAPClient.set(uids), items) {
                bodies[item.uid, default: [:]].merge(item.sections) { $1 }
            }
        }
        for head in heads {
            for part in head.structure?.parts ?? [] where part.isWinmail && part.bytes <= Winmail.largest {
                let found = try await client.fetch("\(head.uid)", "BODY.PEEK[\(part.section)]").first { $0.uid == head.uid }
                bodies[head.uid, default: [:]][part.section] = found?.sections[part.section]
            }
        }
        return heads.map { arrival($0, bodies[$0.uid] ?? [:], own: own, role: role) }
    }

    static func arrival(_ head: IMAPClient.Fetched, _ bodies: [String: Data], own: String, role: MailFolder.Role) -> Arrival {
        let headers = MailText.headers(head.sections["HEADER"] ?? Data())
        func header(_ name: String) -> String { headers.first { $0.name == name }?.value ?? "" }
        func people(_ name: String) -> [Address] {
            Address.list(header(name)).map { Address(name: MailText.words($0.name), email: $0.email) }
        }
        func ids(_ name: String) -> [String] { header(name).matches(of: /<([^<>\s]+)>/).map { String($0.1) } }

        var a = Arrival()
        a.uid = head.uid
        let from = people("from").first ?? Address(email: MailText.words(header("from")))
        a.name = from.label.isEmpty ? "Unknown sender" : from.label
        a.address = from.email
        let received = head.date ?? .now
        a.date = MailText.date(header("date")).map { $0 > received.addingTimeInterval(86400) ? received : $0 } ?? received
        a.sent = role == .sent || role == .drafts || from.email.lowercased() == own.lowercased() && role != .inbox
        a.unread = !head.flags.contains("\\seen") && !a.sent
        a.deleted = head.flags.contains("\\deleted")

        var content = MessageContent()
        content.subject = Outgoing.clean(MailText.words(header("subject")))
        content.messageID = ids("message-id").first ?? ""
        content.references = Array(ids("references").suffix(30))
        if let reply = ids("in-reply-to").first, !content.references.contains(reply) { content.references.append(reply) }
        content.to = people("to")
        content.cc = people("cc")
        content.replyTo = people("reply-to")
        content.parts = head.structure?.parts ?? []
        var plain: [String] = [], rich: [String] = []
        for leaf in head.structure?.texts ?? [] {
            guard let data = bodies[leaf.section] else { continue }
            let text = MailText.string(MailText.decode(data, transfer: leaf.encoding), charset: leaf.parameters["charset"] ?? "")
                .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\0", with: "")
            switch leaf.type {
            case "text/html": rich.append(text)
            case "text/calendar": content.calendar = content.calendar ?? text
            default: plain.append(text)
            }
        }
        for part in content.parts where part.isWinmail {
            guard let data = bodies[part.section], let mail = Winmail(MailText.decode(data, transfer: part.encoding)),
                  let place = content.parts.firstIndex(of: part) else { continue }
            if rich.isEmpty, let html = mail.html { rich.append(html) }
            if plain.isEmpty, !mail.text.isEmpty { plain.append(mail.text) }
            let files = mail.files.enumerated().map { i, file in
                MessagePart(section: part.section, name: file.name, type: file.type, encoding: part.encoding, size: file.data.count,
                            contentID: file.contentID, inline: false, inner: i)
            }
            content.parts.replaceSubrange(place...place, with: mail.complete ? files : files + [part])
        }
        if !rich.isEmpty { content.html = rich.joined(separator: "<hr>") }
        content.text = plain.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if content.text.isEmpty, let html = content.html { content.text = HTMLText.plain(html) }
        a.preview = HTMLText.preview(content.text)
        a.key = content.messageID.isEmpty
            ? MailMessage.key(header("date"), header("from"), header("subject"), header("received"))
            : MailMessage.key(content.messageID)
        if !a.sent {
            a.guess = AppGuess.classify(headers: Dictionary(headers.map { ($0.name, $0.value) }, uniquingKeysWith: { first, _ in first }),
                                        html: content.html ?? "")
        }
        a.sender = Sender.classify(a.address, content, headers: headers)
        a.automatic = !a.sent && Sender.isAutomaticReply(a.address, content, headers: headers)
        a.content = content
        return a
    }

    public func data(for part: MessagePart, of message: MailMessage) async throws -> Data {
        guard let inner = part.inner else { return try await download(part, of: message) }
        if unpacked?.message != message.id || unpacked?.section != part.section {
            unpacked = (message.id, part.section, Winmail(try await download(part, of: message))?.files ?? [])
        }
        guard let files = unpacked?.files, files.indices.contains(inner), files[inner].name == part.name else {
            unpacked = nil
            throw MailError.missing("The attachment couldn’t be read.")
        }
        return files[inner].data
    }

    private func download(_ part: MessagePart, of message: MailMessage) async throws -> Data {
        guard let folder = try await db.folders().first(where: { $0.id == message.folder }),
              let uid = try await db.location(message.id, folder: message.folder).first else {
            throw MailError.missing("This message is no longer in its folder.")
        }
        let raw = try await exclusive { client in
            try await client.select(folder.path)
            return try await client.fetch("\(uid)", "BODY.PEEK[\(part.section)]").first { $0.uid == uid }?.sections[part.section]
        }
        guard let raw else { throw MailError.missing("The attachment couldn’t be downloaded.") }
        return MailText.decode(raw, transfer: part.encoding)
    }

    public func apply(_ reviewed: [QueuedChange]) async throws -> Outcome {
        #if CHANGES
        let queued = try await db.changes()
        var outcome = Outcome()
        let folders = try await db.folders()
        for change in reviewed {
            guard queued.contains(change) else {
                outcome.problems.append("“\(change.subject)” changed after you reviewed it, so it was left alone.")
                continue
            }
            guard let folder = folders.first(where: { $0.id == change.folder }) else { continue }
            do {
                let uids = try await db.location(change.key, folder: change.folder)
                let validity = try await db.state(of: change.folder).validity
                try await exclusive { client in
                    try await client.apply(change, uids: uids, in: folder, validity: validity, folders: folders)
                }
                try await db.applied(change)
                outcome.applied += 1
            } catch {
                outcome.problems.append("“\(change.subject)”: \(error.localizedDescription)")
                switch error {
                case MailError.refused, MailError.missing: continue
                default: return outcome
                }
            }
        }
        return outcome
        #else
        throw Stage.Refusal(errorDescription: "This version only reads mail. Nothing was sent to the server.")
        #endif
    }

    public func send(_ draft: Draft, calendar: CalendarSettings? = nil, calendarPassword: String? = nil) async throws -> String? {
        #if CHANGES
        var extra: [Outgoing.Piece] = []
        if let answer = draft.answer, let invitation = draft.invitation.flatMap(Invitation.init) {
            if let calendar, let calendarPassword {
                try await CalendarServer(user: calendar.user, password: calendarPassword)
                    .save(invitation, answer: answer, own: settings.email, in: calendar.calendar)
            } else if answer != .decline {
                throw MailError.missing("Connect your calendar first, so the meeting can be added to it.")
            }
            extra.append(Outgoing.Piece(type: "text/calendar; charset=utf-8; method=REPLY", headers: [],
                                        data: Data(invitation.reply(own: settings.email, answer: answer).utf8)))
        }
        return try await deliver(Outgoing.message(draft, from: Address(name: settings.name, email: settings.email), extra: extra))
        #else
        throw Stage.Refusal(errorDescription: "This version only reads mail. Sending is turned off.")
        #endif
    }

    #if CHANGES
    private func deliver(_ message: Outgoing.Message) async throws -> String? {
        try await SMTPClient.send(message, server: settings.outgoing, user: settings.user, password: password)
        do {
            let folders = try await db.folders()
            try await exclusive { try await $0.saveSent(message.copy, folders: folders) }
            return nil
        } catch {
            return "The message was sent, but a copy couldn’t be saved in Sent. \(error.localizedDescription)"
        }
    }
    #endif
}
