import Foundation

public struct EventMail: Codable, Equatable, Hashable, Identifiable, Sendable {
    public enum Method: String, Codable, Sendable { case request = "REQUEST", cancel = "CANCEL", reply = "REPLY" }

    public let method: Method
    public let recipients: [Address]
    public let subject: String
    public let body: String
    let calendar: String
    public var id: String { method.rawValue + recipients.map(\.email).joined(separator: ",") + String(calendar.hashValue) }
}

enum Scheduling {
    static func when(_ event: CalendarEvent) -> String {
        let style = Date.FormatStyle(date: .complete, time: .omitted, timeZone: event.start.zone ?? .current)
        let day = event.start.date.formatted(style)
        guard !event.start.allDay else {
            let last = event.end.adding(-86400).date
            return last > event.start.date ? day + " to " + last.formatted(style) : day
        }
        let clock = Date.FormatStyle(date: .omitted, time: .shortened, timeZone: event.start.zone ?? .current)
        let zone = (event.start.zone ?? .current).localizedName(for: .generic, locale: .current) ?? ""
        return "\(day), \(event.start.date.formatted(clock)) to \(event.end.date.formatted(clock)) (\(zone))"
    }

    private static func describe(_ event: CalendarEvent) -> String {
        var lines = [event.title.isEmpty ? "(No title)" : event.title, when(event)]
        if let rule = event.rule { lines.append(rule.summary(from: event.start)) }
        if !event.place.isEmpty { lines.append(event.place) }
        if !event.notes.isEmpty { lines += ["", event.notes] }
        return lines.joined(separator: "\n")
    }

    private static func package(_ meeting: Meeting, _ method: EventMail.Method, _ events: [Component]) -> String {
        var root = meeting.root
        root.remove("METHOD")
        root.lines.append("METHOD:" + method.rawValue)
        root.children = root.children.filter { $0.name == "VTIMEZONE" } + events.map { event in
            var event = event
            event.children = []
            event.lines = event.lines.filter { !Invitation.name($0).hasPrefix("X-MOZ") }.map { line in
                ["ATTENDEE", "ORGANIZER"].contains(Invitation.name(line))
                    ? ["SCHEDULE-AGENT", "SCHEDULE-STATUS", "SCHEDULE-FORCE-SEND"].reduce(line) { Component.setting($1, nil, on: $0) } : line
            }
            return event
        }
        return root.text
    }

    private static func isOver(_ meeting: Meeting, _ now: Date) -> Bool { (meeting.span?.end ?? .distantFuture) < now }

    static func mails(from base: Meeting?, to new: Meeting?, own: Address, serverSends: Bool = false, now: Date = .now) -> [EventMail] {
        guard let subject = new ?? base, !isOver(subject, now) || base.map({ !isOver($0, now) }) == true else { return [] }
        let me: Set<String> = [own.email.lowercased()]
        guard let main = subject.main, let organizer = (new?.main?.organizer ?? base?.main?.organizer) else { return [] }
        if me.contains(organizer.email.lowercased()) {
            return organized(base, new, main, me: me, serverSends: serverSends, now: now)
        }
        guard !serverSends || subject.events.contains(where: { $0.line("ORGANIZER")?.uppercased().contains("SCHEDULE-AGENT=CLIENT") == true }) else { return [] }
        return replies(base, new, to: organizer, own: own, now: now)
    }

