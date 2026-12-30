import Foundation

struct Component: Equatable, Sendable {
    var name: String
    var lines: [String] = []
    var children: [Component] = []

    init(_ name: String, _ lines: [String] = []) {
        self.name = name
        self.lines = lines
    }

    init?(_ text: String) {
        var open: [Component] = []
        for line in Invitation.unfold(text) {
            let word = Invitation.name(line)
            if word == "BEGIN" {
                open.append(Component(Invitation.value(line).trimmingCharacters(in: .whitespaces).uppercased()))
            } else if word == "END" {
                guard let done = open.popLast() else { return nil }
                if open.isEmpty { self = done; return }
                open[open.count - 1].children.append(done)
            } else if !open.isEmpty {
                open[open.count - 1].lines.append(line.last == "\r" ? String(line.dropLast()) : line)
            }
        }
        return nil
    }

    var flat: [String] { ["BEGIN:" + name] + lines + children.flatMap(\.flat) + ["END:" + name] }
    var text: String { Invitation.write(flat) }

    func line(_ name: String) -> String? { lines.first { Invitation.name($0) == name } }
    func all(_ name: String) -> [String] { lines.filter { Invitation.name($0) == name } }
    func value(_ name: String) -> String? { line(name).map(Invitation.value) }
    func words(_ name: String) -> String { Invitation.unescape(value(name) ?? "") }

    mutating func remove(_ names: String...) { lines.removeAll { names.contains(Invitation.name($0)) } }

    mutating func set(_ name: String, _ line: String?) {
        let place = lines.firstIndex { Invitation.name($0) == name } ?? lines.count
        lines.removeAll { Invitation.name($0) == name }
        if let line { lines.insert(line, at: min(place, lines.count)) }
    }

    mutating func write(_ name: String, _ words: String) {
        set(name, words.isEmpty ? nil : name + ":" + Self.escape(words))
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacing(/[\\;,]/) { "\\" + $0.0 }.replacingOccurrences(of: "\n", with: "\\n")
    }

    static func setting(_ parameter: String, _ value: String?, on line: String) -> String {
        let head = Invitation.name(line)
        var kept = Invitation.parameters(line).filter { $0.name != parameter && !$0.name.isEmpty }
        if let value { kept.append((parameter, value)) }
        return head + kept.map { ";\($0.name)=\($0.value)" }.joined() + ":" + Invitation.value(line)
    }

    static func address(_ line: String) -> String {
        Invitation.value(line).trimmingCharacters(in: .whitespaces).lowercased().replacing(/^mailto:/, with: "")
    }
}

public struct EventTime: Hashable, Codable, Sendable {
    public var date: Date
    public var zone: TimeZone?
    public var allDay: Bool

    public init(_ date: Date, zone: TimeZone? = .current, allDay: Bool = false) {
        self.date = date
        self.zone = zone
        self.allDay = allDay
    }

    public static func calendar(_ zone: TimeZone?) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone ?? .current
        return calendar
    }

    init?(_ value: String, zone: TimeZone?) {
        let text = value.trimmingCharacters(in: .whitespaces)
        let digits = text.utf8.compactMap { (48...57).contains($0) ? Int($0) - 48 : nil }
        func number(_ range: Range<Int>) -> Int { digits[range].reduce(0) { $0 * 10 + $1 } }
        guard digits.count == 8 || digits.count == 14 else { return nil }
        allDay = digits.count == 8
        self.zone = allDay ? nil : text.hasSuffix("Z") ? .gmt : zone
        var parts = DateComponents(year: number(0..<4), month: number(4..<6), day: number(6..<8))
        if !allDay { (parts.hour, parts.minute, parts.second) = (number(8..<10), number(10..<12), number(12..<14)) }
        guard let date = Self.calendar(self.zone).date(from: parts) else { return nil }
        self.date = date
    }

    func value(in other: TimeZone? = nil) -> String {
        let zone = other ?? self.zone
        let p = Self.calendar(zone).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let day = String(format: "%04d%02d%02d", p.year!, p.month!, p.day!)
        return allDay ? day : day + String(format: "T%02d%02d%02d", p.hour!, p.minute!, p.second!) + (zone == .gmt ? "Z" : "")
    }

    func line(_ name: String) -> String {
        if allDay { return "\(name);VALUE=DATE:\(value())" }
        guard let zone, zone != .gmt else { return "\(name):\(value())" }
        return "\(name);TZID=\(zone.identifier):\(value())"
    }

    public func adding(_ seconds: TimeInterval) -> EventTime {
        let calendar = Self.calendar(zone)
        let days = Int((seconds / 86400).rounded(.towardZero))
        let day = calendar.date(byAdding: .day, value: days, to: date) ?? date
        var next = self
        next.date = calendar.date(byAdding: .second, value: Int(seconds) - days * 86400, to: day) ?? day
        return next
    }

    public func keepingClock(in zone: TimeZone?, allDay: Bool) -> EventTime {
        let old = value(), day = String(old.prefix(8))
        if allDay { return EventTime(day, zone: nil)! }
        return EventTime(day + (self.allDay ? "T090000" : String(old.dropFirst(8).prefix(7))), zone: zone) ?? self
    }

    func wallDistance(to other: EventTime) -> TimeInterval {
        let a = TimeInterval((zone ?? .current).secondsFromGMT(for: date))
        let b = TimeInterval((other.zone ?? .current).secondsFromGMT(for: other.date))
        return other.date.timeIntervalSince(date) + b - a
    }
}

