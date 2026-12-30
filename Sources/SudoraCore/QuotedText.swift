import Foundation

public struct QuotedText: Equatable, Sendable {
    public let before: String
    public let quote: String
    public let after: String

    struct Word: Equatable {
        let text: String
        let start: String.Index
        let end: String.Index
        let startsLine: Bool
        let depth: Int
    }

    struct Source {
        var words: [Word] = []
        var pictures: [String.Index] = []
        var struck: [String.Index] = []
    }

    public static func find(newestFirst contents: [MessageContent]) -> [QuotedText?] {
        guard contents.count > 1 else { return contents.map { _ in nil } }
        let sources = contents.map { content in
            (content.html.map(read(html:)).map { [$0] } ?? []) + [read(text: content.text)]
        }
        return contents.indices.map { i in find(in: contents[i], sources[i][0], quoting: sources[(i + 1)...]) }
    }

    static func find(in content: MessageContent, quoting older: [MessageContent]) -> QuotedText? {
        find(newestFirst: [content] + older)[0]
    }

    private static func find(in content: MessageContent, _ mine: Source, quoting older: ArraySlice<[Source]>) -> QuotedText? {
        let source = content.html ?? content.text
        for original in older {
            for theirs in original {
                guard let place = range(of: theirs, in: mine) else { continue }
                func edge(_ i: Int) -> String.Index {
                    guard mine.words.indices.contains(i) else { return source.endIndex }
                    let before = source[..<mine.words[i].start]
                    return before.lastIndex { content.html == nil ? $0.isNewline : $0 == ">" }.map(source.index(after:)) ?? source.startIndex
                }
                let quote = edge(place.lowerBound)..<edge(place.upperBound)
                guard mine.pictures.count(where: quote.contains) <= theirs.pictures.count,
                      mine.struck.count(where: quote.contains) <= theirs.struck.count else { continue }
                return QuotedText(before: String(source[..<quote.lowerBound]), quote: String(source[quote]), after: String(source[quote.upperBound...]))
            }
        }
        return nil
    }

    private static func range(of original: Source, in message: Source) -> Range<Int>? {
        let (words, quoted) = (message.words, original.words)
        guard let first = quoted.first else { return nil }
        for place in words.indices where words[place].text == first.text {
            let count = min(quoted.count, words.count - place)
            let end = place + count
            guard zip(words[place..<end], quoted).allSatisfy({ $0.text == $1.text }),
                  count == quoted.count || count >= 8, end == words.count || words[end].startsLine else { continue }
            let title = heading(before: place, in: words)
            let start = title ?? place
            if title == nil, !words[place].startsLine || words[place].depth == 0 && count < 8 { continue }
            if words[..<start].allSatisfy({ $0.depth == 0 }), !hasHeading(words[..<start]) { return start..<end }
        }
        return nil
    }

    private static func lineStart(_ i: Int, _ words: ArraySlice<Word>) -> Int {
        words[...i].lastIndex(where: \.startsLine) ?? words.startIndex
    }

    private static func isWarning(_ words: ArraySlice<Word>) -> Bool {
        let text = Set(words.map(\.text))
        return words.count <= 60 && !text.isDisjoint(with: ["external", "outside"])
            && !text.isDisjoint(with: ["caution", "warning", "click", "links", "attachments", "organization", "organisation"])
    }

    private static func heading(before place: Int, in words: [Word]) -> Int? {
        let before = words[..<place]
        func reaches(_ end: Int) -> Bool { end == place || isWarning(words[end..<place]) }
        if let wrote = before.suffix(61).lastIndex(where: { $0.text == "wrote" }), reaches(wrote + 1) {
            let line = lineStart(wrote, before)
            return before[max(0, wrote - 40)...wrote].lastIndex { $0.text == "on" && $0.startsLine } ?? line
        }
        if let subject = before.suffix(120).lastIndex(where: { $0.text == "subject" && $0.startsLine }) {
            let fields = before[max(0, subject - 150)...]
            let lines = ((subject + 1)..<place).filter { words[$0].startsLine }
            let end = lines.first { !["to", "cc", "date", "sent", "importance", "attachments", "reply"].contains(words[$0].text) } ?? place
            guard reaches(end) else { return nil }
            guard let from = fields[...subject].lastIndex(where: { $0.text == "from" && $0.startsLine }),
                  fields[from...].contains(where: { ["sent", "date"].contains($0.text) && $0.startsLine }) else { return nil }
            guard from > 0 else { return from }
            let line = lineStart(from - 1, words[..<from])
            let title = words[line..<from].map(\.text)
            return ["original message", "forwarded message", "begin forwarded message"].contains(title.joined(separator: " ")) ? line : from
        }
        return nil
    }

    private static func hasHeading(_ words: ArraySlice<Word>) -> Bool {
        words.indices.contains { i in
            words[i].text == "from" && words[i].startsLine
                && words[i...].prefix(150).contains { ["sent", "date"].contains($0.text) && $0.startsLine }
                && words[i...].prefix(150).contains { $0.text == "subject" && $0.startsLine }
        }
    }
}

