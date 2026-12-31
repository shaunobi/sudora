import Foundation

public struct Guest: Hashable, Identifiable, Sendable {
    public enum Status: String, Codable, Sendable {
        case waiting = "NEEDS-ACTION", accepted = "ACCEPTED", tentative = "TENTATIVE", declined = "DECLINED", delegated = "DELEGATED"
    }

    public var address: Address
    public var status = Status.waiting
    public var optional = false
    public var id: String { address.email.lowercased() }

    public init(_ address: Address, status: Status = .waiting, optional: Bool = false) {
        (self.address, self.status, self.optional) = (address, status, optional)
    }

    init?(_ line: String) {
        let email = Invitation.value(line).trimmingCharacters(in: .whitespaces).replacing(/^(?i)mailto:/, with: "")
        guard email.contains("@") else { return nil }
        let parameters = Dictionary(Invitation.parameters(line).map { ($0.name, $0.value.replacingOccurrences(of: "\"", with: "")) }) { $1 }
        address = Address(name: parameters["CN"].flatMap { $0.lowercased() == email.lowercased() ? nil : $0 } ?? "", email: email)
        status = Status(rawValue: parameters["PARTSTAT"]?.uppercased() ?? "") ?? .waiting
        optional = ["OPT-PARTICIPANT", "NON-PARTICIPANT"].contains(parameters["ROLE"]?.uppercased())
    }

    private static func name(_ address: Address) -> String {
        let name = Outgoing.clean(address.name).replacingOccurrences(of: "\"", with: "")
        return name.isEmpty ? "" : ";CN=\"\(name)\""
    }

    static func organizer(_ address: Address) -> String { "ORGANIZER\(name(address)):mailto:\(address.email)" }

    var line: String {
        "ATTENDEE\(Self.name(address));ROLE=\(optional ? "OPT" : "REQ")-PARTICIPANT;PARTSTAT=\(status.rawValue)"
            + (status == .waiting ? ";RSVP=TRUE" : "") + ";SCHEDULE-AGENT=CLIENT:mailto:\(address.email)"
    }
}

public struct CalendarEvent: Equatable, Sendable {
    public var uid = UUID().uuidString.lowercased()
    public var title = ""
    public var place = ""
    public var notes = ""
    public var start: EventTime
    public var end: EventTime
    public var rule: Repeat?
    public var reminders: [Int] = []
    public var busy = true
    public var isPrivate = false
    public var organizer: Address?
    public var guests: [Guest] = []
    public internal(set) var cancelled = false
    public internal(set) var tentative = false

    public init(start: EventTime, end: EventTime) { (self.start, self.end) = (start, end) }

    init?(_ event: Component, _ zones: Zones) {
        guard let uid = event.value("UID"), !uid.isEmpty, let start = event.line("DTSTART").flatMap(zones.time) else { return nil }
        self.uid = uid
        self.start = start
        if let end = event.line("DTEND").flatMap(zones.time), end.date >= start.date { self.end = end }
        else if let duration = event.value("DURATION").flatMap(Self.seconds) { end = start.adding(duration) }
        else { end = start.allDay ? start.adding(86400) : start }
        if start.allDay && end.date <= start.date { end = start.adding(86400) }
        (title, place, notes) = (event.words("SUMMARY"), event.words("LOCATION"), event.words("DESCRIPTION"))
        rule = event.value("RRULE").flatMap(Repeat.init)
        reminders = Self.alarms(event).compactMap(\.minutes).sorted()
        busy = event.value("TRANSP")?.uppercased() != "TRANSPARENT"
        isPrivate = ["PRIVATE", "CONFIDENTIAL"].contains(event.value("CLASS")?.uppercased())
        organizer = event.line("ORGANIZER").flatMap(Guest.init)?.address
        guests = event.all("ATTENDEE").compactMap(Guest.init)
        cancelled = event.value("STATUS")?.uppercased() == "CANCELLED"
        tentative = event.value("STATUS")?.uppercased() == "TENTATIVE"
    }

