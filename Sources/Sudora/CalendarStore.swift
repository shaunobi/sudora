import AppKit
import AuthenticationServices
import Combine
import SudoraCore
import SwiftUI
import UserNotifications

@MainActor final class CalendarStore: NSObject, ObservableObject {
    enum Layout: String, CaseIterable {
        case day = "Day", week = "Week", month = "Month", agenda = "List"
        var unit: Calendar.Component { switch self { case .day: .day; case .week: .weekOfYear; case .month, .agenda: .month } }
    }

    struct Editing: Identifiable {
        let id = UUID()
        let original: Occurrence?
        var event: CalendarEvent
        var calendar: URL
        var scope = Meeting.Scope.all
    }

    struct Question {
        let title: String
        var following = true
        let act: @MainActor (Meeting.Scope) -> Void
    }

    enum Panel: Identifiable {
        case commands, calendars, connect, goTo, cleanUp(Int, unclear: Int), scope(Question), review([CalendarChange])
        var id: String {
            switch self {
            case .commands: "commands"
            case .calendars: "calendars"
            case .connect: "connect"
            case .goTo: "goTo"
            case .cleanUp: "cleanUp"
            case .scope: "scope"
            case .review: "review"
            }
        }
    }

    @Published var showing = false
    @Published private(set) var settingsOpen = false
    @Published private(set) var layout = Layout(rawValue: UserDefaults.standard.string(forKey: "Sudora.calendar") ?? "") ?? .week
    @Published private(set) var date = Calendar.current.startOfDay(for: .now)
    @Published private(set) var calendars: [CalendarInfo] = []
    @Published private(set) var loaded: [Occurrence] = []
    @Published private(set) var updates: [CalendarUpdate] = []
    @Published private(set) var results: [Occurrence]?
    @Published private(set) var others: [CalendarSettings] = []
    @Published private(set) var arriving: Set<String> = []
    @Published private(set) var downloading = false
    @Published private(set) var failures: [String: String] = [:]
    @Published private(set) var me: Set<String> = []
    @Published private(set) var queued = 0
    @Published private(set) var canUndo = false
    @Published private(set) var status = ""
    @Published private(set) var own = Address(email: "")
    @Published private(set) var connected = false
    @Published private(set) var applying: Task<Void, Never>? { didSet { mail.eventsSyncing = applying != nil } }
    @Published var selection: Occurrence?
    @Published var update: CalendarUpdate?
    @Published var editing: Editing?
    var editor: (can: @MainActor (EventAction) -> Bool, perform: @MainActor (EventAction) -> Void)?
    @Published var panel: Panel?
    @Published var problem: String?
    @Published var searching = false
    @Published var query = "" { didSet { if query != oldValue { search() } } }

    let mail: MailStore
    private var account: CalendarAccount?
    private var settings: CalendarSettings?
    private var watching: Set<AnyCancellable> = []
    private var polling: Task<Void, Never>?
    private var loading: Task<Void, Never>?
    private var finding: Task<Void, Never>?
    private var answering: Task<Void, Never>?
    private var afterPanel: (@MainActor () -> Void)?
    private var place: (id: String, offset: CGFloat)?
    private var signIn: ASWebAuthenticationSession?
    private var shownProgress = Date.distantPast

    init(mail: MailStore) {
        self.mail = mail
        super.init()
        mail.events = self
        if Bundle.main.bundleIdentifier != nil { UNUserNotificationCenter.current().delegate = self }
        mail.$phase.combineLatest(mail.$calendar).debounce(for: .milliseconds(50), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in Task { await self?.follow() } }.store(in: &watching)
        mail.$inbox.debounce(for: .seconds(2), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in Task { await self?.readMail() } }.store(in: &watching)
        mail.$contents.debounce(for: .milliseconds(20), scheduler: DispatchQueue.main).sink { [weak self] _ in self?.readAnswers() }.store(in: &watching)
        for name in [NSNotification.Name.NSSystemTimeZoneDidChange, .NSCalendarDayChanged] {
            NotificationCenter.default.publisher(for: name).receive(on: DispatchQueue.main).sink { [weak self] _ in self?.reload() }.store(in: &watching)
        }
    }

