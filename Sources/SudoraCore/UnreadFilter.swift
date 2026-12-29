public struct UnreadFilter: Sendable {
    private var kept: Set<String> = []

    public init() {}

    public mutating func threads(_ all: [MailThread]) -> [MailThread] {
        let rows = all.filter { $0.messages.contains { $0.unread || $0.queued || kept.contains($0.id) } }
        kept.formUnion(rows.lazy.flatMap(\.messages).map(\.id))
        return rows
    }
}
