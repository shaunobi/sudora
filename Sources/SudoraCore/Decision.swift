import Foundation

public struct Decision: Codable, Equatable, Identifiable, Sendable {
    public enum Action: String, Codable, Sendable {
        case open, toggleRead, archive, delete, spam, notSpam, push, wait, undo
    }

    public struct Context: Codable, Equatable, Sendable {
        public let threadID: String
        public let messageID: String
        public let threadMessageIDs: [String]
        public let navigation: Inbox.Navigation
        public let anchorID: String?
        public let before: MailMessage.Flags
    }

    public let id: UUID
    public let timestamp: Date
    public let context: Context
    public let action: Action
    public let after: MailMessage.Flags
    public let undoOf: UUID?

    public static func actuals(in events: [Decision]) -> [Decision] {
        let retracted = Set(events.compactMap(\.undoOf))
        return events.filter { $0.action != .undo && $0.action != .open && !retracted.contains($0.id) }
    }
}
