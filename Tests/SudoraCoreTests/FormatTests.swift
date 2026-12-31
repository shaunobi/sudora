import Foundation
import XCTest
@testable import SudoraCore

final class FormatTests: XCTestCase {
    func testHeadersAndCharsets() {
        XCTAssertEqual(MailText.words("=?UTF-8?Q?Caf=C3=A9_?= =?utf-8?B?4oCUIG1lbnU=?= now"), "Café — menu now")
        XCTAssertEqual(MailText.words("=?iso-8859-1?q?J=F6rg?="), "Jörg")
        XCTAssertEqual(MailText.words("=?utf-8?B?w?= broken"), " broken")
        XCTAssertEqual(MailText.folderName("INBOX.Entw&APw-rfe &- more"), "INBOX.Entwürfe & more")
        XCTAssertEqual(MailText.string(Data([0x93, 0x68, 0x69, 0x94]), charset: ""), "“hi”")
        XCTAssertEqual(MailText.parameter("filename", in: ["filename*0*": "utf-8''r%C3%A9", "filename*1": "sum.pdf"]), "résum.pdf")
        XCTAssertEqual(MailText.date("Thu, 23 Apr 2026 10:42:00 -0400 (EDT)"), MailText.date("23 Apr 2026 14:42:00 +0000"))
        XCTAssertEqual(String(decoding: MailText.quotedPrintable(Data("a=\r\nb=3D=\nc".utf8)), as: UTF8.self), "ab=c")
    }

    func testAddressLists() {
        let list = Address.list("\"Park, Elena\" <elena@atlas.example>, robin@studio.example, Team: a@b.example (Al), Bo <bo@b.example>;")
        XCTAssertEqual(list.map(\.email), ["elena@atlas.example", "robin@studio.example", "a@b.example", "bo@b.example"])
        XCTAssertEqual(list[0].name, "Park, Elena")
        XCTAssertEqual(Address.list(Outgoing.join(list)), list)
        XCTAssertFalse(Address(email: "x@y.example\r\nBcc: z@y.example").isValid)
    }

    func testBodyStructureNumbersNestedParts() {
        let line = #"(((("text" "plain" ("charset" "utf-8") NIL NIL "7bit" 5 1)("text" "html" NIL NIL NIL "base64" 9 1) "alternative")("image" "png" ("name" "a.png") "<pic@x>" NIL "base64" 88 NIL ("inline" ("filename" "a.png"))) "related")("application" "pdf" NIL NIL NIL "base64" 99 NIL ("attachment" ("filename" "b.pdf"))) "mixed")"#
        let value = IMAPValue.parse([(Data(line.utf8), nil)])[0]
        let structure = BodyStructure(value)
        XCTAssertEqual(structure.texts.map(\.section), ["1.1.1", "1.1.2"])
        XCTAssertEqual(structure.parts.map(\.section), ["1.2", "2"])
        XCTAssertEqual(structure.parts[0].contentID, "pic@x")
    }

    func testDesignedMailCannotLoadAnythingUntilAllowed() {
        let html = #"<base href="https://t.example/"><link rel=stylesheet href=//t.example/a.css><script>x()</script><iframe src=x></iframe><img src="https://t.example/p.gif"><img src="cid:pic@x">"#
        XCTAssertTrue(HTMLText.hasRemoteImages(html))
        XCTAssertFalse(HTMLText.hasRemoteImages("<img src=\"cid:a\"><a href=\"https://a.example\">x</a>"))
        let page = HTMLText.page(html, images: false, inline: ["pic@x": "data:image/png;base64,AA"])
        XCTAssertTrue(page.contains("img-src data:;"))
        for tag in ["<base", "<link", "<script", "<iframe"] { XCTAssertFalse(page.contains(tag), tag) }
        XCTAssertTrue(page.contains("src=\"data:image/png;base64,AA\""))
        XCTAssertEqual(HTMLText.plain("<style>p{}</style><p>One &amp; two</p><p>Three&#8217;s<br>four</p>"), "One & two\n\nThree’s\nfour")
    }

