import Foundation

struct RichText {
    private static let largest = 16_000_000

    private(set) var html = ""
    private(set) var isPlain = false

    init?(compressed bytes: ArraySlice<UInt8>) {
        guard let rtf = Self.decompress(bytes) else { return nil }
        self.init(rtf)
    }

    // Format: https://learn.microsoft.com/openspecs/exchange_server_protocols/ms-oxrtfcp
    static func decompress(_ bytes: ArraySlice<UInt8>) -> [UInt8]? {
        var reader = Winmail.Reader(rest: bytes)
        guard reader.number(4) != nil, let size = reader.number(4), let kind = reader.number(4), reader.number(4) != nil,
              size <= largest else { return nil }
        if kind == 0x414C454D { return reader.take(size).map(Array.init) }
        guard kind == 0x75465A4C else { return nil }
        let common = "{\\rtf1\\ansi\\mac\\deff0\\deftab720{\\fonttbl;}{\\f0\\fnil \\froman \\fswiss \\fmodern \\fscript \\fdecor MS Sans SerifSymbolArialTimes New RomanCourier{\\colortbl\\red0\\green0\\blue0\r\n\\par \\pard\\plain\\f0\\fs20\\b\\i\\u\\tab\\tx"
        var window = Array(common.utf8)
        var place = window.count
        window += [UInt8](repeating: 0, count: 4096 - place)
        var result: [UInt8] = []
        func add(_ byte: UInt8) {
            result.append(byte)
            window[place] = byte
            place = (place + 1) & 4095
        }
        while result.count < size {
            guard let control = reader.number(1) else { return nil }
            for bit in 0..<8 where result.count < size {
                if control >> bit & 1 == 0 {
                    guard let byte = reader.number(1) else { return nil }
                    add(UInt8(byte))
                } else {
                    guard let high = reader.number(1), let low = reader.number(1) else { return nil }
                    let offset = high << 4 | low >> 4
                    if offset == place { return result }
                    for i in 0..<(low & 15) + 2 { add(window[(offset + i) & 4095]) }
                }
            }
        }
        return Array(result.prefix(size))
    }

    private struct Look: Equatable {
        var bold = false, italic = false, underline = false, strike = false
        var size = 0, color = 0
        var link: String?
    }

    private struct State {
        enum Place { case text, tag, fonts, colors, instruction, skipped }
        var place = Place.text
        var hidden = false
        var skip = 1
        var font = 0
        var look = Look()
    }

