import Foundation

public struct Availability: Identifiable, Sendable {
    public struct Time: Hashable, Sendable {
        public let start: Date, end: Date, title: String
        public init(start: Date, end: Date, title: String) { (self.start, self.end, self.title) = (start, end, title) }
        public func overlaps(_ start: Date, _ end: Date) -> Bool { self.start < end && self.end > start }
    }

    public enum Source: Equatable, Sendable { case own, server, shared(String), unknown }

    public let address: Address
    public let source: Source
    public let times: [Time]
    public let days: [Time]
    public var id: String { source == .own ? "" : address.email.lowercased() }

    public func clashes(_ start: Date, _ end: Date) -> [Time] { times.filter { $0.overlaps(start, end) } }

    public static func nextTime(from start: Date, length: TimeInterval, for people: [Availability], within days: Int = 14, hours: Range<Int> = 9..<17,
                                calendar: Calendar = .current) -> Date? {
        let busy = people.flatMap(\.times), step: TimeInterval = 1800
        let last = calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: start))!
        var time = Date(timeIntervalSinceReferenceDate: (start.timeIntervalSinceReferenceDate / step).rounded(.up) * step)
        while time < last {
            let end = time.addingTimeInterval(length)
            if !calendar.isDateInWeekend(time), let opens = calendar.date(bySettingHour: hours.lowerBound, minute: 0, second: 0, of: time),
               let closes = calendar.date(bySettingHour: hours.upperBound, minute: 0, second: 0, of: time),
               time >= opens, end <= closes, !busy.contains(where: { $0.overlaps(time, end) }) { return time }
            time += step
        }
        return nil
    }
}

extension CalendarInfo {
    func belongs(to person: Address, near own: Address) -> Bool {
        guard shared, let owner = owner?.lowercased() else { return false }
        let email = person.email.lowercased()
        return owner == email || !owner.contains("@") && own.email.split(separator: "@").last.map { owner + "@" + $0.lowercased() } == email
    }
}