    static func seconds(_ text: String) -> TimeInterval? {
        guard let match = text.uppercased().wholeMatch(of: /([+-]?)P(?:(\d+)W)?(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?)?\s*/) else { return nil }
        let parts = [(match.2, 604800), (match.3, 86400), (match.4, 3600), (match.5, 60), (match.6, 1)]
        return parts.reduce(0) { $0 + (Double($1.0 ?? "0") ?? 0) * Double($1.1) } * (match.1 == "-" ? -1 : 1)
    }

    private static func alarms(_ event: Component) -> [(index: Int, minutes: Int?)] {
        event.children.enumerated().filter { $0.element.name == "VALARM" }.map { i, alarm in
            guard let line = alarm.line("TRIGGER"), !line.uppercased().contains("RELATED=END"),
                  let seconds = seconds(Invitation.value(line)), seconds <= 0 else { return (i, nil) }
            return (i, Int(-seconds / 60))
        }
    }

    public func guest(_ own: Set<String>) -> Guest? { guests.first { own.contains($0.id) } }

    public func isOrganized(by own: Set<String>) -> Bool { organizer.map { own.contains($0.email.lowercased()) } ?? true }

    func write(to event: inout Component, was old: CalendarEvent?, own: Address) {
        if old?.title != title { event.write("SUMMARY", title) }
        if old?.place != place { event.write("LOCATION", place) }
        if old?.notes != notes { event.write("DESCRIPTION", notes); event.remove("X-ALT-DESC") }
        if old?.start != start || old?.end != end {
            event.set("DTSTART", start.line("DTSTART"))
            event.set("DTEND", end.line("DTEND"))
            event.remove("DURATION")
        }
        if old?.rule != rule { event.set("RRULE", rule.map { "RRULE:" + $0.value }) }
        if old?.busy != busy { event.set("TRANSP", "TRANSP:" + (busy ? "OPAQUE" : "TRANSPARENT")) }
        if old?.isPrivate != isPrivate { event.set("CLASS", isPrivate ? "CLASS:PRIVATE" : nil) }
        if (old?.reminders ?? []) != reminders {
            for alarm in Self.alarms(event).reversed() where alarm.minutes != nil { event.children.remove(at: alarm.index) }
            for minutes in Set(reminders).sorted() {
                event.children.append(Component("VALARM", ["ACTION:DISPLAY", "DESCRIPTION:Reminder", "TRIGGER:-PT\(minutes)M"]))
            }
        }
        guard (old?.guests ?? []) != guests else { return }
        let ids = Set(guests.map(\.id)), known = Set((old?.guests ?? []).map(\.id))
        event.lines.removeAll { Invitation.name($0) == "ATTENDEE" && !ids.contains(Component.address($0)) }
        if guests.isEmpty { event.remove("ORGANIZER"); return }
        if event.line("ORGANIZER") == nil {
            event.lines.append(Guest.organizer(own))
            if !ids.contains(own.email.lowercased()) { event.lines.append(Guest(own, status: .accepted).line) }
        }
        for guest in guests where !known.contains(guest.id) { event.lines.append(guest.line) }
    }
}

public struct Occurrence: Identifiable, Equatable, Sendable {
    public let event: CalendarEvent
    public let key: EventTime?
    public internal(set) var calendar: URL
    public internal(set) var copies = 1
    public internal(set) var queued = false
    public internal(set) var disagreement: Disagreement?
    public internal(set) var removal: Removal?
    public var id: String { event.uid + "/" + (key.map { String(Int($0.date.timeIntervalSince1970)) } ?? "") }
    public var start: Date { event.start.date }
    public var end: Date { event.end.date }
    public var repeats: Bool { key != nil }
}

public struct Meeting: Equatable, Sendable {
    public enum Scope: Sendable { case one, following, all }

    var root: Component
    public let uid: String

    init?(_ text: String) {
        guard let root = Component(text), let uid = root.children.first(where: { $0.name == "VEVENT" })?.value("UID") else { return nil }
        (self.root, self.uid) = (root, uid)
    }

    public init(_ event: CalendarEvent, own: Address, now: Date = .now) {
        uid = event.uid
        root = Component("VCALENDAR", ["VERSION:2.0", "PRODID:-//Sudora//EN"])
        let stamp = EventTime(now, zone: .gmt).value()
        var part = Component("VEVENT", ["UID:" + event.uid, "CREATED:" + stamp, "DTSTAMP:" + stamp, "LAST-MODIFIED:" + stamp, "SEQUENCE:0"])
        event.write(to: &part, was: nil, own: own)
        root.children = [part]
        addZones()
    }

