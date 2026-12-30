import Foundation

public struct Repeat: Equatable, Hashable, Sendable {
    public enum Frequency: String, CaseIterable, Sendable { case daily = "DAILY", weekly = "WEEKLY", monthly = "MONTHLY", yearly = "YEARLY" }
    public enum End: Equatable, Hashable, Sendable { case never, on(Date), after(Int) }

    static let days = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"]

    var parts: [String: String]

    public init(_ frequency: Frequency, every interval: Int = 1, end: End = .never) {
        parts = ["FREQ": frequency.rawValue]
        if interval > 1 { parts["INTERVAL"] = String(interval) }
        self.end = end
    }

    init?(_ value: String) {
        parts = Dictionary(value.uppercased().split(separator: ";").compactMap { piece in
            let pair = piece.split(separator: "=", maxSplits: 1)
            return pair.count == 2 ? (String(pair[0]), String(pair[1]).trimmingCharacters(in: .whitespaces)) : nil
        }) { $1 }
        if parts["FREQ"] == nil { return nil }
    }

    var value: String {
        let order = ["FREQ", "INTERVAL", "UNTIL", "COUNT"]
        return (order.filter { parts[$0] != nil } + parts.keys.filter { !order.contains($0) }.sorted())
            .map { "\($0)=\(parts[$0]!)" }.joined(separator: ";")
    }

    public var frequency: Frequency? { parts["FREQ"].flatMap(Frequency.init) }
    public var interval: Int {
        get { max(1, parts["INTERVAL"].flatMap(Int.init) ?? 1) }
        set { parts["INTERVAL"] = newValue > 1 ? String(newValue) : nil }
    }
    public var end: End {
        get {
            if let count = parts["COUNT"].flatMap(Int.init) { return .after(count) }
            return parts["UNTIL"].flatMap { EventTime($0, zone: nil) }.map { .on($0.date) } ?? .never
        }
        set {
            (parts["COUNT"], parts["UNTIL"]) = (nil, nil)
            switch newValue {
            case .never: break
            case .on(let date): parts["UNTIL"] = EventTime(date, zone: .gmt).value()
            case .after(let count): parts["COUNT"] = String(count)
            }
        }
    }
    public var weekdays: Set<Int> {
        get { Set(list("BYDAY").compactMap { Self.days.firstIndex(of: $0).map { $0 + 1 } }) }
        set { parts["BYDAY"] = newValue.isEmpty ? nil : newValue.sorted().map { Self.days[$0 - 1] }.joined(separator: ",") }
    }

    public var isOrdinal: Bool { frequency == .monthly && parts["BYDAY"]?.contains(where: \.isNumber) == true }
    public var isSimple: Bool {
        let known: Set<String> = ["FREQ", "INTERVAL", "UNTIL", "COUNT", "WKST"]
        let rest = Set(parts.keys).subtracting(known)
        return frequency != nil && (rest.isEmpty || rest == ["BYDAY"] && (frequency == .weekly || isOrdinal && !parts["BYDAY"]!.contains(",")))
    }

    public static func monthly(onWeekdayOf start: EventTime) -> Repeat {
        let p = EventTime.calendar(start.zone).dateComponents([.day, .weekday], from: start.date)
        let nth = (p.day! - 1) / 7 + 1
        var rule = Repeat(.monthly)
        rule.parts["BYDAY"] = "\(nth == 5 ? -1 : nth)" + days[p.weekday! - 1]
        return rule
    }

    private func list(_ name: String) -> [String] { parts[name]?.split(separator: ",").map(String.init) ?? [] }
    private func numbers(_ name: String) -> [Int] { list(name).compactMap(Int.init) }

