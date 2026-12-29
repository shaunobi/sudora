import AppKit
import SwiftUI
import SudoraCore

@MainActor final class ReaderPlace: ObservableObject {
    @Published fileprivate(set) var id: String?
    fileprivate(set) var top: CGFloat = 0
    fileprivate(set) var bottom: CGFloat = 0
}

@MainActor final class ScrollHandle: NSObject, ObservableObject {
    enum Landing { case top, bottom, saved(CGFloat) }

    private weak var scrollView: NSScrollView?
    private weak var row: NSView?
    private var rowID: String?
    private var landing: (id: String, target: Landing)?
    private var refreshPending = false
    private var held: String?
    let place = ReaderPlace()

    @Published private(set) var moreAbove = false
    @Published private(set) var moreBelow = false

    private struct Geometry {
        let viewport: CGRect
        let message: CGRect
        var top: CGFloat { viewport.minY }
    }

    func attach(_ view: NSView, id: String?) {
        guard let scroll = view.enclosingScrollView else { return }
        if scroll !== scrollView || row !== view {
            let center = NotificationCenter.default
            center.removeObserver(self)
            scrollView = scroll
            row = view
            if id != nil {
                let clip = scroll.contentView
                clip.postsBoundsChangedNotifications = true
                view.postsFrameChangedNotifications = true
                center.addObserver(self, selector: #selector(changed(_:)),
                                   name: NSView.boundsDidChangeNotification, object: clip)
                center.addObserver(self, selector: #selector(changed(_:)),
                                   name: NSView.frameDidChangeNotification, object: view)
            }
        }
        rowID = id
        if id != nil { refreshSoon() }
    }

    @objc private func changed(_ notification: Notification) { refreshSoon() }

    private func refreshSoon() {
        guard !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshPending = false
            self.refresh()
        }
    }

    func reveal(_ id: String, at target: Landing) {
        landing = (id, target)
        refreshSoon()
    }

    func hold(_ id: String) { held = id }

    func release(_ id: String) {
        guard held == id else { return }
        held = nil
        refreshSoon()
    }

    private func geometry() -> Geometry? {
        guard let scrollView, let document = scrollView.documentView,
              let row, row.window != nil, row.enclosingScrollView === scrollView else { return nil }
        func normalized(_ frame: CGRect) -> CGRect {
            guard !document.isFlipped else { return frame }
            return CGRect(x: frame.minX, y: document.bounds.maxY - frame.maxY,
                          width: frame.width, height: frame.height)
        }
        let clip = scrollView.contentView
        let area = normalized(document.convert(clip.bounds, from: clip))
        let message = normalized(document.convert(row.bounds, from: row))
        guard area.height > 0, message.height > 0 else { return nil }
        return Geometry(viewport: area, message: message)
    }

    var offset: CGFloat { geometry()?.top ?? 0 }

    private func refresh() {
        scrollView?.layoutSubtreeIfNeeded()
        guard let g = geometry() else { return }
        if let request = landing {
            guard request.id == rowID else { return }
            if held == request.id {
                scroll(to: g.message.minY)
                return
            }
            landing = nil
            let lowerEdge = g.message.maxY - g.viewport.height
            switch request.target {
            case .saved(let position):
                scroll(to: position)
            case .top, .bottom:
                if g.message.height <= g.viewport.height {
                    scroll(to: min(g.message.minY, max(lowerEdge, g.top)))
                } else if case .bottom = request.target {
                    scroll(to: lowerEdge)
                } else {
                    scroll(to: g.message.minY)
                }
            }
        }
        guard let current = geometry() else { return }
        let above = destination(.forward, current) != nil
        let below = destination(.backward, current) != nil
        if moreAbove != above { moreAbove = above }
        if moreBelow != below { moreBelow = below }
        let top = min(1, max(0, (current.viewport.minY - current.message.minY) / current.message.height))
        let bottom = min(1, max(top, (current.viewport.maxY - current.message.minY) / current.message.height))
        if rowID != nil, place.id != rowID || place.top != top || place.bottom != bottom {
            (place.top, place.bottom) = (top, bottom)
            place.id = rowID
        }
    }

    func scroll(to y: CGFloat) {
        guard let scrollView, let document = scrollView.documentView, let g = geometry() else { return }
        let clip = scrollView.contentView
        var proposed = clip.bounds
        proposed.origin.y += (document.isFlipped ? 1 : -1) * (y - g.top)
        clip.scroll(to: clip.constrainBoundsRect(proposed).origin)
        scrollView.reflectScrolledClipView(clip)
    }

    func scroll(toFraction fraction: CGFloat) {
        guard let g = geometry() else { return }
        scroll(to: g.message.minY + fraction * g.message.height - g.viewport.height / 2)
    }

    func scroll(_ action: MailAction) {
        guard let g = geometry() else { return }
        let page = [.freePageDown, .freePageUp, .listPageDown, .listPageUp].contains(action)
        let up = [.up, .freePageUp, .listUp, .listPageUp].contains(action)
        let amount: CGFloat = page ? max(36, g.viewport.height - 46) : 36
        scroll(to: g.top + (up ? -amount : amount))
    }

    private func destination(_ direction: Inbox.Direction, _ g: Geometry) -> CGFloat? {
        SmartPager.destination(direction: direction, viewport: g.viewport, message: g.message)
    }

    func pageReachedBoundary(_ direction: Inbox.Direction, of id: String) -> Bool {
        guard id == rowID, landing == nil, let g = geometry() else { return false }
        guard let target = destination(direction, g) else { return true }
        scroll(to: target)
        return false
    }
}

