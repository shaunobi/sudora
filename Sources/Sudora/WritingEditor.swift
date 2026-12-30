import AppKit
import SudoraCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor extension Writing {
    static let size: CGFloat = 16
    private static let indent: CGFloat = 36

    private static let markers: [List: [NSTextList]] = [
        .bullet: ["{disc}", "{circle}", "{square}"].map { NSTextList(markerFormat: .init(rawValue: $0), options: 0) },
        .number: (0..<3).map { _ in NSTextList(markerFormat: .init(rawValue: "{decimal}."), options: 0) }
    ]

    static func font(bold: Bool, italic: Bool) -> NSFont {
        let font = NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
        return italic ? NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(bold ? [.italic, .bold] : .italic), size: size) ?? font : font
    }

    static func style(_ lists: [List]) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 3
        style.textLists = lists.enumerated().map { markers[$1]![$0 % 3] }
        style.headIndent = indent * CGFloat(lists.count)
        return style
    }

    static func lists(_ style: Any?) -> [List] {
        (style as? NSParagraphStyle)?.textLists.map { $0.markerFormat.rawValue.contains("{decimal}") ? .number : .bullet } ?? []
    }

    static var plainAttributes: [NSAttributedString.Key: Any] {
        [.font: font(bold: false, italic: false), .foregroundColor: NSColor.textColor, .paragraphStyle: style([])]
    }

    var attributed: NSAttributedString {
        let result = NSMutableAttributedString()
        for (i, paragraph) in paragraphs.enumerated() {
            let style = Self.style(paragraph.lists)
            let start = result.length
            for run in paragraph.runs {
                if let picture = run.picture {
                    result.append(NSAttributedString(attachment: PictureAttachment(picture)))
                    continue
                }
                var attributes = Self.plainAttributes
                attributes[.font] = Self.font(bold: run.bold, italic: run.italic)
                if run.underline { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
                if run.strike { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                if let link = run.link.flatMap(URL.init) { attributes[.link] = link }
                result.append(NSAttributedString(string: run.text, attributes: attributes))
            }
            if i < paragraphs.count - 1 { result.append(NSAttributedString(string: "\n", attributes: Self.plainAttributes)) }
            result.addAttribute(.paragraphStyle, value: style, range: NSRange(location: start, length: result.length - start))
        }
        return result
    }

    init(_ string: NSAttributedString) {
        let text = string.string as NSString
        var result: [Paragraph] = []
        var place = 0
        repeat {
            var end = 0, contentsEnd = 0
            text.getParagraphStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: place, length: 0))
            let lists = end > place ? Self.lists(string.attribute(.paragraphStyle, at: place, effectiveRange: nil)) : []
            if !lists.isEmpty, let marker = text.substring(with: NSRange(location: place, length: contentsEnd - place)).firstMatch(of: /^\t[^\t]{1,8}\t/) {
                place += marker.0.utf16.count
            }
            var runs: [Run] = []
            string.enumerateAttributes(in: NSRange(location: place, length: contentsEnd - place)) { attributes, range, _ in
                if let picture = (attributes[.attachment] as? PictureAttachment)?.picture { runs.append(Run(picture)); return }
                var run = Run(text.substring(with: range).replacingOccurrences(of: "\u{FFFC}", with: ""))
                guard !run.text.isEmpty else { return }
                let traits = (attributes[.font] as? NSFont)?.fontDescriptor.symbolicTraits ?? []
                (run.bold, run.italic) = (traits.contains(.bold), traits.contains(.italic))
                run.underline = attributes[.link] == nil && (attributes[.underlineStyle] as? Int ?? 0) != 0
                run.strike = (attributes[.strikethroughStyle] as? Int ?? 0) != 0
                let link = (attributes[.link] as? URL)?.absoluteString ?? attributes[.link] as? String
                if let link, link.contains(/^(?i)(https?|mailto):/), !(Writing.same(link, run.text) && run.text.contains(/^(?i)https?:/)) { run.link = link }
                runs.append(run)
            }
            result.append(Paragraph(runs, lists: lists))
            if end == text.length, contentsEnd < end { result.append(Paragraph([])) }
            place = end
        } while place < text.length
        self.init(result)
    }
}

@MainActor
final class WritingController: ObservableObject {
    enum Mark: String { case bold, italic, underline, strike }

