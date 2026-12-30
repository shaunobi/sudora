import SwiftUI
import SudoraCore
import WebKit

struct MailBody: View {
    let id: String
    let content: MessageContent
    let images: Bool
    let inline: [String: String]
    let ready: (CGFloat) -> Void
    let pictured: (CGImage) -> Void
    let mailto: (URL) -> Void
    @State private var height: CGFloat = 60

    var body: some View {
        if let html = content.html {
            DesignedMail(page: HTMLText.page(html, images: images, inline: inline), images: images, mailto: mailto, pictured: pictured) {
                height = $0
                ready($0)
            }
            .frame(height: height)
            .frame(maxWidth: .infinity)
            .id(id)
        } else {
            Text(Self.linked(content.text))
                .font(.system(size: 16))
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: 675, alignment: .leading)
                .onAppear { ready(0) }
                .onChange(of: id) { ready(0) }
                .environment(\.openURL, OpenURLAction { url in
                    if url.scheme == "mailto" { mailto(url); return .handled }
                    return ["http", "https"].contains(url.scheme) ? .systemAction : .discarded
                })
        }
    }

    private static func linked(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        guard text.utf8.count < 100_000, let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return result }
        for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let url = match.url, let range = Range(match.range, in: text),
                  let low = AttributedString.Index(range.lowerBound, within: result),
                  let high = AttributedString.Index(range.upperBound, within: result) else { continue }
            result[low..<high].link = url
            result[low..<high].foregroundColor = .deepTurquoise
        }
        return result
    }
}

struct DesignedMail: NSViewRepresentable {
    let page: String
    let images: Bool
    var controller: WritingController?
    var edited: ((String) -> Void)?
    let mailto: (URL) -> Void
    let pictured: (CGImage) -> Void
    let measured: (CGFloat) -> Void

    final class Page: WKWebView {
        weak var controller: WritingController?
        var resized: (() -> Void)?
        var editable: Bool { controller != nil }

        private func takes(_ drag: any NSDraggingInfo) -> Bool { editable && drag.draggingPasteboard.availableType(from: PastedPicture.dragged) != nil }

        override func draggingEntered(_ drag: any NSDraggingInfo) -> NSDragOperation { takes(drag) ? .copy : super.draggingEntered(drag) }
        override func draggingUpdated(_ drag: any NSDraggingInfo) -> NSDragOperation { takes(drag) ? .copy : super.draggingUpdated(drag) }
        override func prepareForDragOperation(_ drag: any NSDraggingInfo) -> Bool { takes(drag) || super.prepareForDragOperation(drag) }

        override func performDragOperation(_ drag: any NSDraggingInfo) -> Bool {
            guard takes(drag) else { return super.performDragOperation(drag) }
            return controller?.insert(from: drag.draggingPasteboard, inQuoteAt: convert(drag.draggingLocation, from: nil)) ?? false
        }

        func run(_ script: String) { evaluateJavaScript(script, in: nil, in: .defaultClient) }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if editable, window?.firstResponder === self, controller?.perform(event) == true { return true }
            return super.performKeyEquivalent(with: event)
        }

        override func scrollWheel(with event: NSEvent) { nextResponder?.scrollWheel(with: event) }
        override func setFrameSize(_ size: NSSize) {
            let changed = abs(size.width - frame.width) > 0.5
            super.setFrameSize(size)
            if changed { resized?() }
        }
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var parent: DesignedMail
        var loaded: String?
        private var finished = false
        private var drawing: Task<Void, Never>?
        init(_ parent: DesignedMail) { self.parent = parent }

        func load(_ view: WKWebView) {
            guard loaded != parent.page else { return }
            loaded = parent.page
            (view as? Page)?.controller = parent.controller
            finished = false
            let page = parent.page
            let rules = parent.images ? #"[{"trigger":{"url-filter":".*","resource-type":["document","style-sheet","script","font","raw","svg-document","media","popup"]},"action":{"type":"block"}},{"trigger":{"url-filter":"^about:"},"action":{"type":"ignore-previous-rules"}},{"trigger":{"url-filter":"^data:"},"action":{"type":"ignore-previous-rules"}}]"#
                : #"[{"trigger":{"url-filter":".*"},"action":{"type":"block"}},{"trigger":{"url-filter":"^about:"},"action":{"type":"ignore-previous-rules"}},{"trigger":{"url-filter":"^data:"},"action":{"type":"ignore-previous-rules"}}]"#
            WKContentRuleListStore.default().compileContentRuleList(forIdentifier: parent.images ? "Sudora.images" : "Sudora.none",
                                                                     encodedContentRuleList: rules) { [weak self, weak view] list, _ in
                guard let self, let view, let list, self.loaded == page else { return }
                view.configuration.userContentController.removeAllContentRuleLists()
                view.configuration.userContentController.add(list)
                view.loadHTMLString(page, baseURL: nil)
            }
        }

