import Foundation

actor IMAPClient {
    struct Listing: Sendable {
        let path: String
        let name: String
        let attributes: Set<String>
        let delimiter: String
    }

    struct Status: Equatable, Sendable {
        let validity: String
        let signature: String
    }

    struct Fetched: Sendable {
        var uid: UInt32 = 0
        var flags: Set<String> = []
        var date: Date?
        var structure: BodyStructure?
        var sections: [String: Data] = [:]
    }

    struct Reply {
        let lines: [[IMAPValue]]
        let status: String
    }

    let wire: Wire
    private(set) var capabilities: Set<String> = []
    private var tag = 0
    private var idling = false
    private(set) var selected: (path: String, writable: Bool)?
    private(set) var alive = true

    init(server: Server, user: String, password: String) async throws {
        wire = try Wire(server)
        let greeting = try await response()
        guard greeting.first?.text == "*", greeting.dropFirst().first?.text?.uppercased() == "OK" else {
            throw MailError.unexpected("This may not be an IMAP server.")
        }
        try await command("CAPABILITY")
        if server.security == .startTLS {
            guard capabilities.contains("STARTTLS") else { throw MailError.insecure }
            try await command("STARTTLS")
            try await wire.startTLS()
            try await command("CAPABILITY")
        }
        guard await wire.secure || server.isLocal else { throw MailError.insecure }
        do {
            if capabilities.contains("AUTH=PLAIN") {
                try await command("AUTHENTICATE PLAIN",
                                  continuation: Data("\0\(user)\0\(password)".utf8).base64EncodedString())
            } else {
                try await command("LOGIN \(Self.quoted(user)) \(Self.quoted(password))")
            }
        } catch MailError.refused(let text) {
            throw MailError.signIn(text)
        }
        try await command("CAPABILITY")
    }

    static func quoted(_ text: String) throws -> String {
        guard text.unicodeScalars.allSatisfy({ $0.isASCII && $0.value >= 32 && $0.value != 127 }) else {
            throw MailError.missing("The user name or password has characters this server can’t accept.")
        }
        return "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private func response(within limit: Duration? = nil) async throws -> [IMAPValue] {
        var chunks: [(line: Data, literal: Data?)] = []
        while true {
            let line = try await wire.line(within: limit)
            if line.last == 125, let open = line.lastIndex(of: 123),
               let count = Int(String(decoding: line[(open + 1)..<(line.endIndex - 1)], as: UTF8.self)) {
                chunks.append((Data(line[..<open]), try await wire.bytes(count)))
            } else {
                chunks.append((line, nil))
                return IMAPValue.parse(chunks)
            }
        }
    }

    @discardableResult
    func command(_ text: String, continuation: String? = nil, literal: Data? = nil) async throws -> Reply {
        tag += 1
        let label = "S\(tag)"
        var lines: [[IMAPValue]] = []
        do {
            try await wire.send("\(label) \(text)")
            while true {
                let line = try await response()
                guard let first = line.first?.text else { continue }
                if first == "+" {
                    if let literal { try await wire.send(literal + Data("\r\n".utf8)) }
                    else { try await wire.send(continuation ?? "*") }
                    continue
                }
                if first == label {
                    let detail = line.dropFirst(2).compactMap(\.text).joined(separator: " ")
                    guard line.dropFirst().first?.text?.uppercased() == "OK" else { throw MailError.refused(detail) }
                    return Reply(lines: lines, status: detail)
                }
                guard first == "*" else { continue }
                if line.dropFirst().first?.text?.uppercased() == "CAPABILITY" {
                    capabilities = Set(line.dropFirst(2).compactMap { $0.text?.uppercased() })
                }
                lines.append(Array(line.dropFirst()))
            }
        } catch let error as MailError {
            if case .refused = error { throw error }
            alive = false
            throw error
        } catch {
            alive = false
            throw error
        }
    }

    func idle(for limit: Duration) async throws -> Bool {
        tag += 1
        let label = "S\(tag)"
        var changed = false, ready = false
        do {
            try await wire.send("\(label) IDLE")
            idling = true
            let alarm = Task {
                try await Task.sleep(for: limit)
                try await stopIdling()
            }
            defer { alarm.cancel() }
            while true {
                let line = try await response(within: idling ? limit + .seconds(60) : nil)
                let words = line.prefix(3).map { $0.text?.uppercased() ?? "" }
                if words.first == label {
                    idling = false
                    guard words.dropFirst().first == "OK" else {
                        throw MailError.refused(line.dropFirst(2).compactMap(\.text).joined(separator: " "))
                    }
                    return changed
                }
                if words.first == "*", let event = words.last, ["EXISTS", "EXPUNGE", "FETCH"].contains(event) { changed = true }
                if words.first == "+" { ready = true }
                if changed, ready { try await stopIdling() }
            }
        } catch {
            alive = false
            throw error
        }
    }

    private func stopIdling() async throws {
        guard idling else { return }
        idling = false
        try await wire.send("DONE")
    }

    func close() async { await wire.close() }

    func folders() async throws -> [Listing] {
        try await command("LIST \"\" \"*\"").lines.compactMap { line in
            guard line.first?.text?.uppercased() == "LIST", line.count >= 4, let path = line[3].text else { return nil }
            let attributes = Set((line[1].items ?? []).compactMap { $0.text?.lowercased() })
            guard attributes.isDisjoint(with: ["\\noselect", "\\nonexistent"]) else { return nil }
            return Listing(path: path, name: MailText.folderName(path), attributes: attributes,
                           delimiter: line[2].text ?? "/")
        }
    }

    func status(_ path: String) async throws -> Status {
        let modseq = capabilities.contains("CONDSTORE") ? " HIGHESTMODSEQ" : ""
        let reply = try await command("STATUS \(Self.quoted(path)) (UIDVALIDITY UIDNEXT MESSAGES UNSEEN\(modseq))")
        guard let items = reply.lines.first(where: { $0.first?.text?.uppercased() == "STATUS" })?.last?.items else {
            throw MailError.unexpected("The folder status is missing.")
        }
        var values: [String: String] = [:]
        for i in stride(from: 0, to: items.count - 1, by: 2) {
            values[items[i].text?.uppercased() ?? ""] = items[i + 1].text
        }
        return Status(validity: values["UIDVALIDITY"] ?? "0",
                      signature: values.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))
    }

    @discardableResult
    func select(_ path: String, writable: Bool = false, again: Bool = false) async throws -> String? {
        if !again, let selected, selected.path == path, selected.writable == writable { return nil }
        selected = nil
        let reply = try await command("\(writable ? "SELECT" : "EXAMINE") \(Self.quoted(path))")
        selected = (path, writable)
        for line in reply.lines {
            let text = line.compactMap(\.text).joined(separator: " ")
            if let match = text.firstMatch(of: /(?i)\[UIDVALIDITY (\d+)/) { return String(match.1) }
        }
        return nil
    }

    static func set(_ uids: [UInt32]) -> String {
        var ranges: [ClosedRange<UInt32>] = []
        for uid in uids.sorted() {
            if let last = ranges.last, uid <= last.upperBound &+ 1 {
                ranges[ranges.count - 1] = last.lowerBound...max(uid, last.upperBound)
            } else { ranges.append(uid...uid) }
        }
        return ranges.map { $0.count == 1 ? "\($0.lowerBound)" : "\($0.lowerBound):\($0.upperBound)" }.joined(separator: ",")
    }

    func fetch(_ set: String, _ items: String) async throws -> [Fetched] {
        try await command("UID FETCH \(set) (UID \(items))").lines.compactMap { line in
            guard line.count >= 3, line[1].text?.uppercased() == "FETCH", let items = line[2].items else { return nil }
            var result = Fetched()
            for i in stride(from: 0, to: items.count - 1, by: 2) {
                let value = items[i + 1]
                let name = items[i].text?.uppercased() ?? ""
                switch name {
                case "UID": result.uid = UInt32(value.text ?? "") ?? 0
                case "FLAGS": result.flags = Set((value.items ?? []).compactMap { $0.text?.lowercased() })
                case "INTERNALDATE": result.date = value.text.flatMap(MailText.date)
                case "BODYSTRUCTURE": result.structure = BodyStructure(value)
                default:
                    if name.hasPrefix("BODY["), let end = name.firstIndex(of: "]") {
                        result.sections[String(name[name.index(name.startIndex, offsetBy: 5)..<end])] = value.bytes ?? Data()
                    }
                }
            }
            return result.uid == 0 ? nil : result
        }
    }
}
