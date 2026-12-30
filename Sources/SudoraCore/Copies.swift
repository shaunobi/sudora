import Foundation

public struct Disagreement: Equatable, Sendable {
    public internal(set) var copies: Int
    public internal(set) var without: Int
    public internal(set) var inNewest: Bool
    public internal(set) var times: [DateInterval] = []
}

public struct Removal: Equatable, Sendable {
    public let declined: Bool
    public let saved: Date?
}

struct OtherCopy {
    let meeting: Meeting
    let settled: Set<Date>
    var saved = Date.distantPast

    static func day(_ one: Occurrence) -> Date { Calendar.current.startOfDay(for: (one.key ?? one.event.start).date) }
}

extension Meeting {
    private var repeating: Bool { master?.line("RRULE") != nil || master?.line("RDATE") != nil }

    var dates: Set<String> {
        let zones = zones, master = master.flatMap { CalendarEvent($0, zones) }
        let removed = Set(self.master?.all("EXDATE").flatMap(zones.times).map(\.date) ?? [])
        var result = Set(removed.map { "without \($0.timeIntervalSince1970)" })
        for line in self.master?.all("RDATE") ?? [] { result.formUnion(zones.times(line).map { "with \($0.date.timeIntervalSince1970)" }) }
        for part in events {
            guard let event = CalendarEvent(part, zones) else { continue }
            let key = key(part)
            if let key, let master, !event.cancelled, event.start.date == key.date, !removed.contains(key.date),
               master.start.wallDistance(to: master.end) == event.start.wallDistance(to: event.end),
               master.rule?.dates(from: master.start, in: key.date..<key.date.addingTimeInterval(1)).contains(key.date) == true { continue }
            result.insert([key.map { String($0.date.timeIntervalSince1970) } ?? "", String(event.start.date.timeIntervalSince1970),
                           String(event.end.date.timeIntervalSince1970), String(event.cancelled), event.rule?.value ?? ""].joined(separator: " "))
        }
        return result
    }

    func answers(_ me: Set<String>) -> Set<String> {
        let zones = zones
        return Set(events.compactMap { part in
            CalendarEvent(part, zones)?.guest(me).map { "\(key(part).map { String($0.date.timeIntervalSince1970) } ?? "") \($0.status.rawValue)" }
        })
    }

    private func mentions(_ me: Set<String>) -> [(key: Date, removed: Bool, declined: Bool)] {
        let zones = zones
        return (master?.all("EXDATE").flatMap(zones.times).map { ($0.date, true, false) } ?? []) + events.compactMap { part in
            guard let key = key(part)?.date, let event = CalendarEvent(part, zones) else { return nil }
            let declined = event.guest(me)?.status == .declined && !event.isOrganized(by: me)
            return (key, event.cancelled || declined, declined && !event.cancelled)
        }
    }

    func occurrences(in range: Range<Date>, calendar: URL, comparedWith others: [OtherCopy], saved: Date, me: Set<String>) -> [Occurrence] {
        let found = occurrences(in: range, calendar: calendar, comparedWith: others)
        guard !others.isEmpty else { return found }
        var last: [Date: (saved: Date, removed: Bool, declined: Bool)] = [:]
        for copy in [OtherCopy(meeting: self, settled: [], saved: saved)] + others {
            for one in copy.meeting.mentions(me) where last[one.key].map({ $0.saved < copy.saved }) ?? true
                && !copy.settled.contains(Calendar.current.startOfDay(for: one.key)) { last[one.key] = (copy.saved, one.removed, one.declined) }
        }
        return found.map { one in
            guard let key = one.key?.date, let word = last[key] else { return one }
            var one = one
            if word.removed {
                (one.removal, one.disagreement) = (Removal(declined: word.declined, saved: word.saved > .distantPast && word.saved < .now ? word.saved : nil), nil)
            } else if one.disagreement?.times.isEmpty == true { one.disagreement = nil }
            return one
        }
    }

    private func around(_ range: Range<Date>, _ calendar: URL) -> [Occurrence] {
        let all = Date.distantPast..<Date.distantFuture
        guard repeating else { return occurrences(in: all, calendar: calendar) }
        var changed = self
        changed.events = events.filter { key($0) != nil }
        let found = occurrences(in: range, calendar: calendar), ids = Set(found.map(\.id))
        return found + changed.occurrences(in: all, calendar: calendar).filter { !ids.contains($0.id) }
    }

    func occurrences(in range: Range<Date>, calendar: URL, comparedWith others: [OtherCopy]) -> [Occurrence] {
        let mine = dates, others = others.filter { $0.meeting.dates != mine }
        guard !others.isEmpty else { return occurrences(in: range, calendar: calendar) }
        let wide = range.lowerBound.addingTimeInterval(-2 * 86400)..<range.upperBound.addingTimeInterval(2 * 86400)
        let copies = others.map { (copy: $0, found: $0.meeting.around(wide, calendar)) }
        func compare(_ one: Occurrence, inNewest: Bool) -> Occurrence {
            let day = OtherCopy.day(one)
            var result = one, about = Disagreement(copies: 1, without: inNewest ? 0 : 1, inNewest: inNewest)
            for (copy, found) in copies where !copy.settled.contains(day) {
                let match = found.first { $0.id == one.id } ?? found.first { OtherCopy.day($0) == day }
                if match == nil, copy.meeting.master == nil { continue }
                about.copies += 1
                guard let match, !match.event.cancelled else { about.without += 1; continue }
                let time = DateInterval(start: match.start, end: max(match.start, match.end))
                if match.start != one.start || match.end != one.end, !about.times.contains(time) { about.times.append(time) }
            }
            about.times.sort()
            let differs = inNewest ? about.without > 0 : about.without < about.copies
            if differs || !about.times.isEmpty { result.disagreement = about }
            return result
        }
        let shown = around(wide, calendar)
        var result = shown.map { compare($0, inNewest: !$0.event.cancelled) }
        var ids = Set(shown.map(\.id)), days = Set(shown.map(OtherCopy.day))
        for (copy, found) in copies {
            let extra = found.filter { !$0.event.cancelled && !copy.settled.contains(OtherCopy.day($0)) && !ids.contains($0.id) && !days.contains(OtherCopy.day($0)) }
            result += extra.map { compare($0, inNewest: false) }
            ids.formUnion(extra.map(\.id))
            days.formUnion(extra.map(OtherCopy.day))
        }
        return result.filter { $0.start < range.upperBound && ($0.end > range.lowerBound || $0.start >= range.lowerBound) }
    }
}
