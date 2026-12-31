import Foundation

public struct Draft: Codable, Identifiable, Hashable, Sendable {
    public struct File: Codable, Hashable, Identifiable, Sendable {
        public let url: URL
        public let type: String
        public var name: String { url.lastPathComponent }
        public var id: URL { url }
        public init(url: URL, type: String) {
            self.url = url
            self.type = type
        }
    }

    public var id = UUID()
    public var to = ""
    public var cc = ""
    public var bcc = ""
    public var subject = ""
    public var body = ""
    public var rich: Writing?
    public var signature: Signature?
    public var quote: Quote?
    public var files: [File] = []
    public var inReplyTo: String?
    public var references: [String] = []
    public var replyingTo: String?
    public var forwards: Bool?
    public var started = Date.now
    public var state: State?
    public var queuedAt: Date?
    public var wait: Date?
    public var invitation: String?
    public var answer: Invitation.Answer?

    public init() {}

    public var recipients: [Address] {
        var seen = Set<String>()
        return [to, cc, bcc].flatMap(Address.list).filter { seen.insert($0.email.lowercased()).inserted }
    }

    public var isBlank: Bool {
        guard files.isEmpty, quote?.edited != true, Outgoing.written(body).isEmpty else { return false }
        return replyingTo != nil && forwards != true || Outgoing.bare(subject).isEmpty && recipients.isEmpty
            || subject.hasPrefix("Fwd: ") && recipients.isEmpty
    }
}

public enum Outgoing {
    public enum Kind: Sendable { case reply, replyAll, forward }

