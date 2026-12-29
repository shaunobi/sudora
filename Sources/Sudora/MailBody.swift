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

private struct DesignedMail: NSViewRepresentable {
    let page: String
    let images: Bool
    let mailto: (URL) -> Void
    let pictured: (CGImage) -> Void
    let measured: (CGFloat) -> Void

    final class Page: WKWebView {
        var resized: (() -> Void)?
        override func scrollWheel(with event: NSEvent) { nextResponder?.scrollWheel(with: event) }
        override func setFrameSize(_ size: NSSize) {
            let changed = abs(size.width - frame.width) > 0.5
            super.setFrameSize(size)
            if changed { resized?() }
        }
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        var parent: DesignedMail
        var loaded: String?
        private var finished = false
        private var drawing: Task<Void, Never>?
        init(_ parent: DesignedMail) { self.parent = parent }

        func load(_ view: WKWebView) {
            guard loaded != parent.page else { return }
            loaded = parent.page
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
        }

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
        let view = Page(frame: .zero, configuration: configuration)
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
