import AppKit
import SwiftUI
import SudoraCore
import UniformTypeIdentifiers

struct Sending: Identifiable {
    let draft: Draft
    let review: Outgoing.Review
    var id: UUID { draft.id }
}

enum MailPanel: Identifiable {
    case commands, folders, push, pushed, evidence, calendar, whatsNew([ReleaseNotes]), review([QueuedChange], [Sending], [CalendarChange])
    var id: String {
        switch self {
        case .commands: "commands"
        case .folders: "folders"
        case .push: "push"
        case .pushed: "pushed"
        case .evidence: "evidence"
        case .calendar: "calendar"
        case .whatsNew: "whatsNew"
        case .review: "review"
        }
    }
}

@MainActor final class MailStore: ObservableObject {
    struct ListReveal: Equatable {
        var count = 0
        var gliding = false
    }

    enum Phase { case opening, setup, sample, ready }

    enum Question: Identifiable {
        case removeAccount, discard(Draft)
        var id: String {
            switch self {
            case .removeAccount: "remove"
            case .discard: "discard"
            }
        }
    }

    @Published private(set) var phase = Phase.opening
    @Published private(set) var inbox: Inbox? { didSet { if inbox != nil { showBadge() } } }
    @Published private(set) var folders: [MailFolder] = []
    @Published private(set) var folder: MailFolder?
    @Published private(set) var drafts: [Draft] = []
    @Published private(set) var inboxes: [MailInbox] = []
    @Published private(set) var open = MailInbox.all
    @Published private(set) var unread: [String: Int] = [:]
    @Published private(set) var pushed: [MailThread] = []
    @Published private var lastPush: MailThread?
    @Published private(set) var pushing: [String: MailThread] = [:]
    @Published private(set) var contents: [String: MessageContent] = [:]
    @Published private(set) var inline: [String: [String: String]] = [:]
    @Published private(set) var readings: [String: Reading] = [:]
    @Published private(set) var quotesShown: Set<String> = []
    @Published private var imagesAllowed: Set<String> = []
    @Published private var imageSenders: Set<String> = []
    @Published private(set) var status = ""
    @Published private var changed = 0
    @Published private(set) var busy = false
    @Published private(set) var navigation = UserDefaults.standard.string(forKey: navigationKey)
        .flatMap(Inbox.Navigation.init(rawValue:)) ?? .triage
    @Published private(set) var arrived: [String: String] = [:]
    @Published private(set) var listReveal = ListReveal()
    @Published private(set) var calendar: CalendarSettings?
    @Published var panel: MailPanel?
    @Published var question: Question?
    @Published var problem: String?
    @Published var searching = false
    @Published var query = "" { didSet { if query != oldValue { searchChanged() } } }
    @Published private(set) var editing: UUID?

    let list = ScrollHandle()
    let reader = ScrollHandle()
    let pictures = ThreadPictures()
    private(set) var settings: AccountSettings?
    private(set) var pending: Task<Void, Never>?
    private(set) var applying: Task<Void, Never>?
    private var typing: Draft?
    private var saving: Task<Void, Never>?
    private var arriving: String?
    private var cameFrom: (message: String, inbox: MailInbox)?
    private var revealing = false
    private var skimming = false
    private var loading: Task<Void, Never>?
    private var database: MailDatabase?
    private var account: MailAccount?
    private var sample: [MailThread] = []
    private var everything: [MailThread] = []
    private var positions: [String: Int] = [:]
    private var sorting = Sorting()
    private var visited: [MailInbox: Inbox] = [:]
    private var settled: Set<String> = []
    private var anchor: (reader: CGFloat, list: CGFloat)?
    private var opening = false
    private var afterPanel: (@MainActor @Sendable () -> Void)?
    private var edits = 0
    private var source = 0
    private var reloading = false
    private var reloadAgain = false
    private var polling: Task<Void, Never>?
    private var searchDelay: Task<Void, Never>?
    private var arrivalNotice: Task<Void, Never>?
    private var returning: Task<Void, Never>?
    private var lists: [Int64: UnreadFilter] = [:]
    private var listsAreFixed = false
    private var startingOver = false
    private var triaging = true
    private static let navigationKey = "Sudora.navigation"
    static let home = ProcessInfo.processInfo.environment["SUDORA_HOME"].map { URL(fileURLWithPath: $0) }
        ?? URL.applicationSupportDirectory.appendingPathComponent("Sudora")

    init() { Task { await open() } }

    @Published var guestAnswers: [String: GuestAnswer] = [:]
    @Published var eventsQueued = 0
    weak var events: CalendarStore?

    var title: String? { isMainList ? nil : folder?.name }
    var queued: Int { changed + pushing.count + drafts.count { $0.status == .waiting } + eventsQueued }
    var own: Address { Address(name: settings?.name ?? "", email: settings?.email ?? "me@localhost") }
    var editor: Draft? {
        drafts.first { $0.id == editing && $0.key(own: own.email) == inbox?.message.id }
    }
    var openDraft: Draft? {
        guard let inbox else { return nil }
        let keys = Set(inbox.thread.messages.map(\.id))
        let open = drafts.filter { draft in
            draft.answer == nil && keys.contains(draft.key(own: own.email)) && (draft.status == .writing || draft.status == .waiting && !busy)
        }
        if inbox.message.draft != nil { return open.first { $0.key(own: own.email) == inbox.message.id } }
        return open.first { $0.replyingTo == inbox.message.id } ?? open.max { $0.started < $1.started }
    }
    private var isMainList: Bool { phase == .sample || !searching && folder?.role == .inbox }
    var isModal: Bool { panel != nil || question != nil }

