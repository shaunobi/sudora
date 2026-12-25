import XCTest
import SudoraCore

final class AppGuessTests: XCTestCase {
    func testExplicitAppWinsOverMarkup() {
        let hint = AppGuess.classify(
            headers: ["uSER-aGENT": "Mozilla/5.0 (Macintosh) Thunderbird/128.0"],
            html: #"<p class="MsoNormal">Text</p>"#
        )
        XCTAssertEqual(hint.app, "Thunderbird")
        XCTAssertEqual(hint.confidence, "Likely")
        XCTAssertTrue(hint.evidence.contains("User-Agent"))
        XCTAssertEqual(AppGuess.classify(headers: ["x-mailer": "Mutt/2.2"]).app, "Mutt")
    }

    func testConflictingHeadersAndProviderAloneAreUnknown() {
        XCTAssertEqual(AppGuess.classify(headers: [
            "X-Mailer": "Outlook 16.0", "User-Agent": "Mutt/2.2"
        ]).app, "Unknown")
        XCTAssertEqual(AppGuess.classify(headers: [
            "Received": "via Gmail", "From": "a@gmail.example", "X-Mailer": "Outlookish"
        ]).app, "Unknown")
    }

    func testQuotedAndForwardedMarkupIsExcluded() {
        for marker in ["<blockquote>", "<div id='divRplyFwd'>",
                       "<div class='gmail_quote'>", "-----Original Message-----"] {
            let hint = AppGuess.classify(headers: [:], html: marker + "<p class='MsoNormal'>Text</p>")
            XCTAssertEqual(hint.app, "Unknown")
        }
    }

    func testWeakFormattingCluesRemainTentative() {
        let hint = AppGuess.classify(headers: [:], html: "<div CLASS='a gmail_default b'>Hi</div>")
        XCTAssertEqual(hint.app, "Gmail")
        XCTAssertEqual(hint.confidence, "Possible")
        XCTAssertEqual(AppGuess.classify(headers: [:], html: "gmail_default").app, "Unknown")
        XCTAssertEqual(AppGuess.classify(
            headers: [:], html: "<p class='not-gmail_default'>Hi</p>"
        ).app, "Unknown")
        XCTAssertEqual(AppGuess.classify(
            headers: [:], html: "<div class='gmail_default'><p class='MsoNormal'>Mixed</p></div>"
        ).app, "Unknown")
    }
}