    // http://howardhinnant.github.io/date_algorithms.html
    private static func day(_ year: Int, _ month: Int, _ day: Int) -> Int {
        let y = month > 2 ? year : year - 1
        let era = (y >= 0 ? y : y - 399) / 400, yoe = y - era * 400
        return era * 146097 + yoe * 365 + yoe / 4 - yoe / 100 + (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1 - 719468
    }

    private static func civil(_ day: Int) -> (year: Int, month: Int, day: Int) {
        let z = day + 719468, era = (z >= 0 ? z : z - 146096) / 146097, doe = z - era * 146097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365, doy = doe - (365 * yoe + yoe / 4 - yoe / 100), mp = (5 * doy + 2) / 153
        let month = mp < 10 ? mp + 3 : mp - 9
        return (yoe + era * 400 + (month <= 2 ? 1 : 0), month, doy - (153 * mp + 2) / 5 + 1)
    }

    private static func weekday(_ day: Int) -> Int { ((day + 4) % 7 + 7) % 7 }
    private static func month(_ index: Int) -> Range<Int> {
        let first = { (i: Int) in day(i / 12, i % 12 + 1, 1) }
        return first(index)..<first(index + 1)
    }

    private func days(in period: Range<Int>, start: Int) -> [Int] {
        let months = Set(numbers("BYMONTH")), dates = Set(numbers("BYMONTHDAY")), yearDays = Set(numbers("BYYEARDAY")), weeks = Set(numbers("BYWEEKNO"))
        var weekdays = list("BYDAY").compactMap { item in Self.days.firstIndex(of: String(item.suffix(2))).map { (Int(item.dropLast(2)) ?? 0, $0) } }
        let first = Self.civil(start), frequency = parts["FREQ"]
        let open = weekdays.isEmpty && dates.isEmpty && yearDays.isEmpty
        if open, frequency == "WEEKLY" || !weeks.isEmpty { weekdays = [(0, Self.weekday(start))] }
        let onDate = open && weeks.isEmpty && ["MONTHLY", "YEARLY"].contains(frequency)
        let year = Self.civil(period.lowerBound).year, yearStart = Self.day(year, 1, 1), yearEnd = Self.day(year + 1, 1, 1)
        let monday = parts["WKST"].flatMap { Self.days.firstIndex(of: $0) } ?? 1
        func weekStart(_ year: Int) -> Int {
            let fourth = Self.day(year, 1, 4)
            return fourth - (Self.weekday(fourth) - monday + 7) % 7
        }
        let span = weeks.isEmpty ? period : weekStart(year)..<weekStart(year + 1)
        return span.filter { day in
            let c = Self.civil(day), month = Self.month(c.year * 12 + c.month - 1)
            if !months.isEmpty, !months.contains(c.month) { return false }
            if onDate { return c.day == first.day && (frequency == "MONTHLY" || !months.isEmpty || c.month == first.month) }
            if !dates.isEmpty, !dates.contains(c.day), !dates.contains(day - month.upperBound) { return false }
            if !yearDays.isEmpty, !yearDays.contains(day - yearStart + 1), !yearDays.contains(day - yearEnd) { return false }
            if !weeks.isEmpty, !weeks.contains((day - span.lowerBound) / 7 + 1), !weeks.contains((day - span.upperBound - 6) / 7) { return false }
            guard !weekdays.isEmpty else { return true }
            let around = frequency == "MONTHLY" || !months.isEmpty ? month : yearStart..<yearEnd
            return weekdays.contains { nth, weekday in
                weekday == Self.weekday(day) && (nth == 0 || (nth > 0 ? (day - around.lowerBound) / 7 + 1 == nth : (around.upperBound - 1 - day) / 7 + 1 == -nth))
            }
        }
    }

    func dates(from start: EventTime, in range: Range<Date>) -> [Date] {
        let calendar = EventTime.calendar(start.zone)
        func split(_ date: Date) -> (day: Int, second: Int) {
            let p = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
            return (Self.day(p.year!, p.month!, p.day!), p.hour! * 3600 + p.minute! * 60 + p.second!)
        }
        func date(_ day: Int, _ second: Int) -> Date? {
            let c = Self.civil(day)
            return calendar.date(from: DateComponents(year: c.year, month: c.month, day: c.day, hour: second / 3600, minute: second / 60 % 60, second: second % 60))
        }
        let first = split(start.date), head = range.contains(start.date) ? [start.date] : []
        var last = range.upperBound, left = Int.max
        switch end {
        case .never: break
        case .after(let count): left = count - 1
        case .on(let until): last = min(last, parts["UNTIL"]!.count == 8 ? EventTime(until, zone: nil).adding(86400).date : until.addingTimeInterval(1))
        }
        let finalDay = split(min(last, start.date.addingTimeInterval(200 * 366 * 86400))).day
        let from = split(max(range.lowerBound, start.date)).day - 1
        let hours = numbers("BYHOUR"), minutes = numbers("BYMINUTE"), positions = numbers("BYSETPOS")
        let times = (hours.isEmpty ? [first.second / 3600] : hours.sorted()).flatMap { hour in
            (minutes.isEmpty ? [first.second / 60 % 60] : minutes.sorted()).map { hour * 3600 + $0 * 60 + first.second % 60 }
        }
        let origin = Self.civil(first.day), monday = parts["WKST"].flatMap { Self.days.firstIndex(of: $0) } ?? 1
        let week = first.day - (Self.weekday(first.day) - monday + 7) % 7
        let period: (Int) -> Range<Int>, length: Int
        switch parts["FREQ"] {
        case "DAILY": (period, length) = ({ first.day + $0..<first.day + $0 + 1 }, 1)
        case "WEEKLY": (period, length) = ({ week + $0 * 7..<week + $0 * 7 + 7 }, 7)
        case "MONTHLY": (period, length) = ({ Self.month(origin.year * 12 + origin.month - 1 + $0) }, 31)
        case "YEARLY": (period, length) = ({ Self.day(origin.year + $0, 1, 1)..<Self.day(origin.year + $0 + 1, 1, 1) }, 366)
        case "HOURLY":
            let step = Double(interval) * 3600
            let skipped = left == .max ? max(1, ((range.lowerBound.timeIntervalSince(start.date)) / step).rounded(.down)) : 1
            return head + stride(from: start.date.addingTimeInterval(skipped * step), to: last, by: step).prefix(min(left, 5000)).filter(range.contains)
        default: return head
        }
        var found = head
        var i = left == .max ? max(0, (from - first.day) / length / interval * interval - interval) : 0
        while left > 0, found.count < 5000 {
            let span = period(i)
            guard span.lowerBound <= finalDay + 7 else { break }
            i += interval
            var set = days(in: span, start: first.day).flatMap { day in times.map { (day, $0) } }
            if !positions.isEmpty {
                set = Set(positions.map { $0 > 0 ? $0 - 1 : set.count + $0 }).filter(set.indices.contains).sorted().map { set[$0] }
            }
            for (day, second) in set where (day, second) > (first.day, first.second) && left > 0 {
                left -= 1
                guard day >= from, let date = date(day, second) else { continue }
                if date >= last { return found }
                if range.contains(date) { found.append(date) }
            }
        }
        return found
    }

    public func summary(from start: EventTime) -> String {
        guard let frequency else { return "Repeats" }
        let unit = switch frequency { case .daily: "day"; case .weekly: "week"; case .monthly: "month"; case .yearly: "year" }
        var text = interval == 1 ? "Every \(unit)" : "Every \(interval) \(unit)s"
        let symbols = Calendar.current.weekdaySymbols
        let days = list("BYDAY")
        if weekdays == Set(2...6), days.count == 5 { text = interval == 1 ? "Every weekday" : text + " on weekdays" }
        else if !days.isEmpty {
            text += " on " + days.compactMap { item in
                guard let day = Self.days.firstIndex(of: String(item.suffix(2))) else { return nil }
                let nth = Int(item.dropLast(2)) ?? 0
                let place = nth == 0 ? "" : nth == -1 ? "the last " : "the \(["first", "second", "third", "fourth", "fifth"][min(4, max(0, abs(nth) - 1))]) "
                return place + symbols[day]
            }.joined(separator: ", ")
        }
        switch end {
        case .never: break
        case .after(let count): text += ", \(count) times"
        case .on(let date): text += ", until " + date.formatted(date: .abbreviated, time: .omitted)
        }
        return text
    }
}