extension QuotedText {
    private static let blocks: Set = ["address", "article", "blockquote", "body", "br", "center", "dd", "div", "dl", "dt", "footer", "h1", "h2", "h3", "h4",
                                      "h5", "h6", "header", "hr", "li", "ol", "p", "pre", "section", "table", "tbody", "td", "th", "tr", "ul"]
    private static let hidden: Set = ["head", "script", "style", "title"]

    static func read(text: String) -> Source {
        var source = Source()
        var line = text.startIndex
        while line < text.endIndex {
            let end = text[line...].firstIndex(where: \.isNewline) ?? text.endIndex
            var reader = Reader(depth: text[line..<end].first { $0 != " " } == ">" ? 1 : 0)
            reader.read(text[line..<end], entities: false)
            source.words += reader.finish(end)
            line = end < text.endIndex ? text.index(after: end) : end
        }
        return source
    }

    static func read(html: String) -> Source {
        var source = Source()
        var reader = Reader(depth: 0)
        var at = html.startIndex
        while at < html.endIndex {
            guard html[at] == "<" else {
                let end = html[at...].firstIndex(of: "<") ?? html.endIndex
                reader.read(html[at..<end], entities: true)
                at = end
                continue
            }
            if html[at...].hasPrefix("<!--") {
                at = html.range(of: "-->", range: at..<html.endIndex)?.upperBound ?? html.endIndex
                continue
            }
            let close = html[at...].firstIndex(of: ">") ?? html.index(before: html.endIndex)
            let tag = html[html.index(after: at)..<close]
            let ending = tag.first == "/"
            let name = tag.drop { $0 == "/" }.prefix { $0.isLetter || $0.isNumber }.lowercased()
            let next = html.index(after: close)
            if hidden.contains(name), !ending {
                let end = html.range(of: "</" + name, options: .caseInsensitive, range: next..<html.endIndex)?.lowerBound
                at = end ?? next
                continue
            }
            if blocks.contains(name) { reader.breakLine(at) }
            if name == "blockquote" { reader.depth = max(0, reader.depth + (ending ? -1 : 1)) }
            if name == "img", !ending { source.pictures.append(at) }
            if !ending, ["s", "strike", "del"].contains(name) || tag.contains("line-through") { source.struck.append(at) }
            at = next
        }
        source.words = reader.finish(html.endIndex)
        return source
    }

    private struct Reader {
        var depth: Int
        private var words: [Word] = []
        private var word = ""
        private var start: String.Index?
        private var last: String.Index?
        private var newLine = true

        init(depth: Int) { self.depth = depth }

        mutating func breakLine(_ at: String.Index) {
            end(at)
            newLine = true
        }

        mutating func finish(_ at: String.Index) -> [Word] {
            end(at)
            return words
        }

        private mutating func end(_ at: String.Index) {
            if let start { add(word, start, last ?? at) }
            (word, start, last) = ("", nil, nil)
        }

        private mutating func add(_ text: String, _ start: String.Index, _ end: String.Index) {
            words.append(Word(text: text, start: start, end: end, startsLine: newLine, depth: depth))
            newLine = false
        }

        mutating func read(_ text: Substring, entities: Bool) {
            var i = text.startIndex
            while i < text.endIndex {
                let rest = text[i...]
                if start == nil, rest.first == "h" || rest.first == "H", rest.prefix(8).lowercased().contains(/^https?:\/\//) {
                    let end = rest.firstIndex { $0.isWhitespace || "<>\"".contains($0) } ?? text.endIndex
                    add("link", i, end)
                    i = end
                    continue
                }
                if start == nil, rest.first == "<", rest.hasPrefix("<mailto:"), let close = rest.firstIndex(of: ">") {
                    i = text.index(after: close)
                    continue
                }
                if start == nil, rest.first == "[", rest.contains(/^\[(cid|image):/), let close = rest.firstIndex(of: "]") {
                    i = text.index(after: close)
                    continue
                }
                var character = text[i]
                var next = text.index(after: i)
                if entities, character == "&", let close = rest.prefix(12).firstIndex(of: ";"),
                   let found = HTMLText.character(rest[next..<close]) {
                    character = found
                    next = text.index(after: close)
                }
                take(character, i, next)
                i = next
            }
        }

        private mutating func take(_ character: Character, _ i: String.Index, _ next: String.Index) {
            if character.isLetter || character.isNumber {
                if start == nil { start = i }
                word += character.lowercased()
                last = next
            } else if !character.unicodeScalars.allSatisfy({ [0xAD, 0x200B, 0x200C, 0x200D, 0xFEFF].contains($0.value) }) {
                end(i)
                let symbol = character.unicodeScalars.first!.properties
                if "?!".contains(character) || symbol.isEmojiPresentation { add(String(character), i, next) }
            }
        }
    }
}