    fileprivate(set) weak var view: WritingText?
    weak var page: DesignedMail.Page?
    @Published private(set) var marks: Set<Mark> = []
    @Published private(set) var list: Writing.List?
    @Published var link: String?
    private var linksQuote = false
    var save: ((PastedPicture) -> Quote.Picture?)?
    var addToQuote: ((Quote.Picture) -> Void)?
    var attach: (([URL]) -> Void)?

    private var inQuote: Bool { page.map { $0.window?.firstResponder === $0 } ?? false }

    func show(_ marks: Set<Mark>, _ list: Writing.List?) {
        if self.marks != marks { self.marks = marks }
        if self.list != list { self.list = list }
    }

    func toggle(_ mark: Mark) {
        if inQuote { page?.run("document.execCommand('\(mark == .strike ? "strikeThrough" : mark.rawValue)')") } else { view?.toggle(mark) }
    }

    func toggle(_ list: Writing.List) {
        if inQuote { page?.run("document.execCommand('\(list == .bullet ? "insertUnorderedList" : "insertOrderedList")')") } else { view?.toggle(list) }
    }

    func insert(from board: NSPasteboard, inQuoteAt point: CGPoint? = nil) -> Bool {
        let found = PastedPicture.read(board)
        if !found.files.isEmpty { attach?(found.files) }
        for pasted in found.pictures {
            guard let picture = save?(pasted) else { continue }
            guard point != nil || inQuote, let page else { view?.insert(Writing([.init([.init(picture)])])); continue }
            addToQuote?(picture)
            page.window?.makeFirstResponder(page)
            Task {
                _ = try? await page.callAsyncJavaScript("""
                    const place = (x < 0 ? null : document.caretRangeFromPoint(x, y)) || getSelection().getRangeAt(0);
                    const image = Object.assign(document.createElement('img'), {src, width});
                    image.style.cssText = 'max-width:100%;height:auto';
                    place.deleteContents();
                    place.insertNode(image);
                    getSelection().setBaseAndExtent(image.parentNode, [...image.parentNode.childNodes].indexOf(image) + 1,
                                                    image.parentNode, [...image.parentNode.childNodes].indexOf(image) + 1);
                    document.dispatchEvent(new Event('input'));
                    """, arguments: ["x": point?.x ?? -1, "y": point?.y ?? 0, "width": pasted.width,
                                     "src": "data:\(pasted.type);base64,\(pasted.data.base64EncodedString())#cid:\(picture.id)"],
                    in: nil, contentWorld: .defaultClient)
            }
        }
        return !found.pictures.isEmpty || !found.files.isEmpty
    }

    func editLink() {
        linksQuote = inQuote
        link = linksQuote ? "" : view?.currentLink() ?? ""
    }

    func finishLink(_ typed: String?) {
        link = nil
        let url = typed.flatMap(Writing.link)
        if linksQuote, let page {
            page.window?.makeFirstResponder(page)
            guard typed != nil else { return }
            Task {
                _ = try? await page.callAsyncJavaScript("""
                    if (!url) document.execCommand('unlink');
                    else if (getSelection().isCollapsed) document.execCommand('insertHTML', false, Object.assign(document.createElement('a'), {href: url, textContent: url}).outerHTML);
                    else document.execCommand('createLink', false, url);
                    """, arguments: ["url": url ?? ""], in: nil, contentWorld: .defaultClient)
            }
        } else {
            if typed != nil { view?.setLink(url) }
            focus()
        }
    }

    func focus() { if let view { view.window?.makeFirstResponder(view) } }

    func enterQuote() -> Bool {
        guard let page, let window = page.window, window.makeFirstResponder(page) else { return false }
        page.run("enter()")
        return true
    }

    func leaveQuote() {
        guard let view else { return }
        focus()
        view.setSelectedRange(NSRange(location: view.textStorage!.length, length: 0))
        view.scrollRangeToVisible(view.selectedRange())
    }

    func unsavedQuote() async -> String? {
        guard let page else { return nil }
        return try? await page.callAsyncJavaScript("return window.pending ? pending() : null", in: nil, contentWorld: .defaultClient) as? String
    }

