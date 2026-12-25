import SwiftUI
import SudoraCore

struct MailKey: Equatable {
    let key: String
    var shift = false
    var option = false
    var command = false

    init(_ key: String, shift: Bool = false, option: Bool = false, command: Bool = false) {
        self.key = key
        self.shift = shift
        self.option = option
        self.command = command
    }

    var label: String {
        (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "") + key
    }
}

enum MailAction: CaseIterable {
    case forward, backward, upThread, downThread, older, newer, returnToAnchor
    case pageDown, pageUp, down, up, freePageDown, freePageUp
    case listDown, listUp, listPageDown, listPageUp
    case readNext, unreadNext, toggleRead, tag, undo, sender
    case startReadThrough, startTriage, commands, reset

    enum Group: String, CaseIterable {
        case navigate = "Navigate"
        case reader = "Reader"
        case list = "Thread list"
        case message = "Message"
        case inbox = "Inbox"
    }

    private struct Spec {
        let group: Group
        let name: String
        let keys: [MailKey]
        init(_ group: Group, _ name: String, _ key: MailKey, _ aliases: MailKey...) {
            self.group = group
            self.name = name
            self.keys = [key] + aliases
        }
    }

    private var spec: Spec {
        switch self {
        case .forward: return Spec(.navigate, "Next message", MailKey("K"))
        case .backward: return Spec(.navigate, "Previous message", MailKey("J"))
        case .upThread: return Spec(.navigate, "Next thread up", MailKey("K", shift: true))
        case .downThread: return Spec(.navigate, "Previous thread down", MailKey("J", shift: true))
        case .older: return Spec(.navigate, "Older context in this thread", MailKey("["))
        case .newer: return Spec(.navigate, "Newer context in this thread", MailKey("]"))
        case .returnToAnchor: return Spec(.navigate, "Return to reading position", MailKey("Esc"))
        case .pageDown: return Spec(.reader, "Read forward by page or message", MailKey("Page Down"))
        case .pageUp: return Spec(.reader, "Read backward by page or message", MailKey("Page Up"))
        case .down: return Spec(.reader, "Scroll conversation down", MailKey("↓"))
        case .up: return Spec(.reader, "Scroll conversation up", MailKey("↑"))
        case .freePageDown: return Spec(.reader, "Page conversation down", MailKey("Page Down", option: true))
        case .freePageUp: return Spec(.reader, "Page conversation up", MailKey("Page Up", option: true))
        case .listDown: return Spec(.list, "Scroll thread list down", MailKey("↓", shift: true))
        case .listUp: return Spec(.list, "Scroll thread list up", MailKey("↑", shift: true))
        case .listPageDown: return Spec(.list, "Page thread list down", MailKey("Page Down", shift: true))
        case .listPageUp: return Spec(.list, "Page thread list up", MailKey("Page Up", shift: true))
        case .readNext: return Spec(.message, "Mark read and advance", MailKey("N"))
        case .unreadNext: return Spec(.message, "Leave unread and advance", MailKey("U"))
        case .toggleRead: return Spec(.message, "Toggle read status in place", MailKey("M"))
        case .tag: return Spec(.message, "Tag or untag message", MailKey("Space"), MailKey("T"))
        case .undo: return Spec(.message, "Undo last mail change", MailKey("Z", command: true))
        case .sender: return Spec(.message, "Inspect sending app guess", MailKey("I"))
        case .startReadThrough: return Spec(.inbox, "Read through from oldest thread", MailKey("R", option: true))
        case .startTriage: return Spec(.inbox, "Triage from oldest new message", MailKey("T", option: true))
        case .commands: return Spec(.inbox, "Find commands and shortcuts", MailKey("K", command: true), MailKey("?"))
        case .reset: return Spec(.inbox, "Reset sample inbox…", MailKey("0", shift: true, command: true))
        }
    }

    var title: String { spec.name }
    var group: Group { spec.group }
    var shortcut: String { spec.keys.map(\.label).joined(separator: " or ") }
    var hint: String { "\(title) (\(shortcut))" }

    static func matching(_ key: MailKey) -> MailAction? {
        allCases.first { $0.spec.keys.contains(key) }
    }

    var repeatable: Bool {
        switch self {
        case .down, .up, .freePageDown, .freePageUp, .listDown, .listUp, .listPageDown, .listPageUp:
            return true
        default: return false
        }
    }
}

enum MailPanel: Identifiable {
    case commands, evidence
    var id: Self { self }
}

@MainActor final class MailStore: ObservableObject {
    @Published private(set) var inbox: Inbox?
    @Published var panel: MailPanel?
    @Published var confirmReset = false
    @Published var problem: String?
    @Published private(set) var revealList = 0

    let list = ScrollHandle()
    let reader = ScrollHandle()
    private var anchor: (reader: CGFloat, list: CGFloat)?
    private var queuedCommand: MailAction?
    private let navigationKey = "Sudora.navigation"
    private let journal = DecisionJournal(directory: URL.applicationSupportDirectory.appendingPathComponent("Sudora"))
    private(set) var pending: Task<Void, Never>?