    private static func organized(_ base: Meeting?, _ new: Meeting?, _ main: CalendarEvent, me: Set<String>, serverSends: Bool, now: Date) -> [EventMail] {
        func guests(_ meeting: Meeting?) -> [String: Address] {
            var found: [String: Address] = [:]
            for line in meeting?.events.flatMap({ $0.all("ATTENDEE") }) ?? [] {
                guard let guest = Guest(line), !me.contains(guest.id),
                      !serverSends || line.uppercased().contains("SCHEDULE-AGENT=CLIENT") else { continue }
                found[guest.id] = guest.address
            }
            return found
        }
        func sorted(_ people: [String: Address]) -> [Address] { people.sorted { $0.key < $1.key }.map(\.value) }
        let before = guests(base), after = guests(new)
        let title = main.title.isEmpty ? "(No title)" : main.title
        var mails: [EventMail] = []

        func cancel(_ people: [String: Address], _ meeting: Meeting, _ events: [Component], _ event: CalendarEvent) {
            guard !people.isEmpty else { return }
            let ended = events.map { part in
                var part = part
                part.set("STATUS", "STATUS:CANCELLED")
                part.set("DTSTAMP", "DTSTAMP:" + EventTime(now, zone: .gmt).value())
                part.set("SEQUENCE", "SEQUENCE:\(max(new?.version.0 ?? 0, (part.value("SEQUENCE").flatMap(Int.init) ?? 0) + 1))")
                part.lines.removeAll { Invitation.name($0) == "ATTENDEE" && people[Component.address($0)] == nil }
                return part
            }
            mails.append(EventMail(method: .cancel, recipients: sorted(people), subject: "Cancelled: " + title,
                                   body: "This event was cancelled.\n\n" + describe(event), calendar: package(meeting, .cancel, ended)))
        }

        guard let new else {
            if let base { cancel(before, base, base.master.map { [$0] } ?? base.events, main) }
            return mails
        }
        if let base { cancel(before.filter { after[$0.key] == nil }, base, base.master.map { [$0] } ?? base.events, main) }
        let old = base.map(\.events) ?? []
        var changed = base == nil || old.count > new.events.count
        for event in new.events {
            let was = old.first { $0.value("RECURRENCE-ID") == event.value("RECURRENCE-ID") }
            if Meeting.matters(was ?? base?.master, event) { changed = true }
        }
        let gone = Set(new.master?.all("EXDATE").flatMap(new.zones.times).map(\.date) ?? [])
            .subtracting(base?.master?.all("EXDATE").flatMap(base!.zones.times).map(\.date) ?? [])
        if let base, !gone.isEmpty, base.master?.line("DTSTART") == new.master?.line("DTSTART") {
            for date in gone.sorted() where date > now {
                guard let one = base.occurrences(in: date.addingTimeInterval(-86400 * 40)..<date.addingTimeInterval(86400 * 40), calendar: URL(fileURLWithPath: "/"))
                    .first(where: { $0.key?.date == date }), let key = one.key, var part = base.master else { continue }
                part.remove("RRULE", "RDATE", "EXDATE", "DURATION")
                part.set("DTSTART", one.event.start.line("DTSTART"))
                part.set("DTEND", one.event.end.line("DTEND"))
                part.set("RECURRENCE-ID", key.line("RECURRENCE-ID"))
                cancel(before.filter { after[$0.key] != nil }, base, [part], one.event)
            }
            changed = new.events.contains { event in
                let was = old.first { $0.value("RECURRENCE-ID") == event.value("RECURRENCE-ID") } ?? base.master
                return Meeting.matters(was, event)
            }
        }
        let invited = changed ? after : after.filter { before[$0.key] == nil }
        if !invited.isEmpty {
            let isNew = invited.keys.allSatisfy { before[$0] == nil }
            mails.append(EventMail(method: .request, recipients: sorted(invited), subject: (isNew ? "Invitation: " : "Updated invitation: ") + title,
                                   body: describe(main), calendar: package(new, .request, new.events)))
        }
        return mails
    }

    private static func replies(_ base: Meeting?, _ new: Meeting?, to organizer: Address, own: Address, now: Date) -> [EventMail] {
        let me = own.email.lowercased()
        func status(_ event: Component?) -> Guest.Status? { event?.all("ATTENDEE").first { Component.address($0) == me }.flatMap(Guest.init)?.status }
        let subject = new ?? base!
        var mails: [EventMail] = []
        for event in subject.events {
            let was = base.flatMap { base in base.events.first { $0.value("RECURRENCE-ID") == event.value("RECURRENCE-ID") } ?? base.master }
            var now_ = status(event)
            if new == nil {
                guard now_ != nil, now_ != .declined, event.value("STATUS")?.uppercased() != "CANCELLED" else { continue }
                now_ = .declined
            } else if now_ == status(was) || now_ == .waiting { continue }
            guard let answer = now_, let shown = CalendarEvent(event, subject.zones) else { continue }
            if event.line("RECURRENCE-ID") != nil, let master = subject.master, mails.count > 0, status(master) == answer { continue }
            let kept = Set(["UID", "SEQUENCE", "DTSTART", "DTEND", "DURATION", "SUMMARY", "ORGANIZER", "RECURRENCE-ID", "RRULE"])
            var part = Component("VEVENT", event.lines.filter { kept.contains(Invitation.name($0)) })
            part.lines += ["DTSTAMP:" + EventTime(now, zone: .gmt).value(), Component.setting("ROLE", nil, on: Guest(own, status: answer).line)]
            let word = switch answer { case .accepted: "Accepted"; case .tentative: "Tentative"; default: "Declined" }
            let phrase = switch answer { case .accepted: "accepted"; case .tentative: "tentatively accepted"; default: "declined" }
            mails.append(EventMail(method: .reply, recipients: [organizer], subject: "\(word): \(shown.title)",
                                   body: "\(own.label) has \(phrase) this invitation.\n\n\(shown.title)\n\(when(shown))",
                                   calendar: package(subject, .reply, [part])))
        }
        return mails
    }
}