    func perform(_ event: NSEvent) -> Bool {
        guard let key = MailKey(event: event), key.command, !key.option else { return false }
        let undo = inQuote ? page?.undoManager : view?.undoManager
        switch (key.key, key.shift) {
        case ("B", false): toggle(.bold)
        case ("I", false): toggle(.italic)
        case ("U", false): toggle(.underline)
        case ("X", true): toggle(.strike)
        case ("7", true), ("&", true): toggle(.number)
        case ("8", true), ("*", true): toggle(.bullet)
        case ("K", false): editLink()
        case ("V", false):
            if inQuote { return insert(from: .general) }
            view?.paste(nil)
        case ("Z", false): undo?.undo()
        case ("Z", true): undo?.redo()
        default: return false
        }
        return true
    }
}

struct WritingEditor: NSViewRepresentable {
    @Binding var draft: Draft
    let controller: WritingController
    let focused: Bool
    let measured: (CGFloat) -> Void

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: WritingEditor
        let undo = UndoManager()
        init(_ parent: WritingEditor) {
            self.parent = parent
            super.init()
            for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
                NotificationCenter.default.addObserver(self, selector: #selector(undone), name: name, object: undo)
            }
        }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func textDidChange(_ notification: Notification) {
            if let view = notification.object as? WritingText { read(view) }
        }

        @objc private func undone() {
            if let view = parent.controller.view { read(view) }
        }

        private func read(_ view: WritingText) {
            guard !view.hasMarkedText() else { return }
            let writing = Writing(view.attributedString())
            var draft = parent.draft
            draft.rich = writing.isPlain ? nil : writing
            draft.body = writing.text
            parent.draft = draft
            view.measure()
            view.report()
        }

        func textViewDidChangeSelection(_ notification: Notification) { (notification.object as? WritingText)?.report() }

        func textView(_ view: NSTextView, clickedOnLink link: Any, at index: Int) -> Bool {
            view.setSelectedRange(NSRange(location: index, length: 0))
            return true
        }

        func textView(_ view: NSTextView, shouldChangeTypingAttributes old: [String: Any], toAttributes new: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
            var new = new
            new[.attachment] = nil
            guard new[.link] != nil else { return new }
            let place = view.selectedRange().location
            let storage = view.textStorage!
            if place < storage.length, storage.attribute(.link, at: place, effectiveRange: nil) != nil { return new }
            return new.filter { $0.key != .link }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> WritingText {
        let view = WritingText(usingTextLayoutManager: true)
        view.setUp()
        view.controller = controller
        controller.view = view
        view.textStorage?.setAttributedString((draft.rich ?? Writing(plain: draft.body)).attributed)
        view.typingAttributes = Writing.plainAttributes
        view.setSelectedRange(NSRange(Outgoing.endOfWriting(in: view.string)..<Outgoing.endOfWriting(in: view.string), in: view.string))
        view.claimsFocus = focused
        view.delegate = context.coordinator
        view.measured = measured
        return view
    }

    func updateNSView(_ view: WritingText, context: Context) {
        context.coordinator.parent = self
        view.measured = measured
    }
}

final class WritingText: NSTextView {
    weak var controller: WritingController?
    var measured: ((CGFloat) -> Void)?
    var claimsFocus = false
    private var responder: NSKeyValueObservation?
    private var height: CGFloat = 0
    private var following = false

    func setUp() {
        isRichText = true
        importsGraphics = false
        allowsUndo = true
        drawsBackground = false
        usesFontPanel = false
        usesInspectorBar = false
        isVerticallyResizable = false
        isAutomaticLinkDetectionEnabled = true
        isContinuousSpellCheckingEnabled = true
        textContainer?.widthTracksTextView = true
        textContainer?.lineFragmentPadding = 0
        insertionPointColor = NSColor(Color.deepTurquoise)
        linkTextAttributes = [.foregroundColor: NSColor(Color.deepTurquoise), .underlineStyle: NSUnderlineStyle.single.rawValue]
        setAccessibilityLabel("Message")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        responder = window?.observe(\.firstResponder) { [weak self] _, _ in
            DispatchQueue.main.async { self?.keepFocus() }
        }
        DispatchQueue.main.async { self.keepFocus() }
    }