    public var text: String { root.text }
    var zones: Zones { Zones(root) }

    var events: [Component] {
        get { root.children.filter { $0.name == "VEVENT" } }
        set { root.children = root.children.filter { $0.name != "VEVENT" } + newValue }
    }

    func key(_ event: Component) -> EventTime? { event.line("RECURRENCE-ID").flatMap(zones.time) }

    var master: Component? { events.first { $0.line("RECURRENCE-ID") == nil } }

    public var main: CalendarEvent? { (master ?? events.first).flatMap { CalendarEvent($0, zones) } }

    var version: (Int, String) {
        let events = events
        return (events.compactMap { $0.value("SEQUENCE").flatMap(Int.init) }.max() ?? 0,
                events.compactMap { $0.value("LAST-MODIFIED") ?? $0.value("DTSTAMP") }.max() ?? "")
    }

    private mutating func addZones() {
        var used: [String: Date] = [:]
        for event in events {
            for line in event.lines {
                guard let id = Invitation.parameters(line).first(where: { $0.name == "TZID" })?.value, let time = zones.time(line) else { continue }
                used[id] = min(used[id] ?? time.date, time.date)
            }
        }
        let known = Set(root.children.compactMap { $0.name == "VTIMEZONE" ? $0.value("TZID") : nil })
        for (id, date) in used.sorted(by: { $0.key < $1.key }) where !known.contains(id) {
            if let zone = TimeZone(identifier: id) { root.children.insert(Zones.block(zone, from: date), at: 0) }
        }
    }

    public func occurrences(in range: Range<Date>, calendar: URL) -> [Occurrence] {
        let zones = zones
        var result: [Occurrence] = []
        var changed = Set<Date>()
        let events = events
        let repeating = master?.line("RRULE") != nil || master?.line("RDATE") != nil
        func add(_ event: CalendarEvent, _ key: EventTime?) {
            guard event.start.date < range.upperBound, event.end.date > range.lowerBound || event.start.date >= range.lowerBound else { return }
            result.append(Occurrence(event: event, key: key, calendar: calendar))
        }
        for part in events {
            guard let key = part.line("RECURRENCE-ID").flatMap(zones.time) else { continue }
            changed.insert(key.date)
            if let event = CalendarEvent(part, zones) { add(event, key) }
        }
        guard let master, let event = CalendarEvent(master, zones) else { return result }
        guard repeating else { add(event, nil); return result }
        let length = event.start.wallDistance(to: event.end)
        let removed = Set(master.all("EXDATE").flatMap(zones.times).map(\.date))
        let span = range.lowerBound.addingTimeInterval(-max(0, length) - 7200)..<range.upperBound
        var starts = event.rule?.dates(from: event.start, in: span) ?? (span.contains(event.start.date) ? [event.start.date] : [])
        starts += master.all("RDATE").flatMap(zones.times).map(\.date).filter(span.contains)
        for start in Set(starts).subtracting(removed).subtracting(changed) {
            var one = event
            one.start.date = start
            one.end = one.start.adding(length)
            one.end.zone = event.end.zone
            add(one, one.start)
        }
        return result
    }

    var span: (start: Date, end: Date)? {
        var bounds: [Date] = []
        for part in events {
            guard let event = CalendarEvent(part, zones) else { continue }
            bounds += [event.start.date, event.end.date]
            guard let rule = event.rule else { continue }
            let last: Date
            switch rule.end {
            case .never: return (bounds.min()!, .distantFuture)
            case .on(let date): last = date.addingTimeInterval(86400)
            case .after: last = rule.dates(from: event.start, in: event.start.date..<event.start.date.addingTimeInterval(100 * 366 * 86400)).last ?? event.start.date
            }
            bounds.append(last.addingTimeInterval(event.end.date.timeIntervalSince(event.start.date)))
        }
        for line in master?.all("RDATE") ?? [] { bounds += zones.times(line).map { $0.date.addingTimeInterval(86400) } }
        return bounds.isEmpty ? nil : (bounds.min()!, bounds.max()!)
    }

