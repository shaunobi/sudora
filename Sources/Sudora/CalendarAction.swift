import AppKit
import SwiftUI

enum CalendarAction: CaseIterable {
    case next, previous, forward, back, today, goTo, day, week, month, agenda
    case new, edit, delete, accept, maybe, decline, link, write
    case save, undo, updates, search, calendars, refresh, cleanUp, ignoreCopies, commands, close

    enum Group: String, CaseIterable { case go = "Go", event = "Event", calendar = "Calendar" }

    private var spec: (group: Group, name: String, keys: [MailKey]) {
        switch self {
        case .next: (.go, "Next event", [MailKey("J"), MailKey("↓")])
        case .previous: (.go, "Previous event", [MailKey("K"), MailKey("↑")])
        case .forward: (.go, "Next day, week or month", [MailKey("→"), MailKey("]"), MailKey("Page Down")])
        case .back: (.go, "Previous day, week or month", [MailKey("←"), MailKey("["), MailKey("Page Up")])
        case .today: (.go, "Go to today", [MailKey("T")])
        case .goTo: (.go, "Go to date…", [MailKey("G")])
        case .day: (.go, "Show a day", [MailKey("1")])
        case .week: (.go, "Show a week", [MailKey("2")])
        case .month: (.go, "Show a month", [MailKey("3")])
        case .agenda: (.go, "Show a list", [MailKey("4")])
        case .new: (.event, "New event", [MailKey("C"), MailKey("N", command: true)])
        case .edit: (.event, "Edit event or apply update", [MailKey("↩"), MailKey("E")])
        case .delete: (.event, "Delete event", [MailKey("D"), MailKey("⌫")])
        case .accept: (.event, "Accept invitation", [MailKey("Y")])
        case .maybe: (.event, "Answer maybe", [MailKey("M")])
        case .decline: (.event, "Decline invitation", [MailKey("N")])
        case .link: (.event, "Open the event’s link", [MailKey("O")])
        case .write: (.event, "Write to everyone invited", [MailKey("R")])
        case .save: (.calendar, "Save changes and send invitations…", [MailKey("$")])
        case .undo: (.calendar, "Undo last change", [MailKey("Z", command: true)])
        case .updates: (.calendar, "Next invitation or update", [MailKey("U")])
        case .search: (.calendar, "Search events", [MailKey("/")])
        case .calendars: (.calendar, "Show or hide calendars…", [MailKey("L")])
        case .refresh: (.calendar, "Check for changes", [MailKey("R", command: true)])
        case .cleanUp: (.calendar, "Clean up duplicate copies…", [])
        case .ignoreCopies: (.event, "Ignore the event’s other copies", [])
        case .commands: (.calendar, "Find commands and shortcuts", [MailKey("K", command: true), MailKey("?")])
        case .close: (.calendar, "Close event or search", [MailKey("Esc")])
        }
    }

    var title: String { spec.name }
    var group: Group { spec.group }
    var shortcut: String { spec.keys.map(\.label).joined(separator: " or ") }
    var hint: String { spec.keys.isEmpty ? title : "\(title) (\(shortcut))" }
    var repeatable: Bool { [.next, .previous, .forward, .back].contains(self) }

    static func matching(_ event: NSEvent) -> CalendarAction? {
        let flags = event.modifierFlags.intersection([.command, .option, .control])
        let key: MailKey? = switch event.keyCode {
        case 123: flags.isEmpty ? MailKey("←") : nil
        case 124: flags.isEmpty ? MailKey("→") : nil
        default: MailKey(event: event)
        }
        return key.flatMap { key in allCases.first { $0.spec.keys.contains(key) } }
    }
}

struct CalendarKeys: NSViewRepresentable {
    let calendar: CalendarStore

    final class Listener: NSView {
        weak var calendar: CalendarStore?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in self?.consume(event) == true ? nil : event }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private func consume(_ event: NSEvent) -> Bool {
            guard let calendar, let window, window.isKeyWindow, window === event.window, window.attachedSheet == nil,
                  !calendar.isModal, calendar.editing == nil, NSApp.modalWindow == nil else { return false }
            if let editor = window.firstResponder as? NSTextView, editor.isEditable || editor.hasMarkedText() { return false }
            guard let action = CalendarAction.matching(event) else { return false }
            if action == .close, !calendar.canPerform(.close) { return !window.styleMask.contains(.fullScreen) }
            if !event.isARepeat || action.repeatable { calendar.perform(action) }
            return true
        }
    }

    func makeNSView(context: Context) -> Listener {
        let view = Listener()
        view.calendar = calendar
        return view
    }
    func updateNSView(_ view: Listener, context: Context) { view.calendar = calendar }
    static func dismantleNSView(_ view: Listener, coordinator: ()) { view.stop() }
}

@MainActor
struct CalendarActionItems: View {
    @ObservedObject var calendar: CalendarStore

    var body: some View {
        ForEach(CalendarAction.Group.allCases, id: \.self) { group in
            Menu(group.rawValue) {
                ForEach(CalendarAction.allCases.filter { $0.group == group }, id: \.self) { action in
                    Button(action.hint) { calendar.perform(action) }.disabled(!calendar.canPerform(action))
                }
            }
        }
    }
}
