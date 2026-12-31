import Foundation

public struct Inbox: Sendable {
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

    private var positions: [String: Position] = [:]
    private var focus = Position(thread: 0, message: 0)
    private var anchor: Position?
    private var history: [Edit] = []
    private var output = Output()
    private var held: (id: String, date: Date)?
    public private(set) var threads: [MailThread] = []
    public private(set) var heading = Direction.down

    public var threadIndex: Int { focus.thread }
    public var thread: MailThread { threads[focus.thread] }
    public var message: MailMessage { thread.messages[focus.message] }
    public var contextAnchorID: String? { anchor.map { item(at: $0).id } }
    public var canUndo: Bool { !history.isEmpty }
    public private(set) var unreadCount = 0
    public private(set) var queuedCount = 0

    public init?(threads: [MailThread]) {
        guard load(threads) else { return nil }
        focus = entry(in: 0)
        keepPlace()
    }

    private mutating func load(_ rows: [MailThread]) -> Bool {
        let rows = rows.filter { !$0.messages.isEmpty }
            .sorted(by: above)
        guard !rows.isEmpty else { return false }
        threads = rows
        positions = [:]
        (unreadCount, queuedCount) = (0, 0)
        for (i, thread) in rows.enumerated() {
            for (j, message) in thread.messages.enumerated() {
                positions[message.id] = positions[message.id] ?? Position(thread: i, message: j)
                count(message, 1)
            }
        }
        return true
    }

    private static func date(_ thread: MailThread) -> Date { thread.returned ?? thread.messages[0].date }

    private func above(_ a: MailThread, _ b: MailThread) -> Bool {
        let (x, y) = (held?.id == a.id ? held!.date : Self.date(a), held?.id == b.id ? held!.date : Self.date(b))
        return x == y ? MailMessage.newer(a.messages[0], b.messages[0]) : x > y
    }

    private mutating func keepPlace() {
        guard held?.id != thread.id else { return }
        let left = held.flatMap { old in threads.first { $0.id == old.id }.map { Self.date($0) != old.date } } ?? false
        held = (thread.id, Self.date(thread))
        guard left else { return }
        let (current, returning) = (message.id, contextAnchorID)
        _ = load(threads)
        focus = positions[current] ?? focus
        anchor = returning.flatMap { positions[$0] }
    }

    private static func waiting(_ message: MailMessage) -> Bool { message.unread && !message.sent }

    private mutating func count(_ message: MailMessage, _ amount: Int) {
        if message.unread { unreadCount += amount }
        if message.queued { queuedCount += amount }
    }

    public mutating func refresh(_ rows: [MailThread], startingOver: Bool = false, atTop: Bool = false) -> Bool {
        let current = message.id
        let place = thread
        let returning = contextAnchorID
        if atTop { held = nil }
        if let held, let same = rows.first(where: { $0.messages.contains { $0.id == current } }) { self.held = (same.id, held.date) }
        guard load(rows) else { return false }
        history.removeAll { edit in edit.before.contains { positions[$0.id] == nil } }
        anchor = nil
        if !atTop, let position = positions[current] {
            focus = position
            anchor = returning.flatMap { positions[$0] }.flatMap { $0.thread == focus.thread ? $0 : nil }
        } else if atTop || startingOver {
            heading = .down
            focus = entry(in: 0)
        } else {
            focus = entry(in: threads.lastIndex { above($0, place) } ?? 0)
        }
        keepPlace()
        return true
    }

    public mutating func take() -> Output {
        defer { output = Output() }
        return output
    }

    public var changes: [QueuedChange] {
        threads.flatMap { thread in
            thread.messages.filter { $0.queued && $0.draft == nil }.map {
                QueuedChange(folder: $0.folder, key: $0.id, subject: thread.subject, name: $0.name, address: $0.address,
                             unread: $0.unread == $0.unreadOnServer ? nil : $0.unread, move: $0.move)
            }
        }
    }

    public mutating func settleReturned() { threads[focus.thread].later = nil }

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

    private mutating func log(_ action: Decision.Action, id: UUID = UUID(), at time: Date = .now,
                              before: MailMessage.Flags, after: MailMessage.Flags, undoOf: UUID? = nil) {
        output.decisions.append(Decision(
            id: id, timestamp: time,
            context: .init(threadID: thread.id, messageID: message.id, threadMessageIDs: thread.messages.map(\.id),
                           anchorID: contextAnchorID, before: before),
            action: action, after: after, undoOf: undoOf))
    }

    @discardableResult
    private mutating func move(to next: Position, inContext: Bool = false) -> Bool {
        guard next != focus else { return false }
        if !inContext || next == anchor { anchor = nil }
        focus = next
        keepPlace()
        return true
    }

    @discardableResult
    public mutating func selectMessage(_ id: String) -> Bool {
        guard let position = positions[id] else { return false }
        return move(to: position)
    }

    @discardableResult
    public mutating func selectThread(_ id: String) -> Bool {
        guard let i = threads.firstIndex(where: { $0.id == id }) else { return false }
        return move(to: entry(in: i))
    }

    private func entry(in index: Int) -> Position {
        Position(thread: index, message: threads[index].messages.lastIndex(where: Self.waiting) ?? 0)
    }

