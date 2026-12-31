import AppKit
import SudoraCore
import SwiftUI

@MainActor struct KeyPress {
    let key: String
    let typing: Bool
    let repeating: Bool
    let late: Bool
    let fullScreen: Bool

    init?(_ event: NSEvent, in window: NSWindow) {
        let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
        let named: [UInt16: String] = [123: "←", 124: "→", 125: "↓", 126: "↑", 121: "Page Down", 116: "Page Up", 115: "Home", 119: "End",
                                       36: "↩", 76: "↩", 51: "⌫", 117: "⌫", 53: "Esc", 48: "Tab", 49: "Space"]
        var name = "", shift = flags.contains(.shift)
        if let found = named[event.keyCode] { name = found }
        else if flags.isDisjoint(with: [.control, .option, .command]) {
            name = event.characters ?? ""
            if name.first?.isLetter == true { name = name.uppercased() } else { shift = false }
        } else { name = (event.characters(byApplyingModifiers: flags.intersection(.command)) ?? "").uppercased() }
        guard !name.isEmpty else { return nil }
        key = (flags.contains(.control) ? "⌃" : "") + (flags.contains(.option) ? "⌥" : "") + (shift ? "⇧" : "")
            + (flags.contains(.command) ? "⌘" : "") + name
        typing = (window.firstResponder as? NSTextView)?.isEditable == true || (window.firstResponder as? DesignedMail.Page)?.editable == true
        repeating = event.isARepeat
        late = ProcessInfo.processInfo.systemUptime - event.timestamp > 0.05
        fullScreen = window.styleMask.contains(.fullScreen)
    }
}

struct KeyListener: NSViewRepresentable {
    let press: @MainActor (KeyPress) -> Bool

    final class Listener: NSView {
        var press: (@MainActor (KeyPress) -> Bool)?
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
            guard let window, window.isKeyWindow, window === event.window, window.attachedSheet == nil, NSApp.modalWindow == nil,
                  (window.firstResponder as? NSTextInputClient)?.hasMarkedText() != true,
                  let found = KeyPress(event, in: window) else { return false }
            return press?(found) ?? false
        }
    }

    func makeNSView(context: Context) -> Listener { Listener() }
    func updateNSView(_ view: Listener, context: Context) { view.press = press }
    static func dismantleNSView(_ view: Listener, coordinator: ()) { view.stop() }
}

struct KeyHint: View {
    let key: String
    let text: String

    init(_ key: String, _ text: String) { (self.key, self.text) = (key, text) }

    init<A: KeyedAction>(_ actions: A..., text: String) {
        self.init(actions.map(\.key).joined(separator: " "), text)
    }

    var body: some View {
        HStack(spacing: 5) {
            Text(key).font(.system(.caption, design: .monospaced).weight(.medium))
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(Color.secondary.opacity(0.11), in: .rect(cornerRadius: 4))
            Text(text).foregroundStyle(.secondary)
        }
    }
}