    func testOutgoingMessageKeepsBccPrivateAndBlocksHeaderInjection() throws {
        var draft = Draft()
        draft.to = "Jörg <jo@b.example>"
        draft.bcc = "secret@b.example"
        draft.subject = "Grüße\r\nX-Evil: yes"
        draft.body = "Hi — ok\n.\n> old\nhttps://a.example/x."
        let message = try Outgoing.message(draft, from: Address(name: "Robin", email: "robin@studio.example"))
        let text = String(decoding: message.data, as: UTF8.self)
        XCTAssertFalse(text.contains("secret"))
        XCTAssertTrue(String(decoding: message.copy, as: UTF8.self).contains("secret"))
        XCTAssertEqual(message.recipients, ["jo@b.example", "secret@b.example"])
        XCTAssertFalse(text.contains("\r\nX-Evil"))
        XCTAssertTrue(text.contains("text/plain") && text.contains("text/html"))
        XCTAssertTrue(Outgoing.html(draft.body).contains("<a href=\"https://a.example/x\">"))
        XCTAssertTrue(Outgoing.html("> old <b>").contains("old &lt;b&gt;"))
    }

    func testReviewCatchesMistakes() {
        var draft = Draft()
        draft.to = "elena@atlas.example, broken@"
        draft.body = "See attached.\n\nOn Monday, X wrote:\n> hi"
        let review = Outgoing.review(draft, newestReply: Date.now.addingTimeInterval(60))
        XCTAssertFalse(review.blocking.isEmpty)
        XCTAssertEqual(review.warnings.count, 3)
        draft.to = "elena@atlas.example"
        draft.subject = "Hi"
        draft.body = "Thanks\n> attached"
        XCTAssertEqual(Outgoing.review(draft, newestReply: nil), .init())
        XCTAssertFalse(Outgoing.review(Draft(), newestReply: nil).blocking.isEmpty)
    }

    func testReplyAllLeavesYouOutAndHonorsReplyTo() throws {
        let message = try XCTUnwrap(SampleMail().threads.first?.messages.first)
        var content = MessageContent()
        content.subject = "RE: Fwd: Plan"
        content.messageID = "m2@x"
        content.references = ["m1@x"]
        content.replyTo = [Address(email: "list@b.example")]
        content.to = [Address(email: "Robin@studio.example"), Address(email: "c@b.example")]
        content.text = "Line"
        let draft = Outgoing.draft(.replyAll, to: message, content: content, own: "robin@studio.example")
        XCTAssertEqual([draft.to, draft.cc, draft.subject], ["list@b.example", "c@b.example", "Re: Plan"])
        XCTAssertEqual(draft.references, ["m1@x", "m2@x"])
        XCTAssertEqual(draft.body, "")
        XCTAssertTrue(draft.text.hasSuffix("wrote:\n> Line"))
        XCTAssertTrue(draft.isBlank, "A reply with nothing written isn’t worth keeping.")
        XCTAssertEqual(Outgoing.endOfWriting(in: draft.text), draft.text.startIndex, "Writing starts above the quoted message.")
        let edited = "Yes.\n" + draft.text
        XCTAssertEqual(String(edited[..<Outgoing.endOfWriting(in: edited)]), "Yes.")
        XCTAssertEqual(Outgoing.endOfWriting(in: "Hi "), "Hi ".index("Hi ".startIndex, offsetBy: 2))
    }

