import Foundation
import UniformTypeIdentifiers

// Format: https://learn.microsoft.com/openspecs/exchange_server_protocols/ms-oxtnef
struct Winmail: Sendable {
    struct File: Sendable {
        let name: String
        let type: String
        let contentID: String?
        let data: Data
    }

    static let largest = 60_000_000
    private static let mostFiles = 200
    private static let longest = 1_000_000

    private(set) var text = ""
    private(set) var html: String?
    private(set) var files: [File] = []
    private(set) var complete = true
    private var subject = ""
    private var from = Address(email: "")
    private var to = "", cc = ""
    private var date: Date?

    init?(_ data: Data) { self.init([UInt8](data)[...], depth: 0) }

    private init?(_ bytes: ArraySlice<UInt8>, depth: Int) {
        var reader = Reader(rest: bytes)
        guard reader.number(4) == 0x223E9F78, reader.number(2) != nil else { return nil }
        var codepage = 1252
        var message = Properties()
        var body: ArraySlice<UInt8>?
        var attachments: [Attachment] = []
        while !reader.rest.isEmpty {
            guard let level = reader.number(1), let id = reader.number(4), let length = reader.number(4),
                  let data = reader.take(length), reader.number(2) != nil else { complete = false; break }
            switch (level, id & 0xFFFF) {
            case (1, 0x9007): codepage = Reader(rest: data).peek(4) ?? codepage
            case (1, 0x9003): message = Properties(data)
            case (1, 0x800C): body = data
            case (2, 0x9002): attachments.append(Attachment())
            case (2, let field):
                if attachments.isEmpty { attachments.append(Attachment()) }
                let last = attachments.count - 1
                if field == 0x800F { attachments[last].data = data }
                if field == 0x8010 { attachments[last].title = data }
                if field == 0x9005 { attachments[last].properties = Properties(data) }
            default: break
            }
            if attachments.count > Self.mostFiles { attachments.removeLast(); complete = false; break }
        }
        complete = complete && message.complete

        func string(_ id: Int, in properties: Properties) -> String { properties.string(id, codepage) }
        text = string(0x1000, in: message)
        if text.isEmpty, let body { text = Codepage.string(body, codepage) }
        text = String(Self.tidy(text).prefix(Self.longest))
        subject = string(0x0037, in: message)
        let sender = [0x5D01, 0x0C1F].map { string($0, in: message) }.first { $0.contains("@") } ?? ""
        from = Address(name: string(0x0C1A, in: message), email: sender)
        (to, cc) = (string(0x0E04, in: message), string(0x0E03, in: message))
        date = message.date(0x0039)
        if let page = message[0x1013] {
            html = page.type == 0x102 ? Codepage.string(page.data, message.number(0x3FDE) ?? codepage) : string(0x1013, in: message)
        } else if let packed = message[0x1009]?.data {
            if let rich = RichText(compressed: packed) {
                if rich.isPlain { if text.isEmpty { text = Self.tidy(HTMLText.plain(rich.html)) } } else { html = rich.html }
            } else { complete = false }
        }
        if let page = html {
            html = String(Self.tidy(page).prefix(Self.longest))
            if HTMLText.plain(html!).isEmpty, !page.contains(/(?i)<img\b/) { html = nil }
        }

        for attachment in attachments {
            let properties = attachment.properties
            complete = complete && properties.complete
            let object = properties[0x3701]
            var name = [0x3707, 0x3704, 0x3001].lazy.map { string($0, in: properties) }.first { !$0.isEmpty }
                ?? attachment.title.map { Codepage.string($0, codepage) } ?? ""
            if properties.number(0x3705) == 5 {
                guard depth < 4, let object, let inner = Winmail(object.data.dropFirst(16), depth: depth + 1) else { complete = false; continue }
                complete = complete && inner.complete
                name = Self.name(inner.subject.isEmpty ? name : inner.subject)
                files.append(File(name: name.lowercased().hasSuffix(".eml") ? name : name + ".eml", type: "message/rfc822", contentID: nil,
                                  data: inner.message))
                continue
            }
            guard let data = attachment.data ?? object.map({ $0.type == 0x0D ? $0.data.dropFirst(16) : $0.data }) else { complete = false; continue }
            name = Self.name(name)
            files.append(File(name: name, type: Self.type(string(0x370E, in: properties), name),
                              contentID: Self.contentID(string(0x3712, in: properties)), data: Data(data)))
        }
    }

    private var message: Data {
        Outgoing.saved(from: from, to: to, cc: cc, subject: subject, date: date, text: text, html: html, files: files)
    }

    private static func tidy(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\0", with: "")
    }

