import Foundation

public struct MailThread: Decodable, Identifiable, Sendable {
    public let id: String
    public let subject: String
    public fileprivate(set) var messages: [MailMessage]
}

public struct MailMessage: Decodable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let address: String
    public let date: Date
    public let body: String
    public let sent: Bool
    public let guess: AppGuess?

    public var isNew: Bool { flags.isNew }
    public var unread: Bool { flags.unread }
    public var tagged: Bool { flags.tagged }

    public struct Flags: Codable, Equatable, Sendable {
        public fileprivate(set) var isNew: Bool
        public fileprivate(set) var unread: Bool
        public fileprivate(set) var tagged = false
    }
    fileprivate var flags: Flags

    private enum CodingKeys: CodingKey {
        case id, name, address, date, body, isNew, unread, sent, headers, html
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        address = try values.decode(String.self, forKey: .address)
        date = try values.decode(Date.self, forKey: .date)
        body = try values.decode(String.self, forKey: .body)
        sent = try values.decode(Bool.self, forKey: .sent)
        let fresh = try values.decode(Bool.self, forKey: .isNew)
        let unread = try values.decode(Bool.self, forKey: .unread)
        flags = Flags(isNew: !sent && fresh, unread: !sent && unread)
        if sent {
            guess = nil
        } else {
            guess = try AppGuess.classify(
                headers: values.decode([String: String].self, forKey: .headers),
                html: values.decode(String.self, forKey: .html)
            )
        }
    }

    fileprivate static func newer(_ a: Self, _ b: Self) -> Bool {
        a.date == b.date ? a.id > b.id : a.date > b.date
    }
}

public struct Inbox: Sendable {
    public enum Navigation: String, Codable, Sendable {
        case triage, readThrough
    }

    public enum LoadError: Error {
        case fixtureMissing, emptyInbox, emptyThread, duplicateID
    }

    private struct Position: Equatable {
        var thread: Int
        var message: Int
    }

    private struct Edit {
        let id: UUID
        let position: Position
        let flags: MailMessage.Flags
        let anchor: Position?
    }

    static let source = "sample-v1"
    private let arrivalOrder: [Position]
    private let arrivalIndex: [String: Int]
    private var focus = Position(thread: 0, message: 0)
    private var anchor: Position?
    private var history: [Edit] = []
    public private(set) var threads: [MailThread]
    public private(set) var navigation: Navigation = .triage

    public var thread: MailThread { threads[focus.thread] }
    public var message: MailMessage { thread.messages[focus.message] }
    public var contextAnchorID: String? { anchor.map { item(at: $0).id } }
    public var canUndo: Bool { !history.isEmpty }
    public private(set) var newCount = 0
    public private(set) var unreadCount = 0
    public private(set) var taggedCount = 0

    public init(events: [Decision] = [], navigation: Navigation = .triage) throws {
        guard let url = Bundle.module.url(forResource: "inbox", withExtension: "json") else {
            throw LoadError.fixtureMissing
        }
        try self.init(data: Data(contentsOf: url), events: events, navigation: navigation)
    }

    public init(data: Data, events: [Decision] = [], navigation: Navigation = .triage) throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var rows = try decoder.decode([MailThread].self, from: data)
        guard !rows.isEmpty else { throw LoadError.emptyInbox }

        var threadIDs = Set<String>()
        var messageIDs = Set<String>()
        for i in rows.indices {
            guard !rows[i].messages.isEmpty else { throw LoadError.emptyThread }
            guard threadIDs.insert(rows[i].id).inserted else { throw LoadError.duplicateID }
            for message in rows[i].messages {
                guard messageIDs.insert(message.id).inserted else { throw LoadError.duplicateID }
                if message.isNew { newCount += 1 }
                if message.unread { unreadCount += 1 }
            }
            rows[i].messages.sort(by: MailMessage.newer)
        }
        rows.sort { MailMessage.newer($0.messages[0], $1.messages[0]) }
        threads = rows
        let positions = rows.indices.flatMap { i in
            rows[i].messages.indices.map { Position(thread: i, message: $0) }
        }
        arrivalOrder = positions.sorted { a, b in
            MailMessage.newer(rows[b.thread].messages[b.message], rows[a.thread].messages[a.message])
        }
        arrivalIndex = Dictionary(uniqueKeysWithValues: arrivalOrder.enumerated().map { i, p in
            (rows[p.thread].messages[p.message].id, i)
        })

