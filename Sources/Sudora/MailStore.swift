import AppKit
import SwiftUI
import SudoraCore
import UniformTypeIdentifiers

enum MailPanel: Identifiable {
    case commands, folders, evidence, calendar, review([QueuedChange])
    var id: String {
        switch self {
        case .commands: "commands"
        case .folders: "folders"
        case .evidence: "evidence"
        case .calendar: "calendar"
        case .review: "review"
        }
    }
}

@MainActor final class MailStore: ObservableObject {
    enum Phase { case opening, setup, sample, ready }

    enum Question: Identifiable {
        case removeAccount, answer(Invitation, Invitation.Answer)
        var id: String { if case .removeAccount = self { "remove" } else { "answer" } }
    }

    @Published private(set) var phase = Phase.opening
    @Published private(set) var inbox: Inbox?
    @Published private(set) var folders: [MailFolder] = []
    @Published private(set) var folder: MailFolder?
    @Published private(set) var drafts: [Draft] = []
    @Published private(set) var contents: [String: MessageContent] = [:]
    @Published private(set) var inline: [String: [String: String]] = [:]
    @Published private(set) var imagesAllowed: Set<String> = []
    @Published private(set) var status = ""
    @Published private(set) var queued = 0
    @Published private(set) var busy = false
    @Published private(set) var navigation = UserDefaults.standard.string(forKey: navigationKey)
        .flatMap(Inbox.Navigation.init(rawValue:)) ?? .triage
    @Published private(set) var arrived: [String: String] = [:]
    @Published private(set) var revealList = 0
    @Published private(set) var calendar: CalendarSettings?
    @Published var panel: MailPanel?
    @Published var question: Question?
    @Published var problem: String?
    @Published var searching = false
    @Published var query = "" { didSet { if query != oldValue { searchChanged() } } }
    @Published var composing: UUID?

    let list = ScrollHandle()
    let reader = ScrollHandle()
    let pictures = ThreadPictures()
    private(set) var settings: AccountSettings?
    private(set) var pending: Task<Void, Never>?
    private var database: MailDatabase?
    private var account: MailAccount?
    private var sample: [MailThread] = []
    private var anchor: (reader: CGFloat, list: CGFloat)?
    private var queuedCommand: MailAction?
    private var edits = 0
    private var source = 0
    private var reloading = false
    private var reloadAgain = false
    private var polling: Task<Void, Never>?
    private var searchDelay: Task<Void, Never>?
    private var arrivalNotice: Task<Void, Never>?
    private var lists: [Int64: UnreadFilter] = [:]
    private var listsAreFixed = false
    private var startingOver = false
    private var triaging = true
    private static let navigationKey = "Sudora.navigation"
    static let home = ProcessInfo.processInfo.environment["SUDORA_HOME"].map { URL(fileURLWithPath: $0) }
        ?? URL.applicationSupportDirectory.appendingPathComponent("Sudora")

    init() { Task { await open() } }

    var title: String { searching ? "Search" : phase == .sample ? "Sample mail" : folder?.name ?? "Inbox" }
    var isModal: Bool { panel != nil || question != nil }

    var unreadOnly: Bool { triaging && navigation == .triage && !searching }

    private func open() async {
        do {
            let database = try MailDatabase(directory: Self.home)
            self.database = database
            drafts = try await database.drafts()
            calendar = try await database.value("calendar")
            guard let settings: AccountSettings = try await database.value("account") else {
                phase = .setup
                return
            }
            self.settings = settings
            folders = try await database.folders()
            folder = folders.first { $0.role == .inbox }
            phase = .ready
            reload()
            start(settings, password: try Keychain.password(service: "mail", account: settings.user))
        } catch {
            problem = error.localizedDescription
            if settings == nil { phase = .setup }
        }
    }

    func signIn(_ settings: AccountSettings, password: String) async throws {
        guard let database else { throw MailError.missing(problem ?? "The mail on this Mac couldn’t be opened.") }
        guard await DiskEncryption.isOn() else {
            throw MailError.missing("Turn on FileVault in System Settings first. Sudora keeps your mail on this Mac, so the disk must be encrypted.")
        }
        try await MailAccount.check(settings, password: password)
        try Keychain.save(password, service: "mail", account: settings.user)
        try await database.set("account", settings)
        self.settings = settings
        inbox = nil
        contents = [:]
        lists = [:]
        listsAreFixed = false
        problem = nil
        phase = .ready
        let previous = account
        start(settings, password: password)
        await previous?.close()
        reload()
    }