    private func keepFocus() {
        guard claimsFocus, let window, window.attachedSheet == nil, !(window.firstResponder is NSTextView),
              (window.firstResponder as? DesignedMail.Page)?.editable != true else { return }
        if window.firstResponder !== window, let event = NSApp.currentEvent, [.leftMouseDown, .leftMouseUp].contains(event.type) { return }
        window.makeFirstResponder(self)
    }

    override func becomeFirstResponder() -> Bool {
        claimsFocus = true
        return super.becomeFirstResponder()
    }

    override func updateDragTypeRegistration() { registerForDraggedTypes(PastedPicture.dragged) }

    override func draggingEntered(_ drag: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(drag) }

    override func draggingUpdated(_ drag: any NSDraggingInfo) -> NSDragOperation {
        guard drag.draggingSource as? NSView !== self else { return [] }
        setSelectedRange(NSRange(location: characterIndexForInsertion(at: convert(drag.draggingLocation, from: nil)), length: 0))
        return .copy
    }

    override func prepareForDragOperation(_ drag: any NSDraggingInfo) -> Bool { true }

    override func performDragOperation(_ drag: any NSDraggingInfo) -> Bool {
        window?.makeFirstResponder(self)
        return controller?.insert(from: drag.draggingPasteboard) ?? false
    }

    override func concludeDragOperation(_ drag: (any NSDraggingInfo)?) {}

    func insert(_ writing: Writing) {
        breakUndoCoalescing()
        insertText(writing.attributed, replacementRange: selectedRange())
        typingAttributes[.attachment] = nil
        typingAttributes[.font] = typingAttributes[.font] ?? Writing.font(bold: false, italic: false)
    }

    private static let copied = NSPasteboard.PasteboardType("app.sudora.writing")

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [Self.copied] + super.writablePasteboardTypes }

    override func writeSelection(to board: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == Self.copied else { return super.writeSelection(to: board, type: type) }
        guard let data = try? JSONEncoder().encode(Writing(attributedString().attributedSubstring(from: selectedRange()))) else { return false }
        return board.setData(data, forType: type)
    }

    private func own(_ board: NSPasteboard) -> Writing? {
        guard let data = board.data(forType: Self.copied), var writing = try? JSONDecoder().decode(Writing.self, from: data),
              !writing.pictures.isEmpty else { return nil }
        for i in writing.paragraphs.indices {
            writing.paragraphs[i].runs = writing.paragraphs[i].runs.compactMap { run in
                guard let picture = run.picture else { return run }
                guard let type = UTType(mimeType: picture.file.type), let data = try? Data(contentsOf: picture.file.url),
                      let read = PastedPicture(data, type: type, name: picture.file.url.deletingPathExtension().lastPathComponent),
                      let saved = controller?.save?(read) else { return nil }
                return .init(saved)
            }
        }
        return writing
    }

    override func setFrameSize(_ size: NSSize) {
        let changed = abs(size.width - frame.width) > 0.5
        super.setFrameSize(size)
        if changed { measure() }
        if following {
            following = false
            scrollRangeToVisible(selectedRange())
        }
    }

    func measure() {
        guard frame.width > 0, let layout = textLayoutManager else { return }
        layout.ensureLayout(for: layout.documentRange)
        let needed = ceil(layout.usageBoundsForTextContainer.height) + 4
        guard abs(needed - height) > 0.5 else { return }
        following = height > 0
        height = needed
        DispatchQueue.main.async { self.measured?(needed) }
    }

    override func scrollRangeToVisible(_ range: NSRange) {
        guard let caret = line(at: range.upperBound) else { return }
        scrollToVisible(caret.insetBy(dx: 0, dy: -12))
    }

    private func line(at place: Int) -> NSRect? {
        guard let layout = textLayoutManager, let start = layout.location(layout.documentRange.location, offsetBy: place) else { return nil }
        layout.ensureLayout(for: layout.documentRange)
        var found: NSRect?
        layout.enumerateTextSegments(in: NSTextRange(location: start), type: .standard, options: .upstreamAffinity) { _, frame, _, _ in
            found = frame.offsetBy(dx: self.textContainerOrigin.x, dy: self.textContainerOrigin.y)
            return false
        }
        return found
    }

    private var paragraphs: NSRange { (string as NSString).paragraphRange(for: selectedRange()) }