        for event in events where event.source == Self.source {
            guard let index = arrivalIndex[event.context.messageID] else { continue }
            let target = arrivalOrder[index]
            guard threads[target.thread].id == event.context.threadID else { continue }
            setFlags(event.after, at: target)
        }
        start(navigation)
    }

    public mutating func start(_ navigation: Navigation) {
        self.navigation = navigation
        anchor = nil
        switch navigation {
        case .triage:
            focus = Position(thread: 0, message: 0)
            oldestNew()
        case .readThrough:
            focus = entry(in: threads.count - 1)
        }
    }

    private mutating func setFlags(_ flags: MailMessage.Flags, at position: Position) {
        let old = item(at: position).flags
        if old.isNew != flags.isNew { newCount += flags.isNew ? 1 : -1 }
        if old.unread != flags.unread { unreadCount += flags.unread ? 1 : -1 }
        if old.tagged != flags.tagged { taggedCount += flags.tagged ? 1 : -1 }
        threads[position.thread].messages[position.message].flags = flags
    }

    private func item(at p: Position) -> MailMessage {
        threads[p.thread].messages[p.message]
    }

    @discardableResult
    private mutating func move(to next: Position, inContext: Bool = false) -> Bool {
        guard next != focus else { return false }
        if !inContext || next == anchor { anchor = nil }
        focus = next
        return true
    }

    @discardableResult
    public mutating func selectMessage(_ id: String) -> Bool {
        guard let index = arrivalIndex[id] else { return false }
        return move(to: arrivalOrder[index])
    }

    @discardableResult
    public mutating func selectThread(_ id: String) -> Bool {
        guard let i = threads.firstIndex(where: { $0.id == id }) else { return false }
        return move(to: entry(in: i))
    }

    private func entry(in index: Int) -> Position {
        let messages = threads[index].messages
        let first = navigation == .readThrough ? messages.count - 1 : (messages.lastIndex(where: \.isNew) ?? 0)
        return Position(thread: index, message: first)
    }

    @discardableResult
    public mutating func moveThread(_ delta: Int) -> Bool {
        let i = focus.thread + delta
        guard delta != 0, threads.indices.contains(i) else { return false }
        return move(to: entry(in: i))
    }

    @discardableResult
    public mutating func moveMessage(_ delta: Int) -> Bool {
        let j = focus.message + delta
        guard delta != 0, thread.messages.indices.contains(j) else { return false }
        if anchor == nil { anchor = focus }
        return move(to: Position(thread: focus.thread, message: j), inContext: true)
    }

    @discardableResult
    public mutating func browseMessage(_ id: String) -> Bool {
        guard let j = thread.messages.firstIndex(where: { $0.id == id }) else { return false }
        return moveMessage(j - focus.message)
    }

    @discardableResult
    public mutating func returnToAnchor() -> Bool {
        guard let anchor else { return false }
        return move(to: anchor)
    }

    public enum Direction: Int { case forward = -1, backward = 1 }

    private func neighbor(_ direction: Direction) -> Position? {
        if anchor == nil && navigation == .triage {
            guard let cursor = arrivalIndex[message.id] else { return nil }
            let stride = direction == .forward ? 1 : -1
            var i = cursor + stride
            while arrivalOrder.indices.contains(i) {
                let position = arrivalOrder[i]
                if item(at: position).isNew { return position }
                i += stride
            }
            return nil
        }
        let j = focus.message + direction.rawValue
        if thread.messages.indices.contains(j) {
            return Position(thread: focus.thread, message: j)
        }
        guard anchor == nil else { return nil }
        let i = focus.thread + direction.rawValue
        guard threads.indices.contains(i) else { return nil }
        return direction == .forward ? entry(in: i) : Position(thread: i, message: 0)
    }

    public func canStep(_ direction: Direction) -> Bool {
        neighbor(direction) != nil
    }

    @discardableResult
    public mutating func step(_ direction: Direction) -> Bool {
        guard let next = neighbor(direction) else { return false }
        return move(to: next, inContext: anchor != nil)
    }

    @discardableResult
    public mutating func oldestNew() -> Bool {
        guard let target = arrivalOrder.first(where: { item(at: $0).isNew }) else { return false }
        return move(to: target)
    }

    @discardableResult
    public mutating func decide(_ action: Decision.Action, id: UUID = UUID(), at time: Date = .now) -> Decision? {
        var after = message.flags
        var undoOf: UUID?
        switch action {
        case .undo:
            guard let edit = history.popLast() else { return nil }
            focus = edit.position
            anchor = edit.anchor
            after = edit.flags
            undoOf = edit.id
        case .tag:
            after.tagged.toggle()
        case .readNext, .unreadNext, .toggleRead:
            guard !message.sent else { return nil }
            after.isNew = false
            after.unread = action == .toggleRead ? !message.unread : action == .unreadNext
        }

        let before = message.flags
        let changed = after != before
        let target = focus
        let origin = contextAnchorID
        if changed {
            if action != .undo {
                history.append(Edit(id: id, position: focus, flags: before, anchor: anchor))
            }
            setFlags(after, at: focus)
        }
        if action == .readNext || action == .unreadNext {
            if navigation == .readThrough || anchor != nil { step(.forward) }
            else { oldestNew() }
        }
        guard changed else { return nil }
        let row = threads[target.thread]
        let context = Decision.Context(threadID: row.id, messageID: row.messages[target.message].id,
                                       threadMessageIDs: row.messages.map(\.id), navigation: navigation,
                                       anchorID: origin, before: before)
        return Decision(id: id, timestamp: time, source: Self.source, context: context,
                        action: action, after: after, undoOf: undoOf)
    }
}