struct ScrollProbe: NSViewRepresentable {
    let handle: ScrollHandle
    var messageID: String? = nil

    final class Probe: NSView {
        weak var handle: ScrollHandle?
        var messageID: String?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { handle?.attach(self, id: messageID) }
        }
        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            if superview != nil { handle?.attach(self, id: messageID) }
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.handle = handle
        view.messageID = messageID
        return view
    }

    func updateNSView(_ view: Probe, context: Context) {
        view.messageID = messageID
        handle.attach(view, id: messageID)
    }
}

private extension MailKey {
    init?(event: NSEvent) {
        let flags = event.modifierFlags
        guard !flags.contains(.control) else { return nil }
        let key: String
        switch event.keyCode {
        case 125: key = "↓"
        case 126: key = "↑"
        case 121: key = "Page Down"
        case 116: key = "Page Up"
        case 36, 76: key = "↩"
        case 51, 117: key = "⌫"
        case 115: key = "Home"
        case 119: key = "End"
        case 53: key = "Esc"
        case 49: key = "Space"
        default:
            if let symbol = event.characters, "?$!/[]".contains(symbol), symbol.count == 1, flags.intersection([.command, .option]).isEmpty {
                self.init(symbol)
                return
            }
            guard let letter = event.charactersIgnoringModifiers, letter.count == 1 else { return nil }
            key = letter.uppercased()
        }
        self.init(key, shift: flags.contains(.shift), option: flags.contains(.option),
                  command: flags.contains(.command))
    }
}

struct MailKeys: NSViewRepresentable {
    let mail: MailStore

    final class Listener: NSView {
        weak var mail: MailStore?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard self?.consume(event) == true else { return event }
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private func consume(_ event: NSEvent) -> Bool {
            guard let mail, let window, window.isKeyWindow, window === event.window,
                  window.attachedSheet == nil, !mail.isModal,
                  NSApp.modalWindow == nil else { return false }
            if let editor = window.firstResponder as? NSTextView,
               editor.isEditable || editor.hasMarkedText() { return false }
            if let input = window.firstResponder as? NSTextInputClient, input.hasMarkedText() { return false }
            guard let key = MailKey(event: event),
                  let action = MailAction.matching(key) else { return false }
            if key.key == "Space" && window.firstResponder is NSControl { return false }
            if [.returnToAnchor, .edit].contains(action) && !mail.canPerform(action) {
                return mail.editor == nil && !window.styleMask.contains(.fullScreen)
            }
            let late = ProcessInfo.processInfo.systemUptime - event.timestamp > 0.05
            if !event.isARepeat || action.repeatable && !late { mail.perform(action, repeating: event.isARepeat) }
            return true
        }
    }

    func makeNSView(context: Context) -> Listener {
        let view = Listener()
        view.mail = mail
        return view
    }
    func updateNSView(_ view: Listener, context: Context) { view.mail = mail }
    static func dismantleNSView(_ view: Listener, coordinator: ()) { view.stop() }
}