    private mutating func touch(_ now: Date, mine: Bool, sequence: Bool) {
        let stamp = EventTime(now, zone: .gmt).value()
        events = events.map { event in
            var event = event
            if mine { event.set("DTSTAMP", "DTSTAMP:" + stamp) }
            event.set("LAST-MODIFIED", "LAST-MODIFIED:" + stamp)
            if sequence { event.set("SEQUENCE", "SEQUENCE:\((event.value("SEQUENCE").flatMap(Int.init) ?? 0) + 1)") }
            return event
        }
    }

    private static let shape: Set<String> = ["DTSTART", "DTEND", "DURATION", "RRULE", "RDATE", "EXDATE"]

    static func matters(_ a: Component?, _ b: Component?) -> Bool {
        let names = shape.union(["SUMMARY", "LOCATION", "DESCRIPTION", "STATUS", "URL"]).subtracting(["EXDATE"])
        func seen(_ event: Component?) -> Set<String> {
            Set((event?.lines ?? []).filter { names.contains(Invitation.name($0)) && !Invitation.value($0).isEmpty })
        }
        return seen(a) != seen(b)
    }

    public mutating func save(_ edited: CalendarEvent, from original: Occurrence, scope: Scope, own: Address, now: Date = .now) -> Meeting? {
        let before = self
        let mine = edited.isOrganized(by: [own.email.lowercased()])
        var split: Meeting?
        if let key = original.key, scope == .one {
            override(key) { edited.write(to: &$0, was: original.event, own: own) }
        } else if let key = original.key, scope == .following, key.date != main?.start.date {
            split = following(edited, from: original, at: key, own: own, now: now)
            cut(at: key)
        } else {
            change(edited, from: original, own: own)
        }
        addZones()
        let reshaped = events.contains { event in
            let old = before.events.first { $0.value("RECURRENCE-ID") == event.value("RECURRENCE-ID") } ?? before.master
            return Self.shape.contains { event.all($0) != (old?.all($0) ?? []) }
        }
        if mine, reshaped {
            events = events.map { event in
                var event = event
                let old = before.events.first { $0.value("RECURRENCE-ID") == event.value("RECURRENCE-ID") } ?? before.master
                guard event.line("DTSTART") != old?.line("DTSTART") || event.line("DTEND") != old?.line("DTEND") else { return event }
                event.lines = event.lines.map { line in
                    Invitation.name(line) == "ATTENDEE" && Component.address(line) != own.email.lowercased()
                        ? Component.setting("RSVP", "TRUE", on: Component.setting("PARTSTAT", "NEEDS-ACTION", on: line)) : line
                }
                return event
            }
        }
        touch(now, mine: mine, sequence: mine && reshaped)
        return split
    }

    private func moving(_ edited: CalendarEvent, from original: Occurrence) -> (EventTime) -> EventTime {
        let old = original.key ?? original.event.start, new = edited.start
        func day(_ time: EventTime) -> Date { EventTime(String(time.value().prefix(8)), zone: nil)!.date }
        let days = Calendar.current.dateComponents([.day], from: day(old), to: day(new)).day ?? 0
        return { time in
            let moved = Calendar.current.date(byAdding: .day, value: days, to: day(time)) ?? day(time)
            let date = EventTime(moved, zone: nil, allDay: true).value()
            return new.allDay ? EventTime(date, zone: nil)! : EventTime(date + new.value().dropFirst(8), zone: new.zone)!
        }
    }

    private static func moved(_ rule: Repeat?, _ old: EventTime, _ new: EventTime) -> Repeat? {
        guard var rule else { return nil }
        let a = EventTime.calendar(old.zone).dateComponents([.weekday, .day, .month], from: old.date)
        let b = EventTime.calendar(new.zone).dateComponents([.weekday, .day, .month], from: new.date)
        guard a != b else { return rule }
        let shift = (b.weekday! - a.weekday! + 7) % 7
        if let days = rule.parts["BYDAY"] {
            rule.parts["BYDAY"] = days.split(separator: ",").map { item in
                let i = Repeat.days.firstIndex(of: String(item.suffix(2))) ?? 0
                return item.dropLast(2) + Repeat.days[(i + shift) % 7]
            }.joined(separator: ",")
        }
        if rule.parts["BYMONTHDAY"] == String(a.day!) { rule.parts["BYMONTHDAY"] = String(b.day!) }
        if rule.parts["BYMONTH"] == String(a.month!) { rule.parts["BYMONTH"] = String(b.month!) }
        return rule
    }

