import Foundation
import XCTest
@testable import SudoraCore

struct PackedMail {
    enum Value { case long(Int), string8(String), unicode(String), binary([UInt8]), object([UInt8]), time(Date) }

    static func number(_ value: Int, _ size: Int) -> [UInt8] { (0..<size).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }

    static func attribute(_ level: Int, _ id: Int, _ data: [UInt8]) -> [UInt8] {
        number(level, 1) + number(id, 4) + number(data.count, 4) + data + number(data.reduce(0) { $0 + Int($1) }, 2)
    }

    static func properties(_ list: [(Int, Value)]) -> [UInt8] {
        func sized(_ type: Int, _ id: Int, _ data: [UInt8]) -> [UInt8] {
            number(type, 2) + number(id, 2) + number(1, 4) + number(data.count, 4) + data + [UInt8](repeating: 0, count: -data.count & 3)
        }
        let named = number(0x1F, 2) + number(0x8001, 2) + [UInt8](repeating: 7, count: 16) + number(1, 4) + number(6, 4)
            + [65, 0, 66, 0, 0, 0, 0, 0] + number(1, 4) + number(4, 4) + [67, 0, 0, 0]
        let several = number(0x1003, 2) + number(0x6001, 2) + number(3, 4) + [UInt8](repeating: 1, count: 12)
        return number(list.count + 2, 4) + named + several + list.flatMap { id, value in
            switch value {
            case .long(let value): number(3, 2) + number(id, 2) + number(value, 4)
            case .time(let date): number(0x40, 2) + number(id, 2) + number(Int((date.timeIntervalSince1970 + 11_644_473_600) * 10_000_000), 8)
            case .string8(let text): sized(0x1E, id, Array(text.data(using: .windowsCP1252)!) + [0])
            case .unicode(let text): sized(0x1F, id, Array(text.data(using: .utf16LittleEndian)!) + [0, 0])
            case .binary(let data): sized(0x102, id, data)
            case .object(let data): sized(0x0D, id, [UInt8](repeating: 9, count: 16) + data)
            }
        }
    }

    static func message(_ list: [(Int, Value)], _ attachments: [[UInt8]] = []) -> [UInt8] {
        number(0x223E9F78, 4) + number(1, 2) + attribute(1, 0x89006, number(0x10000, 4)) + attribute(1, 0x69007, number(1252, 8))
            + attribute(1, 0x69003, properties(list)) + attachments.flatMap { $0 }
    }

    static func file(_ title: String, _ data: [UInt8], _ list: [(Int, Value)] = []) -> [UInt8] {
        attribute(2, 0x69002, [UInt8](repeating: 0, count: 14)) + attribute(2, 0x18010, Array(title.utf8) + [0])
            + attribute(2, 0x6800F, data) + attribute(2, 0x69005, properties(list))
    }

    static func rtf(_ text: String) -> Value {
        .binary(number(text.utf8.count + 12, 4) + number(text.utf8.count, 4) + number(0x414C454D, 4) + number(0, 4) + Array(text.utf8))
    }

    static let page = #"{\rtf1\ansi\ansicpg1252\fromhtml1 \deff0{\fonttbl{\f0\fswiss Arial;}}{\*\generator x;}{\*\htmltag64 <p class="a\'22>}\htmlrtf {\b\htmlrtf0 Caf\'e9 {\*\htmltag84 &lt;}\u8364 ?1\htmlrtf\par}\htmlrtf0{\*\htmltag72 </p>}{\*\htmltag148 <img src="cid:pic@x">}{\*\mhtmltag148 <img src="no">}}"#

    static let sample = message([
        (0x0037, .unicode("Plans")), (0x1000, .string8("Café\r\nplain")), (0x1009, rtf(page))
    ], [
        file("BUDGET~1.XLS", Array("numbers".utf8), [(0x3707, .unicode("Größe 2027.xlsx")), (0x3705, .long(1))]),
        file("pic.png", [1, 2, 3], [(0x370E, .string8("image/png")), (0x3712, .string8("<pic@x>"))])
    ])
}

final class WinmailTests: XCTestCase {
    private func open(_ bytes: [UInt8]) -> Winmail? { Winmail(Data(bytes)) }

    func testFilesAndFormattedTextComeOut() throws {
        let mail = try XCTUnwrap(open(PackedMail.sample))
        XCTAssertTrue(mail.complete)
        XCTAssertEqual(mail.text, "Café\nplain")
        XCTAssertEqual(mail.html, "<p class=\"a\">Café &lt;€1</p><img src=\"cid:pic@x\">")
        XCTAssertEqual(mail.files.map(\.name), ["Größe 2027.xlsx", "pic.png"])
        XCTAssertEqual(mail.files.map(\.data), [Data("numbers".utf8), Data([1, 2, 3])])
        XCTAssertEqual(mail.files[0].type, "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet")
        XCTAssertEqual(mail.files[1].contentID, "pic@x")
        XCTAssertNil(open(Array("not one of these".utf8)))
    }

    func testCompressedRTF() throws {
        let packed: [UInt8] = [0x2d, 0, 0, 0, 0x2b, 0, 0, 0, 0x4c, 0x5a, 0x46, 0x75, 0xf1, 0xc5, 0xc7, 0xa7, 3, 0, 0x0a, 0, 0x72, 0x63, 0x70, 0x67,
                               0x31, 0x32, 0x35, 0x42, 0x32, 0x0a, 0xf3, 0x20, 0x68, 0x65, 0x6c, 9, 0, 0x20, 0x62, 0x77, 5, 0xb0, 0x6c, 0x64, 0x7d,
                               0x0a, 0x80, 0x0f, 0xa0]
        XCTAssertEqual(RichText.decompress(packed[...]).map { String(decoding: $0, as: UTF8.self) },
                       "{\\rtf1\\ansi\\ansicpg1252\\pard hello world}\r\n")
        XCTAssertNil(RichText.decompress(packed.prefix(30)))
        XCTAssertNil(RichText.decompress((packed.prefix(4) + [255, 255, 255, 255] + packed.dropFirst(8))[...]))
    }