    private static func name(_ raw: String) -> String {
        let last = raw.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last ?? ""
        let hidden = CharacterSet.controlCharacters
        let scalars = last.unicodeScalars.filter { !hidden.contains($0) && $0.properties.generalCategory != .format }
        let clean = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces).drop { $0 == "." || $0 == " " }
        var name = String(clean.suffix(120))
        while name.utf8.count > 200 { name.removeFirst() }
        return name.isEmpty ? "Attachment" : name
    }

    private static func type(_ given: String, _ name: String) -> String {
        let given = given.lowercased()
        if given.wholeMatch(of: /[a-z0-9.+-]{1,60}\/[a-z0-9.+-]{1,100}/) != nil, !given.hasPrefix("multipart/") { return given }
        return UTType(filenameExtension: (name as NSString).pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    }

    private static func contentID(_ raw: String) -> String? {
        let id = raw.trimmingCharacters(in: CharacterSet(charactersIn: "<> "))
        return id.wholeMatch(of: /[A-Za-z0-9!#$%&'*+\/=?^_`{|}~.@:-]{1,250}/) == nil ? nil : id
    }

    private struct Attachment {
        var title: ArraySlice<UInt8>?
        var data: ArraySlice<UInt8>?
        var properties = Properties()
    }

    struct Reader {
        var rest: ArraySlice<UInt8>

        mutating func take(_ count: Int) -> ArraySlice<UInt8>? {
            guard count >= 0, count <= rest.count else { return nil }
            defer { rest = rest.dropFirst(count) }
            return rest.prefix(count)
        }

        mutating func number(_ size: Int) -> Int? {
            take(size).map { $0.reversed().reduce(0) { $0 << 8 | Int($1) } }
        }

        func peek(_ size: Int) -> Int? {
            var copy = self
            return copy.number(size)
        }
    }

    private struct Properties {
        struct Value {
            let type: Int
            let data: ArraySlice<UInt8>
        }

        private var values: [Int: Value] = [:]
        private(set) var complete = true

        init() {}

        init(_ bytes: ArraySlice<UInt8>) {
            var reader = Reader(rest: bytes)
            complete = read(&reader) != nil
        }

        private mutating func read(_ reader: inout Reader) -> Void? {
            guard let count = reader.number(4) else { return nil }
            for _ in 0..<count {
                guard let tag = reader.number(2), let id = reader.number(2) else { return nil }
                if id >= 0x8000 {
                    guard reader.take(16) != nil, let kind = reader.number(4), let size = reader.number(4) else { return nil }
                    if kind == 1 { guard reader.take((size + 3) & ~3) != nil else { return nil } }
                }
                let type = tag & 0xFFF
                let sized = [0x1E, 0x1F, 0x0D, 0x102].contains(type)
                let many = tag & 0x1000 != 0
                guard let items = many || sized ? reader.number(4) : 1 else { return nil }
                if sized {
                    for item in 0..<items {
                        guard let size = reader.number(4), let data = reader.take(size),
                              reader.take(min(-size & 3, reader.rest.count)) != nil else { return nil }
                        if item == 0, id < 0x8000, values[id] == nil { values[id] = Value(type: type, data: data) }
                    }
                } else {
                    let size: Int
                    switch type {
                    case 0, 1: size = 0
                    case 0x02, 0x03, 0x04, 0x0A, 0x0B: size = 4
                    case 0x05, 0x06, 0x07, 0x14, 0x40: size = 8
                    case 0x48: size = 16
                    default: return nil
                    }
                    guard let data = reader.take(size * items) else { return nil }
                    if id < 0x8000, values[id] == nil { values[id] = Value(type: type, data: data) }
                }
            }
            return ()
        }

        subscript(id: Int) -> Value? { values[id] }

        func number(_ id: Int) -> Int? { values[id].flatMap { $0.type == 3 ? Reader(rest: $0.data).peek(4) : nil } }

        func string(_ id: Int, _ codepage: Int) -> String {
            guard let value = values[id], value.type == 0x1E || value.type == 0x1F else { return "" }
            let text = value.type == 0x1E ? Codepage.string(value.data, codepage) : Codepage.string(value.data.prefix(value.data.count & ~1), 1200)
            return String(text.prefix { $0 != "\0" })
        }

        func date(_ id: Int) -> Date? {
            guard let value = values[id], value.type == 0x40, let low = Reader(rest: value.data).peek(4),
                  let high = Reader(rest: value.data.dropFirst(4)).peek(4) else { return nil }
            let seconds = (Double(high) * 4_294_967_296 + Double(low)) / 10_000_000 - 11_644_473_600
            return 0..<253_402_300_800 ~= seconds ? Date(timeIntervalSince1970: seconds) : nil
        }
    }
}

enum Codepage {
    static func string(_ bytes: ArraySlice<UInt8>, _ codepage: Int) -> String {
        let data = Data(bytes)
        if codepage == 65001 { return MailText.string(data, charset: "utf-8") }
        if codepage == 1200 { return String(data: data, encoding: .utf16LittleEndian) ?? "" }
        let value = CFStringConvertWindowsCodepageToEncoding(UInt32(clamping: codepage))
        let encoding = value == kCFStringEncodingInvalidId ? String.Encoding.windowsCP1252
            : String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(value))
        return String(data: data, encoding: encoding) ?? String(data: data, encoding: .windowsCP1252)
            ?? String(data: data, encoding: .isoLatin1) ?? ""
    }
}