    func testFormattedWritingBecomesHTMLAndPlainText() {
        var bold = Writing.Run("bold & <b>")
        bold.bold = true
        var site = Writing.Run("our site")
        site.link = "https://a.example/?q=\"x\""
        let writing = Writing([
            .init([.init("Hi "), bold]), .init([.init("one")], lists: [.bullet]), .init([.init("deep")], lists: [.bullet, .number]),
            .init([.init("deeper")], lists: [.bullet, .number]), .init([.init("two")], lists: [.bullet]),
            .init([.init("first")], lists: [.number]), .init([]), .init([site]), .init([])
        ])
        XCTAssertEqual(writing.text, "Hi bold & <b>\n• one\n   1. deep\n   2. deeper\n• two\n1. first\n\nour site <https://a.example/?q=\"x\">\n")
        XCTAssertEqual(writing.html.replacingOccurrences(of: "\n", with: ""), "<div>Hi <b>bold &amp; &lt;b&gt;</b></div>"
            + "<ul><li>one<ol><li>deep</li><li>deeper</li></ol></li><li>two</li></ul><ol><li>first</li></ol><div><br></div>"
            + "<div><a href=\"https://a.example/?q=&quot;x&quot;\">our site</a></div>")
        XCTAssertFalse(writing.isPlain)
        XCTAssertTrue(Writing(plain: "a\n\nb").isPlain)
        XCTAssertEqual(Writing(plain: "a\n\nb").text, "a\n\nb")
        XCTAssertEqual(["a.example/x", "me@a.example", "http://b.example", "javascript:alert(1)", "two words", ""].map(Writing.link),
                       ["https://a.example/x", "mailto:me@a.example", "http://b.example", nil, nil, nil])
    }

    func testQuotedOriginalKeepsItsLookAndPictures() throws {
        let message = try XCTUnwrap(SampleMail().threads.first?.messages.first)
        var content = MessageContent()
        content.text = "Line"
        content.html = "<html><head><title>T</title><style>p{color:red}</style></head><body bgcolor=\"#eee\"><p>Line</p><img src=\"cid:pic@x\"><script>bad()</script></body></html>"
        var draft = Outgoing.draft(.reply, to: message, content: content, own: "robin@studio.example")
        XCTAssertTrue(draft.isBlank)
        let picture = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        try Data("pixels".utf8).write(to: picture)
        defer { try? FileManager.default.removeItem(at: picture) }
        draft.quote?.pictures = [.init(id: "pic@x", file: .init(url: picture, type: "image/png"))]
        draft.body = "Yes."
        let page = draft.html
        for kept in ["<style>p{color:red}</style>", "<div bgcolor=\"#eee\"><p>Line</p>", "cid:pic@x", "blockquote", "wrote:"] { XCTAssertTrue(page.contains(kept), kept) }
        for gone in ["<html", "<body", "<title", "bad()"] { XCTAssertFalse(page.contains(gone), gone) }
        let sent = String(decoding: try Outgoing.message(draft, from: Address(email: "robin@studio.example")).data, as: UTF8.self)
        XCTAssertTrue(sent.contains("multipart/related") && sent.contains("Content-ID: <pic@x>") && sent.contains("> Line"))
        draft.quote = nil
        XCTAssertFalse(draft.html.contains("Line"))
    }

    func testSignatureGoesBetweenTheWritingAndTheQuote() throws {
        let message = try XCTUnwrap(SampleMail().threads.first?.messages.first)
        var content = MessageContent()
        (content.text, content.html) = ("Line", "<p>Line</p>")
        var signature = Signature()
        XCTAssertTrue(signature.isEmpty)
        signature.writing = Writing(plain: "Robin <Studio>\nExample 1")
        XCTAssertFalse(signature.isEmpty)
        var draft = Outgoing.draft(.reply, to: message, content: content, own: "robin@studio.example")
        draft.signature = signature
        XCTAssertTrue(draft.isBlank, "A signature isn’t writing.")
        draft.body = "Yes."
        XCTAssertTrue(draft.text.hasPrefix("Yes.\n\nRobin <Studio>\nExample 1\n\nOn "))
        let order = try ["Yes.", "Robin &lt;Studio&gt;", "wrote:", "<p>Line</p>"].map { try XCTUnwrap(draft.html.range(of: $0)).lowerBound }
        XCTAssertEqual(order, order.sorted())
        XCTAssertEqual(try JSONDecoder().decode(Draft.self, from: JSONEncoder().encode(draft)), draft)
        draft.quote = nil
        XCTAssertEqual(draft.text, "Yes.\n\n-- \nRobin <Studio>\nExample 1")
        XCTAssertTrue(draft.html.contains("-- <br>"))
        draft.signature = nil
        XCTAssertEqual(draft.text, "Yes.")
    }