    func cancelSignIn() {
        phase = .ready
        reload()
    }

    func openSample() {
        do {
            let mail = try SampleMail()
            sample = mail.threads
            contents = mail.contents
            lists = [:]
            phase = .sample
            showSample()
        } catch { problem = error.localizedDescription }
    }

    private func showSample() {
        let edited = Dictionary((inbox?.threads ?? []).map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        sample = sample.map { edited[$0.id] ?? $0 }
        show(listed(sample, in: 0))
    }

    func leaveSample() {
        inbox = nil
        contents = [:]
        queued = 0
        phase = .setup
    }

    func removeAccount() {
        polling?.cancel()
        Task {
            await account?.close()
            account = nil
            lists = [:]
            if let settings { Keychain.delete(service: "mail", account: settings.user) }
            if let calendar { Keychain.delete(service: "calendar", account: calendar.user) }
            do { try await database?.erase() } catch { problem = error.localizedDescription }
            try? FileManager.default.removeItem(at: Self.home.appendingPathComponent("Drafts"))
            try? FileManager.default.removeItem(at: Self.home.appendingPathComponent("decisions.jsonl"))
            try? FileManager.default.removeItem(at: Self.home.appendingPathComponent("test-addresses.txt"))
            try? FileManager.default.removeItem(at: Self.attachments)
            (settings, calendar, inbox, folder, folders, drafts) = (nil, nil, nil, nil, [], [])
            (contents, queued, status) = ([:], 0, "")
            NSApp.dockTile.badgeLabel = nil
            phase = .setup
        }
    }

    private func start(_ settings: AccountSettings, password: String) {
        guard let database else { return }
        let account = MailAccount(settings: settings, password: password, testAddresses: Stage.testAddresses(in: Self.home),
                                  database: database) { [weak self] event in
            Task { @MainActor in self?.handle(event) }
        }
        self.account = account
        polling?.cancel()
        polling = Task {
            async let _ = account.watch()
            while !Task.isCancelled {
                await account.refresh()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    private func handle(_ event: MailAccount.Event) {
        guard phase == .ready else { return }
        switch event {
        case .changed:
            reload()
        case .arrived(let mail):
            arrived.merge(mail) { $1 }
            arrivalNotice?.cancel()
            arrivalNotice = Task {
                try? await Task.sleep(for: .seconds(8))
                if !Task.isCancelled { arrived = [:] }
            }
        case .progress(let name, let done, let total):
            status = "Downloading \(name): \(done.formatted()) of \(total.formatted())"
        case .idle:
            status = "Checked " + Date.now.formatted(date: .omitted, time: .shortened)
            listsAreFixed = true
            reload()
        case .failed(let text):
            status = "Showing saved mail. " + text
            listsAreFixed = true
        }
    }

    private func reload() {
        guard phase == .ready, let database else { return }
        guard !reloading else { reloadAgain = true; return }
        reloading = true
        Task {
            repeat {
                reloadAgain = false
                await pending?.value
                let stamp = (edits, source)
                do {
                    let folders = try await database.folders()
                    let place = folder ?? folders.first { $0.role == .inbox } ?? folders.first
                    let rows: [MailThread] = searching ? try await database.search(query)
                        : place == nil ? [] : try await database.threads(in: place!)
                    let count = try await database.changes().count
                    guard stamp == (edits, source) else { reloadAgain = true; continue }
                    let shown = searching ? rows : place.map { listed(rows, in: $0.id) } ?? rows
                    self.folders = folders
                    if folder == nil { folder = place }
                    queued = count
                    show(shown)
                } catch { problem = error.localizedDescription }
                try? await Task.sleep(for: .milliseconds(700))
            } while reloadAgain
            reloading = false
        }
    }

    private func listed(_ rows: [MailThread], in folder: Int64) -> [MailThread] {
        var list = listsAreFixed || phase == .sample ? lists[folder] ?? UnreadFilter() : UnreadFilter()
        let unread = list.threads(rows)
        lists[folder] = list
        return unreadOnly ? unread : rows
    }

    private func show(_ rows: [MailThread]) {
        var next = inbox
        defer { startingOver = false }
        if next == nil || !next!.refresh(rows, unreadOnly: unreadOnly, startingOver: startingOver) {
            next = Inbox(threads: rows, navigation: searching ? .readThrough : navigation, atOldestUnread: !searching,
                         unreadOnly: unreadOnly)
            if let next { reader.reveal(next.message.id, at: .top) }
            revealList += 1
        } else if next!.message.id != inbox!.message.id {
            reader.reveal(next!.message.id, at: .top)
            if next!.thread.id != inbox!.thread.id, phase == .ready { contents = [:] }
        }
        inbox = next
        loadContents()
        if !searching, phase == .ready, folder?.role == .inbox {
            NSApp.dockTile.badgeLabel = inbox.flatMap { $0.newCount > 0 ? $0.newCount.formatted() : nil }
        }
    }

    private func switchSource() {
        source += 1
        inbox = nil
        anchor = nil
        contents = [:]
        reload()
    }

    func go(to folder: MailFolder) {
        panel = nil
        self.folder = folder
        triaging = folder.role == .inbox
        searching = false
        query = ""
        switchSource()
    }

    private func searchChanged() {
        guard searching else { return }
        searchDelay?.cancel()
        searchDelay = Task {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, searching else { return }
            switchSource()
        }
    }

    func endSearch() {
        guard searching else { return }
        searching = false
        query = ""
        switchSource()
    }

    private func loadContents() {
        guard let inbox, phase == .ready, let database else { return }
        let thread = inbox.thread
        let missing = thread.messages.contains { contents[$0.id] == nil }
        guard missing else { loadInline(); return }
        reader.hold(inbox.message.id)
        Task {
            do {
                let loaded = try await database.contents(thread)
                guard self.inbox?.thread.id == thread.id else { return }
                contents = loaded
                loadInline()
            } catch { problem = error.localizedDescription }
        }
    }

    private func loadInline() {
        guard let message = inbox?.message, let account, inline[message.id] == nil,
              let content = contents[message.id], let html = content.html, html.contains("cid:") else { return }
        let parts = content.parts.filter { $0.contentID.map { html.contains("cid:" + $0) } ?? false && $0.type.hasPrefix("image/") }
        inline[message.id] = [:]
        Task {
            var images: [String: String] = [:]
            for part in parts {
                if let data = try? await account.data(for: part, of: message) {
                    images[part.contentID!] = "data:\(part.type);base64,\(data.base64EncodedString())"
                }
            }
            inline[message.id] = images.isEmpty ? nil : images
        }
    }

    private func commit(_ next: inout Inbox) {
        let output = next.take()
        guard !output.edited.isEmpty || !output.decisions.isEmpty else { return }
        edits += 1
        guard phase == .ready, let database else { queued = next.queuedCount; return }
        pending = Task { [pending] in
            await pending?.value
            do {
                try await database.save(output)
                queued = try await database.changes().count
            } catch { problem = "Recent changes are in memory only. " + error.localizedDescription }
        }
    }

    private func begin(_ next: Inbox.Navigation) {
        let filtered = unreadOnly
        navigation = next
        UserDefaults.standard.set(next.rawValue, forKey: Self.navigationKey)
        if next == .triage { triaging = true }
        if searching { endSearch(); return }
        if var value = inbox {
            value.start(next)
            update(value, reveal: true)
        }
        guard filtered != unreadOnly || inbox == nil else { return }
        source += 1
        revealList += 1
        if phase == .sample { showSample() } else { reload() }
    }

    func canPerform(_ action: MailAction) -> Bool {
        phase == .ready || phase == .sample ? !isModal && enabled(action) : false
    }

    func enabled(_ action: MailAction) -> Bool {
        if phase == .sample, [.search, .folders, .refresh, .calendar, .changeSignIn, .removeAccount].contains(action) { return false }
        if action == .save { return queued > 0 && !busy }
        if action.worksWithoutMail { return true }
        guard let inbox else { return false }
        let content = contents[inbox.message.id]
        switch action {
        case .markRead: return inbox.message.unread && !inbox.message.sent
        case .toggleRead: return !inbox.message.sent
        case .archive: return inbox.canMove(.archive) && (searching || folder?.role != .archive)
        case .delete: return inbox.canMove(.delete)
        case .sender: return inbox.message.guess != nil
        case .forward: return inbox.canStep(.forward)
        case .jumpDown: return inbox.canPage(.backward)
        case .jumpUp: return inbox.canPage(.forward)
        case .backward: return inbox.canStep(.backward)
        case .downThread: return inbox.threads.last?.id != inbox.thread.id
        case .upThread: return inbox.threads.first?.id != inbox.thread.id
        case .older: return inbox.thread.messages.last?.id != inbox.message.id
        case .newer: return inbox.thread.messages.first?.id != inbox.message.id
        case .returnToAnchor: return inbox.contextAnchorID != nil || searching
        case .undo: return inbox.canUndo
        case .images: return content?.html.map(HTMLText.hasRemoteImages) == true && !imagesAllowed.contains(inbox.message.id)
        case .openAttachment: return content?.attachments.isEmpty == false && account != nil
        case .accept, .decline: return invitation(inbox.message.id)?.isRequest == true && account != nil && !busy
        case .reply, .replyAll, .forwardMail: return content != nil
        default: return true
        }
    }

    func invitation(_ id: String) -> Invitation? { contents[id]?.calendar.flatMap(Invitation.init) }

    func selectThread(_ id: String) {
        guard var value = inbox else { return }
        value.selectThread(id)
        update(value, reveal: true)
    }

    func selectMessage(_ id: String) {
        guard var value = inbox, value.browseMessage(id) else { return }
        update(value)
    }

    func choose(_ action: MailAction) {
        guard enabled(action) else { return }
        queuedCommand = action
        panel = nil
    }

    func didDismissPanel() {
        guard let action = queuedCommand else { return }
        queuedCommand = nil
        perform(action)
    }

    private func update(_ value: Inbox, atBottom: Bool = false, reveal: Bool = false) {
        var next = value
        commit(&next)
        let previous = inbox
        let previousAnchor = previous?.contextAnchorID
        if previousAnchor == nil, next.contextAnchorID != nil { anchor = (reader.offset, list.offset) }
        inbox = next
        if phase == .ready, previous?.thread.id != next.thread.id { contents = [:] }
        loadContents()
        if let point = anchor, previousAnchor == next.message.id, next.contextAnchorID == nil {
            reader.reveal(next.message.id, at: .saved(point.reader))
            list.scroll(to: point.list)
        } else if reveal || previous?.message.id != next.message.id {
            reader.reveal(next.message.id, at: atBottom ? .bottom : .top)
            if reveal || previous?.thread.id != next.thread.id { revealList += 1 }
        }
        if next.contextAnchorID == nil { anchor = nil }
    }

    func perform(_ action: MailAction) {
        guard canPerform(action) else { return }
        switch action {
        case .commands: panel = .commands; return
        case .folders: panel = .folders; return
        case .calendar: panel = .calendar; return
        case .changeSignIn: phase = .setup; return
        case .removeAccount: question = .removeAccount; return
        case .compose: write(Draft()); return
        case .save: review(); return
        case .startReadThrough: begin(.readThrough); return
        case .startTriage: begin(.triage); return
        case .refresh:
            guard let account else { problem = "Choose “Change sign-in or servers” to sign in again."; return }
            status = "Checking for mail…"
            Task { await account.refresh() }
            return
        case .search:
            guard !searching else { return }
            searching = true
            switchSource()
            return
        default: break
        }
        guard var value = inbox else { return }
        switch action {
        case .listDown, .listUp, .listPageDown, .listPageUp: list.scroll(action); return
        case .down, .up, .freePageDown, .freePageUp: reader.scroll(action); return
        case .pageDown, .pageUp:
            let direction: Inbox.Direction = action == .pageDown ? .backward : .forward
            guard reader.pageReachedBoundary(direction, of: value.message.id), value.page(direction) else { return }
        case .jumpDown: value.page(.backward)
        case .jumpUp: value.page(.forward)
        case .sender: panel = .evidence; return
        case .images: imagesAllowed.insert(value.message.id); return
        case .openAttachment:
            if let part = contents[value.message.id]?.attachments.first { open(part, of: value.message) }
            return
        case .accept, .decline: answer(action == .accept ? .accept : .decline); return
        case .reply: respond(.reply, value.message); return
        case .replyAll: respond(.replyAll, value.message); return
        case .forwardMail: respond(.forward, value.message); return
        case .forward: value.step(.forward)
        case .backward: value.step(.backward)
        case .newest: value.moveToEnd(.forward)
        case .oldest: value.moveToEnd(.backward)
        case .downThread: value.moveThread(1)
        case .upThread: value.moveThread(-1)
        case .older: value.moveMessage(1)
        case .newer: value.moveMessage(-1)
        case .returnToAnchor:
            if value.contextAnchorID == nil { endSearch(); return }
            value.returnToAnchor()
        case .markRead, .toggleRead: value.decide(.toggleRead)
        case .archive: value.decide(.archive)
        case .delete: value.decide(.delete)
        case .tag: value.decide(.tag)
        case .undo: value.decide(.undo)
        default: return
        }
        update(value, atBottom: action == .pageUp, reveal: [.undo, .newest, .oldest].contains(action))
    }

    private func review() {
        if phase == .sample, let inbox {
            panel = .review(inbox.changes)
            return
        }
        Task {
            await pending?.value
            do { panel = .review(try await database?.changes() ?? []) } catch { problem = error.localizedDescription }
        }
    }

    var applyProblem: String? {
        if phase == .sample { return "Sample mail isn’t connected to a mail server." }
        if Stage.current == .reading { return "This version only reads mail, so nothing can be saved to the server yet. Your changes stay on this Mac." }
        return account == nil ? "Sign in to save changes." : nil
    }

    func apply(_ changes: [QueuedChange]) {
        guard let account else { return }
        panel = nil
        busy = true
        status = "Saving changes…"
        Task {
            do {
                let outcome = try await account.apply(changes)
                status = "Saved \(outcome.applied.formatted()) \(outcome.applied == 1 ? "change" : "changes")"
                if !outcome.problems.isEmpty {
                    problem = "\(changes.count - outcome.applied) not saved. " + outcome.problems.prefix(3).joined(separator: " ")
                }
                edits += 1
                if outcome.applied > 0 { (lists, startingOver) = ([:], true) }
                inbox?.forgetHistory()
                reload()
                await account.refresh()
            } catch { problem = error.localizedDescription }
            busy = false
        }
    }

    private func answer(_ answer: Invitation.Answer) {
        guard let inbox, let invitation = invitation(inbox.message.id) else { return }
        if answer == .accept && calendar == nil { panel = .calendar } else { question = .answer(invitation, answer) }
    }

    func confirm(_ invitation: Invitation, _ answer: Invitation.Answer) {
        guard let account else { return }
        busy = true
        Task {
            do {
                let password = try calendar.map { try Keychain.password(service: "calendar", account: $0.user) }
                let warning = try await account.answer(invitation, answer, calendar: calendar, calendarPassword: password)
                status = answer == .accept ? "Accepted. The meeting is on your calendar." : "Declined."
                if let warning { problem = warning }
            } catch { problem = error.localizedDescription }
            busy = false
        }
    }

    func connect(_ found: CalendarServer.Found, user: String, password: String) async throws {
        try Keychain.save(password, service: "calendar", account: user)
        let settings = CalendarSettings(user: user, calendar: found.url, name: found.name)
        try await database?.set("calendar", settings)
        calendar = settings
        panel = nil
    }

    static let attachments = URL.cachesDirectory.appendingPathComponent("Sudora")

    private static func safe(_ name: String) -> String {
        let clean = name.replacing(/[\/:\p{Cc}]/, with: "-").drop { $0 == "." }
        return clean.isEmpty ? "Attachment" : String(clean.suffix(150))
    }

    private func download(_ part: MessagePart, of message: MailMessage, to folder: URL) async throws -> URL {
        guard let account else { throw MailError.missing("Sign in to download attachments.") }
        let data = try await account.data(for: part, of: message)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = Self.safe(part.name) as NSString
        var file = folder.appendingPathComponent(name as String)
        var copy = 2
        while FileManager.default.fileExists(atPath: file.path) {
            let suffix = name.pathExtension.isEmpty ? "" : "." + name.pathExtension
            file = folder.appendingPathComponent("\(name.deletingPathExtension) \(copy)\(suffix)")
            copy += 1
        }
        try data.write(to: file, options: .withoutOverwriting)
        var values = URLResourceValues()
        values.quarantineProperties = [kLSQuarantineTypeKey as String: kLSQuarantineTypeEmailAttachment as String,
                                       kLSQuarantineAgentNameKey as String: "Sudora"]
        try file.setResourceValues(values)
        return file
    }

    func open(_ part: MessagePart, of message: MailMessage, saving: Bool = false) {
        status = "Downloading \(part.name)…"
        Task {
            do {
                let folder = saving ? URL.downloadsDirectory : Self.attachments.appendingPathComponent(UUID().uuidString)
                let file = try await download(part, of: message, to: folder)
                status = saving ? "Saved \(file.lastPathComponent) in Downloads" : ""
                if saving { NSWorkspace.shared.activateFileViewerSelecting([file]) } else { NSWorkspace.shared.open(file) }
            } catch { problem = error.localizedDescription }
        }
    }

    func write(_ draft: Draft) {
        if !drafts.contains(where: { $0.id == draft.id }) { drafts.insert(draft, at: 0) }
        panel = nil
        composing = draft.id
    }

    func write(to url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
        var draft = Draft()
        draft.to = parts.path
        for item in parts.queryItems ?? [] {
            switch item.name.lowercased() {
            case "subject": draft.subject = item.value ?? ""
            case "body": draft.body = item.value ?? ""
            case "cc": draft.cc = item.value ?? ""
            default: break
            }
        }
        write(draft)
    }

    private func respond(_ kind: Outgoing.Kind, _ message: MailMessage) {
        guard let content = contents[message.id] else { return }
        var draft = Outgoing.draft(kind, to: message, content: content, own: settings?.email ?? "")
        guard kind == .forward, !content.attachments.isEmpty, account != nil else { write(draft); return }
        status = "Downloading attachments to forward…"
        Task {
            do {
                for part in content.attachments {
                    let file = try await download(part, of: message, to: fileFolder(draft.id))
                    draft.files.append(.init(url: file, type: part.type))
                }
                status = ""
                write(draft)
            } catch { problem = "The message can’t be forwarded with its attachments. " + error.localizedDescription }
        }
    }

    private func fileFolder(_ draft: UUID) -> URL {
        Self.home.appendingPathComponent("Drafts").appendingPathComponent(draft.uuidString)
    }

    func attach(_ files: [URL], to draft: inout Draft) {
        let folder = fileFolder(draft.id)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for file in files {
                let target = folder.appendingPathComponent(file.lastPathComponent)
                guard !FileManager.default.fileExists(atPath: target.path) else { continue }
                try FileManager.default.copyItem(at: file, to: target)
                let type = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                draft.files.append(.init(url: target, type: type))
            }
        } catch { problem = error.localizedDescription }
    }

    func keep(_ draft: Draft) {
        guard let i = drafts.firstIndex(where: { $0.id == draft.id }) else { return }
        drafts[i] = draft
        pending = Task { [pending] in
            await pending?.value
            guard drafts.contains(where: { $0.id == draft.id }) else { return }
            do { try await database?.save(draft) } catch { problem = "The draft couldn’t be saved. " + error.localizedDescription }
        }
    }

    func discard(_ id: UUID) {
        drafts.removeAll { $0.id == id }
        pending = Task { [pending] in
            await pending?.value
            try? await database?.deleteDraft(id)
            try? FileManager.default.removeItem(at: fileFolder(id))
        }
    }

    func check(_ draft: Draft) async -> Outgoing.Review {
        await account?.refresh()
        var newest: Date?
        if let key = draft.replyingTo { newest = (try? await database?.newest(inThreadOf: key)) ?? nil }
        return Outgoing.review(draft, newestReply: newest)
    }

    var sendProblem: String? {
        if phase == .sample || account == nil { return "Sign in to a mail account to send." }
        return Stage.current == .reading ? "This version only reads mail, so sending is turned off. Your draft is kept." : nil
    }

    func send(_ draft: Draft) async throws {
        guard let account else { throw MailError.missing("Sign in to a mail account to send.") }
        let warning = try await account.send(draft)
        discard(draft.id)
        status = "Sent"
        if let warning { problem = warning }
        Task { await account.refresh() }
    }

    func people(_ text: String) async -> [Address] {
        (try? await database?.people(matching: text)) ?? []
    }
}

enum DiskEncryption {
    static func isOn() async -> Bool {
        await Task.detached {
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/fdesetup")
            process.arguments = ["status"]
            process.standardOutput = output
            guard (try? process.run()) != nil else { return false }
            let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            return text.contains("FileVault is On")
        }.value
    }
}