    var isModal: Bool { panel != nil || mail.panel != nil }
    var writable: [CalendarInfo] { calendars.filter(\.writable) }
    var waiting: [CalendarSettings] {
        guard connected else { return [] }
        return ((settings.map { [$0] } ?? []) + others).filter { one in !calendars.contains { $0.account == one.id } }
    }
    var home: URL? { writable.first { $0.url == settings?.calendar }?.url ?? writable.first?.url }

    private func follow() async {
        guard mail.phase != .opening else { return }
        do {
            if account == nil {
                let directory = MailStore.home
                account = try await Task.detached { try CalendarAccount(directory: directory) }.value
            }
            guard let account else { return }
            let calendar = mail.calendar
            if calendar == nil, mail.phase == .setup, mail.settings == nil, mail.problem == nil, try await account.hasMain || !own.email.isEmpty {
                polling?.cancel()
                polling = nil
                for other in try await account.accounts() { Keychain.delete(service: "calendar", account: other.id) }
                try await account.erase()
                (settings, connected, selection, editing, update, others, own) = (nil, false, nil, nil, nil, [], Address(email: ""))
                reload()
                return
            }
            others = try await account.accounts()
            guard calendar != nil || !others.isEmpty else { return }
            let address = Address(name: mail.settings?.name ?? "", email: mail.settings?.email ?? "")
            guard calendar != settings || address != own && !address.email.isEmpty || !connected else { return }
            settings = calendar
            if let calendar {
                let password = try? Keychain.password(service: "calendar", account: calendar.user)
                try await account.connect(calendar, password: password, own: address)
            } else { try await account.use(address) }
            if !connected {
                for other in others {
                    let secret = try? Keychain.password(service: "calendar", account: other.id)
                    try await account.add(other, server: secret.map { other.google == true ? CalendarServer(GoogleSession(refresh: $0)) : CalendarServer(user: other.user, password: $0) })
                }
            }
            (own, me) = (address, await account.me)
            connected = true
            reload()
            poll()
        } catch { problem = error.localizedDescription }
    }

    func connect(_ found: CalendarServer.Found, user: String, password: String) async throws {
        let new = CalendarSettings(user: user, calendar: found.url, name: found.name)
        if mail.calendar == nil || mail.calendar?.id == new.id { try await mail.connect(found, user: user, password: password); panel = nil }
        else { try await add(new, secret: password, CalendarServer(user: user, password: password)) }
    }

    func connectGoogle() async throws {
        let google = Google(), request = google.request()
        let answer: URL = try await withCheckedThrowingContinuation { next in
            let session = ASWebAuthenticationSession(url: request.page, callback: .customScheme(request.scheme)) { @Sendable url, error in
                if let url { next.resume(returning: url) } else { next.resume(throwing: error ?? MailError.closed) }
            }
            session.presentationContextProvider = self
            signIn = session
            session.start()
        }
        signIn = nil
        let session = try await google.finish(request, with: answer), server = CalendarServer(session)
        try await add(server.googleAccount(), secret: session.refresh, server)
    }

    func cancelSignIn() { signIn?.cancel() }

    private func add(_ new: CalendarSettings, secret: String, _ server: CalendarServer) async throws {
        guard let account else { return }
        try Keychain.save(secret, service: "calendar", account: new.id)
        try await account.add(new, server: server)
        (others, me) = (try await account.accounts(), await account.me)
        connected = true
        panel = nil
        Task {
            await load(new)
            if polling == nil { poll() }
        }
    }

