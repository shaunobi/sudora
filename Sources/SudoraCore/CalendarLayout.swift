import Foundation

public enum CalendarLayout {
    public struct Slot: Equatable, Sendable {
        public let column: Int
        public let columns: Int
    }

    public static func columns(_ spans: [Range<Int>]) -> [Slot] {
        var result = Array(repeating: Slot(column: 0, columns: 1), count: spans.count)
        var group: [(index: Int, column: Int)] = [], ends: [Int] = []
        func close() {
            for item in group { result[item.index] = Slot(column: item.column, columns: ends.count) }
            (group, ends) = ([], [])
        }
        for i in spans.indices.sorted(by: { (spans[$0].lowerBound, -spans[$0].count, $0) < (spans[$1].lowerBound, -spans[$1].count, $1) }) {
            if ends.allSatisfy({ $0 <= spans[i].lowerBound }) { close() }
            let column = ends.firstIndex { $0 <= spans[i].lowerBound } ?? ends.count
            if column == ends.count { ends.append(0) }
            ends[column] = spans[i].upperBound
            group.append((i, column))
        }
        close()
        return result
    }

    public static func grid(around date: Date, calendar: Calendar = .current) -> [Date] {
        let month = calendar.dateInterval(of: .month, for: date)!.start
        let first = calendar.dateInterval(of: .weekOfYear, for: month)!.start
        return (0..<42).map { calendar.date(byAdding: .day, value: $0, to: first)! }
    }
}