struct Zones {
    private let custom: [String: TimeZone]

    init(_ root: Component) {
        custom = Dictionary(root.children.filter { $0.name == "VTIMEZONE" }.compactMap { block in
            guard let id = block.value("TZID"), Self.known(id) == nil else { return nil }
            return (id, Self.closest(block))
        }) { first, _ in first }
    }

    static func known(_ id: String) -> TimeZone? {
        let suffix = id.split(separator: "/").suffix(2).joined(separator: "/")
        return TimeZone(identifier: id) ?? TimeZone(identifier: suffix) ?? Invitation.windows[id].flatMap(TimeZone.init(identifier:))
    }

    private static func closest(_ block: Component) -> TimeZone {
        func offset(_ kind: String) -> Int? {
            block.children.last { $0.name == kind }?.value("TZOFFSETTO").flatMap { text in
                let digits = text.filter(\.isNumber)
                guard digits.count >= 4, let hours = Int(digits.prefix(2)), let minutes = Int(digits.dropFirst(2).prefix(2)) else { return nil }
                return (text.hasPrefix("-") ? -1 : 1) * (hours * 3600 + minutes * 60)
            }
        }
        let standard = offset("STANDARD") ?? offset("DAYLIGHT") ?? 0
        let summer = offset("DAYLIGHT") ?? standard
        let winterDay = Date(timeIntervalSince1970: 1_768_500_000), summerDay = Date(timeIntervalSince1970: 1_784_100_000)
        func fits(_ zone: TimeZone) -> Bool {
            let offsets = [zone.secondsFromGMT(for: winterDay), zone.secondsFromGMT(for: summerDay)]
            return offsets == [standard, summer] || offsets == [summer, standard]
        }
        let common = Invitation.windows.values.sorted().compactMap(TimeZone.init(identifier:))
        return ([.current] + common).first(where: fits) ?? TimeZone(secondsFromGMT: standard) ?? .current
    }

    func time(_ line: String) -> EventTime? { times(line).first }

    func times(_ line: String) -> [EventTime] {
        let id = Invitation.parameters(line).first { $0.name == "TZID" }?.value.replacingOccurrences(of: "\"", with: "")
        let zone = id.map { Self.known($0) ?? custom[$0] ?? .current }
        return Invitation.value(line).split(separator: ",").compactMap { EventTime(String($0.split(separator: "/")[0]), zone: zone) }
    }

    static func block(_ zone: TimeZone, from date: Date) -> Component {
        var block = Component("VTIMEZONE", ["TZID:" + zone.identifier])
        func offset(_ seconds: Int) -> String {
            String(format: "%@%02d%02d", seconds < 0 ? "-" : "+", abs(seconds) / 3600, abs(seconds) / 60 % 60)
        }
        func part(_ kind: String, _ start: String, from old: Int, to new: Int, rule: String?) {
            block.children.append(Component(kind, ["DTSTART:" + start, "TZOFFSETFROM:" + offset(old), "TZOFFSETTO:" + offset(new)]
                                            + (rule.map { ["RRULE:" + $0] } ?? [])))
        }
        let year = EventTime.calendar(zone).component(.year, from: date)
        var moment = EventTime.calendar(.gmt).date(from: DateComponents(year: year - 1, month: 12, day: 31))!
        for _ in 0..<2 {
            guard let next = zone.nextDaylightSavingTimeTransition(after: moment), next.timeIntervalSince(moment) < 366 * 86400 else { break }
            moment = next
            let old = zone.secondsFromGMT(for: next.addingTimeInterval(-60)), new = zone.secondsFromGMT(for: next)
            let local = EventTime.calendar(TimeZone(secondsFromGMT: old))
            let p = local.dateComponents([.month, .day, .weekday], from: next)
            let last = p.day! + 7 > local.range(of: .day, in: .month, for: next)!.count
            let rule = "FREQ=YEARLY;BYMONTH=\(p.month!);BYDAY=\(last ? -1 : (p.day! + 6) / 7)\(Repeat.days[p.weekday! - 1])"
            part(zone.isDaylightSavingTime(for: next) ? "DAYLIGHT" : "STANDARD", EventTime(next, zone: local.timeZone).value(), from: old, to: new, rule: rule)
        }
        if block.children.isEmpty {
            let offset = zone.secondsFromGMT(for: date)
            part("STANDARD", "19700101T000000", from: offset, to: offset, rule: nil)
        }
        return block
    }
}