    func load(_ new: CalendarSettings) async {
        guard let account, arriving.insert(new.id).inserted else { return }
        failures[new.id] = nil
        status = "Loading calendars for \(new.user)…"
        do {
            _ = try await account.refresh(only: new.id, progress: progress)
            me = await account.me
            status = ""
        } catch is CancellationError {} catch {
            status = ""
            failures[new.id] = error.localizedDescription
            problem = "The calendars for \(new.user) couldn’t be loaded. \(error.localizedDescription)"
        }
        arriving.remove(new.id)
        downloading = false
        reload()
    }

    private func note(_ text: String) {
        (status, downloading) = (text, true)
        guard shownProgress.timeIntervalSinceNow < -1.5 else { return }
        shownProgress = .now
        reload()
    }

    private var progress: @Sendable (String) -> Void {
        { [weak self] text in Task { @MainActor in self?.note(text) } }
    }

    func disconnect(_ other: CalendarSettings) {
        act { [weak self] account in
            try await account.remove(other)
            Keychain.delete(service: "calendar", account: other.id)
            let (left, me) = (try await account.accounts(), await account.me)
            await MainActor.run { if let self { (self.others, self.me) = (left, me) } }
        }
    }

    private func poll() {
        let old = polling
        old?.cancel()
        polling = Task {
            await old?.value
            while !Task.isCancelled {
                await refresh()
                await readMail()
                try? await Task.sleep(for: .seconds(120))
            }
        }
    }

    private func refresh() async {
        guard let account, connected else { return }
        if loaded.isEmpty { status = "Checking the calendar…" }
        do {
            let changed = try await account.refresh(progress: progress)
            (own, me) = (await account.address(), await account.me)
            if arriving.isEmpty { (status, downloading, failures) = ("", false, [:]) }
            if changed || calendars.isEmpty { reload() }
        } catch {
            guard !Task.isCancelled, arriving.isEmpty else { return }
            (status, downloading) = (error.localizedDescription, false)
            for one in waiting { failures[one.id] = error.localizedDescription }
        }
    }

    private func readMail() async {
        guard let account, connected else { return }
        if (try? await account.readMail(at: MailStore.home.appendingPathComponent("mail.sqlite"))) == true { reload() }
    }

    private func readAnswers() {
        answering?.cancel()
        answering = Task {
            guard let account, connected else { return }
            var found: [String: GuestAnswer] = [:]
            for message in mail.inbox?.thread.messages ?? [] where message.draft == nil && !message.sent && mail.invitation(message.id)?.isAnswer == true {
                if let text = mail.contents[message.id]?.calendar { found[message.id] = try? await account.answer(in: text, of: message) }
            }
            if !Task.isCancelled, found != mail.guestAnswers { mail.guestAnswers = found }
        }
    }

    func record(_ answer: GuestAnswer) {
        guard let update = answer.update else { return }
        act { try await answer.state == .queued ? $0.takeBack(update) : $0.apply(update) }
    }

    func show(_ event: CalendarEvent) { show(event.uid, at: event.start.date) }

    private func show(_ uid: String, at start: Date) {
        switchTo(mail: false)
        go(to: start)
        Task {
            await loading?.value
            select(loaded.first { $0.event.uid == uid && $0.start == start })
        }
    }

    static func range(_ layout: Layout, _ date: Date) -> Range<Date> {
        let calendar = Calendar.current
        switch layout {
        case .day, .week:
            let span = calendar.dateInterval(of: layout.unit, for: date)!
            return span.start..<span.end
        case .month:
            let days = CalendarLayout.grid(around: date)
            return days[0]..<calendar.date(byAdding: .day, value: 1, to: days[41])!
        case .agenda: return date..<calendar.date(byAdding: .day, value: 60, to: date)!
        }
    }

    var range: Range<Date> { Self.range(layout, date) }
    var shown: [Occurrence] {
        if let results { return results }
        return loaded.filter { $0.start < range.upperBound && max($0.end, $0.start.addingTimeInterval(1)) > range.lowerBound }
    }

