import CryptoKit
import Foundation

public struct MailThread: Identifiable, Equatable, Sendable {
    public let id: String
    public let subject: String
    public internal(set) var messages: [MailMessage]
    private(set) var saved: Later?

    public init(id: String, subject: String, messages: [MailMessage], later: Later? = nil) {
        saved = later
        self.id = id
        self.subject = subject
        self.messages = messages.sorted(by: MailMessage.newer)
    }

    public var later: Later? {
        get { if let wait = messages.first?.wait, wait > .now { .waiting(until: wait) } else { saved } }
        set { saved = newValue }
    }
    public var queued: Bool { messages.contains(where: \.queued) }
    public var pushedUntil: Date? { if case .pushed(let date) = later { date } else { nil } }
    public var waitingUntil: Date? { if case .waiting(let date) = later { date } else { nil } }
    public var returned: Date? {
        switch later {
        case .returned(let date), .unanswered(let date): date
        default: nil
        }
    }
    public var move: Move? { messages.lazy.compactMap(\.move).first }
    var handled: Bool { move != nil || pushedUntil != nil }
}

public enum Move: String, Codable, Sendable {
    case archive, delete, spam, inbox
}

public struct MailMessage: Identifiable, Equatable, Sendable {
    public struct Flags: Codable, Equatable, Sendable {
        public internal(set) var isNew: Bool
        public internal(set) var unread: Bool
        public internal(set) var move: Move?
    }

    public let id: String
    public let folder: Int64
    public let name: String
    public let address: String
    public let date: Date
    public let preview: String
    public let sent: Bool
    public let movable: Bool
    public let hasAttachments: Bool
    public let guess: AppGuess?
    public let unreadOnServer: Bool
    public internal(set) var flags: Flags
    public internal(set) var draft: Draft.State?
    var wait: Date?

    public var isNew: Bool { flags.isNew }
    public var unread: Bool { flags.unread }
    public var move: Move? { flags.move }
    public var queued: Bool { move != nil || unread != unreadOnServer || draft == .waiting }

    static func newer(_ a: Self, _ b: Self) -> Bool {
        a.date == b.date ? a.id > b.id : a.date > b.date
    }

    static func key(_ parts: String...) -> String {
        SHA256.hash(data: Data(parts.joined(separator: "\n").utf8)).prefix(8)
            .map { String(format: "%02x", $0) }.joined()
    }
}

public struct Address: Codable, Hashable, Sendable {
    public var name: String
    public var email: String

    public init(name: String = "", email: String) {
        self.name = name
        self.email = email
    }

    public var label: String { name.isEmpty ? email : name }
    public var full: String { name.isEmpty ? email : "\(name) <\(email)>" }

    public static func list(_ text: String) -> [Address] {
        var pieces: [String] = []
        var piece = ""
        var quoted = false, escaped = false, angle = false
        var comment = 0
        for c in text {
            if escaped { piece.append(c); escaped = false; continue }
            if c == "\\" { escaped = true; if comment == 0 { continue } }
            if c == "\"" && comment == 0 { quoted.toggle(); piece.append(c); continue }
            if !quoted {
                if c == "(" { comment += 1; continue }
                if c == ")" && comment > 0 { comment -= 1; continue }
                if comment > 0 { continue }
                if c == "<" { angle = true }
                if c == ">" { angle = false }
                if (c == "," || c == ";") && !angle { pieces.append(piece); piece = ""; continue }
                if c == ":" && !angle { piece = ""; continue }
            }
            piece.append(c)
        }
        pieces.append(piece)
        return pieces.compactMap { raw in
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let open = text.lastIndex(of: "<"), let close = text.lastIndex(of: ">"), open < close {
                let email = text[text.index(after: open)..<close].trimmingCharacters(in: .whitespaces)
                let name = text[..<open].replacingOccurrences(of: "\"", with: "")
                    .trimmingCharacters(in: .whitespaces)
                return email.isEmpty ? nil : Address(name: name == email ? "" : name, email: email)
            }
            return text.contains("@") && !text.contains(" ") ? Address(email: text) : nil
        }
    }

    public var isValid: Bool {
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty && parts[1].contains(".")
            && email.unicodeScalars.allSatisfy { $0.isASCII && $0.value > 32 && !"<>,;:\"()[]\\".unicodeScalars.contains($0) }
    }
}

public struct MessagePart: Codable, Hashable, Identifiable, Sendable {
    public let section: String
    public let name: String
    public let type: String
    public let encoding: String
    public let size: Int
    public let contentID: String?
    public let inline: Bool
    var inner: Int?
    public var id: String { inner.map { "\(section)/\($0)" } ?? section }
    public var bytes: Int { inner == nil && encoding.lowercased() == "base64" ? size / 4 * 3 : size }
    var isWinmail: Bool {
        inner == nil && (type.hasSuffix("ms-tnef") || ["winmail.dat", "win.dat"].contains(name.lowercased()))
    }
}

public struct MessageContent: Codable, Equatable, Sendable {
    public var text = ""
    public var html: String?
    public var calendar: String?
    public var parts: [MessagePart] = []
    public var to: [Address] = []
    public var cc: [Address] = []
    public var replyTo: [Address] = []
    public var messageID = ""
    public var references: [String] = []
    public var subject = ""

    public init() {}

    public var pictures: [MessagePart] {
        parts.filter { part in
            guard let id = part.contentID, let html, part.type.hasPrefix("image/") else { return false }
            return html.contains("cid:" + id)
        }
    }

    public var attachments: [MessagePart] {
        let pictures = pictures
        return parts.filter { !pictures.contains($0) }
    }
}

public struct MailFolder: Codable, Identifiable, Hashable, Sendable {
    public enum Role: String, Codable, Sendable {
        case inbox, sent, drafts, archive, junk, trash, other
    }
    public let id: Int64
    public let path: String
    public let name: String
    public let role: Role
}

public struct QueuedChange: Identifiable, Equatable, Sendable {
    public let folder: Int64
    public let key: String
    public let subject: String
    public let name: String
    public let address: String
    public let unread: Bool?
    public let move: Move?
    public var id: String { "\(folder)/\(key)" }
}