    private mutating func change(_ edited: CalendarEvent, from original: Occurrence, own: Address) {
        guard let place = events.firstIndex(where: { $0.line("RECURRENCE-ID") == nil }) ?? events.indices.first,
              let old = CalendarEvent(events[place], zones) else { return }
        var new = edited
        var parts = events
        if original.key != nil, edited.start == original.event.start, edited.end == original.event.end {
            (new.start, new.end) = (old.start, old.end)
        } else if original.key != nil {
            let move = moving(edited, from: original)
            let zones = zones
            new.start = move(old.start)
            new.end = new.start.adding(edited.start.wallDistance(to: edited.end))
            new.end.zone = edited.end.zone
            if edited.rule == original.event.rule { new.rule = Self.moved(old.rule, old.start, new.start) }
            let removed = parts[place].all("EXDATE").flatMap(zones.times)
            parts[place].remove("EXDATE")
            parts[place].lines += removed.map { move($0).line("EXDATE") }
            for i in parts.indices where i != place {
                if let key = parts[i].line("RECURRENCE-ID").flatMap(zones.time) { parts[i].set("RECURRENCE-ID", move(key).line("RECURRENCE-ID")) }
            }
        }
        if edited.rule != original.event.rule, let rule = edited.rule {
            let starts = rule.dates(from: new.start, in: new.start.date..<Date(timeInterval: 3 * 366 * 86400, since: max(.now, new.start.date)))
            let zones = zones
            parts = parts.enumerated().filter { i, part in
                i == place || part.line("RECURRENCE-ID").flatMap(zones.time).map { starts.contains($0.date) } ?? true
            }.map(\.element)
        } else if edited.rule == nil { parts = [parts[place]] }
        let i = parts.firstIndex { $0.line("RECURRENCE-ID") == nil } ?? 0
        new.write(to: &parts[i], was: old, own: own)
        if new.rule == nil { parts[i].remove("EXDATE", "RDATE") }
        for j in parts.indices where j != i {
            guard let was = CalendarEvent(parts[j], zones) else { continue }
            var next = was
            if edited.title != original.event.title, was.title == original.event.title { next.title = edited.title }
            if edited.place != original.event.place, was.place == original.event.place { next.place = edited.place }
            if edited.guests != original.event.guests {
                let kept = Set(edited.guests.map(\.id))
                next.guests = was.guests.filter { kept.contains($0.id) } + edited.guests.filter { guest in !was.guests.contains { $0.id == guest.id } }
            }
            next.write(to: &parts[j], was: was, own: own)
        }
        events = parts
    }

    private mutating func override(_ key: EventTime, _ edit: (inout Component) -> Void) {
        var parts = events
        if let i = parts.firstIndex(where: { self.key($0)?.date == key.date }) { edit(&parts[i]) }
        else if var one = master, let start = CalendarEvent(one, zones) {
            one.remove("RRULE", "RDATE", "EXDATE", "DURATION")
            var time = start.start
            time.date = key.date
            var end = time.adding(start.start.wallDistance(to: start.end))
            end.zone = start.end.zone
            one.set("DTSTART", time.line("DTSTART"))
            one.set("DTEND", end.line("DTEND"))
            one.set("RECURRENCE-ID", time.line("RECURRENCE-ID"))
            edit(&one)
            parts.append(one)
        }
        events = parts
    }

    private mutating func cut(at key: EventTime) {
        let zones = zones
        events = events.compactMap { event in
            if let id = event.line("RECURRENCE-ID").flatMap(zones.time) { return id.date < key.date ? event : nil }
            var event = event
            guard var rule = event.value("RRULE").flatMap(Repeat.init) else { return event }
            rule.end = .on(key.date.addingTimeInterval(-1))
            if key.allDay { rule.parts["UNTIL"] = key.adding(-86400).value() }
            event.set("RRULE", "RRULE:" + rule.value)
            return event
        }
    }