    @discardableResult
    public mutating func moveMessage(_ delta: Int) -> Bool {
        let j = focus.message + delta
        guard delta != 0, thread.messages.indices.contains(j) else { return false }
        if anchor == nil { anchor = focus }
        return move(to: Position(thread: focus.thread, message: j), inContext: true)
    }

    @discardableResult
    public mutating func returnToAnchor() -> Bool {
        guard let anchor else { return false }
        return move(to: anchor)
    }

    public enum Direction: Int, Sendable {
        case up = -1, down = 1
        var opposite: Self { self == .up ? .down : .up }
    }

    private func neighbor(_ direction: Direction, where fits: (MailThread) -> Bool) -> Position? {
        var i = focus.thread + direction.rawValue
        while threads.indices.contains(i) {
            if fits(threads[i]) { return entry(in: i) }
            i += direction.rawValue
        }
        return nil
    }

    private func neighbor(_ direction: Direction, unread: Bool) -> Position? {
        neighbor(direction) { !unread || $0.messages.contains(where: Self.waiting) }
    }

    public func canStep(_ direction: Direction, unread: Bool = false) -> Bool { neighbor(direction, unread: unread) != nil }

    @discardableResult
    public mutating func step(_ direction: Direction, unread: Bool = false) -> Bool {
        guard let next = neighbor(direction, unread: unread) else { return false }
        heading = direction
        return move(to: next)
    }

    public mutating func moveToEnd(_ direction: Direction) {
        heading = direction.opposite
        move(to: entry(in: direction == .up ? 0 : threads.count - 1))
    }

    public var nextIsUnread: Bool { neighbor(heading, unread: false).map { Self.waiting(item(at: $0)) } ?? false }

    public func canPage(_ direction: Direction) -> Bool {
        thread.messages.indices.contains(focus.message + direction.rawValue)
    }

    @discardableResult
    public mutating func page(_ direction: Direction) -> Bool {
        guard canPage(direction) else { return false }
        return move(to: Position(thread: focus.thread, message: focus.message + direction.rawValue), inContext: anchor != nil)
    }

    public func canMove(_ kind: Move) -> Bool { thread.messages.contains { $0.movable && (kind != .spam || !$0.sent) } }

    @discardableResult
    public mutating func decide(_ action: Decision.Action, id: UUID = UUID(), at time: Date = .now) -> Decision? {
        let before = message.flags
        switch action {
        case .open:
            return nil
        case .push:
            log(.push, id: id, at: time, before: before, after: before)
            leaveThread()
            return output.decisions.last
        case .wait:
            log(.wait, id: id, at: time, before: before, after: before)
            return output.decisions.last
        case .undo:
            guard let edit = history.popLast(), let place = positions[edit.focus] else { return nil }
            focus = place
            anchor = edit.anchor.flatMap { positions[$0] }
            keepPlace()
            let current = message.flags
            for (id, flags) in edit.before {
                if let position = positions[id] { setFlags(flags, at: position) }
            }
            log(.undo, id: id, at: time, before: current, after: message.flags, undoOf: edit.id)
            return output.decisions.last
        case .toggleRead:
            guard !message.sent else { return nil }
            let decision = toggleRead(id, at: time)
            moveOn()
            return decision
        case .archive, .delete, .spam, .notSpam:
            let kind: Move = switch action {
            case .archive: .archive
            case .spam: .spam
            case .notSpam: .inbox
            default: .delete
            }
            guard canMove(kind) else { return nil }
            let targets = thread.messages.indices.filter { thread.messages[$0].movable }
                .map { Position(thread: focus.thread, message: $0) }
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
        if thread.move != nil, [.archive, .delete, .spam, .notSpam].contains(action) { leaveThread() }
        return decision
    }

    @discardableResult
    private mutating func toggleRead(_ id: UUID = UUID(), at time: Date = .now) -> Decision? {
        let before = message.flags
        var after = before
        after.unread.toggle()
        after.isNew = false
        remember(id, [focus])
        setFlags(after, at: focus)
        log(.toggleRead, id: id, at: time, before: before, after: after)
        return output.decisions.last
    }

    public mutating func moveOn() {
        let messages = thread.messages
        let unread = messages.indices.filter { $0 != focus.message && Self.waiting(messages[$0]) }
        if let next = unread.last(where: { $0 < focus.message }) ?? unread.first {
            move(to: Position(thread: focus.thread, message: next))
        } else if let next = neighbor(heading, where: { !$0.handled }) { move(to: next) }
    }

    public mutating func markRead(_ id: String) {
        guard let position = positions[id], Self.waiting(item(at: position)) else { return }
        let place = focus
        focus = position
        toggleRead()
        focus = place
    }

    private mutating func remember(_ id: UUID, _ targets: [Position]) {
        history.append(Edit(id: id, focus: message.id, anchor: contextAnchorID,
                            before: targets.map { (item(at: $0).id, item(at: $0).flags) }))
    }

    private mutating func leaveThread() {
        let open: (MailThread) -> Bool = { !$0.handled }
        if let next = neighbor(heading, where: open) ?? neighbor(heading.opposite, where: open) { move(to: next) } else { anchor = nil }
    }
}
