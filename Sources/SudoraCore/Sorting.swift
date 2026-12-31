import Foundation

public struct MailInbox: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String

    public static let all = Self(id: "all", name: "All")
    public static let unread = Self(id: "unread", name: "Unread")
    public static let sent = Self(id: "sent", name: "Sent")
    public static let newsletters = Self(id: "newsletters", name: "Newsletters")
    public static let notifications = Self(id: "notifications", name: "Notifications")
    public static let other = Self(id: "other", name: "Other")
}

public struct Sorting: Sendable {
    public var inboxes: [MailInbox] = [.all, .unread]
    public var outside: Set<String> = []
    var places: [String: Set<String>] = [:]

    public init() {}

    public func holds(_ thread: String, in inbox: MailInbox) -> Bool {
        if inbox == .all { return true }
        if inbox != .sent, outside.contains(thread) { return false }
        return inbox == .unread || places[thread]?.contains(inbox.id) == true
    }

    public func occupied(by threads: [MailThread], keeping current: MailInbox) -> [MailInbox] {
        let used = threads.reduce(into: Set<String>()) { $0.formUnion(places[$1.id] ?? []) }
        return inboxes.filter { [.all, .unread, .sent, current].contains($0) || used.contains($0.id) }
    }

    public func unread(in threads: [MailThread]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for thread in threads {
            let unread = thread.messages.count(where: \.unread)
            guard unread > 0 else { continue }
            counts[MailInbox.all.id, default: 0] += unread
            guard !outside.contains(thread.id) else { continue }
            counts[MailInbox.unread.id, default: 0] += unread
            for place in places[thread.id] ?? [] { counts[place, default: 0] += unread }
        }
        return counts
    }
}

enum Sender: Int {
    case person, newsletter, machine

    static func classify(_ address: String, _ content: MessageContent, headers: [(name: String, value: String)] = []) -> Self {
        func header(_ name: String) -> String? { headers.first { $0.name == name }?.value.lowercased() }
        if header("list-unsubscribe") != nil || header("list-id") != nil
            || ["bulk", "list", "junk"].contains(header("precedence") ?? "")
            || mentionsUnsubscribing(content.text) || mentionsUnsubscribing(content.html ?? "") { return .newsletter }
        if isAutomatic(content, headers) || content.calendar?.contains("METHOD:REPLY") == true { return .machine }
        let name = address.lowercased().prefix { $0 != "@" }
        let words = Set(name.split { !$0.isLetter }.map(String.init))
        let machines: Set = ["alert", "alerts", "automated", "billing", "bounce", "bounces", "digest", "invoice", "invoices", "mailer",
                             "notification", "notifications", "notify", "postmaster", "receipt", "receipts", "system"]
        return name.filter(\.isLetter).contains("noreply") || name.filter(\.isLetter).contains("donotreply")
            || !words.isDisjoint(with: machines) ? .machine : .person
    }

    private static func isAutomatic(_ content: MessageContent, _ headers: [(name: String, value: String)]) -> Bool {
        headers.contains { $0.name == "auto-submitted" && $0.value.lowercased() != "no" }
            || ["automatic reply:", "auto-reply:", "autoreply:", "out of office:"].contains(where: content.subject.lowercased().hasPrefix)
    }

    static func isAutomaticReply(_ address: String, _ content: MessageContent, headers: [(name: String, value: String)] = []) -> Bool {
        let failed = ["mailer-daemon@", "postmaster@", "microsoftexchange"].contains(where: address.lowercased().hasPrefix)
            || headers.contains { $0.name == "content-type" && $0.value.lowercased().contains("delivery-status") }
        return !failed && isAutomatic(content, headers)
    }

    private static func mentionsUnsubscribing(_ text: String) -> Bool {
        String(decoding: text.utf8.suffix(20_000), as: UTF8.self).range(of: "unsubscribe", options: .caseInsensitive) != nil
    }
}

enum Company {
    static let personal: Set = ["aol.com", "comcast.net", "fastmail.com", "gmail.com", "gmx.com", "gmx.de", "googlemail.com", "hey.com",
                                "hotmail.com", "icloud.com", "live.com", "mac.com", "mail.com", "me.com", "msn.com", "outlook.com",
                                "pm.me", "proton.me", "protonmail.com", "web.de", "yahoo.com", "ymail.com"]

    static func domain(_ address: String) -> String { address.split(separator: "@").last.map { $0.lowercased() } ?? "" }

    private static func stem(_ domain: String) -> String {
        let label = domain.split(separator: ".").dropLast().reversed().max { $0.count < $1.count } ?? domain[...]
        return String(label)
    }

    static func name(_ domain: String, in texts: [String]) -> String {
        let label = stem(domain)
        let stem = label.filter { $0.isLetter || $0.isNumber }
        var found: [String: Int] = [:]
        for text in texts {
            var seen: Set<String> = []
            for line in text.split(whereSeparator: \.isNewline) {
                let words = line.split { $0.isWhitespace || "|,;:()<>\"*•–—".contains($0) }
                    .map { $0.trimmingCharacters(in: .punctuationCharacters) }
                for start in words.indices where words[start].first?.isLetter == true || words[start].first?.isNumber == true {
                    var joined = ""
                    for end in start..<words.count where joined.count < stem.count {
                        if words[end].contains(where: { "@./".contains($0) }) { break }
                        joined += words[end].lowercased().filter { $0.isLetter || $0.isNumber }
                        let spelled = end - start > 1 && words[start...end].count(where: { $0.count == 1 }) * 2 > end - start + 1
                        if joined == stem, !spelled { seen.insert(words[start...end].joined(separator: " ")) }
                        if !stem.hasPrefix(joined) { break }
                    }
                }
            }
            for name in seen where name != name.lowercased() { found[name, default: 0] += 1 }
        }
        return found.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? label.prefix(1).uppercased() + label.dropFirst()
    }
}
