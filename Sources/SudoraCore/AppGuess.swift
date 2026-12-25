import Foundation

public struct AppGuess: Codable, Equatable, Sendable {
    public let app: String
    public let confidence: String
    public let evidence: String

    public static func classify(headers: [String: String], html: String = "") -> Self {
        var hints: [(app: String, field: String)] = []
        for (name, value) in headers {
            let field = name.lowercased()
            guard field == "x-mailer" || field == "user-agent",
                  let app = product(value) else { continue }
            hints.append((app, field == "x-mailer" ? "X-Mailer" : "User-Agent"))
        }
        if let first = hints.first {
            guard hints.allSatisfy({ $0.app == first.app }) else {
                return unknown("Sending app headers disagree.")
            }
            let fields = Set(hints.map { $0.field }).sorted().joined(separator: " and ")
            return Self(app: first.app, confidence: "Likely",
                        evidence: "\(first.app) was named in \(fields). Headers are unverified.")
        }

        var lead = String(decoding: html.utf8.prefix(8192), as: UTF8.self).lowercased()
        for boundary in ["<blockquote", "gmail_quote", "divrplyfwd", "moz-cite-prefix",
                         "outlookmessageheader", "forwarded message", "original message",
                         "<!--", "<script"] {
            if let index = lead.range(of: boundary)?.lowerBound {
                lead = String(lead[..<index])
            }
        }
        let styles = [
            ("gmail_default", "Gmail"),
            ("msonormal", "Outlook"),
            ("moz-text-html", "Thunderbird"),
            ("apple-interchange-newline", "Apple Mail")
        ]
        let matches = styles.filter { style in
            let pattern = #"<[a-z][^<>]*\sclass\s*=\s*["'](?:[^"'<>]*\s)?"#
                + style.0 + #"(?=["'\s])"#
            return lead.range(of: pattern, options: .regularExpression) != nil
        }
        if matches.count == 1, let (style, name) = matches.first {
            return Self(app: name, confidence: "Possible",
                        evidence: "The \(style) HTML class is a clue. Copied formatting can be misleading.")
        }
        return unknown(matches.isEmpty ? "No recognizable sending app clues." : "Mixed formatting clues.")
    }

    private static func unknown(_ reason: String) -> Self {
        Self(app: "Unknown", confidence: "Unknown", evidence: reason)
    }

    private static func product(_ header: String) -> String? {
        let value = String(decoding: header.utf8.prefix(512), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let products = [
            ("apple mail", "Apple Mail"), ("iphone mail", "iOS Mail"),
            ("ipad mail", "iOS Mail"), ("ios mail", "iOS Mail"),
            ("microsoft outlook", "Outlook"), ("microsoft-macoutlook", "Outlook"),
            ("outlook", "Outlook"), ("mozilla thunderbird", "Thunderbird"),
            ("thunderbird", "Thunderbird"), ("gmail", "Gmail"), ("mutt", "Mutt"),
            ("neomutt", "NeoMutt"), ("spark", "Spark"), ("superhuman", "Superhuman"),
            ("airmail", "Airmail"), ("postbox", "Postbox"), ("em client", "eM Client")
        ]
        for (token, app) in products where value.hasPrefix(token) {
            let rest = value.dropFirst(token.count)
            if rest.isEmpty || rest.first.map({ " /(;".contains($0) }) == true { return app }
        }
        if value.hasPrefix("mozilla/"), value.contains(" thunderbird/") { return "Thunderbird" }
        return nil
    }
}