    func testOutlookRichTextKeepsItsFormatting() {
        let rtf = #"{\rtf1\ansi{\fonttbl{\f0 Arial;}{\f1\fcharset204 Arial;}{\f2\fcharset2 Symbol;}}{\colortbl ;\red200\green0\blue0;}{\info{\title Hidden}}\pard Hi \b bold\b0  & {\cf1 red}\par\par{\f2\'b7}\tab {\f1\'cf\'f0}\u-10179 ?\u-8704 ?\par{\field{\*\fldinst{HYPERLINK "https://a.example/?a&b"}}{\fldrslt site}}{\field{\*\fldinst HYPERLINK "javascript:x()"}{\fldrslt bad}}{\pict\bin3 }}}}end}"#
        let html = RichText(Array(rtf.utf8)).html
        XCTAssertEqual(HTMLText.plain(html), "Hi bold & red\n\n• Пр😀\n\nsitebadend")
        XCTAssertTrue(html.contains("<span style=\"font-weight:bold;\">bold</span>"))
        XCTAssertTrue(html.contains("<span style=\"color:rgb(200,0,0);\">red</span>"))
        XCTAssertTrue(html.contains("<a href=\"https://a.example/?a&amp;b\">"))
        XCTAssertFalse(html.contains("javascript") || html.contains("Hidden"))
    }

    func testMessageInsideOpensAsMail() throws {
        let inner = PackedMail.message([(0x0037, .unicode("Déjà vu")), (0x0C1A, .unicode("Elena")), (0x0C1F, .unicode("elena@atlas.example")),
                                        (0x0039, .time(Date(timeIntervalSince1970: 1_700_000_000))), (0x1000, .unicode("Inside"))],
                                       [PackedMail.file("a.txt", Array("deep".utf8))])
        let mail = try XCTUnwrap(open(PackedMail.message([], [PackedMail.file("x", [], [(0x3705, .long(5)), (0x3701, .object(inner))])])))
        XCTAssertTrue(mail.complete)
        XCTAssertEqual(mail.files.map(\.name), ["Déjà vu.eml"])
        XCTAssertEqual(mail.files[0].type, "message/rfc822")
        let text = String(decoding: mail.files[0].data, as: UTF8.self)
        for part in ["From: \"Elena\" <elena@atlas.example>", "Date: Tue, 14 Nov 2023 22:13:20 +0000", "Inside", "filename=\"a.txt\"",
                     Data("deep".utf8).base64EncodedString()] { XCTAssertTrue(text.contains(part), part) }
    }

    func testNamesAndTypesFromStrangersAreCleaned() throws {
        let bad = ["../../.ssh/config", #"C:\Users\x\run.bat"#, "..", "invoice\u{202E}fdp.exe", "a\r\nb.txt", String(repeating: "é", count: 900) + ".pdf"]
        let mail = try XCTUnwrap(open(PackedMail.message([], bad.map {
            PackedMail.file("x", [1], [(0x3707, .unicode($0)), (0x370E, .unicode("text/html\r\nBcc: x@y.example")), (0x3712, .unicode("a\"><script>"))])
        })))
        XCTAssertEqual(mail.files.prefix(5).map(\.name), ["config", "run.bat", "Attachment", "invoicefdp.exe", "ab.txt"])
        XCTAssertTrue(mail.files[5].name.hasSuffix(".pdf") && mail.files[5].name.utf8.count <= 200)
        for file in mail.files {
            XCTAssertFalse(file.type.contains("\n"))
            XCTAssertNil(file.contentID)
        }
    }

    func testDamagedAndHostileFilesNeverCrash() throws {
        let nested = (0..<30).reduce(PackedMail.sample) { inner, _ in
            PackedMail.message([], [PackedMail.file("x", [], [(0x3705, .long(5)), (0x3701, .object(inner))])])
        }
        XCTAssertEqual(open(nested)?.complete, false)
        XCTAssertEqual(open(PackedMail.message([], (0..<5000).map { PackedMail.file("\($0)", [1]) }))?.files.count, 200)
        XCTAssertNotNil(open(PackedMail.message([(0x1009, PackedMail.rtf(String(repeating: "{\\b", count: 200_000)))])))
        XCTAssertNotNil(open(PackedMail.message([(0x1009, PackedMail.rtf("{\\rtf1\\u99999999999 \\'g\\bin999999999 "))])))

        let first = try XCTUnwrap(open(PackedMail.sample.dropLast(40)))
        XCTAssertFalse(first.complete)
        XCTAssertEqual(first.files.first?.data, Data("numbers".utf8))
        for end in 0..<PackedMail.sample.count { _ = open(Array(PackedMail.sample.prefix(end))) }
        var seed: UInt64 = 42
        func random(_ limit: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(seed >> 33) % limit
        }
        for _ in 0..<8000 {
            var bytes = PackedMail.sample
            for _ in 0...random(6) { bytes[6 + random(bytes.count - 6)] = [0, 255, 127, 128, 92, 123, UInt8(random(256))][random(7)] }
            for file in open(bytes)?.files ?? [] { XCTAssertFalse(file.name.contains("/") || file.name.isEmpty) }
        }
    }
}