    private func following(_ edited: CalendarEvent, from original: Occurrence, at key: EventTime, own: Address, now: Date) -> Meeting? {
        guard let main else { return nil }
        var event = edited
        event.uid = UUID().uuidString.lowercased()
        if event.rule == original.event.rule {
            event.rule = Self.moved(event.rule, key, edited.start)
            if case .after(let count)? = event.rule?.end, let rule = main.rule {
                event.rule?.end = .after(max(1, count - rule.dates(from: main.start, in: main.start.date..<key.date).count))
            }
        }
        event.guests = event.guests.map { own.email.lowercased() == $0.id ? $0 : Guest($0.address, optional: $0.optional) }
        return Meeting(event, own: own, now: now)
    }

    public mutating func delete(_ occurrence: Occurrence, scope: Scope, own: Address, now: Date = .now) -> Bool {
        guard let key = occurrence.key, scope != .all else { return false }
        if scope == .following {
            guard let start = main?.start.date, key.date > start else { return false }
            cut(at: key)
        } else {
            let zones = zones
            events = events.filter { $0.line("RECURRENCE-ID").flatMap(zones.time)?.date != key.date }.map { event in
                guard event.line("RECURRENCE-ID") == nil, let start = event.line("DTSTART").flatMap(zones.time) else { return event }
                var event = event, time = start
                time.date = key.date
                event.lines.append(time.line("EXDATE"))
                return event
            }
            if events.isEmpty { return false }
        }
        let mine = main?.isOrganized(by: [own.email.lowercased()]) != false
        touch(now, mine: mine, sequence: mine)
        return true
    }

    public mutating func answer(_ status: Guest.Status, own: Address, at key: EventTime? = nil, now: Date = .now) {
        func mark(_ event: inout Component) {
            let mine = event.all("ATTENDEE").first { Component.address($0) == own.email.lowercased() }
            let line = Component.setting("RSVP", nil, on: Component.setting("PARTSTAT", status.rawValue, on: mine ?? Guest(own).line))
            event.lines.removeAll { $0 == mine }
            event.lines.append(line)
            event.set("LAST-MODIFIED", "LAST-MODIFIED:" + EventTime(now, zone: .gmt).value())
            if let organizer = event.line("ORGANIZER") { event.set("ORGANIZER", Component.setting("SCHEDULE-AGENT", "CLIENT", on: organizer)) }
        }
        if let key { override(key) { mark(&$0) } } else {
            events = events.map { var event = $0; mark(&event); return event }
        }
    }

    mutating func record(_ status: Guest.Status, of guest: Address, at key: EventTime?) {
        func mark(_ event: inout Component) {
            var found = false
            event.lines = event.lines.map { line in
                guard Invitation.name(line) == "ATTENDEE", Component.address(line) == guest.email.lowercased() else { return line }
                found = true
                return Component.setting("RSVP", nil, on: Component.setting("PARTSTAT", status.rawValue, on: line))
            }
            if !found { event.lines.append(Guest(guest, status: status).line) }
        }
        if let key { override(key) { mark(&$0) } } else {
            events = events.map { event in
                var event = event
                if event.line("RECURRENCE-ID") == nil || self.master == nil { mark(&event) }
                return event
            }
        }
    }

    mutating func restore(_ guest: Address, from base: Meeting, at key: EventTime?) {
        let id = guest.email.lowercased()
        func isTheirs(_ line: String) -> Bool { Invitation.name(line) == "ATTENDEE" && Component.address(line) == id }
        events = events.compactMap { event in
            let date = self.key(event)?.date
            guard date == key?.date || key == nil && master == nil else { return event }
            let old = base.events.first { base.key($0)?.date == date }, line = (old ?? base.master)?.lines.first(where: isTheirs)
            var event = event
            event.lines = event.lines.compactMap { isTheirs($0) ? line : $0 }
            if old == nil, let key {
                var plain = base
                plain.override(key) { _ in }
                if plain.events.last?.lines == event.lines { return nil }
            }
            return event
        }
    }

