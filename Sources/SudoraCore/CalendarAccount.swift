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
    private var server: CalendarServer?
    private var settings: CalendarSettings?
    private var own = Address(email: "")
    private var overview = CalendarServer.Overview()
    private var history: [Step] = []
    private var refreshing = false

    public init(directory: URL?) throws { db = try CalendarDatabase(directory: directory) }

    public func connect(_ settings: CalendarSettings, password: String?, own: Address) async throws {
        if let old: CalendarSettings = try await db.value("connection"), old.user != settings.user || old.calendar.host != settings.calendar.host
            || old.calendar.deletingLastPathComponent() != settings.calendar.deletingLastPathComponent() {
            try await db.erase()
            history = []
        }
        try await db.set("connection", settings)
        self.settings = settings
        self.own = own
        server = password.map { CalendarServer(user: settings.user, password: $0) }
        if let own: String = try await db.value("own"), self.own.email.isEmpty { self.own.email = own }
    }

    public func erase() async throws {
        (server, settings, history) = (nil, nil, [])
        try await db.erase()
    }

    public func address() -> Address { own }
    public func calendars() async throws -> [CalendarInfo] { try await db.calendars() }
    public func show(_ calendar: CalendarInfo) async throws { try await db.show(calendar) }
    public func changes() async throws -> [CalendarChange] { try await db.changes() }
    public var canUndo: Bool { !history.isEmpty }
    private var me: Set<String> { [own.email.lowercased()] }

    public func readMail(at file: URL) async throws -> Bool {
        let last: Int64 = try await db.value("mail") ?? 0
        let found = try await Task.detached(priority: .utility) { try CalendarDatabase.readMail(at: file, after: last) }.value
        try await db.add(found.found)
        if found.last != last { try await db.set("mail", found.last) }
        return !found.found.isEmpty
    }

    private func connection() throws -> CalendarServer {
        guard let server else { throw MailError.missing("Connect the calendar again to check for changes.") }
        return server
    }

    public func refresh(progress: @Sendable (String) -> Void = { _ in }) async throws -> Bool {
        guard let settings, !refreshing else { return false }
        refreshing = true
        defer { refreshing = false }
        let server = try connection()
        overview = try await server.overview(near: settings.calendar)
        if own.email.isEmpty, let address = overview.addresses.first(where: { $0.lowercased().hasPrefix("mailto:") }) {
            own.email = String(address.dropFirst(7))
            try await db.set("own", own.email)
        }
        let old = try await db.calendars()
        try await db.setCalendars(overview.calendars)
        var changed = old.map(\.url) != overview.calendars.map(\.url)
        for calendar in overview.calendars {
            let synced = try await db.synced(calendar.url)
            if let tag = calendar.tag, synced == tag { continue }
            let found = try await server.tags(in: calendar.url, since: synced)
            let known = try await db.tags(in: calendar.url)
            let gone = found.complete ? known.keys.filter { found.changed[$0] == nil } : found.removed
            try await db.remove(Array(gone))
            let wanted = found.changed.filter { known[$0.key] != $0.value }.map(\.key).sorted { $0.absoluteString < $1.absoluteString }
            for start in stride(from: 0, to: wanted.count, by: 100) {
                if wanted.count > 100 { progress("Downloading \(calendar.name): \(start.formatted()) of \(wanted.count.formatted())") }
                let copies = try await server.files(Array(wanted[start..<min(start + 100, wanted.count)]), in: calendar.url)
                try await db.store(copies, in: calendar.url, own: me)
            }
            try await db.finish(calendar.url, tag: calendar.tag)
            changed = changed || !wanted.isEmpty || !gone.isEmpty
        }
        return changed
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
        let meeting = Meeting(event, own: own)
        record([try await queue(CalendarChange(uid: event.uid, calendar: calendar, text: meeting.text))])
    }

    public func save(_ edited: CalendarEvent, from original: Occurrence, scope: Meeting.Scope, in calendar: URL) async throws {
        var (change, meeting) = try await editable(original.event.uid)
        guard edited != original.event || calendar != change.calendar else { return }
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
        let mine = Set(try await db.calendars().filter { $0.writable && !$0.shared }.map(\.url))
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
            let dates = now.meeting?.dates
            guard others(now.entries, than: entry.url, in: entry.calendar, settled: dismissed).allSatisfy({ $0.meeting.dates == dates }) else {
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
        meeting.answer(status, own: own, at: scope == .one ? occurrence.key : nil)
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
                guard let guest = event.guests.first, let old, existing?.main?.isOrganized(by: me) == true, turns.0 >= turns.1 else { continue }
                let id = "reply " + place + guest.id
                if meeting.root.value("METHOD")?.uppercased() == "COUNTER" { add(id, update(.proposal, guest.address, expecting: guest.address)); continue }
                let known = CalendarEvent(old, existing!.zones)?.guests.first { $0.id == guest.id }?.status
                add(id, known == guest.status || guest.status == .waiting ? nil : update(.reply(guest.status), guest.address, expecting: guest.address))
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
            guard let settings, let text = update.text, let invitation = Meeting(text) else { return [] }
            (change, meeting) = (CalendarChange(uid: update.uid, calendar: settings.calendar), invitation)
        }
        let old = meeting.dates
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
        meeting.prepareToStore(keepingAgents: overview.sendsInvitations)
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
                if var meeting = change.text.flatMap(Meeting.init), change.text != change.base {
                    meeting.prepareToStore(keepingAgents: overview.sendsInvitations)
                    change.text = meeting.text
                }
                let mails = change.tellsGuests ? Scheduling.mails(from: change.base.flatMap(Meeting.init), to: change.text.flatMap(Meeting.init),
                                                                  own: own, serverSends: overview.sendsInvitations) : []
                change.posts = mails.map { CalendarChange.Post(mail: $0) }
                try await db.save(change)
            }
            result.append(change)
        }
        return result
    }

    public func busy(_ people: [Address], in range: Range<Date>) async -> [CalendarServer.Busy] {
        let mine = overview.addresses.first { $0.lowercased().hasPrefix("mailto:") }
        guard let server, let outbox = overview.outbox, let mine, !people.isEmpty,
              let found = try? await server.busy(people, in: range, from: mine, outbox: outbox) else { return [] }
        return found
    }

    public func apply(_ reviewed: [CalendarChange], sender: MailSender?) async throws -> Outcome {
        #if CHANGES
        let server = try connection()
        var outcome = Outcome()
        for reviewed in reviewed {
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
                    let touched = try await store(&change, server)
                    (change.saved, change.stored) = (true, change.text)
                    try await db.save(change)
                    for id in change.settles ?? [] { try await db.dismiss(id) }
                    outcome.saved += 1
                    for (calendar, url) in touched {
                        let copies = try await server.files([url], in: calendar)
                        try await db.store(copies, in: calendar, own: me)
                        change.file = copies.first.map { .init(url: $0.url, tag: $0.tag) }
                        try await db.save(change)
                    }
                }
                for i in change.posts.indices where change.posts[i].state != .sent {
                    guard change.posts[i].state == .waiting, let sender else {
                        change.posts[i].state = .waiting
                        try await db.save(change)
                        throw MailError.missing("Sudora closed while sending, so the message may have been sent. Check your Sent folder before saving again.")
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
                outcome.problems.append("“\(title)” changed on the server, so your change wasn’t saved. Check it and save again.")
            } catch {
                outcome.problems.append("“\(title)”: \(error.localizedDescription)")
                if case MailError.signIn = error { break }
            }
        }
        history = []
        return outcome
        #else
        throw Stage.Refusal(errorDescription: "This version only reads mail and calendars. Nothing was sent to the server.")
        #endif
    }

    #if CHANGES
    private func store(_ change: inout CalendarChange, _ server: CalendarServer) async throws -> [(URL, URL)] {
        guard let text = change.text else {
            for file in [change.file].compactMap(\.self) + change.extras {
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
        if change.file == nil {
            for calendar in overview.calendars where calendar.writable && !calendar.shared {
                guard let copy = try await server.copies(of: change.uid, in: calendar.url).first else { continue }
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
        if text != change.stored ?? change.base {
            do { try await server.put(text, at: url, tag: change.file?.tag) } catch is CalendarServer.Outdated {
                guard let fresh = try await server.files([url], in: change.calendar).first, let theirs = Meeting(fresh.text), let mine = Meeting(text) else {
                    throw MailError.missing("The event was deleted on the server.")
                }
                let merged = Meeting.merge(base: (change.stored ?? change.base).flatMap(Meeting.init), mine: mine, theirs: theirs)
                (change.file, change.base, change.text) = (.init(url: url, tag: fresh.tag), fresh.text, merged.meeting.text)
                if merged.clash {
                    change.warning = "Someone else changed the same details. Saving again keeps your version."
                    try await db.save(change)
                    throw CalendarServer.Outdated()
                }
                try await server.put(merged.meeting.text, at: url, tag: fresh.tag)
            }
        }
        for extra in change.extras {
            try await server.delete(extra.url, tag: extra.tag)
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
