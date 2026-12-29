public struct UnreadFilter: Sendable {
    private var kept: Set<String>

    public init(keeping kept: Set<String> = []) { self.kept = kept }

    public mutating func threads(_ all: [MailThread]) -> [MailThread] {
        let rows = all.filter { $0.messages.contains { $0.unread || $0.queued || $0.draft != nil || kept.contains($0.id) } }
        kept.formUnion(rows.lazy.flatMap(\.messages).map(\.id))
        return rows
    }
}
