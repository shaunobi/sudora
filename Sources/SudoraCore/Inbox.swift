import Foundation

public struct Inbox: Sendable {
    public enum Navigation: String, Codable, Sendable {
        case triage, readThrough
    }

    public struct Output: Sendable {
        public var decisions: [Decision] = []
        public var edited: [MailMessage] = []
    }

    private struct Position: Equatable {
        var thread: Int
        var message: Int
    }

    private struct Edit {
        let id: UUID
        let focus: String
        let anchor: String?
        let before: [(id: String, flags: MailMessage.Flags)]
    }

    private var arrivalOrder: [Position] = []
    private var arrivalIndex: [String: Int] = [:]
    private var focus = Position(thread: 0, message: 0)
    private var anchor: Position?
    private var history: [Edit] = []
    private var route: Set<String> = []
    private var output = Output()
    private var landed = true
    public private(set) var threads: [MailThread] = []
    public private(set) var navigation: Navigation

    public var thread: MailThread { threads[focus.thread] }
    public var message: MailMessage { thread.messages[focus.message] }
    public var contextAnchorID: String? { anchor.map { item(at: $0).id } }
    public var canUndo: Bool { !history.isEmpty }
    public private(set) var newCount = 0
    public private(set) var unreadCount = 0
    public private(set) var taggedCount = 0
    public private(set) var queuedCount = 0

    public init?(threads: [MailThread], navigation: Navigation = .triage, atOldestUnread: Bool = true) {
        self.navigation = navigation
        guard load(threads) else { return nil }
        if atOldestUnread { start(navigation) }
    }

    private mutating func load(_ rows: [MailThread]) -> Bool {
        let rows = rows.filter { !$0.messages.isEmpty }
            .sorted { MailMessage.newer($0.messages[0], $1.messages[0]) }
        guard !rows.isEmpty else { return false }
        threads = rows
        arrivalOrder = rows.indices.flatMap { i in
            rows[i].messages.indices.map { Position(thread: i, message: $0) }
        }.sorted { a, b in
            MailMessage.newer(rows[b.thread].messages[b.message], rows[a.thread].messages[a.message])
        }
        arrivalIndex = Dictionary(arrivalOrder.enumerated().map { i, p in
            (rows[p.thread].messages[p.message].id, i)
        }, uniquingKeysWith: { first, _ in first })
        (newCount, unreadCount, taggedCount, queuedCount) = (0, 0, 0, 0)
        for message in rows.lazy.flatMap(\.messages) {
            count(message, 1)
            if Self.waiting(message) { route.insert(message.id) }
        }
        return true
    }

    private static func waiting(_ message: MailMessage) -> Bool { message.unread && !message.sent }

    private mutating func count(_ message: MailMessage, _ amount: Int) {
        if message.isNew { newCount += amount }
        if message.unread { unreadCount += amount }
        if message.tagged { taggedCount += amount }
        if message.queued { queuedCount += amount }
    }

    public mutating func refresh(_ rows: [MailThread]) -> Bool {
        let current = message.id
        let place = focus.thread
        let returning = contextAnchorID
        let untouched = landed && Self.waiting(message)
        guard load(rows) else { return false }
        history.removeAll { edit in edit.before.contains { arrivalIndex[$0.id] == nil } }
        anchor = nil
        if let index = arrivalIndex[current] {
            focus = arrivalOrder[index]
            if let returning, let index = arrivalIndex[returning], arrivalOrder[index].thread == focus.thread {
                anchor = arrivalOrder[index]
            }
            if untouched, !Self.waiting(message) { start(navigation) }
        } else {
            focus = entry(in: min(max(place - 1, 0), threads.count - 1))
            landed = true
        }
        return true
    }

    public mutating func start(_ navigation: Navigation) {
        self.navigation = navigation
        anchor = nil
        landed = true
        if let target = arrivalOrder.first(where: { Self.waiting(item(at: $0)) && threads[$0.thread].move == nil }) {
            focus = navigation == .triage ? target : entry(in: target.thread)
        }
    }

    public mutating func take() -> Output {
        defer { output = Output() }
        return output
    }

    public var changes: [QueuedChange] {
        threads.flatMap { thread in
            thread.messages.filter(\.queued).map {
                QueuedChange(folder: $0.folder, key: $0.id, subject: thread.subject, name: $0.name, address: $0.address,
                             unread: $0.unread == $0.unreadOnServer ? nil : $0.unread, move: $0.move)
            }
        }
    }

    public mutating func forgetHistory() { history.removeAll() }

    private mutating func setFlags(_ flags: MailMessage.Flags, at p: Position) {
        guard item(at: p).flags != flags else { return }
        count(item(at: p), -1)
        threads[p.thread].messages[p.message].flags = flags
        count(item(at: p), 1)
        output.edited.append(item(at: p))
    }

    private func item(at p: Position) -> MailMessage {
        threads[p.thread].messages[p.message]
    }

    public mutating func open() {
        guard message.unread || message.isNew else { return }
        let before = message.flags
        var after = before
        after.unread = false
        after.isNew = false
        setFlags(after, at: focus)
        log(.open, before: before, after: after)
    }