    private func lists(at place: Int) -> [Writing.List] {
        place < textStorage!.length ? Writing.lists(textStorage!.attribute(.paragraphStyle, at: place, effectiveRange: nil))
            : Writing.lists(typingAttributes[.paragraphStyle])
    }

    func report() {
        let attributes = selectedRange().length == 0 ? typingAttributes : textStorage!.attributes(at: selectedRange().location, effectiveRange: nil)
        let traits = (attributes[.font] as? NSFont)?.fontDescriptor.symbolicTraits ?? []
        var marks: Set<WritingController.Mark> = []
        if traits.contains(.bold) { marks.insert(.bold) }
        if traits.contains(.italic) { marks.insert(.italic) }
        if attributes[.underlineStyle] as? Int ?? 0 != 0 { marks.insert(.underline) }
        if attributes[.strikethroughStyle] as? Int ?? 0 != 0 { marks.insert(.strike) }
        let list = lists(at: paragraphs.location).last
        DispatchQueue.main.async { [weak controller] in
            controller?.show(marks, list)
        }
    }

    private func change(_ range: NSRange, _ edit: (NSTextStorage) -> Void) {
        guard range.length > 0, shouldChangeText(in: range, replacementString: nil) else { return }
        textStorage!.beginEditing()
        edit(textStorage!)
        textStorage!.endEditing()
        didChangeText()
    }

    private static func set(_ mark: WritingController.Mark, _ on: Bool, in attributes: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
        var attributes = attributes
        let traits = (attributes[.font] as? NSFont)?.fontDescriptor.symbolicTraits ?? []
        switch mark {
        case .bold: attributes[.font] = Writing.font(bold: on, italic: traits.contains(.italic))
        case .italic: attributes[.font] = Writing.font(bold: traits.contains(.bold), italic: on)
        case .underline: attributes[.underlineStyle] = on ? NSUnderlineStyle.single.rawValue : nil
        case .strike: attributes[.strikethroughStyle] = on ? NSUnderlineStyle.single.rawValue : nil
        }
        return attributes
    }

    func toggle(_ mark: WritingController.Mark) {
        let on = !(controller?.marks.contains(mark) ?? false)
        breakUndoCoalescing()
        change(selectedRange()) { storage in
            storage.enumerateAttributes(in: selectedRange()) { attributes, range, _ in
                storage.setAttributes(Self.set(mark, on, in: attributes), range: range)
            }
        }
        typingAttributes = Self.set(mark, on, in: typingAttributes)
        report()
    }

    private func setLists(_ edit: ([Writing.List]) -> [Writing.List]) {
        let selection = selectedRange()
        breakUndoCoalescing()
        undoManager?.beginUndoGrouping()
        if NSMaxRange(paragraphs) == textStorage!.length, paragraphs.length == 0 || selection.location == textStorage!.length {
            let end = NSRange(location: textStorage!.length, length: 0)
            if shouldChangeText(in: end, replacementString: "\n") {
                textStorage!.append(NSAttributedString(string: "\n", attributes: typingAttributes))
                didChangeText()
            }
            setSelectedRange(selection)
        }
        change(paragraphs) { storage in
            let all = paragraphs
            var place = all.location
            while place < NSMaxRange(all) {
                let whole = (string as NSString).paragraphRange(for: NSRange(location: place, length: 0))
                storage.addAttribute(.paragraphStyle, value: Writing.style(edit(lists(at: place))), range: whole)
                place = NSMaxRange(whole)
            }
        }
        undoManager?.endUndoGrouping()
        setSelectedRange(selection)
        typingAttributes[.paragraphStyle] = Writing.style(lists(at: paragraphs.location))
        report()
    }

    func toggle(_ list: Writing.List) {
        let off = lists(at: paragraphs.location).last == list
        setLists { off ? [] : $0.isEmpty ? [list] : $0.dropLast() + [list] }
    }

    private var linkRange: NSRange? {
        let selection = selectedRange()
        guard selection.length == 0, textStorage!.length > 0 else { return nil }
        for place in [selection.location, selection.location - 1] where place >= 0 && place < textStorage!.length {
            var range = NSRange()
            if textStorage!.attribute(.link, at: place, longestEffectiveRange: &range, in: NSRange(location: 0, length: textStorage!.length)) != nil { return range }
        }
        return nil
    }