        func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url else { return .cancel }
            if action.navigationType == .linkActivated {
                if url.scheme == "mailto" { parent.mailto(url) }
                else if ["http", "https"].contains(url.scheme) { NSWorkspace.shared.open(url) }
                return .cancel
            }
            return action.navigationType == .other && url.scheme == "about" ? .allow : .cancel
        }

        func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
            finished = true
            measure(view)
            if parent.controller != nil { (view as? Page)?.run(Self.editing) }
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let view = message.webView as? Page, let body = message.body as? [String: Any] else { return }
            switch body["kind"] as? String {
            case "resized": measure(view)
            case "edited": if let html = body["html"] as? String { parent.edited?(html) }
            case "left": parent.controller?.leaveQuote()
            case "moved":
                guard view.window?.firstResponder === view else { return }
                let marks = Set((body["marks"] as? [String] ?? []).compactMap(WritingController.Mark.init))
                parent.controller?.show(marks, (body["list"] as? String).flatMap(Writing.List.init))
                if let y = body["y"] as? Double, let height = body["height"] as? Double {
                    view.scrollToVisible(NSRect(x: 0, y: y - 12, width: 1, height: height + 24))
                }
            default: break
            }
        }

        private static let editing = """
        (() => {
          const post = message => webkit.messageHandlers.editor.postMessage(message);
          const place = () => {
            const s = getSelection();
            if (!s.rangeCount) return null;
            const r = s.getRangeAt(0), box = r.getClientRects()[0];
            if (box) return box;
            const n = r.startContainer, e = n.nodeType == 1 ? n.childNodes[r.startOffset] || n : n;
            return (e.nodeType == 1 ? e : e.parentElement).getBoundingClientRect();
          };
          const html = () => {
            const copy = document.body.cloneNode(true);
            copy.querySelectorAll('img').forEach(i => {
              const s = i.getAttribute('src') || '', at = s.indexOf('#cid:');
              if (at > 0) i.setAttribute('src', s.slice(at + 1));
            });
            return copy.innerHTML;
          };
          let waiting = 0;
          window.pending = () => { if (!waiting) return null; clearTimeout(waiting); waiting = 0; return html(); };
          window.enter = () => { document.body.focus(); getSelection().setPosition(document.body, 0); getSelection().modify('move', 'backward', 'lineboundary'); };
          document.addEventListener('input', () => {
            post({kind: 'resized'});
            if (!waiting) waiting = setTimeout(() => post({kind: 'edited', html: pending()}), 200);
          });
          document.addEventListener('selectionchange', () => {
            const box = place(), on = c => document.queryCommandState(c);
            if (box) post({kind: 'moved', y: box.top, height: Math.min(box.height, 40),
              marks: [['bold', 'bold'], ['italic', 'italic'], ['underline', 'underline'], ['strike', 'strikeThrough']].filter(m => on(m[1])).map(m => m[0]),
              list: on('insertUnorderedList') ? 'bullet' : on('insertOrderedList') ? 'number' : ''});
          });
          document.addEventListener('keydown', e => {
            const s = getSelection();
            if (!['ArrowUp', 'ArrowLeft'].includes(e.key) || e.shiftKey || e.metaKey || e.altKey || e.ctrlKey || !s.isCollapsed) return;
            const top = place()?.top, node = s.anchorNode, offset = s.anchorOffset;
            setTimeout(() => {
              const now = getSelection();
              if (e.key == 'ArrowUp' ? Math.abs((place()?.top ?? top) - top) < 2 : now.anchorNode === node && now.anchorOffset === offset) post({kind: 'left'});
            });
          });
        })()
        """

        func measure(_ view: WKWebView) {
            guard finished else { return }
            let script = """
            (() => { const b = document.body; if (!b) return 0; b.style.zoom = 1;
            const w = document.documentElement.clientWidth, s = b.scrollWidth;
            if (s > w + 1 && w > 0) b.style.zoom = w / s;
            return Math.ceil(Math.max(b.getBoundingClientRect().bottom, b.scrollHeight * (s > w + 1 ? w / s : 1))); })()
            """
            Task {
                guard let value = try? await view.evaluateJavaScript(script) as? Double, value > 0 else { return }
                let height = min(max(CGFloat(value), 20), 60_000)
                parent.measured(height)
                draw(view, height)
            }
        }

        private func draw(_ view: WKWebView, _ height: CGFloat) {
            guard parent.controller == nil else { return }
            drawing?.cancel()
            drawing = Task {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, view.window != nil, view.bounds.width > 0 else { return }
                let picture = WKSnapshotConfiguration()
                picture.rect = CGRect(x: 0, y: 0, width: view.bounds.width, height: height)
                picture.snapshotWidth = NSNumber(value: Double(Minimap.content))
                guard let image = try? await view.takeSnapshot(configuration: picture), !Task.isCancelled,
                      let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
                parent.pictured(pixels)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Page {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.preferences.isFraudulentWebsiteWarningEnabled = false
        if controller != nil { configuration.userContentController.add(context.coordinator, contentWorld: .defaultClient, name: "editor") }
        let view = Page(frame: .zero, configuration: configuration)
        view.controller = controller
        controller?.page = view
        view.navigationDelegate = context.coordinator
        view.resized = { [weak view, weak coordinator = context.coordinator] in
            if let view, coordinator?.loaded != nil { coordinator?.measure(view) }
        }
        return view
    }

    func updateNSView(_ view: Page, context: Context) {
        context.coordinator.parent = self
        context.coordinator.load(view)
    }
}