    private mutating func log(_ action: Decision.Action, id: UUID = UUID(), at time: Date = .now,
                              before: MailMessage.Flags, after: MailMessage.Flags, undoOf: UUID? = nil) {
        output.decisions.append(Decision(
            id: id, timestamp: time,
            context: .init(threadID: thread.id, messageID: message.id, threadMessageIDs: thread.messages.map(\.id),
                           navigation: navigation, anchorID: contextAnchorID, before: before),
            action: action, after: after, undoOf: undoOf))
    }

    @discardableResult
    private mutating func move(to next: Position, inContext: Bool = false) -> Bool {
        guard next != focus else { return false }
        if !inContext || next == anchor { anchor = nil }
        focus = next
        landed = false
        open()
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
        let first = navigation == .readThrough ? messages.count - 1 : (messages.lastIndex(where: Self.waiting) ?? 0)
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

    public enum Direction: Int, Sendable { case forward = -1, backward = 1 }

    private func neighbor(_ direction: Direction) -> Position? {
        if anchor == nil && navigation == .triage, let cursor = arrivalIndex[message.id] {
            let stride = direction == .forward ? 1 : -1
            var i = cursor + stride
            while arrivalOrder.indices.contains(i) {
                let position = arrivalOrder[i]
                if route.contains(item(at: position).id), threads[position.thread].move == nil { return position }
                i += stride
            }
        }
        let j = focus.message + direction.rawValue
        if thread.messages.indices.contains(j) {
            return Position(thread: focus.thread, message: j)
        }
        return anchor == nil ? neighborThread(direction) : nil
    }

    private func neighborThread(_ direction: Direction) -> Position? {
        var i = focus.thread + direction.rawValue
        while threads.indices.contains(i) {
            if threads[i].move == nil {
                return direction == .forward ? entry(in: i) : Position(thread: i, message: 0)
            }
            i += direction.rawValue
        }
        return nil
    }

    public func canStep(_ direction: Direction) -> Bool { neighbor(direction) != nil }

    public var nextIsUnread: Bool { neighbor(.forward).map { Self.waiting(item(at: $0)) } ?? false }

    @discardableResult
    public mutating func step(_ direction: Direction) -> Bool {
        guard let next = neighbor(direction) else { return false }
        if landed { open() }
        return move(to: next, inContext: anchor != nil)
    }

    public func canPage(_ direction: Direction) -> Bool {
        thread.messages.indices.contains(focus.message + direction.rawValue)
    }

    @discardableResult
    public mutating func page(_ direction: Direction) -> Bool {
        guard canPage(direction) else { return false }
        if landed { open() }
        return move(to: Position(thread: focus.thread, message: focus.message + direction.rawValue), inContext: anchor != nil)
    }

    public func canMove(_ kind: Move) -> Bool { thread.messages.contains(where: \.movable) }

    @discardableResult
    public mutating func decide(_ action: Decision.Action, id: UUID = UUID(), at time: Date = .now) -> Decision? {
        let before = message.flags
        switch action {
        case .open:
            open()
            return nil
        case .undo:
            guard let edit = history.popLast(), let index = arrivalIndex[edit.focus] else { return nil }
            focus = arrivalOrder[index]
            anchor = edit.anchor.flatMap { arrivalIndex[$0] }.map { arrivalOrder[$0] }
            let current = message.flags
            for (id, flags) in edit.before {
                if let index = arrivalIndex[id] { setFlags(flags, at: arrivalOrder[index]) }
            }
            log(.undo, id: id, at: time, before: current, after: message.flags, undoOf: edit.id)
            return output.decisions.last
        case .tag, .toggleRead:
            guard action == .tag || !message.sent else { return nil }
            if action == .toggleRead { landed = false }
            var after = before
            if action == .tag { after.tagged.toggle() } else {
                after.unread.toggle()
                after.isNew = false
            }
            remember(id, [focus])
            setFlags(after, at: focus)
        case .archive, .delete:
            let kind: Move = action == .archive ? .archive : .delete
            let targets = thread.messages.indices.filter { thread.messages[$0].movable }
                .map { Position(thread: focus.thread, message: $0) }
            guard !targets.isEmpty else { return nil }
            let next = thread.move == kind ? nil : kind
            remember(id, targets)
            for target in targets {
                var after = item(at: target).flags
                after.move = next
                setFlags(after, at: target)
            }
        }
        log(action, id: id, at: time, before: before, after: message.flags)
        let decision = output.decisions.last
        if thread.move != nil, action == .archive || action == .delete { leaveThread() }
        return decision
    }

    private mutating func remember(_ id: UUID, _ targets: [Position]) {
        history.append(Edit(id: id, focus: message.id, anchor: contextAnchorID,
                            before: targets.map { (item(at: $0).id, item(at: $0).flags) }))
    }

    private mutating func leaveThread() {
        anchor = nil
        if let next = neighbor(.forward), next.thread != focus.thread { move(to: next) }
        else if let next = neighborThread(.forward) ?? neighborThread(.backward) { move(to: next) }
    }
}
