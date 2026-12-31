import Foundation

public actor CalendarAccount {
    public struct MailSender: Sendable {
        let settings: AccountSettings
        let password: String
        let folders: [MailFolder]
        public init(settings: AccountSettings, password: String, folders: [MailFolder]) {
            (self.settings, self.password, self.folders) = (settings, password, folders)
        }
    }

    public struct Outcome: Sendable {
        public var saved = 0
        public var sent = 0
        public var problems: [String] = []
    }

    private enum Step { case change(String, CalendarChange?), dismissed(String), group([Step]) }

    private let db: CalendarDatabase
    private struct Line {
        let settings: CalendarSettings
        var server: CalendarServer?
        var overview = CalendarServer.Overview()
        var sends: Bool { settings.google == true || overview.sendsInvitations }
    }

    private var lines: [Line] = []
    private var own = Address(email: "")
    private var history: [Step] = []
    private var refreshing: Set<String> = []

    public init(directory: URL?) throws { db = try CalendarDatabase(directory: directory) }

    public func connect(_ settings: CalendarSettings, password: String?, own: Address) async throws {
        let old: CalendarSettings? = try await db.value("connection")
        if let old, old.id != settings.id {
            let others = try await accounts()
            try await db.erase()
            try await db.set("accounts", others)
            history = []
        }
        try await db.set("connection", settings)
        lines.removeAll { $0.settings.id == old?.id || $0.settings.id == settings.id }
        lines.insert(Line(settings: settings, server: password.map { CalendarServer(user: settings.user, password: $0) }), at: 0)
        try await use(own)
    }

    public func use(_ own: Address) async throws {
        self.own = own
        if let own: String = try await db.value("own"), self.own.email.isEmpty { self.own.email = own }
    }

    public func erase() async throws {
        (lines, history) = ([], [])
        try await db.erase()
    }

    public func accounts() async throws -> [CalendarSettings] { try await db.value("accounts") ?? [] }
    public var hasMain: Bool { get async throws { try await db.value("connection", as: CalendarSettings.self) != nil } }

    public func add(_ settings: CalendarSettings, server: CalendarServer?) async throws {
        try await db.set("accounts", accounts().filter { $0.id != settings.id } + [settings])
        if let i = lines.firstIndex(where: { $0.settings.id == settings.id }) { lines[i].server = server } else { lines.append(Line(settings: settings, server: server)) }
    }

    public func remove(_ settings: CalendarSettings) async throws {
        let gone = Set(try await db.calendars().filter { $0.account == settings.id }.map(\.url))
        guard try await !db.changes().contains(where: { gone.contains($0.calendar) }) else {
            throw MailError.missing("Some changes to these calendars aren’t synced yet. Sync or undo them first.")
        }
        try await db.setCalendars([], account: settings.id, at: 1)
        try await db.set("accounts", accounts().filter { $0.id != settings.id })
        lines.removeAll { $0.settings.id == settings.id }
        history = []
    }

    private func line(_ calendar: URL) async throws -> Line? {
        let account = try await db.calendars().first { $0.url.host == calendar.host && $0.url.port == calendar.port && $0.url.path == calendar.path }?.account
        return lines.first { $0.settings.id == account } ?? lines.first
    }

    private func server(_ calendar: URL) async throws -> CalendarServer {
        guard let server = try await line(calendar)?.server else { throw MailError.missing("Connect the calendar again to check for changes.") }
        return server
    }

    private func own(_ calendar: URL) async throws -> Address {
        guard let line = try await line(calendar), line.settings.google == true else { return own }
        return Address(name: own.name, email: line.settings.user)
    }

    public func address() -> Address { own }
    public func calendars() async throws -> [CalendarInfo] { try await db.calendars() }
    public func show(_ calendar: CalendarInfo) async throws { try await db.show(calendar) }
    public func changes() async throws -> [CalendarChange] { try await db.changes() }
    public var canUndo: Bool { !history.isEmpty }
    public var me: Set<String> { Set(([own.email] + lines.filter { $0.settings.google == true }.map(\.settings.user)).map { $0.lowercased() }) }

    public func readMail(at file: URL) async throws -> Bool {
        let last: Int64 = try await db.value("mail") ?? 0
        let found = try await Task.detached(priority: .utility) { try CalendarDatabase.readMail(at: file, after: last) }.value
        try await db.add(found.found)
        if found.last != last { try await db.set("mail", found.last) }
        return !found.found.isEmpty
    }

    public func refresh(only account: String? = nil, progress: @Sendable (String) -> Void = { _ in }) async throws -> Bool {
        var changed = false, problem: (any Error)?
        for (place, line) in lines.enumerated() where account == nil || line.settings.id == account {
            guard refreshing.insert(line.settings.id).inserted else { continue }
            defer { refreshing.remove(line.settings.id) }
            do { if try await refresh(line, at: place, progress) { changed = true } } catch is CancellationError { throw CancellationError() } catch {
                problem = problem ?? (lines.count > 1 && account == nil ? MailError.refused("\(line.settings.user): \(error.localizedDescription)") : error)
            }
        }
        if !changed, let problem { throw problem }
        return changed
    }

    private func refresh(_ line: Line, at place: Int, _ progress: @Sendable (String) -> Void) async throws -> Bool {
        guard let server = line.server else { throw MailError.missing("Connect the calendar again to check for changes.") }
        let overview = try await server.overview(near: line.settings.calendar)
        guard let i = lines.firstIndex(where: { $0.settings.id == line.settings.id }) else { return false }
        lines[i].overview = overview
        if own.email.isEmpty, let address = overview.addresses.first(where: { $0.lowercased().hasPrefix("mailto:") }) {
            own.email = String(address.dropFirst(7))
            try await db.set("own", own.email)
        }
        let old = try await db.calendars().filter { $0.account == line.settings.id }
        try await db.setCalendars(overview.calendars, account: line.settings.id, at: place)
        var changed = old.map(\.url) != overview.calendars.map(\.url)
        if changed { progress("Loading \(overview.calendars.count.formatted()) calendars…") }
        for calendar in overview.calendars where try await db.synced(calendar.url) == nil {
            guard try await db.tags(in: calendar.url).isEmpty else { continue }
            let near = (try? await server.files(in: calendar.url, during: Date.now.addingTimeInterval(-21 * 86400)..<Date.now.addingTimeInterval(45 * 86400))) ?? []
            try Task.checkCancellation()
            guard !near.isEmpty else { continue }
            try await store(near, in: calendar.url, for: line)
            changed = true
            progress("Loading \(calendar.name)…")
        }
        for calendar in overview.calendars {
            let synced = try await db.synced(calendar.url)
            if let tag = calendar.tag, synced == tag { continue }
            let found = try await server.tags(in: calendar.url, since: synced)
            let known = try await db.tags(in: calendar.url)
            let gone = found.complete ? known.keys.filter { found.changed[$0] == nil } : found.removed
            try await db.remove(Array(gone))
            let wanted = found.changed.filter { known[$0.key] != $0.value }.map(\.key).sorted { $0.absoluteString < $1.absoluteString }
            var parts = stride(from: 0, to: wanted.count, by: 100).map { Array(wanted[$0..<min($0 + 100, wanted.count)]) }.makeIterator(), done = 0
            try await withThrowingTaskGroup(of: (Int, [CalendarServer.Copy]).self) { group in
                func begin() { if let part = parts.next() { group.addTask { (part.count, try await server.files(part, in: calendar.url)) } } }
                for _ in 0..<4 { begin() }
                while let (count, copies) = try await group.next() {
                    try await store(copies, in: calendar.url, for: line)
                    done += count
                    if wanted.count > 100 { progress("Downloading \(calendar.name): \(done.formatted()) of \(wanted.count.formatted())") }
                    begin()
                }
            }
            try await db.finish(calendar.url, tag: calendar.tag)
            changed = changed || !wanted.isEmpty || !gone.isEmpty
        }
        return changed
    }

    private func store(_ copies: [CalendarServer.Copy], in calendar: URL, for line: Line) async throws {
        guard lines.contains(where: { $0.settings.id == line.settings.id }) else { throw CancellationError() }
        try await db.store(copies, in: calendar, own: me)
    }

    private func best(_ entries: [CalendarDatabase.Entry], _ calendars: [URL: CalendarInfo]) -> (entry: CalendarDatabase.Entry, meeting: Meeting)? {
        entries.compactMap { entry in Meeting(entry.text).map { (entry, $0) } }.max { a, b in
            let mine = { (entry: CalendarDatabase.Entry) in calendars[entry.calendar].map { ($0.shared ? 0 : 2) + ($0.writable ? 1 : 0) } ?? 0 }
            let whole = { (meeting: Meeting) in meeting.master == nil ? 0 : 1 }
            return (mine(a.0), whole(a.1), a.1.version.0, a.1.version.1) < (mine(b.0), whole(b.1), b.1.version.0, b.1.version.1)
        }
    }

    private func others(_ entries: [CalendarDatabase.Entry], than file: URL?, in calendar: URL, settled: Set<String>) -> [OtherCopy] {
        entries.compactMap { entry -> (Meeting, OtherCopy)? in
            let id = Self.settling(entry)
            guard entry.calendar == calendar, entry.url != file, !settled.contains(id), let meeting = Meeting(entry.text) else { return nil }
            let days = settled.compactMap { $0.hasPrefix(id + " ") ? Double($0.dropFirst(id.count + 1)) : nil }
            return (meeting, OtherCopy(meeting: meeting, settled: Set(days.map { Calendar.current.startOfDay(for: Date(timeIntervalSince1970: $0)) }), saved: entry.saved))
        }
        .sorted { $0.0.version > $1.0.version }.map(\.1)
    }

    private static func settling(_ entry: CalendarDatabase.Entry) -> String { "copy \(entry.url.absoluteString) \(entry.tag)" }

    private func settle(_ change: inout CalendarChange, at key: EventTime?) async throws {
        let gone = Set(change.extras.map(\.url))
        let ids = try await db.entries(change.uid).filter { $0.calendar == change.calendar && $0.url != change.file?.url && !gone.contains($0.url) }
            .map { Self.settling($0) + (key.map { " \($0.date.timeIntervalSince1970)" } ?? "") }
        if !ids.isEmpty { change.settles = Array(Set(change.settles ?? []).union(ids)).sorted() }
    }

    public func ignoreOtherCopies(of occurrence: Occurrence) async throws {
        let now = try await current(occurrence.event.uid), file = now.change?.file?.url ?? now.entry?.url
        let dismissed = try await db.dismissed()
        let ids = now.entries.filter { $0.calendar == occurrence.calendar && $0.url != file }.map(Self.settling).filter { !dismissed.contains($0) }
        for id in ids { try await db.dismiss(id) }
        record(ids.map { .dismissed($0) })
    }

    private func merged(_ entries: [CalendarDatabase.Entry], in range: Range<Date>, visibleOnly: Bool = true) async throws -> [Occurrence] {
        let calendars = Dictionary(uniqueKeysWithValues: try await db.calendars().map { ($0.url, $0) })
        let changes = Dictionary(uniqueKeysWithValues: try await db.changes().map { ($0.uid, $0) })
        var groups: [String: [CalendarDatabase.Entry]] = [:]
        for entry in entries where !visibleOnly || calendars[entry.calendar]?.visible != false {
            if let uid = Meeting.uid(entry.text) { groups[uid, default: []].append(entry) }
        }
        var result: [Occurrence] = []
        let repeated = Set(try await db.repeatedUIDs()), dismissed = try await db.dismissed()
        for (uid, found) in groups where changes[uid] == nil {
            let entries = repeated.contains(uid) ? try await db.entries(uid).filter { !visibleOnly || calendars[$0.calendar]?.visible != false } : found
            guard let (entry, meeting) = best(entries, calendars) else { continue }
            let copies = entries.count { $0.calendar == entry.calendar }
            result += meeting.occurrences(in: range, calendar: entry.calendar, comparedWith: others(entries, than: entry.url, in: entry.calendar, settled: dismissed),
                                          saved: entry.saved, me: me)
                .map { var one = $0; one.copies = copies; return one }
        }
        for change in changes.values where !visibleOnly || calendars[change.calendar]?.visible != false {
            guard let meeting = change.text.flatMap(Meeting.init) else { continue }
            let gone = Set(change.extras.map(\.url)), settled = dismissed.union(change.settles ?? [])
            let entries = repeated.contains(change.uid) ? try await db.entries(change.uid).filter { !gone.contains($0.url) } : []
            let others = others(entries, than: change.file?.url, in: change.calendar, settled: settled)
            result += meeting.occurrences(in: range, calendar: change.calendar, comparedWith: others, saved: .distantFuture, me: me).map {
                var one = $0
                (one.queued, one.copies) = (true, 1 + change.extras.count)
                return one
            }
        }
        return result.sorted { ($0.start, $1.end, $0.event.title, $0.id) < ($1.start, $0.end, $1.event.title, $1.id) }
    }

    public func occurrences(in range: Range<Date>) async throws -> [Occurrence] {
        try await merged(db.entries(in: range), in: range)
    }

    public func search(_ text: String, now: Date = .now) async throws -> [Occurrence] {
        let words = text.lowercased().split(separator: " ")
        let range = now.addingTimeInterval(-3 * 366 * 86400)..<now.addingTimeInterval(366 * 86400)
        var seen: [String: Int] = [:]
        let found = try await merged(db.entries(matching: text), in: range, visibleOnly: false).filter { one in
            let event = one.event
            let place = ([event.title, event.place, event.notes, event.organizer?.full ?? ""] + event.guests.map(\.address.full)).joined(separator: "\n").lowercased()
            return words.allSatisfy(place.contains)
        }
        let ahead = found.filter { $0.end >= now }, past = found.filter { $0.end < now }.reversed()
        return Array((ahead + past).filter { seen[$0.event.uid, default: 0] += 1; return seen[$0.event.uid]! <= 3 }.prefix(100))
            .sorted { $0.start < $1.start }
    }

    private func current(_ uid: String) async throws -> (change: CalendarChange?, entry: CalendarDatabase.Entry?, entries: [CalendarDatabase.Entry], meeting: Meeting?) {
        let calendars = Dictionary(uniqueKeysWithValues: try await db.calendars().map { ($0.url, $0) })
        let entries = try await db.entries(uid)
        let found = best(entries, calendars)
        let change = try await db.changes().first { $0.uid == uid }
        return (change, found?.entry, entries, change.map { $0.text.flatMap(Meeting.init) } ?? found?.meeting)
    }

    private func editable(_ uid: String) async throws -> (CalendarChange, Meeting) {
        let now = try await current(uid)
        guard let meeting = now.meeting else { throw MailError.missing("This event is no longer on the calendar.") }
        if let change = now.change { return (change, meeting) }
        guard let entry = now.entry else { throw MailError.missing("This event is no longer on the calendar.") }
        guard try await db.calendars().first(where: { $0.url == entry.calendar })?.writable == true else {
            throw MailError.missing("This event is on a calendar you can only read.")
        }
        return (CalendarChange(uid: uid, calendar: entry.calendar, file: .init(url: entry.url, tag: entry.tag), base: entry.text, text: entry.text), meeting)
    }

    private func queue(_ change: CalendarChange) async throws -> Step {
        let old = try await db.changes().first { $0.uid == change.uid }
        var change = change
        (change.saved, change.posts, change.warning) = (false, [], nil)
        if change.stored == nil && change.text == change.base && change.extras.isEmpty && change.file?.url.deletingLastPathComponent().path == change.calendar.path
            || change.text == nil && change.file == nil && change.base == nil {
            try await db.forget(change.uid)
        } else { try await db.save(change) }
        return .change(change.uid, old)
    }

    private func record(_ steps: [Step]) { if !steps.isEmpty { history.append(.group(steps)) } }

    public func create(_ event: CalendarEvent, in calendar: URL) async throws {
        let meeting = Meeting(event, own: try await own(calendar))
        record([try await queue(CalendarChange(uid: event.uid, calendar: calendar, text: meeting.text))])
    }

    public func save(_ edited: CalendarEvent, from original: Occurrence, scope: Meeting.Scope, in calendar: URL) async throws {
        var (change, meeting) = try await editable(original.event.uid)
        guard edited != original.event || calendar != change.calendar else { return }
        let from = try await line(change.calendar), to = try await line(calendar), own = try await own(change.calendar)
        if calendar != change.calendar, from?.settings.id != to?.settings.id || to?.settings.google == true, !edited.guests.isEmpty {
            throw MailError.missing("An event with guests can’t move to that calendar. Create it there and delete this one.")
        }
        var steps: [Step] = []
        if edited != original.event {
            let old = meeting.dates
            let split = meeting.save(edited, from: original, scope: scope, own: own)
            change.text = meeting.text
            if meeting.dates != old { try await settle(&change, at: scope == .one ? original.key : nil) }
            if let split { steps.append(try await queue(CalendarChange(uid: split.uid, calendar: calendar, text: split.text))) }
        }
        if scope == .all || original.key == nil { change.calendar = calendar }
        steps.append(try await queue(change))
        record(steps)
    }

    public func delete(_ occurrence: Occurrence, scope: Meeting.Scope) async throws {
        var (change, meeting) = try await editable(occurrence.event.uid)
        let own = try await own(change.calendar)
        if meeting.delete(occurrence, scope: scope, own: own) {
            change.text = meeting.text
            try await settle(&change, at: scope == .one ? occurrence.key : nil)
        } else {
            change.text = nil
            change.extras = try await extras(of: change)
        }
        record([try await queue(change)])
    }

    private func extras(of change: CalendarChange) async throws -> [CalendarChange.File] {
        let calendars = try await db.calendars(), account = calendars.first { $0.url == change.calendar }?.account
        let mine = Set(calendars.filter { $0.writable && !$0.shared && $0.account == account }.map(\.url))
        return try await db.entries(change.uid).filter { mine.contains($0.calendar) && $0.url != change.file?.url }.map { .init(url: $0.url, tag: $0.tag) }
    }

    public func cleanUp() async throws -> (extra: Int, unclear: Int) {
        var steps: [Step] = [], count = 0, unclear = 0
        let dismissed = try await db.dismissed()
        let mine = Set(try await db.calendars().filter { $0.writable && !$0.shared }.map(\.url))
        for uid in try await db.repeatedUIDs() {
            let now = try await current(uid)
            guard now.change == nil, let entry = now.entry, mine.contains(entry.calendar) else { continue }
            let extras = now.entries.filter { $0.calendar == entry.calendar && $0.url != entry.url }.map { CalendarChange.File(url: $0.url, tag: $0.tag) }
            guard !extras.isEmpty else { continue }
            let dates = now.meeting?.dates, answers = now.meeting?.answers(me)
            guard others(now.entries, than: entry.url, in: entry.calendar, settled: dismissed).allSatisfy({ $0.meeting.dates == dates && $0.meeting.answers(me) == answers }) else {
                unclear += 1
                continue
            }
            count += extras.count
            steps.append(try await queue(CalendarChange(uid: uid, calendar: entry.calendar, file: .init(url: entry.url, tag: entry.tag),
                                                        extras: extras, base: entry.text, text: entry.text, tellsGuests: false)))
        }
        record(steps)
        return (count, unclear)
    }

    public func answer(_ status: Guest.Status, to occurrence: Occurrence, scope: Meeting.Scope) async throws {
        var (change, meeting) = try await editable(occurrence.event.uid)
        let old = meeting.dates
        meeting.answer(status, own: try await own(change.calendar), at: scope == .one ? occurrence.key : nil)
        if meeting.dates != old { try await settle(&change, at: occurrence.key) }
        change.text = meeting.text
        record([try await queue(change)])
    }

    public func undo() async throws {
        guard let step = history.popLast() else { return }
        try await reverse(step)
    }

    private func reverse(_ step: Step) async throws {
        switch step {
        case .group(let steps): for step in steps.reversed() { try await reverse(step) }
        case .change(let uid, let old): if let old { try await db.save(old) } else { try await db.forget(uid) }
        case .dismissed(let id): try await db.restore(id)
        }
    }

    public func discard(_ uid: String) async throws {
        guard let old = try await db.changes().first(where: { $0.uid == uid }) else { return }
        try await db.forget(uid)
        record([.change(uid, old)])
    }

    public func updates(now: Date = .now) async throws -> [CalendarUpdate] {
        let dismissed = try await db.dismissed()
        var found: [String: CalendarUpdate] = [:]
        var order: [String] = []
        func add(_ id: String, _ update: CalendarUpdate?) {
            order.removeAll { $0 == id }
            found[id] = update
            if update != nil { order.append(id) }
        }
        for notice in try await db.notices() {
            guard let meeting = Meeting(notice.text), let part = meeting.events.first, let event = meeting.main,
                  (meeting.span?.end ?? .distantPast) > now else { continue }
            let key = part.line("RECURRENCE-ID").flatMap(meeting.zones.time)
            let existing = try await current(meeting.uid).meeting
            let place = meeting.uid + "/" + (key.map { String($0.date.timeIntervalSince1970) } ?? "")
            let old = existing?.events.first { existing!.key($0)?.date == key?.date } ?? existing?.master
            let stamps = (part.value("DTSTAMP") ?? "", old?.value("DTSTAMP") ?? "")
            let turns = (part.value("SEQUENCE").flatMap(Int.init) ?? 0, old?.value("SEQUENCE").flatMap(Int.init) ?? 0)
            func update(_ kind: CalendarUpdate.Kind, _ who: Address, expecting: Address? = nil) -> CalendarUpdate {
                let honest = expecting.map { $0.email.lowercased() == notice.sender.email.lowercased() } ?? true
                return CalendarUpdate(id: notice.key + "/" + place, kind: kind, event: event, who: who,
                                      warning: honest ? nil : "Sent from \(notice.sender.email)", uid: meeting.uid, key: key, text: notice.text)
            }
            switch (meeting.root.value("METHOD") ?? "").uppercased() {
            case "REQUEST":
                guard let organizer = event.organizer, !event.isOrganized(by: me) else { continue }
                let status = old.flatMap { CalendarEvent($0, existing!.zones) }?.guest(me)?.status
                if old == nil { add("request " + place, update(.invitation, organizer, expecting: organizer)) }
                else if turns.0 > turns.1 || turns.0 == turns.1 && stamps.0 > stamps.1, Meeting.matters(part, old) {
                    add("request " + place, update(status == .waiting ? .invitation : .changed, organizer, expecting: organizer))
                } else { add("request " + place, status == .waiting ? update(.invitation, organizer, expecting: organizer) : nil) }
            case "CANCEL":
                add("request " + place, nil)
                guard let existing, let organizer = existing.main?.organizer, turns.0 >= turns.1, !existing.main!.isOrganized(by: me),
                      old?.value("STATUS")?.uppercased() != "CANCELLED" else { continue }
                if let key, !existing.occurrences(in: key.date.addingTimeInterval(-86400 * 60)..<key.date.addingTimeInterval(86400 * 60),
                                                  calendar: URL(fileURLWithPath: "/")).contains(where: { $0.key?.date == key.date || $0.key == nil }) { continue }
                add("request " + place, update(.cancelled, organizer, expecting: organizer))
            case "REPLY", "COUNTER":
                guard let answer = try await answer(in: notice) else { continue }
                let id = "reply \(meeting.uid)/\(answer.update?.key?.date.timeIntervalSince1970 ?? 0)/\(answer.guest.id)"
                switch answer.state {
                case .open: add(id, answer.update)
                case .recorded, .queued: add(id, nil)
                default: continue
                }
            default: continue
            }
        }
        let asked = Set(found.values.map(\.uid))
        for entry in try await db.waiting(after: now) {
            guard let uid = Meeting.uid(entry.text), !asked.contains(uid), found["waiting " + uid] == nil else { continue }
            let state = try await current(uid)
            guard state.entry?.url == entry.url, state.change == nil, let event = state.meeting?.main, !event.cancelled, event.guest(me)?.status == .waiting,
                  let organizer = event.organizer else { continue }
            add("waiting " + uid, CalendarUpdate(id: "waiting " + uid, kind: .invitation, event: event, who: organizer, warning: nil, uid: uid, key: nil, text: nil))
        }
        return order.compactMap { found[$0] }.filter { !dismissed.contains($0.id) }.sorted { ($0.event.start.date, $0.id) < ($1.event.start.date, $1.id) }
    }

    public func answer(in text: String, of message: MailMessage) async throws -> GuestAnswer? {
        let notice = CalendarNotice(key: message.id, text: text, sender: Address(name: message.name, email: message.address), date: message.date)
        guard let found = try await answer(in: notice) else { return nil }
        guard [.open, .queued].contains(found.state), let uid = Meeting.uid(text) else { return found }
        for later in try await db.notices() where later.date > message.date && Meeting.uid(later.text) == uid {
            if let next = try await answer(in: later), let update = next.update, !next.proposes, next.guest.id == found.guest.id, update.key?.date == found.update?.key?.date {
                return GuestAnswer(guest: found.guest, state: .replaced, event: found.event, update: nil)
            }
        }
        return found
    }

    private func answer(in notice: CalendarNotice) async throws -> GuestAnswer? {
        guard let invitation = Invitation(notice.text), let guest = invitation.answer(from: notice.sender),
              let meeting = Meeting(notice.text), let part = meeting.events.first, let event = meeting.main else { return nil }
        let now = try await current(meeting.uid)
        guard let existing = now.meeting, let main = existing.main else { return GuestAnswer(guest: guest, state: .missing, event: nil, update: nil) }
        let asked = meeting.key(part), key = asked.flatMap(existing.date(near:)), day = key?.date ?? .now
        let dates = main.rule == nil ? [] : existing.occurrences(in: day.addingTimeInterval(-86400 * 60)..<day.addingTimeInterval(86400 * 366), calendar: URL(fileURLWithPath: "/"))
        let shown = dates.filter { key == nil ? $0.end > day : $0.key?.date == day }.min { $0.start < $1.start }?.event ?? main
        func found(_ state: GuestAnswer.State, _ update: CalendarUpdate? = nil) -> GuestAnswer { GuestAnswer(guest: guest, state: state, event: shown, update: update) }
        guard main.isOrganized(by: me) else { return found(.notMine) }
        if asked != nil, key == nil { return found(.changed) }
        func status(_ meeting: Meeting?) -> Guest.Status? {
            guard let meeting else { return nil }
            return (meeting.events.first { meeting.key($0)?.date == key?.date } ?? meeting.master).flatMap { CalendarEvent($0, meeting.zones) }?.guests.first { $0.id == guest.id }?.status
        }
        let honest = notice.sender.email.lowercased() == guest.id
        let id = notice.key + "/" + meeting.uid + "/" + (asked.map { String($0.date.timeIntervalSince1970) } ?? "")
        let update = CalendarUpdate(id: id, kind: invitation.proposes ? .proposal : .reply(guest.status), event: event, who: guest.address,
                                    warning: honest ? nil : "Sent from \(notice.sender.email)", uid: meeting.uid, key: key, text: notice.text)
        if !invitation.proposes {
            if guest.status == .waiting || status(existing) == guest.status {
                let queued = now.change != nil && status(now.change?.base.flatMap(Meeting.init)) != guest.status
                return found(queued ? .queued : .recorded, update)
            }
        }
        let old = existing.events.first { existing.key($0)?.date == key?.date } ?? existing.master
        let turns = [part, old].map { $0?.value("SEQUENCE").flatMap(Int.init) ?? 0 }
        return turns[0] < turns[1] ? found(.changed) : found(.open, update)
    }

    public func takeBack(_ update: CalendarUpdate) async throws {
        let now = try await current(update.uid)
        guard var change = now.change, var meeting = now.meeting, var base = change.base.flatMap(Meeting.init) else { return }
        let sends = try await line(change.calendar)?.sends == true, google = try await line(change.calendar)?.settings.google == true
        base.prepareToStore(keepingAgents: sends, google: google)
        meeting.prepareToStore(keepingAgents: sends, google: google)
        meeting.restore(update.who, from: base, at: update.key)
        change.text = meeting.text == base.text ? change.base : meeting.text
        record([try await queue(change)])
    }

    public func dismiss(_ update: CalendarUpdate) async throws {
        try await db.dismiss(update.id)
        record([.dismissed(update.id)])
    }

    public func apply(_ update: CalendarUpdate, answer: Guest.Status? = nil) async throws {
        record(try await steps(update, answer))
    }

    public func applyReplies() async throws {
        var steps: [Step] = []
        for update in try await updates() {
            if case .reply = update.kind, update.warning == nil { steps += try await self.steps(update, nil) }
        }
        record(steps)
    }

    private func steps(_ update: CalendarUpdate, _ answer: Guest.Status?) async throws -> [Step] {
        let now = try await current(update.uid)
        var change: CalendarChange, meeting: Meeting
        if now.meeting != nil { (change, meeting) = try await editable(update.uid) } else {
            guard let settings = lines.first?.settings, let text = update.text, let invitation = Meeting(text) else { return [] }
            (change, meeting) = (CalendarChange(uid: update.uid, calendar: settings.calendar), invitation)
        }
        let old = meeting.dates, own = try await own(change.calendar), sends = try await line(change.calendar)?.sends == true
        switch update.kind {
        case .invitation, .changed:
            guard let answer else { return [] }
            if let text = update.text, let invitation = Meeting(text) {
                if now.meeting != nil { meeting.take(invitation) }
                if now.meeting == nil, answer == .declined {
                    (change.base, change.text) = (invitation.text, nil)
                    return [try await queue(change), try await dismissing(update)]
                }
            }
            meeting.answer(answer, own: own, at: update.key)
        case .cancelled:
            change.tellsGuests = false
            if let key = update.key, meeting.delete(Occurrence(event: update.event, key: key, calendar: change.calendar), scope: .one, own: own) { break }
            change.text = nil
            change.extras = try await extras(of: change)
            return [try await queue(change)]
        case .reply(let status): meeting.record(status, of: update.who, at: update.key)
        case .proposal: return [try await dismissing(update)]
        }
        meeting.prepareToStore(keepingAgents: sends, google: try await line(change.calendar)?.settings.google == true)
        change.text = meeting.text
        if meeting.dates != old { try await settle(&change, at: update.key) }
        return [try await queue(change)]
    }

    private func dismissing(_ update: CalendarUpdate) async throws -> Step {
        try await db.dismiss(update.id)
        return .dismissed(update.id)
    }

    public func review() async throws -> [CalendarChange] {
        var result: [CalendarChange] = []
        for var change in try await db.changes() {
            if !change.saved {
                let own = try await own(change.calendar), line = try await line(change.calendar)
                let sends = line?.sends == true, google = line?.settings.google == true
                if var meeting = change.text.flatMap(Meeting.init), change.text != change.base {
                    meeting.prepareToStore(keepingAgents: sends, google: google)
                    change.text = meeting.text
                }
                let mails = change.tellsGuests ? Scheduling.mails(from: change.base.flatMap(Meeting.init), to: change.text.flatMap(Meeting.init),
                                                                  own: own, serverSends: sends && !google) : []
                change.posts = google ? [] : mails.map { CalendarChange.Post(mail: $0) }
                var told: Set<String> = []
                change.googleTells = google ? mails.flatMap(\.recipients).filter { told.insert($0.email.lowercased()).inserted } : nil
                try await db.save(change)
            }
            result.append(change)
        }
        return result
    }

    public func availability(of people: [Address], in range: Range<Date>, except uid: String) async throws -> [Availability] {
        let calendars = try await db.calendars(), found = try await db.entries(in: range), dismissed = try await db.dismissed()
        func lane(_ address: Address, _ source: Availability.Source, _ urls: Set<URL>, _ who: Set<String>) -> Availability {
            let groups = Dictionary(grouping: found.filter { urls.contains($0.calendar) }) { Meeting.uid($0.text) ?? "" }
            let all = groups.filter { $0.key != uid }.values.flatMap { entries -> [Occurrence] in
                guard let (entry, meeting) = best(entries, [:]) else { return [] }
                let copies = others(entries, than: entry.url, in: entry.calendar, settled: dismissed)
                return meeting.occurrences(in: range, calendar: entry.calendar, comparedWith: copies, saved: entry.saved, me: who)
            }
                .filter { $0.removal == nil && $0.event.busy && !$0.event.cancelled && $0.event.guest(who)?.status != .declined }.sorted { $0.start < $1.start }
            func times(_ allDay: Bool) -> [Availability.Time] {
                all.filter { $0.event.start.allDay == allDay }.map { .init(start: $0.start, end: $0.end, title: $0.event.title) }
            }
            return Availability(address: address, source: source, times: times(false), days: times(true))
        }
        var result = [lane(own, .own, Set(calendars.filter { !$0.shared }.map(\.url)), me)]
        var asking: [Address] = [], answers: [String: [Range<Date>]] = [:]
        let shared = people.map { person in calendars.filter { $0.belongs(to: person, near: own) } }
        for (person, calendars) in zip(people, shared) where calendars.isEmpty { asking.append(person) }
        for line in lines where !asking.isEmpty {
            guard let server = line.server else { continue }
            var some: [CalendarServer.Busy] = []
            if let google = server.google { some = (try? await server.googleBusy(asking, in: range, google)) ?? [] }
            else if let outbox = line.overview.outbox, let mine = line.overview.addresses.first(where: { $0.lowercased().hasPrefix("mailto:") }) {
                some = (try? await server.busy(asking, in: range, from: mine, outbox: outbox)) ?? []
            }
            for one in some { if let times = one.times { answers[one.address.email.lowercased(), default: []] += times } }
            asking.removeAll { answers[$0.email.lowercased()] != nil }
        }
        for (person, calendars) in zip(people, shared) {
            if let first = calendars.first { result.append(lane(person, .shared(first.name), Set(calendars.map(\.url)), [person.email.lowercased()])) }
            else if let times = answers[person.email.lowercased()] {
                result.append(Availability(address: person, source: .server, times: times.map { .init(start: $0.lowerBound, end: $0.upperBound, title: "") }.sorted { $0.start < $1.start }, days: []))
            } else { result.append(Availability(address: person, source: .unknown, times: [], days: [])) }
        }
        return result
    }

    public func apply(_ reviewed: [CalendarChange], sender: MailSender?) async throws -> Outcome {
        #if CHANGES
        var outcome = Outcome(), signedOut: Set<String> = []
        for reviewed in reviewed {
            let line = try await line(reviewed.calendar)
            if let line, signedOut.contains(line.settings.id) { continue }
            guard var change = try await db.changes().first(where: { $0.uid == reviewed.uid }), change == reviewed else {
                outcome.problems.append("An event changed after you reviewed it, so it was left alone.")
                continue
            }
            let title = (change.after ?? change.before)?.title ?? "Event"
            do {
                if sender == nil, change.posts.contains(where: { $0.state == .waiting }) {
                    throw MailError.missing("Sign in to your mail account first, so guests can be told.")
                }
                if !change.saved {
                    let touched = try await store(&change)
                    (change.saved, change.stored) = (true, change.text)
                    try await db.save(change)
                    for id in change.settles ?? [] { try await db.dismiss(id) }
                    outcome.saved += 1
                    for (calendar, url) in touched {
                        let copies = try await server(calendar).files([url], in: calendar)
                        try await db.store(copies, in: calendar, own: me)
                        change.file = copies.first.map { .init(url: $0.url, tag: $0.tag) }
                        try await db.save(change)
                    }
                }
                for i in change.posts.indices where change.posts[i].state != .sent {
                    guard change.posts[i].state == .waiting, let sender else {
                        change.posts[i].state = .waiting
                        try await db.save(change)
                        throw MailError.missing("Sudora closed while sending, so the message may have been sent. Check your Sent folder before syncing again.")
                    }
                    change.posts[i].state = .sending
                    try await db.save(change)
                    do { try await post(change.posts[i], sender, &outcome) } catch {
                        change.posts[i].state = .waiting
                        try await db.save(change)
                        throw error
                    }
                    change.posts[i].state = .sent
                    try await db.save(change)
                    outcome.sent += 1
                }
                try await db.forget(change.uid)
            } catch is CalendarServer.Outdated {
                outcome.problems.append("“\(title)” changed on the server, so your change wasn’t synced. Check it and sync again.")
            } catch {
                outcome.problems.append("“\(title)”: \(error.localizedDescription)")
                if case MailError.signIn = error, let line { signedOut.insert(line.settings.id) }
            }
        }
        history = []
        return outcome
        #else
        throw Stage.Refusal(errorDescription: "This version only reads mail and calendars. Nothing was sent to the server.")
        #endif
    }

    #if CHANGES
    private func store(_ change: inout CalendarChange) async throws -> [(URL, URL)] {
        guard let text = change.text else {
            for file in [change.file].compactMap(\.self) + change.extras {
                let server = try await server(file.url.deletingLastPathComponent())
                do { try await server.delete(file.url, tag: file.tag) } catch is CalendarServer.Outdated {
                    guard let fresh = try await server.files([file.url], in: file.url.deletingLastPathComponent()).first else { continue }
                    if file == change.file { (change.file, change.base) = (.init(url: fresh.url, tag: fresh.tag), fresh.text) } else {
                        change.extras = change.extras.map { $0 == file ? .init(url: fresh.url, tag: fresh.tag) : $0 }
                    }
                    change.warning = "This event changed on the server after you deleted it."
                    try await db.save(change)
                    throw CalendarServer.Outdated()
                }
                try await db.remove([file.url])
            }
            return []
        }
        guard let line = try await line(change.calendar) else { throw MailError.missing("Connect the calendar again to check for changes.") }
        let server = try await server(change.calendar)
        if let file = change.file, case let parent = file.url.deletingLastPathComponent(), parent.path != change.calendar.path {
            let from = try await self.line(parent)?.settings.id
            if line.settings.google == true || from != line.settings.id {
                change.extras.append(file)
                change.file = nil
                try await db.save(change)
            }
        }
        if change.file == nil {
            let gone = Set(change.extras.map(\.url))
            for calendar in line.overview.calendars where calendar.writable && !calendar.shared {
                guard let copy = try await server.copies(of: change.uid, in: calendar.url).first(where: { !gone.contains($0.url) }) else { continue }
                change.file = .init(url: copy.url, tag: copy.tag)
                change.calendar = calendar.url
                break
            }
        }
        if let file = change.file, file.url.deletingLastPathComponent().path != change.calendar.path {
            let moved = try await server.move(file.url, to: change.calendar)
            try await db.remove([file.url])
            guard let copy = try await server.files([moved], in: change.calendar).first else { throw MailError.missing("The event couldn’t be found after it was moved.") }
            change.file = .init(url: copy.url, tag: copy.tag)
            try await db.save(change)
        }
        let url = change.file?.url ?? change.calendar.appendingPathComponent(MailMessage.key(change.uid) + ".ics")
        if change.file == nil || text != change.stored ?? change.base {
            do { try await server.put(text, at: url, tag: change.file?.tag) } catch is CalendarServer.Outdated {
                guard let fresh = try await server.files([url], in: change.calendar).first, let theirs = Meeting(fresh.text), let mine = Meeting(text) else {
                    throw MailError.missing("The event was deleted on the server.")
                }
                let merged = Meeting.merge(base: (change.stored ?? change.base).flatMap(Meeting.init), mine: mine, theirs: theirs)
                (change.file, change.base, change.text) = (.init(url: url, tag: fresh.tag), fresh.text, merged.meeting.text)
                if merged.clash {
                    change.warning = "Someone else changed the same details. Syncing again keeps your version."
                    try await db.save(change)
                    throw CalendarServer.Outdated()
                }
                try await server.put(merged.meeting.text, at: url, tag: fresh.tag)
            }
        }
        for extra in change.extras {
            try await self.server(extra.url.deletingLastPathComponent()).delete(extra.url, tag: extra.tag)
            try await db.remove([extra.url])
        }
        return [(change.calendar, url)]
    }

    private func post(_ post: CalendarChange.Post, _ sender: MailSender, _ outcome: inout Outcome) async throws {
        var draft = Draft()
        draft.id = post.id
        (draft.to, draft.subject, draft.body) = (Outgoing.join(post.mail.recipients), post.mail.subject, post.mail.body)
        let part = Outgoing.Piece(type: "text/calendar; charset=utf-8; method=\(post.mail.method.rawValue)", headers: [], data: Data(post.mail.calendar.utf8))
        let message = try Outgoing.message(draft, from: Address(name: sender.settings.name, email: sender.settings.email), extra: [part])
        try await SMTPClient.send(message, server: sender.settings.outgoing, user: sender.settings.user, password: sender.password)
        do {
            let client = try await IMAPClient(server: sender.settings.incoming, user: sender.settings.user, password: sender.password)
            try await client.saveSent(message.copy, folders: sender.folders)
            await client.close()
        } catch { outcome.problems.append("“\(post.mail.subject)” was sent, but a copy couldn’t be saved in Sent. \(error.localizedDescription)") }
    }
    #endif

    public func reminders(from now: Date = .now) async throws -> [(id: String, date: Date, event: CalendarEvent)] {
        let shared = Set(try await db.calendars().filter { $0.shared }.map(\.url))
        return try await occurrences(in: now..<now.addingTimeInterval(8 * 86400)).filter { !shared.contains($0.calendar) && !$0.event.cancelled && $0.removal == nil && $0.event.guest(me)?.status != .declined }
            .flatMap { one in one.event.reminders.map { ("\(one.id)/\($0)", one.start.addingTimeInterval(-Double($0) * 60), one.event) } }
            .filter { $0.1 > now }.sorted { $0.1 < $1.1 }
    }
}

extension Meeting {
    static func uid(_ text: String) -> String? {
        guard let event = text.range(of: "BEGIN:VEVENT") else { return nil }
        let rest = text[event.upperBound...]
        guard let start = rest.range(of: "\nUID") else { return Meeting(text)?.uid }
        let line = rest[start.upperBound...].prefix { !$0.isNewline }
        let next = rest[start.upperBound...].dropFirst(line.count + 1).first
        return next == " " || next == "\t" ? Meeting(text)?.uid : line.split(separator: ":", maxSplits: 1).last.map(String.init)
    }
}
