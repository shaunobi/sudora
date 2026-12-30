import Foundation

public enum HTMLText {
    private static let entities = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
                                   "copy": "©", "reg": "®", "trade": "™", "hellip": "…", "mdash": "—", "ndash": "–",
                                   "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "bull": "•", "middot": "·",
                                   "euro": "€", "pound": "£", "zwnj": "", "zwj": "", "shy": "", "eacute": "é"]

    public static func plain(_ html: String) -> String {
        var text = html.replacing(/(?is)<!--.*?-->/, with: "")
        text = text.replacing(/(?is)<(head|style|script|title)\b.*?<\/\1\s*>/, with: "")
        text = text.replacing(/\s+/, with: " ")
        text = text.replacing(/(?i)<br\b[^>]*>/, with: "\n")
        text = text.replacing(/(?i)<li\b[^>]*>/, with: "\n• ")
        text = text.replacing(/(?i)<\/?(p|div|tr|table|h[1-6]|ul|ol|blockquote|section|article|hr)\b[^>]*>/, with: "\n")
        text = text.replacing(/<[^>]*>/, with: "")
        text = text.replacing(/&(#[xX]?[0-9a-fA-F]+|[a-zA-Z]+);/) { match in
            let code = match.1
            guard code.first == "#" else { return entities[String(code)] ?? String(match.0) }
            let digits = code.dropFirst()
            let value = digits.first?.lowercased() == "x" ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
            return value.flatMap(Unicode.Scalar.init).map { String($0) } ?? ""
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.joined(separator: "\n").replacing(/\n{3,}/, with: "\n\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    public static func hasRemoteImages(_ html: String) -> Bool {
        html.contains(/(?i)(src|background|srcset)\s*=\s*["']?\s*(https?:)?\/\//)
            || html.contains(/(?i)url\(\s*["']?\s*(https?:)?\/\//)
    }

    private static func safe(_ html: String) -> String {
        html.replacing(/(?is)<script\b.*?<\/script\s*>/, with: "")
            .replacing(/(?i)<\/?(link|base|meta|iframe|object|embed|form|script)\b[^>]*>/, with: "")
    }

    static func fragment(_ html: String) -> String {
        safe(html).replacing(/(?is)<title\b.*?<\/title\s*>/, with: "")
            .replacing(/(?i)<!doctype[^>]*>|<\/?(html|head)\b[^>]*>/, with: "")
            .replacing(/(?i)<(\/?)body\b([^>]*)>/) { "<\($0.1)div\($0.2)>" }
    }

    static func linked(_ escaped: String) -> String {
        escaped.replacing(/https?:\/\/[^\s<>"]+[^\s<>".,;:!?)]/) { "<a href=\"\($0.0)\">\($0.0)</a>" }
    }

    public static func page(_ html: String, images: Bool, inline: [String: String] = [:], editable: Bool = false) -> String {
        var body = safe(html)
        for (id, data) in inline {
            body = body.replacingOccurrences(of: "cid:" + id, with: editable ? data + "#cid:" + id : data)
        }
        let sources = images ? "data: https: http:" : "data:"
        return """
        <!DOCTYPE html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src \(sources); style-src 'unsafe-inline'">
        <meta name="referrer" content="no-referrer"><meta name="viewport" content="width=device-width">
        <style>html,body{margin:0;padding:0;background:#fff;color:#1d1d1f;height:auto!important}
        body{font:16px/1.45 -apple-system,sans-serif;overflow-wrap:break-word;overflow-y:hidden}img{max-width:100%}
        blockquote{margin:0 0 0 8px;padding-left:12px;border-left:2px solid #c9ced6}
        body[contenteditable]{outline:none;caret-color:#00736c}</style></head><body\(editable ? " contenteditable=\"true\"" : "")>\(body)</body></html>
        """
    }

    public static func preview(_ text: String) -> String {
        let lines = text.split(separator: "\n").lazy.map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix(">") }
        return String(lines.prefix(12).joined(separator: " ").prefix(200))
    }
}