    func testSignatureCanBeYourOwnHTML() {
        var signature = Signature()
        signature.writing = Writing(plain: "Robin")
        signature.useHTML(true)
        XCTAssertEqual(signature.source, "<div>Robin</div>\n", "HTML starts from the formatted text.")
        signature.source = "<html><body><p style=\"color:red\">Robin</p><script>bad()</script></body></html>"
        XCTAssertTrue(signature.page(aboveQuote: true).contains("<p style=\"color:red\">Robin</p>"))
        XCTAssertFalse(signature.page(aboveQuote: true).contains("bad()"))
        XCTAssertEqual(signature.text, "Robin")
        signature.source = "<img src=\"https://a.example/logo.png\">"
        XCTAssertFalse(signature.isEmpty)
        signature.source = "<p> </p>"
        XCTAssertTrue(signature.isEmpty)
        signature.useHTML(false)
        XCTAssertEqual(signature.text, "Robin")
    }

    func testPlainDraftsFromEarlierVersionsStillOpen() throws {
        let message = try XCTUnwrap(SampleMail().threads.first?.messages.first)
        var content = MessageContent()
        (content.text, content.html) = ("Line\n> older", "<p>Line</p>")
        let quote = try XCTUnwrap(Outgoing.draft(.reply, to: message, content: content, own: "").quote)
        let old = Data(#"{"id":"\#(UUID().uuidString)","to":"a@b.example","cc":"","bcc":"","subject":"Re: Plan","body":"","files":[],"references":[],"started":0}"#.utf8)
        var draft = try JSONDecoder().decode(Draft.self, from: old)
        draft.body = "Yes.\n\n" + quote.intro + "\n> Line\n>> older"
        let sent = draft.text
        var edited = draft
        edited.body += "\nadded below"
        draft.restoreQuote(of: message, content: content)
        XCTAssertEqual(draft.body, "Yes.")
        XCTAssertEqual(draft.quote, quote)
        XCTAssertEqual(draft.text, sent)
        let kept = edited
        edited.restoreQuote(of: message, content: content)
        XCTAssertEqual(edited, kept, "Writing inside the quote is never moved or lost.")
    }

    static let invitation = """
    BEGIN:VCALENDAR\r
    METHOD:REQUEST\r
    BEGIN:VTIMEZONE\r
    TZID:Eastern Standard Time\r
    END:VTIMEZONE\r
    BEGIN:VEVENT\r
    UID:meet-1\r
    SEQUENCE:2\r
    SUMMARY:Plan\\, review\r
    DTSTART;TZID="Eastern Standard Time":20260601T093000\r
    DTEND;TZID="Eastern Standard Time":20260601T100000\r
    ORGANIZER;CN=Robin:mailto:robin@studio.example\r
    ATTENDEE;CN="Robin; D";PARTSTAT=NEEDS-ACTION;RSVP=TRUE:mailto:Robin@studio\r
     .example\r
    ATTENDEE:mailto:elena@atlas.example\r
    END:VEVENT\r
    END:VCALENDAR\r
    """

    func testInvitationAnswersKeepTheMeetingAndOnlyChangeYou() throws {
        let invitation = try XCTUnwrap(Invitation(Self.invitation))
        XCTAssertTrue(invitation.isRequest)
        XCTAssertEqual(invitation.title, "Plan, review")
        XCTAssertEqual(invitation.guests, 2)
        XCTAssertEqual(invitation.start, MailText.date("1 Jun 2026 13:30:00 +0000"))
        let stored = invitation.stored(own: "robin@studio.example", answer: .accept, existing: nil)
        XCTAssertFalse(stored.contains("METHOD"))
        XCTAssertTrue(stored.contains("ATTENDEE;PARTSTAT=ACCEPTED:mailto:robin@studio.example"))
        XCTAssertTrue(stored.contains("ATTENDEE:mailto:elena@atlas.example"))
        XCTAssertFalse(stored.contains("NEEDS-ACTION"))
        XCTAssertTrue(stored.contains("ORGANIZER;CN=Robin;SCHEDULE-AGENT=CLIENT:mailto:"))
        let reply = invitation.reply(own: "robin@studio.example", answer: .decline)
        XCTAssertTrue(reply.contains("METHOD:REPLY") && reply.contains("PARTSTAT=DECLINED") && reply.contains("SEQUENCE:2"))
        XCTAssertFalse(reply.contains("elena"))
    }

    func testOneChangedMeetingDoesNotReplaceItsSeries() throws {
        let series = "BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:s\r\nRRULE:FREQ=WEEKLY\r\nSUMMARY:Series\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n"
        let one = "BEGIN:VCALENDAR\r\nMETHOD:REQUEST\r\nBEGIN:VEVENT\r\nUID:s\r\nRECURRENCE-ID:20260601T093000Z\r\nSUMMARY:Moved\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n"
        let invitation = try XCTUnwrap(Invitation(one))
        let first = invitation.stored(own: "a@b.example", answer: .accept, existing: series)
        XCTAssertTrue(first.contains("RRULE:FREQ=WEEKLY") && first.contains("Moved"))
        let second = invitation.stored(own: "a@b.example", answer: .decline, existing: first)
        XCTAssertEqual(second.components(separatedBy: "BEGIN:VEVENT").count, 3)
    }

    func testEditedOriginalKeepsPicturesAndCountsAsWriting() {
        var quote = Quote(intro: "Dee wrote:", text: "Plan", html: "<h1>Plan</h1><img src=\"cid:logo@x\"><img src=\"https://a.example/p.png\">", forwarded: false)
        let page = HTMLText.page(quote.original, images: false, inline: ["logo@x": "data:image/png;base64,AAAA"], editable: true)
        XCTAssertTrue(page.contains("data:image/png;base64,AAAA#cid:logo@x"))
        XCTAssertTrue(page.contains("https://a.example/p.png"))
        quote.edit("<h1>Plan</h1><p>Agreed</p><img src=\"data:image/png;base64,AAAA#cid:logo@x\">")
        XCTAssertEqual(quote.html, "<h1>Plan</h1><p>Agreed</p><img src=\"cid:logo@x\">")
        XCTAssertTrue(quote.text.contains("Agreed"))
        XCTAssertEqual(quote.edited, true)
    }

    func testPicturesAreSentInTheText() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try Data([1, 2, 3]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        var draft = Draft()
        (draft.to, draft.subject) = ("a@b.example", "Hi")
        draft.rich = Writing([.init([.init(.init(id: "p1@sudora", file: .init(url: url, type: "image/png"), width: 640))])])
        draft.body = draft.rich!.text
        XCTAssertFalse(draft.isBlank)
        XCTAssertEqual(draft.body, "[\(url.lastPathComponent)]")
        XCTAssertEqual(try JSONDecoder().decode(Draft.self, from: JSONEncoder().encode(draft)), draft)
        let sent = String(decoding: try Outgoing.message(draft, from: Address(name: "", email: "me@b.example")).data, as: UTF8.self)
        XCTAssertTrue(sent.contains("Content-ID: <p1@sudora>"))
        XCTAssertTrue(sent.contains("cid:p1@sudora"))
        XCTAssertTrue(sent.contains("AQID"))
        try FileManager.default.removeItem(at: url)
        XCTAssertFalse(Outgoing.review(draft, newestReply: nil).blocking.isEmpty)
    }

    func testDraftsWithoutPicturesStillDecode() throws {
        let old = #"{"paragraphs":[{"lists":[],"runs":[{"text":"Hi","bold":true,"italic":false,"underline":false,"strike":false}]}]}"#
        XCTAssertEqual(try JSONDecoder().decode(Writing.self, from: Data(old.utf8)).text, "Hi")
        let picture = #"{"id":"a@b","file":{"url":"file:///tmp/a.png","type":"image/png"}}"#
        XCTAssertNil(try JSONDecoder().decode(Quote.Picture.self, from: Data(picture.utf8)).width)
    }

    func testReplyPrefixesAreLeftOutOfSubjects() {
        for subject in ["Plan", "Re: Plan", "RE:Fwd: re : Plan ", "AW: WG: Fw: Plan", "Re[2]: Plan"] { XCTAssertEqual(Outgoing.bare(subject), "Plan", subject) }
        for subject in ["Note: Plan", "Re[x]: Plan", "Review: Re: Plan"] { XCTAssertEqual(Outgoing.bare(subject), subject) }
    }
}
