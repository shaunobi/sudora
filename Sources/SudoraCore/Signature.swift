import Foundation

public struct Signature: Codable, Hashable, Sendable {
    public var writing = Writing(plain: "")
    public var source = ""
    public var usesHTML = false

    public init() {}

    public var isEmpty: Bool {
        text.allSatisfy(\.isWhitespace) && !(usesHTML && source.contains(/(?i)<img\b/))
    }

    public mutating func useHTML(_ on: Bool) {
        if on, source.isEmpty, !isEmpty { source = writing.html }
        usesHTML = on
    }

    var text: String { usesHTML ? HTMLText.plain(source) : writing.text.trimmingCharacters(in: .whitespacesAndNewlines) }

    // Separator line: https://www.rfc-editor.org/rfc/rfc3676#section-4.3
    func text(aboveQuote: Bool) -> String { (aboveQuote ? "" : "-- \n") + text }

    public func page(aboveQuote: Bool) -> String {
        "<div style=\"\(Draft.font)\">" + (aboveQuote ? "" : "-- <br>\n") + (usesHTML ? HTMLText.fragment(source) : writing.html) + "</div>"
    }
}