    func currentLink() -> String? {
        let place = linkRange?.location ?? selectedRange().location
        guard place < textStorage!.length else { return nil }
        let link = textStorage!.attribute(.link, at: place, effectiveRange: nil)
        return (link as? URL)?.absoluteString ?? link as? String
    }

    func setLink(_ link: String?) {
        let range = linkRange ?? selectedRange()
        breakUndoCoalescing()
        if range.length > 0 {
            change(range) { storage in
                if let url = link.flatMap(URL.init) { storage.addAttribute(.link, value: url, range: range) } else { storage.removeAttribute(.link, range: range) }
            }
            setSelectedRange(NSRange(location: NSMaxRange(range), length: 0))
        } else if let link, let url = URL(string: link) {
            var attributes = typingAttributes
            attributes[.link] = url
            insertText(NSAttributedString(string: link.replacing(/^mailto:/, with: ""), attributes: attributes), replacementRange: range)
        }
        typingAttributes[.link] = nil
    }

    override func insertText(_ text: Any, replacementRange: NSRange) {
        super.insertText(text, replacementRange: replacementRange)
        guard text as? String == " ", selectedRange().length == 0 else { return }
        let start = paragraphs.location
        let length = selectedRange().location - start
        guard length <= 3, lists(at: start).isEmpty else { return }
        let typed = NSRange(location: start, length: length)
        let list: Writing.List
        switch (string as NSString).substring(with: typed) {
        case "- ", "* ": list = .bullet
        case "1. ", "1) ": list = .number
        default: return
        }
        breakUndoCoalescing()
        super.insertText("", replacementRange: typed)
        toggle(list)
    }

    override func insertTab(_ sender: Any?) {
        let level = lists(at: paragraphs.location).count
        if level == 0 { super.insertTab(sender) } else if level < 6 { setLists { $0 + $0.suffix(1) } }
    }

    override func insertBacktab(_ sender: Any?) {
        if lists(at: paragraphs.location).isEmpty { window?.selectPreviousKeyView(self) } else { setLists { $0.dropLast() } }
    }

    override func deleteBackward(_ sender: Any?) {
        let selection = selectedRange()
        if selection.length == 0, selection.location == paragraphs.location, !lists(at: selection.location).isEmpty { setLists { $0.dropLast() } }
        else { super.deleteBackward(sender) }
    }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { super.readablePasteboardTypes + PastedPicture.dragged }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)), NSPasteboard.general.availableType(from: readablePasteboardTypes) != nil { return true }
        return super.validateUserInterfaceItem(item)
    }

    override func paste(_ sender: Any?) { paste(from: .general) }

    func paste(from board: NSPasteboard) {
        if let writing = own(board) { insert(writing); return }
        if controller?.insert(from: board) == true { return }
        var found: NSAttributedString?
        if let data = board.data(forType: .rtf) { found = NSAttributedString(rtf: data, documentAttributes: nil) }
        else if let html = board.string(forType: .html) {
            let safe = html.replacing(/(?is)<(style|script|head)\b.*?<\/\1\s*>/, with: "")
                .replacing(/(?i)<\/?(img|picture|link|meta|base|iframe|object|embed|video|audio|source|input|svg)\b[^>]*>/, with: "")
                .replacing(/(?i)url\s*\([^)]*\)/, with: "none")
            found = NSAttributedString(html: Data(safe.utf8), options: [.characterEncoding: String.Encoding.utf8.rawValue], documentAttributes: nil)
        }
        breakUndoCoalescing()
        if let writing = found.map(Writing.init), !writing.isPlain {
            insertText(writing.attributed, replacementRange: selectedRange())
        } else if let text = board.string(forType: .string) ?? found?.string {
            insertText(text, replacementRange: selectedRange())
        }
    }

    override func moveDown(_ sender: Any?) {
        let before = selectedRange()
        super.moveDown(sender)
        let after = selectedRange()
        if before.length == 0, before == after || after.location == textStorage!.length && line(at: before.location)?.minY == line(at: after.location)?.minY { _ = controller?.enterQuote() }
    }

    override func moveRight(_ sender: Any?) {
        if selectedRange() == NSRange(location: textStorage!.length, length: 0), controller?.enterQuote() == true { return }
        super.moveRight(sender)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, controller?.perform(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}