    func date(near key: EventTime) -> EventTime? {
        let found = occurrences(in: key.date.addingTimeInterval(-86400 * 60)..<key.date.addingTimeInterval(86400 * 60), calendar: URL(fileURLWithPath: "/")).compactMap(\.key)
        if let same = found.first(where: { $0.date == key.date }) { return same }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = key.zone ?? .current
        let near = found.filter { calendar.isDate($0.date, inSameDayAs: key.date) }
        return near.count == 1 ? near[0] : nil
    }

    mutating func take(_ invitation: Meeting) {
        let old = self
        var incoming = invitation.events
        for i in incoming.indices {
            let id = invitation.key(incoming[i])?.date
            let mine = old.events.first { old.key($0)?.date == id } ?? old.master
            incoming[i].children = mine?.children.filter { $0.name == "VALARM" } ?? incoming[i].children
        }
        if incoming.contains(where: { $0.line("RECURRENCE-ID") == nil }) { events = incoming } else {
            let ids = Set(incoming.compactMap { invitation.key($0)?.date })
            events = events.filter { event in old.key(event).map { !ids.contains($0.date) } ?? true } + incoming
        }
        let known = Set(root.children.compactMap { $0.name == "VTIMEZONE" ? $0.value("TZID") : nil })
        root.children = invitation.root.children.filter { $0.name == "VTIMEZONE" && !known.contains($0.value("TZID") ?? "") } + root.children
    }

    mutating func prepareToStore(keepingAgents: Bool, google: Bool = false) {
        root.remove("METHOD")
        if keepingAgents && !google { return }
        events = events.map { event in
            var event = event
            event.lines = event.lines.map { line in
                ["ATTENDEE", "ORGANIZER"].contains(Invitation.name(line)) ? Component.setting("SCHEDULE-AGENT", google ? nil : "CLIENT", on: line) : line
            }
            return event
        }
    }

    static func merge(base: Meeting?, mine: Meeting, theirs: Meeting) -> (meeting: Meeting, clash: Bool) {
        guard let base else { return (mine, false) }
        var clash = false
        func id(_ line: String) -> String {
            let name = Invitation.name(line)
            return ["ATTENDEE"].contains(name) ? name + Component.address(line) : ["EXDATE", "RDATE", "CATEGORIES"].contains(name) ? line : name
        }
        let bookkeeping: Set<String> = ["DTSTAMP", "LAST-MODIFIED", "SEQUENCE", "CREATED"]
        func combine(_ base: Component?, _ mine: Component, _ theirs: Component) -> Component {
            var result = theirs
            let b = Dictionary((base?.lines ?? []).map { (id($0), $0) }) { $1 }
            let m = Dictionary(mine.lines.map { (id($0), $0) }) { $1 }
            let t = Dictionary(theirs.lines.map { (id($0), $0) }) { $1 }
            for key in Set(b.keys).union(m.keys) where m[key] != b[key] {
                if t[key] != b[key], t[key] != m[key], !bookkeeping.contains(key), !key.hasPrefix("X-") { clash = true }
                result.lines.removeAll { id($0) == key }
                if let line = m[key] { result.lines.append(line) }
            }
            if mine.children != base?.children { result.children = mine.children }
            return result
        }
        var result = theirs
        var parts: [Component] = []
        let ids = (theirs.events + mine.events).map { ($0, $0.value("RECURRENCE-ID")) }
        var seen = Set<String?>()
        for (_, id) in ids where seen.insert(id).inserted {
            let find = { (meeting: Meeting) in meeting.events.first { $0.value("RECURRENCE-ID") == id } }
            switch (find(base), find(mine), find(theirs)) {
            case (let b, let m?, let t?): parts.append(combine(b, m, t))
            case (nil, let m?, nil): parts.append(m)
            case (nil, nil, let t?): parts.append(t)
            case (let b?, let m?, nil): if m != b { clash = true; parts.append(m) }
            case (let b?, nil, let t?): if t != b { clash = true }
            default: break
            }
        }
        result.events = parts
        result.addZones()
        return (result, clash)
    }
}
