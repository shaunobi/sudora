import Foundation

enum IMAPValue: Equatable, Sendable {
    case atom(String), data(Data), list([IMAPValue])

    var text: String? {
        switch self {
        case .atom(let text): text.uppercased() == "NIL" ? nil : text
        case .data(let data): MailText.string(data, charset: "utf-8")
        case .list: nil
        }
    }

    var bytes: Data? {
        switch self {
        case .atom(let text): text.uppercased() == "NIL" ? nil : Data(text.utf8)
        case .data(let data): data
        case .list: nil
        }
    }

    var items: [IMAPValue]? {
        if case .list(let items) = self { items } else { nil }
    }

    static func parse(_ chunks: [(line: Data, literal: Data?)]) -> [IMAPValue] {
        var stack: [[IMAPValue]] = [[]]
        for chunk in chunks {
            let line = [UInt8](chunk.line)
            var i = 0
            while i < line.count {
                switch line[i] {
                case 32: i += 1
                case 40: stack.append([]); i += 1
                case 41:
                    if stack.count > 1 {
                        let items = stack.removeLast()
                        stack[stack.count - 1].append(.list(items))
                    }
                    i += 1
                case 34:
                    var value = Data()
                    i += 1
                    while i < line.count, line[i] != 34 {
                        if line[i] == 92, i + 1 < line.count { i += 1 }
                        value.append(line[i])
                        i += 1
                    }
                    i += 1
                    stack[stack.count - 1].append(.data(value))
                default:
                    let start = i
                    var depth = 0
                    while i < line.count {
                        if line[i] == 91 { depth += 1 }
                        if line[i] == 93 { depth -= 1 }
                        if depth <= 0, line[i] == 32 || line[i] == 40 || line[i] == 41 { break }
                        i += 1
                    }
                    stack[stack.count - 1].append(.atom(String(decoding: line[start..<i], as: UTF8.self)))
                }
            }
            if let literal = chunk.literal { stack[stack.count - 1].append(.data(literal)) }
        }
        while stack.count > 1 {
            let items = stack.removeLast()
            stack[stack.count - 1].append(.list(items))
        }
        return stack[0]
    }
}

struct BodyStructure: Sendable {
    struct Leaf: Sendable {
        let section: String
        let type: String
        let parameters: [String: String]
        let contentID: String?
        let encoding: String
        let size: Int
        let disposition: String?
        let filename: String?
    }

    private(set) var leaves: [Leaf] = []

    init(_ value: IMAPValue) {
        if let items = value.items { walk(items, "", depth: 0) }
    }

    private mutating func walk(_ items: [IMAPValue], _ prefix: String, depth: Int) {
        guard depth < 50, let first = items.first else { return }
        if first.items != nil {
            for (i, part) in items.prefix(while: { $0.items != nil }).enumerated() {
                walk(part.items ?? [], prefix.isEmpty ? "\(i + 1)" : "\(prefix).\(i + 1)", depth: depth + 1)
            }
            return
        }
        guard items.count >= 7 else { return }
        let type = ((first.text ?? "text") + "/" + (items[1].text ?? "plain")).lowercased()
        let parameters = Self.pairs(items[2])
        var disposition: String?
        var filename: String?
        for item in items.dropFirst(7) {
            guard let pair = item.items, pair.count == 2, let kind = pair[0].text?.lowercased(),
                  kind == "attachment" || kind == "inline" else { continue }
            disposition = kind
            filename = MailText.parameter("filename", in: Self.pairs(pair[1]))
        }
        leaves.append(Leaf(
            section: prefix.isEmpty ? "1" : prefix, type: type, parameters: parameters,
            contentID: items[3].text?.trimmingCharacters(in: CharacterSet(charactersIn: "<> ")),
            encoding: items[5].text ?? "7bit", size: Int(items[6].text ?? "") ?? 0,
            disposition: disposition, filename: filename ?? MailText.parameter("name", in: parameters)))
    }

    private static func pairs(_ value: IMAPValue) -> [String: String] {
        let items = value.items ?? []
        var result: [String: String] = [:]
        for i in stride(from: 0, to: items.count - 1, by: 2) {
            if let name = items[i].text?.lowercased(), let text = items[i + 1].text { result[name] = text }
        }
        return result
    }

    var texts: [Leaf] {
        leaves.filter { leaf in
            leaf.type == "text/calendar" ||
            ["text/plain", "text/html"].contains(leaf.type) && leaf.disposition != "attachment" && leaf.filename == nil
        }
    }

    var parts: [MessagePart] {
        let shown = Set(texts.filter { $0.type != "text/calendar" }.map(\.section))
        return leaves.filter { !shown.contains($0.section) && !($0.type == "text/calendar" && $0.filename == nil) }.map {
            let fallback = $0.type == "message/rfc822" ? "Message.eml" : "Attachment"
            return MessagePart(section: $0.section, name: $0.filename ?? fallback, type: $0.type,
                               encoding: $0.encoding, size: $0.size, contentID: $0.contentID,
                               inline: $0.disposition == "inline")
        }
    }
}