    public static func bare(_ subject: String) -> String {
        var rest = subject[...]
        while let colon = rest.prefix(12).firstIndex(of: ":") {
            let word = rest[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let prefix = word.prefix { $0 != "[" }, number = word.dropFirst(prefix.count)
            guard ["re", "fw", "fwd", "aw", "wg"].contains(prefix), number.isEmpty || number.last == "]" && Int(number.dropFirst().dropLast()) != nil else { break }
            rest = rest[rest.index(after: colon)...]
        }
        return rest.trimmingCharacters(in: .whitespaces)
    }

    public static func draft(_ kind: Kind, to message: MailMessage, content: MessageContent, own: String) -> Draft {
        var draft = Draft()
        let subject = bare(content.subject)
        let stamp = message.date.formatted(date: .abbreviated, time: .shortened)
        let sender = Address(name: message.name, email: message.address)
        draft.replyingTo = message.id
        if !content.messageID.isEmpty { draft.references = content.references.filter { $0 != content.messageID } + [content.messageID] }
        if kind == .forward {
            draft.subject = "Fwd: " + subject
            draft.forwards = true
            draft.quote = Quote(intro: "---------- Forwarded message ----------\nFrom: \(sender.full)\nDate: \(stamp)\nSubject: \(content.subject)\nTo: "
                + content.to.map(\.full).joined(separator: ", "), text: content.text, html: content.html, forwarded: true)
            return draft
        }
        draft.subject = "Re: " + subject
        if !content.messageID.isEmpty { draft.inReplyTo = content.messageID }
        let main = message.sent ? content.to : content.replyTo.isEmpty ? [sender] : content.replyTo
        draft.to = join(main)
        if kind == .replyAll {
            var seen = Set(main.map { $0.email.lowercased() } + [own.lowercased()])
            draft.cc = join(((message.sent ? [] : content.to) + content.cc).filter { seen.insert($0.email.lowercased()).inserted })
        }
        draft.quote = Quote(intro: "On \(stamp), \(sender.label) wrote:", text: content.text, html: content.html)
        return draft
    }

    public static func join(_ list: [Address]) -> String {
        list.map { $0.name.contains(where: { ",;:<>()\"".contains($0) })
            ? "\"\($0.name.replacingOccurrences(of: "\"", with: ""))\" <\($0.email)>" : $0.full }.joined(separator: ", ")
    }

    private static func isQuoteHeader(_ line: Substring) -> Bool {
        line.hasPrefix("---------- Forwarded message") || line.hasPrefix("On ") && line.hasSuffix(" wrote:")
    }

    public static func endOfWriting(in body: String) -> String.Index {
        let quote = body.split(separator: "\n").first(where: isQuoteHeader)?.startIndex ?? body.endIndex
        return body[..<quote].lastIndex { !$0.isWhitespace }.map { body.index(after: $0) }
            ?? (quote == body.endIndex ? quote : body.startIndex)
    }

    static func written(_ body: String) -> String {
        var lines: [Substring] = []
        for line in body.split(separator: "\n") {
            if isQuoteHeader(line) { break }
            if !line.hasPrefix(">") { lines.append(line) }
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public struct Review: Equatable, Sendable {
        public var blocking: [String] = []
        public var warnings: [String] = []
    }

    public static func review(_ draft: Draft, newestReply: Date?) -> Review {
        var review = Review()
        let recipients = draft.recipients
        if recipients.isEmpty { review.blocking.append("Add at least one recipient.") }
        for field in [draft.to, draft.cc, draft.bcc] {
            let list = Address.list(field)
            let typed = field.filter { $0 == "@" }.count
            if list.isEmpty && !field.trimmingCharacters(in: .whitespaces).isEmpty || typed > list.count {
                review.blocking.append("Check the addresses in “\(field)”.")
            }
        }
        for address in recipients where !address.isValid {
            review.blocking.append("“\(address.email)” isn’t a valid address.")
        }
        if let wait = draft.wait, wait <= .now { review.warnings.append("The date you chose to wait for a reply has passed, so this won’t come back.") }
        var total = 0
        for file in draft.files {
            guard let size = try? file.url.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
                review.blocking.append("The attachment “\(file.name)” is missing.")
                continue
            }
            total += size
        }
        for picture in draft.pictures {
            total += (try? picture.file.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        }
        for picture in draft.rich?.pictures ?? [] where !FileManager.default.isReadableFile(atPath: picture.file.url.path) {
            review.blocking.append("The picture “\(picture.file.name)” is missing.")
        }
        if total > 20_000_000 { review.warnings.append("The attachments are large, so some mail servers may reject them.") }
        if draft.subject.trimmingCharacters(in: .whitespaces).isEmpty { review.warnings.append("There is no subject.") }
        let text = written(draft.body)
        if text.isEmpty && draft.files.isEmpty && draft.quote?.edited != true { review.warnings.append("You haven’t written anything.") }
        if draft.files.isEmpty, draft.rich?.pictures.isEmpty != false, text.contains(/(?i)\b(attached|attachment|attaching|enclosed)\b/) {
            review.warnings.append("You mention an attachment, but nothing is attached.")
        }
        if let newestReply, newestReply > draft.started {
            review.warnings.append("A newer reply arrived after you started writing.")
        }
        return review
    }

    struct Message: Sendable {
        let sender: String
        let recipients: [String]
        let data: Data
        let copy: Data
    }

    struct Piece {
        let type: String
        let headers: [String]
        let data: Data
    }

    static func message(_ draft: Draft, from: Address, date: Date = .now, extra: [Piece] = []) throws -> Message {
        var files: [Piece] = extra
        for file in draft.files {
            files.append(Piece(type: file.type, headers: ["Content-Disposition: attachment; " + parameter("filename", file.name)],
                               data: try Data(contentsOf: file.url)))
        }
        var headers = ["Date: " + MailText.formatter("EEE, d MMM yyyy HH:mm:ss Z").string(from: date),
                       "From: " + encode([from])]
        for (name, field) in [("To", draft.to), ("Cc", draft.cc)] {
            let list = Address.list(field)
            if !list.isEmpty { headers.append("\(name): " + encode(list)) }
        }
        let hidden = Address.list(draft.bcc)
        headers.append("Subject: " + encode(clean(draft.subject)))
        headers.append("Message-ID: <\(draft.messageID(own: from.email))>")
        if let reply = draft.inReplyTo { headers.append("In-Reply-To: <\(clean(reply))>") }
        if !draft.references.isEmpty {
            headers.append("References: " + draft.references.suffix(20).map { "<\(clean($0))>" }.joined(separator: "\r\n "))
        }
        headers += ["MIME-Version: 1.0", "User-Agent: Sudora"]

        let pictures = draft.pictures.compactMap { picture in
            (try? Data(contentsOf: picture.file.url)).map {
                encoded(Piece(type: picture.file.type, headers: ["Content-ID: <\(clean(picture.id))>", "Content-Disposition: inline; "
                    + parameter("filename", picture.file.name)], data: $0))
            }
        }
        let page = text("text/html", draft.html)
        let alternative = multipart("alternative", [
            text("text/plain", draft.text), pictures.isEmpty ? page : multipart("related", [page] + pictures)
        ] + files.filter { $0.type.hasPrefix("text/calendar") }.map(encoded))
        let attachments = files.filter { !$0.type.hasPrefix("text/calendar") }.map(encoded)
        let body = attachments.isEmpty ? alternative : multipart("mixed", [alternative] + attachments)
        let head = Data((headers.joined(separator: "\r\n") + "\r\n").utf8)
        let blind = hidden.isEmpty ? Data() : Data(("Bcc: " + encode(hidden) + "\r\n").utf8)
        return Message(sender: from.email, recipients: draft.recipients.map(\.email),
                       data: head + body, copy: blind + head + body)
    }

    static func saved(from: Address, to: String, cc: String, subject: String, date: Date?, text: String, html: String?,
                      files: [Winmail.File]) -> Data {
        var headers = ["Subject: " + encode(clean(subject)), "MIME-Version: 1.0"]
        if !from.label.isEmpty { headers.append("From: " + encode([from])) }
        if !to.isEmpty { headers.append("To: " + encode(clean(to))) }
        if !cc.isEmpty { headers.append("Cc: " + encode(clean(cc))) }
        if let date { headers.append("Date: " + MailText.formatter("EEE, d MMM yyyy HH:mm:ss Z").string(from: date)) }
        let body = html.map { Self.text("text/html", $0) } ?? Self.text("text/plain", text)
        let pieces = files.map { file in
            encoded(Piece(type: file.type, headers: (file.contentID.map { ["Content-ID: <\($0)>"] } ?? [])
                + ["Content-Disposition: attachment; " + parameter("filename", file.name)], data: file.data))
        }
        return Data((headers.joined(separator: "\r\n") + "\r\n").utf8) + multipart("mixed", [body] + pieces)
    }

    private static func text(_ type: String, _ content: String) -> Data {
        Data("Content-Type: \(type); charset=utf-8\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\n\(quotedPrintable(content))\r\n".utf8)
    }

    private static func encoded(_ piece: Piece) -> Data {
        let headers = (["Content-Type: \(piece.type)", "Content-Transfer-Encoding: base64"] + piece.headers).joined(separator: "\r\n")
        return Data((headers + "\r\n\r\n").utf8)
            + piece.data.base64EncodedData(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed])
            + Data("\r\n".utf8)
    }

    private static func multipart(_ kind: String, _ parts: [Data]) -> Data {
        let boundary = "Sudora-\(UUID().uuidString)"
        var result = Data("Content-Type: multipart/\(kind); boundary=\"\(boundary)\"\r\n\r\n".utf8)
        for part in parts { result += Data("--\(boundary)\r\n".utf8) + part }
        return result + Data("--\(boundary)--\r\n".utf8)
    }

    static func clean(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.value >= 32 && $0.value != 127 }))
    }

    static func encode(_ text: String) -> String {
        guard !text.unicodeScalars.allSatisfy(\.isASCII) || text.contains("=?") || text.utf8.count > 900 else { return text }
        var words: [String] = []
        var chunk = ""
        for c in text {
            if chunk.utf8.count + c.utf8.count > 42 { words.append(chunk); chunk = "" }
            chunk.append(c)
        }
        words.append(chunk)
        return words.map { "=?utf-8?B?" + Data($0.utf8).base64EncodedString() + "?=" }.joined(separator: "\r\n ")
    }

    static func encode(_ list: [Address]) -> String {
        list.map { address in
            let name = clean(address.name)
            let email = clean(address.email)
            if name.isEmpty { return email }
            if !name.unicodeScalars.allSatisfy(\.isASCII) { return encode(name) + " <\(email)>" }
            return "\"" + name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\" <\(email)>"
        }.joined(separator: ",\r\n ")
    }

    private static func parameter(_ name: String, _ value: String) -> String {
        let value = clean(value).precomposedStringWithCanonicalMapping
        if value.unicodeScalars.allSatisfy(\.isASCII) {
            return "\(name)=\"" + value.replacingOccurrences(of: "\\", with: "_").replacingOccurrences(of: "\"", with: "'") + "\""
        }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._")
        return "\(name)*=utf-8''" + (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "file")
    }

    static func quotedPrintable(_ text: String) -> String {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        return lines.map { line in
            var result = ""
            var width = 0
            let bytes = Array(line.utf8)
            for (i, b) in bytes.enumerated() {
                let plain = (33...126).contains(b) && b != 61 || (b == 32 || b == 9) && i < bytes.count - 1
                let piece = plain ? String(UnicodeScalar(b)) : String(format: "=%02X", b)
                if width + piece.count > 75 { result += "=\r\n"; width = 0 }
                result += piece
                width += piece.count
            }
            return result
        }.joined(separator: "\r\n")
    }

    static let quoted = "margin:0 0 0 8px;padding-left:12px;border-left:2px solid #c9ced6"

    static func html(_ body: String) -> String {
        var result = ""
        var depth = 0
        for line in body.split(separator: "\n", omittingEmptySubsequences: false) {
            var rest = line[...]
            var level = 0
            while rest.first == ">" {
                level += 1
                rest = rest.dropFirst()
                if rest.first == " " { rest = rest.dropFirst() }
            }
            while depth < level {
                result += "<blockquote style=\"\(quoted)\">"
                depth += 1
            }
            while depth > level { result += "</blockquote>"; depth -= 1 }
            let text = HTMLText.linked(HTMLText.escape(String(rest)))
            result += text + "<br>\n"
        }
        return "<div>" + result + String(repeating: "</blockquote>", count: depth) + "</div>"
    }
}