    var unreadOnly: Bool { triaging && mode == .triage && !searching }
    var mode: Inbox.Navigation { open == .all ? navigation : .readThrough }
    func name(_ inbox: MailInbox) -> String { inbox == .all && navigation == .triage ? "Unread" : inbox.name }

    private func open() async {
        do {
            let database = try MailDatabase(directory: Self.home)
            self.database = database
            drafts = try await database.drafts()
            for var draft in drafts where draft.status == .sending {
                draft.state = draft.answer == nil ? .writing : .waiting
                keep(draft)
                problem = "Sudora closed while sending “\(draft.subject)”, so it may have been sent. Check your Sent folder before sending it again."
            }
            calendar = try await database.value("calendar")
            imageSenders = try await database.value("imageSenders") ?? []
            let news = try await database.unread(ReleaseNotes.all)
            if !news.isEmpty, panel == nil, editing == nil { panel = .whatsNew(news) }
            guard let settings: AccountSettings = try await database.value("account") else {
                phase = .setup
                return
            }
            self.settings = settings
            folders = try await database.folders()
            folder = folders.first { $0.role == .inbox }
            phase = .ready
            reload()
            Task {
                do { try await database.sortSavedMail() } catch { problem = error.localizedDescription }
                reload()
            }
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
        (sorting, open, visited, everything, positions) = (Sorting(), .all, [:], [], [:])
        contents = [:]
        (lists, pushing) = ([:], [:])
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
        sample = sample.map { edited[$0.id] ?? $0 }.withoutDrafts()
        show(listed(sample.adding(drafts, own: own, startingThreads: true), in: 0))
    }

    func leaveSample() {
        inbox = nil
        contents = [:]
        changed = 0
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
            try? FileManager.default.removeItem(at: Self.attachments)
            (settings, calendar, inbox, folder, folders, drafts) = (nil, nil, nil, nil, [], [])
            (contents, changed, status) = ([:], 0, "")
            pushing = [:]
            (imageSenders, imagesAllowed) = ([], [])
            (sorting, open, visited, everything, positions) = (Sorting(), .all, [:], [], [:])
            NSApp.dockTile.badgeLabel = nil
            phase = .setup
        }
    }

