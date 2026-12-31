import Foundation

public struct Writing: Codable, Hashable, Sendable {
    public enum List: String, Codable, Sendable { case bullet, number }

    public struct Run: Codable, Hashable, Sendable {
        public var text: String
        public var bold = false
        public var italic = false
        public var underline = false
        public var strike = false
        public var link: String?
        public var picture: Quote.Picture?
        public init(_ text: String) { self.text = text }
        public init(_ picture: Quote.Picture) { (text, self.picture) = ("[\(picture.file.name)]", picture) }

        var isPlain: Bool { !(bold || italic || underline || strike) && link == nil && picture == nil }
    }

    public struct Paragraph: Codable, Hashable, Sendable {
        public var runs: [Run]
        public var lists: [List]
        public init(_ runs: [Run], lists: [List] = []) {
            self.runs = runs
            self.lists = lists
        }
    }

    public var paragraphs: [Paragraph]
    public init(_ paragraphs: [Paragraph]) { self.paragraphs = paragraphs }

    public init(plain: String) {
        paragraphs = plain.split(separator: "\n", omittingEmptySubsequences: false).map { Paragraph($0.isEmpty ? [] : [Run(String($0))]) }
    }

    public var isPlain: Bool { paragraphs.allSatisfy { $0.lists.isEmpty && $0.runs.allSatisfy(\.isPlain) } }

    public var pictures: [Quote.Picture] { paragraphs.flatMap(\.runs).compactMap(\.picture) }

    public var text: String {
        var counts: [Int] = []
        var open: [List] = []
        return paragraphs.map { paragraph in
            let line = paragraph.runs.map { run in
                let text = run.text.replacingOccurrences(of: "\u{2028}", with: "\n")
                guard let link = run.link, !Self.same(link, run.text) else { return text }
                return "\(text) <\(link)>"
            }.joined()
            let depth = paragraph.lists.count
            let shared = zip(open, paragraph.lists).prefix { $0 == $1 }.count
            counts = counts.prefix(shared) + Array(repeating: 0, count: depth - shared)
            open = paragraph.lists
            guard let list = paragraph.lists.last else { return line }
            counts[depth - 1] += 1
            return String(repeating: "   ", count: depth - 1) + (list == .bullet ? "• " : "\(counts[depth - 1]). ") + line
        }.joined(separator: "\n")
    }

    public static func same(_ link: String, _ text: String) -> Bool {
        func bare(_ value: String) -> String {
            var value = value.lowercased().trimmingCharacters(in: .whitespaces)
            for start in ["https://", "http://", "mailto:"] where value.hasPrefix(start) { value.removeFirst(start.count) }
            return value.hasSuffix("/") ? String(value.dropLast()) : value
        }
        return bare(link) == bare(text)
    }

    public static func link(_ typed: String) -> String? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        if text.contains(/^(?i)(https?:\/\/|mailto:)./) { return text }
        if Address(email: text).isValid { return "mailto:" + text }
        return text.contains(/^[^\/:@]+\.[^\/:@]{2,}(:\d+)?([\/?#].*)?$/) ? "https://" + text : nil
    }

    var html: String {
        var result = ""
        var open: [List] = []
        func close(to depth: Int) {
            while open.count > depth { result += open.removeLast() == .bullet ? "</li></ul>" : "</li></ol>" }
        }
        var shown = paragraphs[...]
        while let last = shown.last, last.runs.allSatisfy({ $0.text.allSatisfy(\.isWhitespace) }) { shown.removeLast() }
        for paragraph in shown {
            let content = paragraph.runs.map(Self.html).joined()
            guard !paragraph.lists.isEmpty else {
                close(to: 0)
                result += "<div>\(content.isEmpty ? "<br>" : content)</div>\n"
                continue
            }
            let shared = zip(open, paragraph.lists).prefix { $0 == $1 }.count
            close(to: shared)
            if shared == paragraph.lists.count { result += "</li>\n<li>" }
            for list in paragraph.lists[shared...] {
                result += list == .bullet ? "<ul><li>" : "<ol><li>"
                open.append(list)
            }
            result += content
        }
        close(to: 0)
        return result
    }

    private static func html(_ run: Run) -> String {
        if let picture = run.picture {
            let width = picture.width.map { " width=\"\($0)\"" } ?? ""
            return "<img src=\"cid:\(picture.id)\" alt=\"\(HTMLText.escape(picture.file.name))\"\(width) style=\"max-width:100%;height:auto\">"
        }
        var text = HTMLText.escape(run.text)
        if let link = run.link { text = "<a href=\"\(HTMLText.escape(link))\">\(text)</a>" } else { text = HTMLText.linked(text) }
        text = text.replacingOccurrences(of: "\u{2028}", with: "<br>").replacingOccurrences(of: "  ", with: " &nbsp;")
        for (on, tag) in [(run.strike, "s"), (run.underline, "u"), (run.italic, "i"), (run.bold, "b")] where on { text = "<\(tag)>\(text)</\(tag)>" }
        return text
    }
}

public struct Quote: Codable, Hashable, Sendable {
    public struct Picture: Codable, Hashable, Sendable {
        public let id: String
        public let file: Draft.File
        public var width: Int?
        public init(id: String, file: Draft.File, width: Int? = nil) {
            self.id = id
            self.file = file
            self.width = width
        }
    }

    public var intro: String
    public var text: String
    public var html: String?
    public var forwarded = false
    public var pictures: [Picture] = []
    public var edited: Bool?

    public var original: String { html.map(HTMLText.fragment) ?? Outgoing.html(text) }

    public mutating func edit(_ page: String) {
        html = page.replacing(/data:[^"'#)\s]*#cid:/, with: "cid:")
        text = HTMLText.plain(html!)
        edited = true
    }

    var plain: String {
        if forwarded { return intro + "\n\n" + text }
        return intro + "\n" + text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.hasPrefix(">") ? ">" + $0 : "> " + $0 }.joined(separator: "\n")
    }

    var page: String {
        let head = "<br><div style=\"\(Draft.font)\">" + HTMLText.escape(intro).replacingOccurrences(of: "\n", with: "<br>\n") + "</div>"
        return head + (forwarded ? "<br><div>\(original)</div>" : "<blockquote type=\"cite\" style=\"\(Outgoing.quoted)\">\(original)</blockquote>")
    }
}

extension Draft {
    static let font = "font-family:-apple-system,'Segoe UI',Helvetica,Arial,sans-serif"

    public var pictures: [Quote.Picture] {
        (rich?.pictures ?? []) + (quote?.pictures ?? []).filter { quote?.edited != true || quote?.html?.contains("cid:" + $0.id) == true }
    }

    var text: String {
        [body, signature?.text(aboveQuote: quote != nil), quote?.plain].compactMap(\.self).joined(separator: "\n\n")
    }

    public mutating func restoreQuote(of message: MailMessage, content: MessageContent) {
        guard quote == nil, rich == nil else { return }
        for original in [Outgoing.Kind.reply, .forward].compactMap({ Outgoing.draft($0, to: message, content: content, own: "").quote }) {
            let end = "\n\n" + original.plain
            guard body.hasSuffix(end) else { continue }
            body.removeLast(end.count)
            quote = original
        }
    }

    var html: String {
        "<div style=\"\(Self.font)\">" + (rich?.html ?? Outgoing.html(body)) + "</div>"
            + (signature.map { "<br>\n" + $0.page(aboveQuote: quote != nil) } ?? "") + (quote?.page ?? "")
    }
}
