import Foundation
import XCTest
@testable import SudoraCore

final class QuotedTextTests: XCTestCase {
    private func content(html: String? = nil, _ text: String = "") -> MessageContent {
        var content = MessageContent()
        (content.html, content.text) = (html, text.isEmpty ? html.map(HTMLText.plain) ?? "" : text)
        return content
    }

    private let original = "<div>Hi Robin,</div><div><br></div><div>The venue is booked for May. Shall we order the caf&eacute; lunch?</div><div>Ada</div>"
    private let heading = "On Mon, Dec 28, 2026 at 12:41 PM Ada Lund &lt;<a href=\"mailto:ada@d.example\">ada@d.example</a>&gt; wrote:"

    private func found(_ html: String) -> QuotedText? { QuotedText.find(in: content(html: html), quoting: [content(html: original)]) }

    func testFoldsAnUnchangedQuoteFromEachMailApp() throws {
        let gmail = "<div dir=\"ltr\">Yes!<img src=\"cid:new\"></div><br><div class=\"gmail_quote\"><div class=\"gmail_attr\">\(heading)<br></div><blockquote>\(original.replacingOccurrences(of: "&eacute;", with: "é"))</blockquote></div>"
        let outlook = "<p>Yes!</p><div style=\"border-top:solid\"><p><b>From:</b> Ada Lund &lt;ada@d.example&gt;<br><b>Sent:</b> Monday 12:41<br><b>To:</b> Robin<br><b>Subject:</b> Venue</p></div>\(original)"
        let warned = outlook.replacingOccurrences(of: original, with: "<table><tr><td>CAUTION: This email is from an external sender. Do not click links.</td></tr></table>\(original)")
        let apple = "<div>Yes!</div><blockquote type=\"cite\"><div>\(heading)</div>\(original)</blockquote>"
        let german = "<div>Yes!</div><div>Am 28.12.2026 schrieb Ada Lund:</div><blockquote>\(original)</blockquote>"
        for (html, rest) in [(gmail, "Yes!"), (outlook, "Yes!"), (warned, "Yes!"), (apple, "Yes!"), (german, "Yes!\n\nAm 28.12.2026 schrieb Ada Lund:")] {
            let fold = try XCTUnwrap(found(html), html)
            XCTAssertEqual(fold.before + fold.quote + fold.after, html)
            XCTAssertEqual(HTMLText.plain(fold.before + fold.after), rest)
        }
        let below = try XCTUnwrap(found("<div>\(heading)</div><blockquote>\(original)</blockquote><div>- Agreed. $5 each</div>"))
        XCTAssertEqual(HTMLText.plain(below.before + below.after), "- Agreed. $5 each")
    }

    func testFoldsPlainTextQuotesThatWereWrapped() throws {
        let first = content("Hi Robin,\n\nThe venue is booked for May. Shall we order the lunch? See https://a.example/x?y=1\n\nAda")
        let reply = content("Yes!\n\nOn Dec 28, 2026, Ada Lund wrote:\n> Hi Robin,\n>\n> The venue is booked for May. Shall we\n> order the lunch? See https://a.example/x?y=1\n>\n> Ada\n")
        let fold = try XCTUnwrap(QuotedText.find(in: reply, quoting: [first]))
        XCTAssertEqual(fold.before, "Yes!\n\n")
        XCTAssertEqual(fold.after, "")
        let next = content("Done.\n\nOn Dec 29, 2026, Robin wrote:\n" + reply.text.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n"))
        XCTAssertEqual(QuotedText.find(in: next, quoting: [reply, first])?.before, "Done.\n\n")
        XCTAssertNil(QuotedText.find(in: next, quoting: [first]), "The message in between is missing, so its text stays.")
    }

    func testShowsAQuoteThatWasEditedOrIsUnknown() {
        let quote = { (body: String) in "<div>See below.</div><div>\(self.heading)</div><blockquote>\(body)</blockquote>" }
        XCTAssertNotNil(found(quote(original)))
        let edits = [
            original.replacingOccurrences(of: "<div>Ada</div>", with: "<div style=\"color:red\">ok</div><div>Ada</div>"),
            original.replacingOccurrences(of: "<div>Ada</div>", with: "<div>👍</div><div>Ada</div>"),
            original.replacingOccurrences(of: "<div>Ada</div>", with: "<div>Да</div><div>Ada</div>"),
            original.replacingOccurrences(of: "<div>Ada</div>", with: "<img src=\"cid:n\"><div>Ada</div>"),
            original.replacingOccurrences(of: "<div>Ada</div>", with: "<div>https://b.example</div><div>Ada</div>"),
            original.replacingOccurrences(of: "for May", with: "for <s>May</s>"),
            original.replacingOccurrences(of: "for May", with: "for June"),
            "<div>Agreed, thanks</div>" + original
        ]
        for body in edits { XCTAssertNil(found(quote(body)), body) }
        XCTAssertNil(QuotedText.find(in: content(html: quote(original)), quoting: []))
        XCTAssertNil(QuotedText.find(in: content(html: quote(original)), quoting: [content("Something else entirely")]))
        XCTAssertNil(found("<div>Hi Robin, the venue is fine.</div>"))
        let between = "<div>\(heading)</div><blockquote><div>Hi Robin,</div></blockquote><div>Hello</div><blockquote>\(original.dropFirst(20))</blockquote>"
        XCTAssertNil(found(between))
    }

    func testForwardStaysInItsThread() throws {
        let message = try XCTUnwrap(SampleMail().threads.first?.messages.first)
        var first = content("The invoice")
        (first.messageID, first.references) = ("b@x", ["a@x"])
        var draft = Outgoing.draft(.forward, to: message, content: first, own: "robin@studio.example")
        XCTAssertEqual(draft.references, ["a@x", "b@x"])
        XCTAssertNil(draft.inReplyTo)
        XCTAssertTrue(draft.isBlank)
        draft.to = "ada@example.com"
        XCTAssertFalse(draft.isBlank, "A forward needs no words of its own.")
        let own = Address(email: "robin@studio.example")
        let rows = try SampleMail().threads.adding([draft], own: own, startingThreads: true)
        XCTAssertEqual(rows.count, 18)
        XCTAssertTrue(rows[0].messages.contains { $0.id == draft.key(own: own.email) })
        XCTAssertNotNil(QuotedText.find(in: draft.content, quoting: [first]))
    }
}