    init() {
        open()
    }

    func open(reset: Bool = false) {
        let navigation = UserDefaults.standard.string(forKey: navigationKey)
            .flatMap(Inbox.Navigation.init(rawValue:)) ?? .triage
        inbox = nil
        problem = nil
        anchor = nil
        pending = Task { [pending] in
            await pending?.value
            do {
                let initial = try await journal.open(navigation: navigation, reset: reset)
                problem = nil
                inbox = initial
                reader.reveal(initial.message.id, at: .top)
            } catch {
                problem = "Could not open the sample inbox. " + error.localizedDescription
            }
        }
    }

    private func record(_ decision: Decision) {
        pending = Task { [pending] in
            await pending?.value
            guard problem == nil else { return }
            do {
                try await journal.append(decision)
            } catch {
                problem = "Recent changes are in memory only. " + error.localizedDescription
            }
        }
    }

    func canPerform(_ action: MailAction) -> Bool {
        guard let inbox, panel == nil, !confirmReset else { return false }
        return Self.enabled(action, in: inbox)
    }

    static func enabled(_ action: MailAction, in inbox: Inbox) -> Bool {
        switch action {
        case .toggleRead, .readNext, .unreadNext: return !inbox.message.sent
        case .sender: return inbox.message.guess != nil
        case .forward: return inbox.canStep(.forward)
        case .backward: return inbox.canStep(.backward)
        case .downThread: return inbox.threads.last?.id != inbox.thread.id
        case .upThread: return inbox.threads.first?.id != inbox.thread.id
        case .older: return inbox.thread.messages.last?.id != inbox.message.id
        case .newer: return inbox.thread.messages.first?.id != inbox.message.id
        case .returnToAnchor: return inbox.contextAnchorID != nil
        case .undo: return inbox.canUndo
        default: return true
        }
    }

    func selectThread(_ id: String) {
        guard var value = inbox else { return }
        value.selectThread(id)
        update(value, reveal: true)
    }

    func selectMessage(_ id: String) {
        guard var value = inbox, value.browseMessage(id) else { return }
        update(value)
    }

    func choose(_ action: MailAction) {
        guard let inbox, Self.enabled(action, in: inbox) else { return }
        queuedCommand = action
        panel = nil
    }

    func didDismissPanel() {
        guard let action = queuedCommand else { return }
        queuedCommand = nil
        perform(action)
    }

    private func update(_ next: Inbox, backward: Bool = false, reveal: Bool = false) {
        let previous = inbox
        let previousAnchor = previous?.contextAnchorID
        if previousAnchor == nil, next.contextAnchorID != nil {
            anchor = (reader.offset, list.offset)
        }
        inbox = next
        if let point = anchor, previousAnchor == next.message.id, next.contextAnchorID == nil {
            reader.reveal(next.message.id, at: .saved(point.reader))
            list.scroll(to: point.list)
        } else if reveal || previous?.message.id != next.message.id {
            reader.reveal(next.message.id, at: backward ? .bottom : .top)
            if reveal || previous?.thread.id != next.thread.id { revealList += 1 }
        }
        if next.contextAnchorID == nil { anchor = nil }
    }

    func perform(_ action: MailAction) {
        guard canPerform(action), var value = inbox else { return }
        var decision: Decision?
        switch action {
        case .listDown, .listUp, .listPageDown, .listPageUp:
            list.scroll(action)
            return
        case .down, .up, .freePageDown, .freePageUp:
            reader.scroll(action)
            return
        case .pageDown, .pageUp:
            let direction: Inbox.Direction = action == .pageDown ? .forward : .backward
            guard reader.pageReachedBoundary(direction, of: value.message.id) else { return }
            guard value.step(direction) else { return }
        case .sender:
            panel = .evidence
            return
        case .commands:
            panel = .commands
            return
        case .reset:
            confirmReset = true
            return
        case .startReadThrough, .startTriage:
            value.start(action == .startReadThrough ? .readThrough : .triage)
            UserDefaults.standard.set(value.navigation.rawValue, forKey: navigationKey)
        case .forward: value.step(.forward)
        case .backward: value.step(.backward)
        case .downThread: value.moveThread(1)
        case .upThread: value.moveThread(-1)
        case .older: value.moveMessage(1)
        case .newer: value.moveMessage(-1)
        case .returnToAnchor: value.returnToAnchor()
        case .readNext: decision = value.decide(.readNext)
        case .unreadNext: decision = value.decide(.unreadNext)
        case .toggleRead: decision = value.decide(.toggleRead)
        case .tag: decision = value.decide(.tag)
        case .undo: decision = value.decide(.undo)
        }
        if let decision { record(decision) }
        update(value, backward: action == .backward || action == .pageUp,
               reveal: [.startReadThrough, .startTriage, .undo].contains(action))
    }
}
