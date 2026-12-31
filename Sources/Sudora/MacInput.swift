import AppKit
import SwiftUI
import SudoraCore

@MainActor final class ReaderPlace: ObservableObject {
    @Published fileprivate(set) var view: ClosedRange<CGFloat> = 0...0
    @Published fileprivate(set) var frames: [String: CGRect] = [:]
}

@MainActor final class ScrollHandle: NSObject, ObservableObject {
    enum Landing { case top, bottom, saved(CGFloat) }

    private weak var scrollView: NSScrollView?
    private weak var row: NSView?
    private var rowID: String?
    private var landing: (id: String, target: Landing, edge: CGFloat?)?
    private var glide: (start: CGFloat, end: CGFloat, began: CFTimeInterval, duration: CFTimeInterval)?
    private var ticker: CADisplayLink?
    private var refreshPending = false
    private var held: String?
    private var expected: CGFloat = 0
    private var steady: (id: String, y: CGFloat)?
    private var tries = 0
    let place = ReaderPlace()
    private(set) var heights: [String: CGFloat] = [:]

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
                for name in [NSScrollView.willStartLiveScrollNotification, NSScrollView.didLiveScrollNotification] {
                    center.addObserver(self, selector: #selector(takenOver(_:)), name: name, object: scroll)
                }
            }
        }
        rowID = id
        if id != nil { refreshSoon() }
    }

    @objc private func changed(_ notification: Notification) { refreshSoon() }

    @objc private func takenOver(_ notification: Notification) { stopGliding() }

    private func refreshSoon() {
        guard !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshPending = false
            self.refresh()
        }
    }

    func reveal(_ id: String, at target: Landing, beside neighbor: Inbox.Direction? = nil) {
        var edge: CGFloat?
        if let neighbor, let g = geometry() {
            edge = min(g.viewport.height, max(0, (neighbor == .down ? g.message.maxY : g.message.minY) - g.top))
        }
        stopGliding()
        landing = (id, target, edge)
        expected = 0
        refreshSoon()
    }

    func hold(_ id: String) { (held, expected) = (id, 0) }

    func measured(_ id: String, _ height: CGFloat) {
        heights[id] = height
        release(id, height: height)
    }

    func moved(_ id: String, _ frame: CGRect?) {
        place.frames[id] = frame
        tries = 0
        refreshSoon()
    }

    private func retry() {
        guard tries < 20 else { return }
        tries += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self] in self?.refreshSoon() }
    }

    private func isCurrent(_ g: Geometry) -> Bool { rowID.flatMap { place.frames[$0] }.map { abs($0.minY - g.message.minY) < 1 } == true }

    private func keepSteady() {
        guard landing == nil, let steady, let frame = place.frames[steady.id], let g = geometry(), isCurrent(g) else { return }
        let shift = frame.minY - steady.y
        guard abs(shift) > 0.5 else { return }
        if let glide { self.glide = (glide.start + shift, glide.end + shift, glide.began, glide.duration) }
        self.steady = (steady.id, frame.minY)
        move(to: g.top + shift)
    }

    var resting: CGFloat { glide?.end ?? offset }

    func release(_ id: String, height: CGFloat) {
        guard held == id else { return }
        (held, expected) = (nil, height)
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
        keepSteady()
        guard let g = geometry() else { return }
        if let request = landing {
            guard request.id == rowID else { return }
            let entersFromBelow = if case .bottom = request.target { true } else { false }
            if let edge = request.edge {
                scroll(to: (entersFromBelow ? g.message.maxY : g.message.minY) - edge)
            } else if held == request.id {
                scroll(to: g.message.minY)
            }
            if held == request.id || g.message.height < expected { return }
            expected = 0
            landing = nil
            steady = (request.id, g.message.minY)
            guard let g = geometry() else { return }
            let peek = request.edge == nil ? 0 : min(SmartPager.peek, g.viewport.height / 6)
            let lowerEdge = g.message.maxY - g.viewport.height
            let go = { (y: CGFloat) in request.edge == nil ? self.scroll(to: y) : self.glide(to: y) }
            switch request.target {
            case .saved(let position):
                scroll(to: position)
            case .top, .bottom:
                if g.message.height <= g.viewport.height {
                    go(min(g.message.minY, max(lowerEdge, g.top)))
                } else {
                    go(entersFromBelow ? lowerEdge + peek : g.message.minY - peek)
                }
            }
        }
        guard let current = geometry() else { return }
        let above = destination(.up, current) != nil
        let below = destination(.down, current) != nil
        if moreAbove != above { moreAbove = above }
        if moreBelow != below { moreBelow = below }
        guard rowID != nil else { return }
        let view = current.viewport.minY...current.viewport.maxY
        if place.view != view { place.view = view }
        guard isCurrent(current) else { return retry() }
        tries = 0
        let inView = place.frames.filter { $0.value.maxY > view.lowerBound + 1 }
        let top = inView.min { $0.value.minY < $1.value.minY }
        let first = view.contains(current.message.minY) ? rowID.map { ($0, current.message.minY) } : top.map { ($0.key, $0.value.minY) }
        steady = first.map { (id: $0.0, y: $0.1) }
    }

    // Klein and Bederson, "Benefits of Animated Scrolling" (2005): 300 ms suits reading.
    func glide(to y: CGFloat, over duration: CFTimeInterval = 0.3) {
        guard let scrollView, let document = scrollView.documentView, let g = geometry() else { return }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              scrollView.window?.occlusionState.contains(.visible) == true else { return scroll(to: y) }
        let end = min(max(0, document.bounds.height - g.viewport.height), max(0, y))
        guard abs(end - g.top) > 0.5 else { return stopGliding() }
        glide = (g.top, end, CACurrentMediaTime(), duration)
        guard ticker == nil else { return }
        ticker = scrollView.displayLink(target: self, selector: #selector(tick))
        ticker?.add(to: .main, forMode: .common)
    }

    @objc private func tick() {
        guard let glide else { return stopGliding() }
        let progress = min(1, max(0, (CACurrentMediaTime() - glide.began) / glide.duration))
        move(to: glide.start + (glide.end - glide.start) * (1 - pow(1 - progress, 3)))
        if progress == 1 { stopGliding() }
    }

    private func stopGliding() {
        glide = nil
        ticker?.invalidate()
        ticker = nil
    }

    func scroll(to y: CGFloat) {
        stopGliding()
        move(to: y)
    }

    private func move(to y: CGFloat) {
        guard let scrollView, let document = scrollView.documentView, let g = geometry() else { return }
        let clip = scrollView.contentView
        var proposed = clip.bounds
        proposed.origin.y += (document.isFlipped ? 1 : -1) * (y - g.top)
        clip.scroll(to: clip.constrainBoundsRect(proposed).origin)
        scrollView.reflectScrolledClipView(clip)
    }

    func center(on y: CGFloat) {
        guard let g = geometry() else { return }
        scroll(to: y - g.viewport.height / 2)
    }

    func page(_ direction: Inbox.Direction) {
        guard let g = geometry() else { return }
        glide(to: (glide?.end ?? g.top) + CGFloat(direction.rawValue) * SmartPager.amount(g.viewport.height))
    }

    private func destination(_ direction: Inbox.Direction, _ g: Geometry) -> CGFloat? {
        SmartPager.destination(direction: direction, viewport: g.viewport, message: g.message)
    }

    func pageReachedBoundary(_ direction: Inbox.Direction, of id: String) -> Bool {
        guard id == rowID, landing == nil, let g = geometry() else { return false }
        let settled = Geometry(viewport: g.viewport.offsetBy(dx: 0, dy: (glide?.end ?? g.top) - g.top), message: g.message)
        guard let target = destination(direction, settled) else { return true }
        glide(to: target)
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
