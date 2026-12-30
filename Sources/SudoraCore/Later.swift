import Foundation

public enum Later: Equatable, Sendable {
    case pushed(until: Date)
    case returned(Date)
    case waiting(until: Date)
    case unanswered(Date)

    public var isWait: Bool {
        switch self {
        case .waiting, .unanswered: true
        case .pushed, .returned: false
        }
    }

    public var date: Date {
        switch self {
        case .pushed(let date), .returned(let date), .waiting(let date), .unanswered(let date): date
        }
    }

    static func state(until: Date, newestThen: Date, newestReceived: Date, newest: Date, forReply: Bool = false, now: Date) -> Self? {
        if newestReceived > newestThen { return nil }
        if until > now { return forReply ? .waiting(until: until) : .pushed(until: until) }
        return newest > until ? nil : forReply ? .unanswered(until) : .returned(until)
    }

    public struct Suggestion: Sendable {
        public let name: String
        public let date: Date
    }

    public static let hour = 8

    public static func suggestions(from now: Date = .now, calendar: Calendar = .current) -> [Suggestion] {
        func morning(_ day: Date) -> Date { calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day }
        func next(_ weekday: Int) -> Date {
            calendar.nextDate(after: now, matching: DateComponents(hour: hour, weekday: weekday), matchingPolicy: .nextTime) ?? now
        }
        func after(_ unit: Calendar.Component, _ count: Int) -> Date { calendar.date(byAdding: unit, value: count, to: now) ?? now }
        return [Suggestion(name: "Later today", date: after(.hour, 3)), Suggestion(name: "Tomorrow", date: morning(after(.day, 1))),
                Suggestion(name: "This weekend", date: next(7)), Suggestion(name: "Next week", date: next(2)),
                Suggestion(name: "In a week", date: morning(after(.day, 7))), Suggestion(name: "In a month", date: morning(after(.month, 1)))]
            .filter { $0.name != "Later today" || calendar.isDate($0.date, inSameDayAs: now) }
    }

    public static func date(from text: String, now: Date = .now, calendar: Calendar = .current) -> Date? {
        var words = text.lowercased().trimmingCharacters(in: .whitespaces)
        if let match = words.wholeMatch(of: /(?:in )?(\d{1,4}) ?(m|mins?|minutes?|h|hrs?|hours?|d|days?|w|weeks?|months?)/), let count = Int(match.1) {
            let unit: Calendar.Component = switch match.2.first {
            case "h": .hour
            case "d": .day
            case "w": .weekOfYear
            default: match.2.hasPrefix("mo") ? .month : .minute
            }
            guard count > 0, let date = calendar.date(byAdding: unit, value: count, to: now) else { return nil }
            return [.hour, .minute].contains(unit) ? date : calendar.date(bySettingHour: hour, minute: 0, second: 0, of: date)
        }
        if let match = words.wholeMatch(of: /(\d{1,2}\/\d{1,2})( .+)?/) {
            words = "\(match.1)/\(calendar.component(.year, from: now))\(match.2 ?? "")"
        }
        for (short, long) in [("next week", "next monday"), ("weekend", "saturday"), ("mon", "monday"), ("tom", "tomorrow"), ("tmrw", "tomorrow")] {
            words = words.replacing(try! Regex("\\b\(short)\\b"), with: long)
        }
        let whole = NSRange(words.startIndex..., in: words)
        guard let match = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue).firstMatch(in: words, range: whole),
              match.range == whole, var date = match.date else { return nil }
        let timed = words.contains(/\d ?[ap]m?\b|\d:\d|noon|lunch|morning|afternoon|evening|night/)
        if !timed { date = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: date) ?? date }
        if date <= now, let later = calendar.date(byAdding: calendar.isDate(date, inSameDayAs: now) ? .day : .year, value: 1, to: date) { date = later }
        return date > now ? date : nil
    }
}