    private func start(_ settings: AccountSettings, password: String) {
        guard let database else { return }
        let account = MailAccount(settings: settings, password: password, database: database) { [weak self] event in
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
                    var rows: [MailThread] = searching ? try await database.search(query)
                        : place == nil ? [] : try await database.threads(in: place!)
                    let count = try await database.changes().count
                    var sorting = try await database.sorting(own: own.email)
                    let isMain = !searching && place?.role == .inbox
                    let sent = isMain && sorting.inboxes.contains(.sent) ? try await database.sentThreads(besides: rows) : []
                    guard stamp == (edits, source) else { reloadAgain = true; continue }
                    for draft in drafts where draft.status == .sent {
                        if try await database.contains(draft.key(own: own.email)) { discard(draft.id) }
                    }
                    guard stamp == (edits, source) else { reloadAgain = true; continue }
                    let away = isMain ? rows.filter { $0.pushedUntil != nil } : []
                    if isMain { rows.removeAll { $0.pushedUntil != nil && pushing[$0.id] == nil } }
                    let all = (rows + sent).adding(drafts, own: own, startingThreads: isMain)
                    let gone = Set(sent.map(\.id)).subtracting(settled)
                    sorting.sentOnly = Set(all.filter { thread in
                        gone.contains(thread.id) && thread.later == nil && !thread.messages.contains { $0.draft != nil }
                    }.map(\.id))
                    if isMain {
                        pushing = pushing.filter { id, _ in away.contains { $0.id == id } }
                        pushed = (away + all.filter { $0.waitingUntil != nil }).sorted { $0.later!.date < $1.later!.date }
                        waitForNextReturn()
                    }
                    let shown = searching || isMain ? all : place.map { listed(all, in: $0.id) } ?? all
                    self.folders = folders
                    if folder == nil { folder = place }
                    changed = count
                    self.sorting = sorting
                    if !sorting.inboxes.contains(open) { open = .all }
                    show(shown)
                } catch { problem = error.localizedDescription }
                try? await Task.sleep(for: .milliseconds(700))
            } while reloadAgain
            reloading = false
        }
    }

    private func waitForNextReturn() {
        returning?.cancel()
        guard let next = pushed.first?.later?.date else { return }
        returning = Task {
            try? await Task.sleep(for: .seconds(max(1, next.timeIntervalSinceNow + 0.5)))
            if !Task.isCancelled { reload() }
        }
    }

    private func setLater(_ thread: MailThread, _ later: Later?) {
        edits += 1
        let (until, forReply) = (later?.date, later?.isWait == true)
        if var draft = drafts.first(where: { $0.key(own: own.email) == thread.messages[0].id }) {
            draft.wait = until
            keep(draft)
            if draft.status == .sent { saveWait(for: draft) }
            if forReply || thread.waitingUntil != nil { return }
        }
        pending = Task { [pending] in
            await pending?.value
            do { try await database?.push(thread, until: until, forReply: forReply) } catch { problem = "The date couldn’t be saved. " + error.localizedDescription }
        }
    }

    private func saveWait(for draft: Draft) {
        let until = draft.wait.flatMap { $0 > .now ? $0 : nil }
        let key = draft.key(own: own.email)
        pending = Task { [pending] in
            await pending?.value
            do { try await database?.wait(forReplyTo: key, answering: draft.replyingTo, until: until) }
            catch { problem = "The date couldn’t be saved. " + error.localizedDescription }
        }
    }

    var waitsForReply: Bool { inbox.map { $0.thread.messages[0].sent || $0.thread.later?.isWait == true } == true }

    func push(until: Date) {
        panel = nil
        guard canPush, var value = inbox else { return }
        let thread = value.thread
        if waitsForReply {
            value.decide(.wait)
            update(value)
            setLater(thread, .waiting(until: until))
            lastPush = thread
            status = "Waiting for a reply until " + MailDate.brief(until)
            mark(thread, .waiting(until: until))
            return
        }
        value.decide(.push)
        update(value)
        setLater(thread, .pushed(until: until))
        lastPush = thread
        pushing[thread.id] = thread
        status = "Pushed to " + MailDate.later(until)
        mark(thread, .pushed(until: until))
    }

    func bringBack(_ thread: MailThread) {
        panel = nil
        setLater(thread, nil)
        lastPush = nil
        pushing[thread.id] = nil
        arriving = thread.messages[0].id
        if thread.waitingUntil == nil { lists[folder?.id ?? 0]?.keep(thread) }
        reload()
    }

    private func undoPush(_ thread: MailThread, focus: String? = nil) {
        setLater(thread, thread.later)
        lastPush = nil
        pushing[thread.id] = nil
        status = ""
        mark(thread, thread.later, focus: focus)
    }

    private func mark(_ thread: MailThread, _ later: Later?, focus: String? = nil) {
        placeDrafts(focus: focus) {
            if let i = self.positions[thread.id] { self.everything[i].later = later }
        }
        reload()
    }

    private var canPush: Bool {
        guard phase == .ready, isMainList, let thread = inbox?.thread, thread.move == nil else { return false }
        if pushing[thread.id] != nil { return true }
        let drafts = thread.messages.compactMap(\.draft)
        guard waitsForReply else { return drafts.isEmpty && !sorting.sentOnly.contains(thread.id) }
        return drafts.allSatisfy { $0 == .sent || $0 == .waiting && !busy }
    }

    private func listed(_ rows: [MailThread], in folder: Int64) -> [MailThread] {
        let unread = keptUnread(rows, in: folder)
        return unreadOnly ? unread : rows
    }

    private func keptUnread(_ rows: [MailThread], in folder: Int64) -> [MailThread] {
        var list = listsAreFixed || phase == .sample ? lists[folder] ?? UnreadFilter() : UnreadFilter()
        let unread = list.threads(rows)
        lists[folder] = list
        return unread
    }

    private var sorted: Bool { phase == .ready && isMainList }

    private func rows(in inbox: MailInbox) -> [MailThread] {
        let rows = everything.filter { sorting.holds($0.id, in: inbox) }
        return inbox == .all && unreadOnly ? keptUnread(rows, in: folder?.id ?? 0) : rows
    }

    private func gather(_ rows: [MailThread]) {
        everything = rows
        positions = Dictionary(rows.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        inboxes = sorted ? sorting.occupied(by: rows, keeping: open) : []
        count()
    }

    private func gatherEdits(_ threads: [MailThread]) {
        for thread in threads { if let i = positions[thread.id] { everything[i] = thread } }
        count()
    }

    private func count() {
        unread = sorted ? sorting.unread(in: everything) : [:]
    }

    private func turn(_ step: Int) {
        guard sorted else { return }
        let waiting = keptUnread(everything.filter { sorting.holds($0.id, in: .all) }, in: folder?.id ?? 0)
        let stops = sorting.occupied(by: waiting, keeping: open)
        guard let i = stops.firstIndex(of: open), stops.count > 1 else { return }
        show(stops[(i + step + stops.count) % stops.count])
    }

    func show(_ next: MailInbox) {
        guard sorted, next != open, inboxes.contains(next) else { return }
        if let inbox { gatherEdits(inbox.threads) }
        settle()
        visited[open] = inbox
        source += 1
        open = next
        let rows = rows(in: next)
        var value = visited[next]
        if value == nil || !value!.refresh(rows, unreadOnly: unreadOnly) {
            value = Inbox(threads: rows, navigation: mode, atOldestUnread: next != .sent, unreadOnly: unreadOnly)
        }
        anchor = nil
        contents = [:]
        inbox = value
        count()
        loadContents()
        if let value { reader.reveal(value.message.id, at: .top) }
        showSelection(gliding: false)
        leaveEditorIfMoved()
        if reloading { reloadAgain = true }
    }

    private func show(_ all: [MailThread]) {
        if let arriving, sorted, let thread = all.first(where: { $0.messages.contains { $0.id == arriving } }),
           !sorting.holds(thread.id, in: open) { open = sorting.holds(thread.id, in: .all) ? .all : .sent }
        gather(all)
        if sorted { _ = keptUnread(all.filter { sorting.holds($0.id, in: .all) }, in: folder?.id ?? 0) }
        let rows = sorted ? rows(in: open) : all
        var next = inbox
        defer { startingOver = false }
        if next == nil || !next!.refresh(rows, unreadOnly: unreadOnly, startingOver: startingOver) {
            next = Inbox(threads: rows, navigation: searching ? .readThrough : mode, atOldestUnread: !searching && open != .sent,
                         unreadOnly: unreadOnly)
            if let next { reader.reveal(next.message.id, at: .top) }
            showSelection(gliding: false)
        } else if next!.message.id != inbox!.message.id {
            reader.reveal(next!.message.id, at: .top)
            showSelection(gliding: true)
        }
        if let id = arriving {
            arriving = nil
            next?.selectMessage(id)
            reader.reveal(id, at: .top)
            showSelection(gliding: true)
        }
        if revealing { showSelection(gliding: false) }
        revealing = false
        if next?.thread.id != inbox?.thread.id, phase == .ready { contents = [:] }
        inbox = next
        leaveEditorIfMoved()
        loadContents()
        if next == nil { showBadge() }
    }

    private func showSelection(gliding: Bool) { listReveal = ListReveal(count: listReveal.count + 1, gliding: gliding) }

    private func showBadge() {
        guard phase == .ready, isMainList else { return }
        let unread = unread[MailInbox.all.id] ?? 0
        let label = unread > 0 ? unread.formatted() : nil
        if NSApp.dockTile.badgeLabel != label { NSApp.dockTile.badgeLabel = label }
    }

    private func switchSource() {
        source += 1
        lastPush = nil
        inbox = nil
        (visited, everything, positions) = ([:], [], [:])
        anchor = nil
        contents = [:]
        reload()
    }

    func go(to folder: MailFolder) {
        panel = nil
        self.folder = folder
        open = .all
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
        guard let inbox else { return }
        guard phase == .ready, let database else { addDraftContents(); return }
        let thread = inbox.thread
        addDraftContents()
        let missing = thread.messages.contains { $0.draft == nil && contents[$0.id] == nil }
        guard missing else { return }
        if inbox.message.draft == nil, contents[inbox.message.id] == nil { reader.hold(inbox.message.id) }
        loading?.cancel()
        loading = Task { [skimming] in
            if skimming { try? await Task.sleep(for: .milliseconds(150)) }
            guard !Task.isCancelled else { return }
            do {
                let loaded = try await database.contents(thread)
                guard self.inbox?.thread.id == thread.id else { return }
                let ready = await Reading.prepare(thread, loaded)
                guard self.inbox?.thread.id == thread.id else { return }
                (contents, readings) = (loaded, ready)
                addDraftContents()
            } catch { problem = error.localizedDescription }
        }
    }

    private func addDraftContents() {
        guard let inbox, phase == .sample || inbox.thread.messages.contains(where: { $0.draft != nil }) else { return }
        for draft in drafts {
            let key = draft.key(own: own.email)
            if inbox.thread.messages.contains(where: { $0.id == key && $0.draft != nil }) {
                contents[key] = draft.content
                loadPictures(draft, key)
            }
        }
        let (thread, known) = (inbox.thread, contents)
        Task {
            let ready = await Reading.prepare(thread, known)
            if self.inbox?.thread.id == thread.id { readings = ready }
        }
    }

    private func loadPictures(_ draft: Draft, _ key: String) {
        let pictures = draft.pictures
        guard inline[key] == nil || editing != draft.id && inline[key]?.count != pictures.count else { return }
        inline[key] = inline[key] ?? [:]
        guard !pictures.isEmpty else { return }
        Task {
            inline[key] = await Task.detached { Self.read(pictures) }.value
        }
    }

    private nonisolated static func read(_ pictures: [Quote.Picture]) -> [String: String] {
        Dictionary(pictures.compactMap { picture in
            (try? Data(contentsOf: picture.file.url)).map { (picture.id, "data:\(picture.file.type);base64,\($0.base64EncodedString())") }
        }) { first, _ in first }
    }

    func loadInline(_ message: MailMessage) {
        guard message.draft == nil, let account, inline[message.id] == nil,
              let content = contents[message.id] else { return }
        let parts = content.pictures
        guard !parts.isEmpty else { return }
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
        lastPush = nil
        edits += 1
        let edited = Set(output.edited.map(\.id))
        gatherEdits(next.threads.filter { $0.messages.contains { edited.contains($0.id) } })
        guard phase == .ready, let database else { changed = next.changes.count; return }
        pending = Task { [pending] in
            await pending?.value
            do {
                try await database.save(output)
                changed = try await database.changes().count
            } catch { problem = "Recent changes are in memory only. " + error.localizedDescription }
        }
    }

    private func begin(_ next: Inbox.Navigation) {
        let filtered = unreadOnly
        navigation = next
        visited = [:]
        UserDefaults.standard.set(next.rawValue, forKey: Self.navigationKey)
        if next == .triage { triaging = true }
        if searching { endSearch(); return }
        if open != .all { show(MailInbox.all); return }
        if var value = inbox {
            value.navigate(next)
            update(value)
        }
        guard filtered != unreadOnly || inbox == nil else { return }
        source += 1
        revealing = true
        if phase == .sample { showSample() } else { reload() }
    }

    func canPerform(_ action: MailAction) -> Bool {
        phase == .ready || phase == .sample ? !isModal && enabled(action) : false
    }

    func enabled(_ action: MailAction) -> Bool {
        if phase == .sample, [.search, .folders, .refresh, .calendar, .changeSignIn, .removeAccount].contains(action) { return false }
        if action == .save { return queued > 0 && !busy && events?.applying == nil }
        if [.nextInbox, .previousInbox].contains(action) { return inboxes.count > 1 }
        if action == .pushed { return phase == .ready && isMainList }
        if action == .undo, lastPush != nil { return true }
        if action.worksWithoutMail { return true }
        guard let inbox else { return false }
        if action == .edit { return openDraft != nil }
        if let draft = inbox.message.draft {
            if action == .delete { return draft == .writing || draft == .waiting && !busy }
            if [.reply, .replyAll, .forwardMail].contains(action) { return false }
        }
        let content = contents[inbox.message.id]
        switch action {
        case .push: return canPush
        case .toggleRead: return !inbox.message.sent || inbox.thread.returned != nil
        case .archive: return inbox.canMove(.archive) && (searching || folder?.role != .archive)
        case .delete: return inbox.canMove(.delete)
        case .spam: return inbox.canMove(.spam)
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
        case .images: return readings[inbox.message.id]?.remoteImages == true && !showsImages(inbox.message.id)
        case .senderImages: return readings[inbox.message.id]?.remoteImages == true && inbox.message.draft == nil && folder?.role != .junk
        case .quote: return readings[inbox.message.id]?.quoted != nil
        case .openAttachment: return content?.attachments.isEmpty == false && account != nil
        case .accept where guestAnswers[inbox.message.id] != nil:
            return Stage.current == .full && !busy && events?.applying == nil && guestAnswers[inbox.message.id].map { [.open, .queued].contains($0.state) && !$0.proposes } == true
        case .accept, .maybe, .decline: return invitation(inbox.message.id)?.isRequest == true && account != nil && !busy
        case .reply, .replyAll, .forwardMail: return content != nil
        default: return true
        }
    }

    func showsImages(_ id: String) -> Bool {
        imagesAllowed.contains(id) || folder?.role != .junk && inbox?.thread.messages.first { $0.id == id }.map(alwaysShowsImages) == true
    }

    func alwaysShowsImages(_ message: MailMessage) -> Bool { imageSenders.contains(message.address.lowercased()) }

    func showImages(_ message: MailMessage) { imagesAllowed.insert(message.id) }

    func alwaysShowImages(_ message: MailMessage) {
        let sender = message.address.lowercased()
        if imageSenders.remove(sender) == nil { imageSenders.insert(sender) } else { imagesAllowed.remove(message.id) }
        let senders = imageSenders
        guard phase == .ready else { return }
        pending = Task { [pending] in
            await pending?.value
            do { try await database?.set("imageSenders", senders) } catch { problem = "The sender couldn’t be saved. " + error.localizedDescription }
        }
    }

    func finishReading(_ news: [ReleaseNotes]) {
        panel = nil
        pending = Task { [pending] in
            await pending?.value
            do { try await database?.markRead(news) } catch { problem = error.localizedDescription }
        }
    }

    func toggleQuote(_ id: String) {
        if quotesShown.remove(id) == nil { quotesShown.insert(id) }
        if contents[id]?.html == nil { pictures.forget(id) }
    }

    func summary(_ id: String) -> String? {
        contents[id].map { readings[id]?.summary(of: $0, open: quotesShown.contains(id)) ?? $0.text }
    }

    var current: MailMessage? {
        let answered = editor?.replyingTo
        return inbox?.thread.messages.first { $0.id == answered } ?? inbox?.message
    }

    func clicked(_ id: String) {
        guard editor == nil, var value = inbox, value.message.id != id, value.selectMessage(id) else { return }
        update(value, scrolling: false)
    }

    func invitation(_ id: String) -> Invitation? { contents[id]?.calendar.flatMap(Invitation.init) }

    func selectThread(_ id: String) {
        guard var value = inbox else { return }
        if value.thread.id == id, canPerform(.edit) { perform(.edit); return }
        value.selectThread(id)
        update(value, reveal: true)
    }

    func selectMessage(_ id: String) {
        guard var value = inbox, value.selectMessage(id) else { return }
        update(value)
    }

    func choose(_ action: MailAction) {
        guard enabled(action) else { return }
        afterPanel = { self.perform(action) }
        panel = nil
    }

    private static func neighbor(from old: Inbox, to new: Inbox) -> Inbox.Direction? {
        guard old.thread.id == new.thread.id, let a = old.thread.messages.firstIndex(where: { $0.id == old.message.id }),
              let b = new.thread.messages.firstIndex(where: { $0.id == new.message.id }), abs(a - b) == 1 else { return nil }
        return b > a ? .backward : .forward
    }

    func didDismissPanel() {
        guard let act = afterPanel else { return }
        afterPanel = nil
        DispatchQueue.main.async(execute: act)
    }

    private func update(_ value: Inbox, atBottom: Bool = false, reveal: Bool = false, scrolling: Bool = true) {
        var next = value
        commit(&next)
        let previous = inbox
        let previousAnchor = previous?.contextAnchorID
        let neighbor = reveal || skimming ? nil : previous.flatMap { Self.neighbor(from: $0, to: next) }
        if previousAnchor == nil, next.contextAnchorID != nil { anchor = (reader.offset, list.offset) }
        inbox = next
        if phase == .ready, previous?.thread.id != next.thread.id { contents = [:] }
        if previous?.message.id != next.message.id, contents[next.message.id]?.html != nil, reader.heights[next.message.id] == nil { reader.hold(next.message.id) }
        loadContents()
        if let point = anchor, previousAnchor == next.message.id, next.contextAnchorID == nil {
            reader.reveal(next.message.id, at: .saved(point.reader))
            list.scroll(to: point.list)
        } else if scrolling, reveal || previous?.message.id != next.message.id {
            reader.reveal(next.message.id, at: atBottom ? .bottom : .top, beside: neighbor)
            if reveal || previous?.thread.id != next.thread.id { showSelection(gliding: true) }
        }
        if next.contextAnchorID == nil { anchor = nil }
        leaveEditorIfMoved()
    }

    func perform(_ action: MailAction, repeating: Bool = false) {
        skimming = repeating
        defer { skimming = false }
        guard canPerform(action) else { return }
        switch action {
        case .commands: panel = .commands; return
        case .folders: panel = .folders; return
        case .push:
            if let thread = inbox.flatMap({ pushing[$0.thread.id] }) { undoPush(thread) } else { panel = .push }
            return
        case .pushed: panel = .pushed; return
        case .undo: if let lastPush { undoPush(lastPush, focus: lastPush.messages[0].id); return }
        case .whatsNew: panel = .whatsNew(ReleaseNotes.all); return
        case .calendar: panel = .calendar; return
        case .changeSignIn: phase = .setup; return
        case .removeAccount: question = .removeAccount; return
        case .compose: write(Draft()); return
        case .save: review(); return
        case .nextInbox: turn(1); return
        case .previousInbox: turn(-1); return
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
        if action == .edit { if let openDraft { edit(openDraft) }; return }
        if value.message.draft != nil, let draft = drafts.first(where: { $0.key(own: own.email) == value.message.id }) {
            if action == .delete { question = .discard(draft); return }
        }
        switch action {
        case .listDown, .listUp, .listPageDown, .listPageUp: list.scroll(action); return
        case .down, .up, .freePageDown, .freePageUp: reader.scroll(action); return
        case .pageDown, .pageUp:
            let direction: Inbox.Direction = action == .pageDown ? .backward : .forward
            guard reader.pageReachedBoundary(direction, of: value.message.id), value.page(direction) else { return }
        case .jumpDown: value.page(.backward)
        case .jumpUp: value.page(.forward)
        case .sender: panel = .evidence; return
        case .images: showImages(value.message); return
        case .senderImages: alwaysShowImages(value.message); return
        case .quote: toggleQuote(value.message.id); return
        case .openAttachment:
            if let part = contents[value.message.id]?.attachments.first { open(part, of: value.message) }
            return
        case .accept where guestAnswers[value.message.id] != nil: guestAnswers[value.message.id].map { events?.record($0) }; return
        case .accept, .maybe, .decline: answer(action == .accept ? .accept : action == .maybe ? .maybe : .decline); return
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
        case .toggleRead:
            if value.thread.returned != nil {
                let returned = value.thread
                setLater(returned, nil)
                value.settleReturned()
                settled.insert(returned.id)
                gatherEdits([value.thread])
                if !value.message.unread { lastPush = returned; break }
            }
            value.decide(.toggleRead)
        case .archive: value.decide(.archive)
        case .delete: value.decide(.delete)
        case .spam: value.decide(folder?.role == .junk && !searching ? .notSpam : .spam)
        case .undo: value.decide(.undo)
        default: return
        }
        update(value, atBottom: action == .pageUp, reveal: [.undo, .newest, .oldest].contains(action))
    }

    private func review() {
        if phase == .sample, let inbox {
            panel = .review(inbox.changes, [], [])
            return
        }
        Task {
            await pending?.value
            do {
                let changes = try await database?.changes() ?? []
                var sending: [Sending] = []
                for draft in drafts where draft.status == .waiting { sending.append(Sending(draft: draft, review: await check(draft))) }
                let dates = try await events?.reviewed() ?? []
                if changes.isEmpty, sending.isEmpty, dates.isEmpty { startOver(); reload() } else { panel = .review(changes, sending, dates) }
            } catch { problem = error.localizedDescription }
        }
    }

    private func startOver(keeping sent: Set<String> = []) {
        startingOver = true
        (lists, settled, pushing, lastPush) = ([:], [], [:], nil)
        if let main = folders.first(where: { $0.role == .inbox }) { lists[main.id] = UnreadFilter(keeping: sent) }
        edits += 1
        status = ""
        visited = [:]
    }

    var applyProblem: String? {
        if phase == .sample { return "Sample mail isn’t connected to a mail server." }
        if Stage.current == .reading { return "This version only reads mail, so nothing can be saved to the server yet. Your changes stay on this Mac." }
        return account == nil ? "Sign in to save changes." : nil
    }

    func apply(_ changes: [QueuedChange], _ sending: [Sending], _ dates: [CalendarChange]) {
        guard let account, let database, applyProblem == nil else { return }
        panel = nil
        if !dates.isEmpty { events?.save(dates) }
        if changes.isEmpty, sending.isEmpty, pushing.isEmpty { return }
        busy = true
        status = sending.isEmpty ? "Saving changes…" : "Sending…"
        applying = Task {
            var problems: [String] = []
            var report: [String] = []
            var saved = false
            do {
                if !changes.isEmpty {
                    let outcome = try await account.apply(changes)
                    report.append("Saved \(outcome.applied.formatted()) \(outcome.applied == 1 ? "change" : "changes")")
                    if !outcome.problems.isEmpty {
                        problems.append("\(changes.count - outcome.applied) not saved. " + outcome.problems.prefix(3).joined(separator: " "))
                    }
                    saved = outcome.applied > 0
                }
            } catch { problems.append(error.localizedDescription) }
            var sent: Set<String> = []
            for item in sending where item.review.blocking.isEmpty {
                if await deliver(item.draft, account, database, &problems) { sent.insert(item.draft.key(own: own.email)) }
            }
            if !sending.isEmpty { report.append("Sent \(sent.count) of \(sending.count)") }
            if saved || !sent.isEmpty || !pushing.isEmpty { startOver(keeping: sent) }
            edits += 1
            status = report.joined(separator: ". ")
            if !problems.isEmpty { problem = problems.joined(separator: " ") }
            inbox?.forgetHistory()
            visited = [:]
            busy = false
            reload()
            Task { await account.refresh() }
            if sending.contains(where: { $0.draft.answer != nil }) { events?.perform(.refresh) }
        }
    }

    private func deliver(_ draft: Draft, _ account: MailAccount, _ database: MailDatabase, _ problems: inout [String]) async -> Bool {
        var draft = draft
        let name = draft.subject.isEmpty ? "(No subject)" : draft.subject
        do {
            await pending?.value
            draft.state = .sending
            try await database.save(draft)
            keep(draft)
            let password = try draft.answer == nil ? nil : calendar.map { try Keychain.password(service: "calendar", account: $0.user) }
            let warning = try await account.send(draft, calendar: calendar, calendarPassword: password)
            draft.state = .sent
            keep(draft)
            if draft.wait != nil { saveWait(for: draft) }
            if let warning { problems.append(warning) }
            return true
        } catch {
            draft.state = error as? MailError == .uncertain && draft.answer == nil ? .writing : .waiting
            keep(draft)
            problems.append("“\(name)” wasn’t sent. \(error.localizedDescription)")
            return false
        }
    }

    func answer(to id: String) -> Draft? {
        drafts.first { $0.answer != nil && $0.replyingTo == id && $0.status == .waiting }
    }

    private func answer(_ answer: Invitation.Answer) {
        guard let message = inbox?.message, let content = contents[message.id] else { return }
        let queued = self.answer(to: message.id)
        if let queued, queued.answer == answer { remove(queued); return }
        if let sendProblem { problem = sendProblem; return }
        if answer != .decline && calendar == nil { panel = .calendar; return }
        guard var draft = Outgoing.answer(answer, to: message, content: content, own: own) else {
            problem = "This invitation doesn’t say who to reply to."
            return
        }
        if let queued { draft.id = queued.id } else { drafts.insert(draft, at: 0) }
        keep(draft)
        placeDrafts(focus: message.id)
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
        if panel != nil {
            afterPanel = { self.write(draft) }
            panel = nil
            return
        }
        settle()
        var draft = draft
        guard [.writing, .waiting].contains(draft.status), !busy || draft.status == .writing else { return }
        if !drafts.contains(where: { $0.id == draft.id }) { drafts.insert(draft, at: 0) }
        if draft.status == .waiting, draft.answer == nil {
            draft.state = .writing
            keep(draft)
        } else if drafts.first(where: { $0.id == draft.id }) != draft { keep(draft) }
        if editing == nil, let inbox { cameFrom = (inbox.message.id, open) }
        let key = draft.key(own: own.email)
        if inline[key]?.count != draft.pictures.count { inline[key] = Self.read(draft.pictures) }
        if draft.answer == nil { editing = draft.id }
        if isMainList || inbox?.thread.messages.contains(where: { $0.id == draft.replyingTo || $0.id == key }) == true {
            placeDrafts(focus: key)
        } else if let main = folders.first(where: { $0.role == .inbox }) {
            go(to: main)
            arriving = key
        }
    }

    private func placeDrafts(focus: String? = nil, after change: () -> Void = {}) {
        edits += 1
        arriving = focus
        if let inbox { gatherEdits(inbox.threads) }
        change()
        show(everything.withoutDrafts().adding(drafts, own: own, startingThreads: isMainList))
    }

    func typed(_ draft: Draft) {
        typing = draft
        saving?.cancel()
        saving = Task {
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled { settle() }
        }
    }

    func settle() {
        saving?.cancel()
        guard let draft = typing else { return }
        typing = nil
        keep(draft)
    }

    private func leaveEditorIfMoved() {
        guard let editing, inbox != nil, editor == nil else { return }
        settle()
        self.editing = nil
        let blank = drafts.first { $0.id == editing }?.isBlank == true
        if blank { discard(editing) }
        Task { placeDrafts() }
    }

    func closeEditor() {
        settle()
        guard let draft = editor else { return }
        editing = nil
        if draft.isBlank { remove(draft) } else { placeDrafts() }
    }

    func remove(_ draft: Draft) {
        if editing == draft.id { (editing, typing) = (nil, nil) }
        discard(draft.id)
        goBack(from: draft)
    }

    private func goBack(from draft: Draft) {
        let key = draft.key(own: own.email)
        guard let cameFrom, cameFrom.message != key || drafts.contains(where: { $0.id == draft.id }) else {
            return placeDrafts(focus: draft.replyingTo)
        }
        if sorted, inboxes.contains(cameFrom.inbox) { open = cameFrom.inbox }
        placeDrafts(focus: cameFrom.message)
    }

    func queue(_ draft: Draft) async -> [String] {
        if let sendProblem { return [sendProblem] }
        let review = await check(draft)
        guard review.blocking.isEmpty else { return review.blocking }
        guard editing == draft.id else { return [] }
        var draft = draft
        (draft.state, draft.queuedAt) = (.waiting, .now)
        saving?.cancel()
        typing = nil
        keep(draft)
        editing = nil
        if let original = draft.replyingTo, var value = inbox {
            value.markRead(original)
            commit(&value)
            inbox = value
        }
        goBack(from: draft)
        return []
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
        guard kind == .forward, !content.attachments.isEmpty, account != nil else { write(draft, quoting: message, content); return }
        status = "Downloading attachments to forward…"
        Task {
            do {
                for part in content.attachments {
                    let file = try await download(part, of: message, to: fileFolder(draft.id))
                    draft.files.append(.init(url: file, type: part.type))
                }
                status = ""
                write(draft, quoting: message, content)
            } catch { problem = "The message can’t be forwarded with its attachments. " + error.localizedDescription }
        }
    }

    private func edit(_ draft: Draft) {
        guard let message = inbox?.thread.messages.first(where: { $0.id == draft.replyingTo }), let content = contents[message.id] else {
            write(draft)
            return
        }
        var restored = draft
        restored.restoreQuote(of: message, content: content)
        if restored == draft { write(draft) } else { write(restored, quoting: message, content) }
    }

    private func write(_ draft: Draft, quoting message: MailMessage, _ content: MessageContent) {
        guard account != nil, draft.quote != nil, !content.pictures.isEmpty else { write(draft); return }
        guard !opening else { return }
        opening = true
        let shown = inline[message.id] ?? [:]
        if shown.count < content.pictures.count { status = "Loading the pictures in this message…" }
        Task {
            defer { (opening, status) = (false, "") }
            var draft = draft
            for (i, part) in content.pictures.enumerated() {
                let folder = fileFolder(draft.id).appendingPathComponent("Pictures/\(i)")
                if let file = try? await picture(part, shown[part.contentID!], of: message, to: folder) {
                    draft.quote?.pictures.append(.init(id: part.contentID!, file: .init(url: file, type: part.type)))
                }
            }
            write(draft)
        }
    }

    private func picture(_ part: MessagePart, _ shown: String?, of message: MailMessage, to folder: URL) async throws -> URL {
        guard let shown, let comma = shown.firstIndex(of: ",") else { return try await download(part, of: message, to: folder) }
        let name = Self.safe(part.name)
        return try await Task.detached {
            guard let data = Data(base64Encoded: String(shown[shown.index(after: comma)...])) else { throw CocoaError(.fileReadCorruptFile) }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent(name)
            try data.write(to: file)
            return file
        }.value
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

    func savePicture(_ picture: PastedPicture, in draft: UUID) -> Quote.Picture? {
        let id = UUID().uuidString.lowercased()
        let folder = fileFolder(draft).appendingPathComponent("Pictures/\(id)")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent(Self.safe(picture.name))
            try picture.data.write(to: file)
            return Quote.Picture(id: id + "@sudora", file: .init(url: file, type: picture.type), width: picture.width)
        } catch { problem = "The picture couldn’t be added. " + error.localizedDescription }
        return nil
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
        var newest: Date?
        if draft.forwards != true, let key = draft.replyingTo { newest = (try? await database?.newest(inThreadOf: key)) ?? nil }
        return Outgoing.review(draft, newestReply: newest)
    }

    var sendProblem: String? {
        if phase == .sample || account == nil { return "Sign in to a mail account to send." }
        return Stage.current == .reading ? "This version only reads mail, so sending is turned off. Your draft is kept." : nil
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