    func reload() {
        loading?.cancel()
        loading = Task {
            guard let account else { return }
            let month = Self.range(.month, date)
            let wide = min(range.lowerBound, month.lowerBound)..<max(range.upperBound, month.upperBound)
            do {
                let found = try await account.occurrences(in: wide)
                let calendars = try await account.calendars()
                let updates = try await account.updates()
                let queued = try await account.changes().count
                let canUndo = await account.canUndo
                if Task.isCancelled { return }
                if found != loaded { loaded = found }
                if calendars != self.calendars { self.calendars = calendars }
                if updates != self.updates { self.updates = updates }
                (self.queued, self.canUndo, mail.eventsQueued) = (queued, canUndo, queued)
                readAnswers()
                if let selection { self.selection = found.first { $0.id == selection.id } ?? (results == nil ? nil : selection) }
                if let update, !updates.contains(update) { self.update = nil }
                remind(try await account.reminders())
            } catch is CancellationError {} catch { problem = error.localizedDescription }
        }
        if results != nil { search() }
    }

    private func search() {
        finding?.cancel()
        guard searching, !query.trimmingCharacters(in: .whitespaces).isEmpty else { results = nil; return }
        finding = Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let account, let found = try? await account.search(query), !Task.isCancelled else { return }
            results = found
        }
    }

    func endSearch() {
        searching = false
        query = ""
        results = nil
    }

    func show(_ layout: Layout) {
        self.layout = layout
        UserDefaults.standard.set(layout.rawValue, forKey: "Sudora.calendar")
        reload()
    }

    func go(to date: Date) {
        self.date = Calendar.current.startOfDay(for: date)
        reload()
    }

    func reveal(_ one: Occurrence) {
        if results != nil { endSearch() }
        select(one)
        if !range.contains(one.start) { go(to: one.start) }
    }

    func select(_ one: Occurrence?) {
        update = nil
        selection = one
    }

    func select(_ update: CalendarUpdate) {
        selection = nil
        self.update = update
        if !range.contains(update.event.start.date) { go(to: update.event.start.date) }
    }

    private func shift(_ by: Int) {
        go(to: Calendar.current.date(byAdding: layout.unit, value: by, to: date) ?? date)
    }

    private func step(_ by: Int) {
        let list = results ?? loaded
        var next: Occurrence?
        if let selection, let i = list.firstIndex(where: { $0.id == selection.id }) { next = list.indices.contains(i + by) ? list[i + by] : nil }
        else { next = by > 0 ? shown.first { results != nil || $0.end > max(.now, range.lowerBound) } ?? shown.first : shown.last }
        guard let next else { if results == nil { shift(by) }; return }
        select(next)
        if results == nil, !range.contains(next.start), !(next.start < range.lowerBound && next.end > range.lowerBound) { go(to: next.start) }
    }

    func canPerform(_ action: CalendarAction) -> Bool {
        let changes = Stage.current == .full
        switch action {
        case .edit: return changes && (update.map { [.cancelled, .reply(.accepted), .reply(.tentative), .reply(.declined)].contains($0.kind) } ?? (selection.map(canChange) == true))
        case .delete: return selection.map(canChange) == true && changes || update != nil
        case .accept, .maybe, .decline: return changes && (update.map { [.invitation, .changed].contains($0.kind) } ?? selection.map(canAnswer) ?? false)
        case .link: return event.flatMap(link) != nil
        case .write: return event.map { !others($0).isEmpty } == true && mail.phase == .ready
        case .ignoreCopies: return selection?.disagreement != nil || selection?.removal != nil
        case .new, .cleanUp: return changes && home != nil
        case .sync: return changes && queued > 0 && applying == nil
        case .undo: return canUndo && applying == nil
        case .updates: return !updates.isEmpty
        case .calendars: return !calendars.isEmpty
        case .refresh, .search: return connected
        case .close: return selection != nil || update != nil || searching
        default: return true
        }
    }

    var event: CalendarEvent? { update?.event ?? selection?.event }
    func canChange(_ one: Occurrence) -> Bool { calendars.first { $0.url == one.calendar }?.writable == true }
    func canAnswer(_ one: Occurrence) -> Bool { canChange(one) && !one.event.isOrganized(by: me) && one.event.guest(me) != nil && !one.event.cancelled }
    func others(_ event: CalendarEvent) -> [Address] {
        let people = event.guests.map(\.address) + [event.organizer].compactMap(\.self)
        var seen = me
        return people.filter { seen.insert($0.email.lowercased()).inserted }
    }

    func link(_ event: CalendarEvent) -> URL? {
        let text = event.place + "\n" + event.notes
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let links = (detector?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []).compactMap(\.url).filter { $0.scheme == "https" }
        let rooms = ["zoom.us", "teams.microsoft.com", "teams.live.com", "meet.google.com", "webex.com", "meet.jit.si", "whereby.com"]
        return links.first { link in rooms.contains { link.host == $0 || link.host?.hasSuffix("." + $0) == true } } ?? links.first
    }

    func perform(_ action: CalendarAction) {
        guard canPerform(action) else { return }
        switch action {
        case .next: step(1)
        case .previous: step(-1)
        case .forward: shift(1)
        case .back: shift(-1)
        case .today: go(to: .now)
        case .goTo: panel = .goTo
        case .day: show(.day)
        case .week: show(.week)
        case .month: show(.month)
        case .agenda: show(.agenda)
        case .new: create()
        case .edit: if let update { apply(update) } else { edit() }
        case .delete: if let update { act { try await $0.dismiss(update) } } else if let selection { delete(selection) }
        case .accept: answer(.accepted)
        case .maybe: answer(.tentative)
        case .decline: answer(.declined)
        case .link: if let link = event.flatMap(link) { NSWorkspace.shared.open(link) }
        case .write: write()
        case .sync: review()
        case .undo: act { try await $0.undo() }
        case .updates: select(updates[((update.flatMap { updates.firstIndex(of: $0) } ?? -1) + 1) % updates.count])
        case .search: searching = true
        case .calendars: panel = .calendars
        case .refresh: status = "Checking the calendar…"; Task { await refresh(); await readMail() }
        case .cleanUp: act { [weak self] account in
            let found = try await account.cleanUp()
            await MainActor.run { self?.panel = .cleanUp(found.extra, unclear: found.unclear) }
        }
        case .ignoreCopies: if let selection { act { try await $0.ignoreOtherCopies(of: selection) } }
        case .commands: panel = .commands
        case .close: if searching { endSearch() } else { select(nil) }
        }
    }

    func choose(_ action: @escaping @MainActor () -> Void) {
        afterPanel = action
        panel = nil
    }

    func didDismissPanel() {
        let next = afterPanel
        afterPanel = nil
        next?()
    }

    private func act(_ change: @escaping @Sendable (CalendarAccount) async throws -> Void) {
        guard let account else { return }
        Task {
            do { try await change(account) } catch { report(error.localizedDescription) }
            reload()
        }
    }

    private func report(_ text: String) { if showing { problem = text } else { mail.problem = text } }

    func create(from start: Date? = nil, to end: Date? = nil, allDay: Bool = false) {
        guard let home, Stage.current == .full else { return }
        let calendar = Calendar.current
        let hour = calendar.isDateInToday(date) ? min(23, calendar.component(.hour, from: .now) + 1) : 9
        let first = start ?? calendar.date(bySettingHour: hour, minute: 0, second: 0, of: date) ?? date
        let last = end ?? (allDay ? calendar.date(byAdding: .day, value: 1, to: first)! : first.addingTimeInterval(3600))
        select(nil)
        editing = Editing(original: nil, event: CalendarEvent(start: EventTime(first, zone: allDay ? nil : .current, allDay: allDay),
                                                               end: EventTime(last, zone: allDay ? nil : .current, allDay: allDay)), calendar: home)
    }

    private func edit() {
        guard let selection else { return }
        let open: @MainActor (Meeting.Scope) -> Void = { [weak self] scope in
            self?.editing = Editing(original: selection, event: selection.event, calendar: selection.calendar, scope: scope)
        }
        if selection.repeats { panel = .scope(Question(title: "Edit “\(selection.event.title)”", following: selection.event.isOrganized(by: me), act: open)) }
        else { open(.all) }
    }

    func finish(_ edited: Editing) {
        editing = nil
        let title = edited.event.title.trimmingCharacters(in: .whitespacesAndNewlines)
        var event = edited.event
        event.title = title
        act { [event] account in
            if let original = edited.original { try await account.save(event, from: original, scope: edited.scope, in: edited.calendar) }
            else { try await account.create(event, in: edited.calendar) }
        }
        if edited.original == nil, !range.contains(event.start.date) { go(to: event.start.date) }
    }

    func move(_ one: Occurrence, to start: Date, end: Date) {
        guard canChange(one), one.event.isOrganized(by: me), Stage.current == .full, start != one.start || end != one.end, end > start else { return }
        var event = one.event
        (event.start.date, event.end.date) = (start, end)
        let save: @MainActor (Meeting.Scope) -> Void = { [weak self] scope in
            self?.act { [event] in try await $0.save(event, from: one, scope: scope, in: one.calendar) }
        }
        if one.repeats { panel = .scope(Question(title: "Move “\(one.event.title)”", act: save)) } else { save(.all) }
    }

    private func delete(_ one: Occurrence) {
        let remove: @MainActor (Meeting.Scope) -> Void = { [weak self] scope in self?.act { try await $0.delete(one, scope: scope) } }
        if one.repeats { panel = .scope(Question(title: "Delete “\(one.event.title)”", following: one.event.isOrganized(by: me), act: remove)) } else { remove(.all) }
    }

    func answer(_ status: Guest.Status) {
        if let update { act { try await $0.apply(update, answer: status) }; return }
        guard let selection else { return }
        let send: @MainActor (Meeting.Scope) -> Void = { [weak self] scope in self?.act { try await $0.answer(status, to: selection, scope: scope) } }
        if selection.repeats { panel = .scope(Question(title: "Answer “\(selection.event.title)”", following: false, act: send)) } else { send(.all) }
    }

    func apply(_ update: CalendarUpdate) { act { try await $0.apply(update) } }
    func applyReplies() { act { try await $0.applyReplies() } }
    func discard(_ uid: String) { act { try await $0.discard(uid) } }

    func toggle(_ calendar: CalendarInfo) {
        var calendar = calendar
        calendar.visible.toggle()
        if let i = calendars.firstIndex(where: { $0.url == calendar.url }) { calendars[i] = calendar }
        act { [calendar] in try await $0.show(calendar) }
    }


    func availability(of people: [Address], in range: Range<Date>, except uid: String) async -> [Availability] {
        (try? await account?.availability(of: people, in: range, except: uid)) ?? []
    }

    func overlapping(_ event: CalendarEvent) async -> [Occurrence] {
        guard let account, event.start.date < event.end.date, !event.start.allDay else { return [] }
        let found = (try? await account.occurrences(in: event.start.date..<event.end.date)) ?? []
        let mine = Set(calendars.filter { !$0.shared }.map(\.url))
        return found.filter { $0.event.uid != event.uid && !$0.event.start.allDay && $0.event.busy && !$0.event.cancelled && $0.removal == nil && $0.start < event.end.date && $0.end > event.start.date
            && $0.event.guest(me)?.status != .declined && mine.contains($0.calendar) }
    }

    private func write() {
        guard let event, let link = Self.mailto(others(event), subject: event.title) else { return }
        switchTo(mail: true)
        mail.write(to: link)
    }

    private static func mailto(_ people: [Address], subject: String) -> URL? {
        var parts = URLComponents()
        (parts.scheme, parts.path) = ("mailto", people.map(\.email).joined(separator: ","))
        parts.queryItems = [URLQueryItem(name: "subject", value: subject)]
        return parts.url
    }

    func switchTo(mail showMail: Bool) {
        guard settingsOpen || showing == showMail, !isModal, mail.question == nil else { return }
        if showMail || settingsOpen {
            (showing, settingsOpen) = (!showMail, false)
            if showMail, let place { mail.reader.reveal(place.id, at: .saved(place.offset)) }
            return
        }
        leaveMail { self.showing = true }
    }

    func can(_ action: ScreenAction) -> Bool {
        guard action == .settings else { return true }
        return !settingsOpen && [.ready, .sample].contains(mail.phase) && !(showing && editing != nil)
    }

    func perform(_ action: ScreenAction) {
        guard action == .settings else { switchTo(mail: action == .mail); return }
        guard can(.settings), !isModal, mail.question == nil else { return }
        if showing { settingsOpen = true } else { leaveMail { self.settingsOpen = true } }
    }

    func closeSettings() { switchTo(mail: !showing) }

    private func leaveMail(_ then: @escaping @MainActor () -> Void) {
        let id = mail.inbox?.message.id
        Task {
            if mail.editor != nil { try? await Task.sleep(for: .milliseconds(300)) }
            mail.settle()
            place = mail.editor == nil ? id.map { ($0, mail.reader.offset) } : nil
            then()
        }
    }

    func reviewed() async throws -> [CalendarChange] { try await account?.review() ?? [] }

    private func review() {
        guard let account else { return }
        Task {
            do {
                let changes = try await account.review()
                if changes.isEmpty { mail.quitWhenSynced() } else { panel = .review(changes) }
            } catch { (mail.quitting, problem) = (false, error.localizedDescription) }
        }
    }

    func sync(_ changes: [CalendarChange]) {
        panel = nil
        guard let account, applying == nil else { return }
        applying = Task {
            status = "Syncing…"
            var sender: CalendarAccount.MailSender?
            if mail.phase == .ready, let settings = mail.settings, let password = try? Keychain.password(service: "mail", account: settings.user) {
                sender = .init(settings: settings, password: password, folders: mail.folders)
            }
            do {
                let outcome = try await account.apply(changes, sender: sender)
                if !outcome.problems.isEmpty { report(outcome.problems.joined(separator: "\n")) }
            } catch { report(error.localizedDescription) }
            status = ""
            applying = nil
            Task {
                await refresh()
                reload()
            }
        }
    }

    private func remind(_ list: [(id: String, date: Date, event: CalendarEvent)]) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let wanted = list.prefix(50).map { item -> UNNotificationRequest in
            let content = UNMutableNotificationContent()
            content.title = item.event.title.isEmpty ? "(No title)" : item.event.title
            content.body = [item.event.start.allDay ? item.event.start.date.formatted(date: .complete, time: .omitted)
                            : item.event.start.date.formatted(date: .omitted, time: .shortened), item.event.place].filter { !$0.isEmpty }.joined(separator: " · ")
            content.sound = .default
            content.userInfo = ["start": item.event.start.date.timeIntervalSince1970, "uid": item.event.uid]
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: item.date)
            return UNNotificationRequest(identifier: "calendar " + item.id, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false))
        }
        Task {
            let center = UNUserNotificationCenter.current()
            let ids = Set(wanted.map(\.identifier))
            let pending = await center.pendingNotificationRequests().map(\.identifier)
            center.removePendingNotificationRequests(withIdentifiers: pending.filter { $0.hasPrefix("calendar ") && !ids.contains($0) })
            guard !wanted.isEmpty, (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            for request in wanted { try? await center.add(request) }
        }
    }
}

extension CalendarStore: ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { NSApp.mainWindow ?? ASPresentationAnchor() }
}

extension CalendarStore: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        guard let start = info["start"] as? Double, let uid = info["uid"] as? String else { return }
        await MainActor.run {
            NSApp.activate()
            show(uid, at: Date(timeIntervalSince1970: start))
        }
    }
}
