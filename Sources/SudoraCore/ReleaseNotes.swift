import Foundation

public struct ReleaseNotes: Decodable, Equatable, Identifiable, Sendable {
    public struct Note: Decodable, Equatable, Identifiable, Sendable {
        public let title, text: String
        public var id: String { title }
    }

    let date: String
    public private(set) var notes: [Note]
    public var id: String { date }

    public static let all = try! JSONDecoder().decode([ReleaseNotes].self, from: Data(PackageResources.whats_new_json))

    var day: Date? { try? Date(date, strategy: .iso8601.year().month().day()) }
    public var name: String {
        day?.formatted(Date.FormatStyle(date: .long, time: .omitted, timeZone: .gmt)) ?? date
    }

    var keys: [String] { notes.map(key) }
    private func key(_ note: Note) -> String { date + " " + note.title }

    func without(_ read: Set<String>) -> ReleaseNotes? {
        var unread = self
        unread.notes.removeAll { read.contains(key($0)) }
        return unread.notes.isEmpty ? nil : unread
    }
}

extension MailDatabase {
    static let notesRead = "notesRead"

    public func unread(_ all: [ReleaseNotes]) throws -> [ReleaseNotes] {
        if let read: Set<String> = try value(Self.notesRead) { return all.compactMap { $0.without(read) } }
        let account: AccountSettings? = try value("account")
        let calendar: CalendarSettings? = try value("calendar")
        guard account == nil, calendar == nil else { return all }
        try markRead(all)
        return []
    }

    public func markRead(_ notes: [ReleaseNotes]) throws {
        let read: Set<String> = try value(Self.notesRead) ?? []
        try set(Self.notesRead, read.union(notes.flatMap(\.keys)))
    }
}