    // Web pages kept inside RTF: https://learn.microsoft.com/openspecs/exchange_server_protocols/ms-oxrtfex
    init(_ rtf: [UInt8]) {
        var state = State()
        var stack: [State] = []
        var pages: [Int: Int] = [:]
        var symbols: Set<Int> = []
        var colors: [String] = [], color = [0, 0, 0]
        var codepage = 1252
        var wrapsHTML = false, optional = false
        var bytes: [UInt8] = [], units: [UInt16] = []
        var instruction = "", link: String?
        var paragraph = "", open: Look?
        var toSkip = 0
        var i = 0

        func close() {
            guard let look = open else { return }
            paragraph += "</span>" + (look.link == nil ? "" : "</a>")
            open = nil
        }
        func write(_ text: String) {
            guard !text.isEmpty, !state.hidden else { return }
            switch state.place {
            case .tag: html += text
            case .instruction: if instruction.utf8.count < 4000 { instruction += text }
            case .text where wrapsHTML: html += HTMLText.escape(text)
            case .text:
                if state.look != open {
                    close()
                    let look = state.look
                    if let link = look.link { paragraph += "<a href=\"\(HTMLText.escape(link))\">" }
                    var style = ""
                    if look.bold { style += "font-weight:bold;" }
                    if look.italic { style += "font-style:italic;" }
                    if look.underline || look.strike {
                        style += "text-decoration:" + (look.underline ? " underline" : "") + (look.strike ? " line-through" : "") + ";"
                    }
                    if look.size > 0 { style += "font-size:\(Double(look.size) / 2)pt;" }
                    if colors.indices.contains(look.color), look.link == nil { style += colors[look.color] }
                    paragraph += "<span style=\"\(style)\">"
                    open = look
                }
                paragraph += HTMLText.escape(text)
            default: break
            }
        }
        func flush() {
            if !bytes.isEmpty {
                if symbols.contains(state.font) { write(String(bytes.map { $0 == 0xB7 || $0 == 0xA7 ? "•" : Character(UnicodeScalar($0)) })) }
                else { write(Codepage.string(bytes[...], pages[state.font] ?? codepage)) }
                bytes = []
            }
            if !units.isEmpty { write(String(decoding: units, as: UTF16.self)); units = [] }
        }
        func add(_ byte: UInt8) {
            if toSkip > 0 { toSkip -= 1; return }
            if state.place == .colors {
                if byte == 59 { colors.append(color == [0, 0, 0] ? "" : "color:rgb(\(color[0]),\(color[1]),\(color[2]));"); color = [0, 0, 0] }
                return
            }
            guard state.place != .skipped, state.place != .fonts else { return }
            if !units.isEmpty { flush() }
            bytes.append(byte)
        }
        func symbol(_ text: String) {
            if toSkip > 0 { toSkip -= 1; return }
            flush()
            write(text)
        }
        func endLine() {
            flush()
            guard !state.hidden else { return }
            if wrapsHTML || state.place == .tag { if state.place == .text || state.place == .tag { html += "\n" }; return }
            guard state.place == .text else { return }
            close()
            html += "<div>" + (paragraph.isEmpty ? "<br>" : paragraph) + "</div>\n"
            paragraph = ""
        }

        while i < rtf.count, html.utf8.count + paragraph.utf8.count < 4_000_000 {
            let byte = rtf[i]
            i += 1
            switch byte {
            case 123:
                flush()
                guard stack.count < 1000 else { i = rtf.count; break }
                (toSkip, optional) = (0, false)
                stack.append(state)
            case 125:
                flush()
                (toSkip, optional) = (0, false)
                guard let previous = stack.popLast() else { i = rtf.count; break }
                if state.place == .instruction, previous.place != .instruction {
                    link = instruction.firstMatch(of: /(?i)HYPERLINK\s+"?((https?:|mailto:)[^"\s]{1,2000})/).map { String($0.1) }
                }
                state = previous
            case 10, 13: break
            case 92:
                guard i < rtf.count else { break }
                let next = rtf[i]
                guard (65...90).contains(next) || (97...122).contains(next) else {
                    i += 1
                    switch next {
                    case 39:
                        guard i + 1 < rtf.count, let value = UInt8(String(decoding: rtf[i..<i + 2], as: UTF8.self), radix: 16) else { break }
                        i += 2
                        add(value)
                    case 42: optional = true
                    case 126: if state.place == .tag || wrapsHTML { flush(); if !state.hidden, state.place == .text || state.place == .tag { html += "&nbsp;" } } else { symbol("\u{A0}") }
                    case 95: symbol("\u{2011}")
                    case 10, 13: endLine()
                    case 92, 123, 125: add(next)
                    default: break
                    }
                    break
                }
                let start = i
                while i < rtf.count, i - start < 40, (65...90).contains(rtf[i]) || (97...122).contains(rtf[i]) { i += 1 }
                let word = String(decoding: rtf[start..<i], as: UTF8.self)
                let digits = i
                if i < rtf.count, rtf[i] == 45 { i += 1 }
                while i < rtf.count, i - digits < 11, (48...57).contains(rtf[i]) { i += 1 }
                let number = Int(String(decoding: rtf[digits..<i], as: UTF8.self))
                if i < rtf.count, rtf[i] == 32 { i += 1 }
                if word == "bin" { i += min(max(number ?? 0, 0), rtf.count - i); break }
                if word == "u" {
                    if toSkip == 0, state.place != .skipped, state.place != .fonts, state.place != .colors {
                        if !bytes.isEmpty { flush() }
                        units.append(UInt16(truncatingIfNeeded: number ?? 63))
                    }
                    toSkip = state.skip
                    break
                }
                flush()
                if optional {
                    optional = false
                    if state.place != .skipped {
                        state.place = word == "htmltag" && wrapsHTML ? .tag : word == "fldinst" ? .instruction : .skipped
                        if word == "fldinst" { instruction = "" }
                    }
                    break
                }
                let on = number != 0
                switch word {
                case "ansicpg": codepage = number ?? codepage
                case "fromhtml": wrapsHTML = true
                case "fromtext": isPlain = true
                case "htmlrtf": state.hidden = on
                case "fonttbl": if state.place == .text { state.place = .fonts }
                case "colortbl": if state.place == .text { state.place = .colors }
                case "stylesheet", "info", "pict", "header", "footer", "headerl", "headerr", "headerf", "footerl", "footerr", "footerf", "listtable", "nonshppict":
                    if state.place != .tag { state.place = .skipped }
                case "fldinst": if state.place == .text { state.place = .instruction; instruction = "" }
                case "fldrslt": state.look.link = link; link = nil
                case "fcharset":
                    guard state.place == .fonts, let number else { break }
                    let known = [128: 932, 129: 949, 134: 936, 136: 950, 161: 1253, 162: 1254, 163: 1258, 177: 1255, 178: 1256,
                                 186: 1257, 204: 1251, 222: 874, 238: 1250]
                    if number == 2 { symbols.insert(state.font) } else { pages[state.font] = known[number] }
                case "red", "green", "blue":
                    if state.place == .colors { color[word == "red" ? 0 : word == "green" ? 1 : 2] = min(max(number ?? 0, 0), 255) }
                case "f": state.font = number ?? 0
                case "uc": state.skip = min(max(number ?? 1, 0), 100)
                case "plain": state.look = Look(link: state.look.link)
                case "b": state.look.bold = on
                case "i": state.look.italic = on
                case "ul": state.look.underline = on
                case "ulnone": state.look.underline = false
                case "strike": state.look.strike = on
                case "fs": state.look.size = min(max(number ?? 24, 0), 200)
                case "cf": state.look.color = number ?? 0
                case "par", "line", "row", "sect", "page": endLine()
                case "tab", "cell": symbol("\t")
                case "emdash": symbol("—")
                case "endash": symbol("–")
                case "bullet": symbol("•")
                case "lquote": symbol("‘")
                case "rquote": symbol("’")
                case "ldblquote": symbol("“")
                case "rdblquote": symbol("”")
                default: break
                }
            default: add(byte)
            }
        }
        flush()
        close()
        if !paragraph.isEmpty { html += "<div>" + paragraph + "</div>" }
        if !wrapsHTML { html = html.replacingOccurrences(of: "\t", with: "\u{2003}") }
    }
}
