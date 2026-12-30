import Foundation
import XCTest
@testable import SudoraCore

final class ReleaseNotesTests: XCTestCase {
    private func notes(_ days: KeyValuePairs<String, [String]>) throws -> [ReleaseNotes] {
        let rows = days.map { day, titles in ["date": day, "notes": titles.map { ["title": $0, "text": "Text"] }] as [String: Any] }
        return try JSONDecoder().decode([ReleaseNotes].self, from: JSONSerialization.data(withJSONObject: rows))
    }

    private let account = AccountSettings(name: "Robin Davis", email: "robin@studio.example", user: "robin@studio.example",
                                          incoming: Server(host: "localhost", port: 993, security: .tls),
                                          outgoing: Server(host: "localhost", port: 465, security: .tls))

    private func titles(_ notes: [ReleaseNotes]) -> [[String]] { notes.map { $0.notes.map(\.title) } }

    func testTheFileIsCompleteAndNewestFirst() {
        let all = ReleaseNotes.all
        XCTAssertFalse(all.isEmpty)
        XCTAssertEqual(all.map(\.date), Set(all.map(\.date)).sorted(by: >))
        for release in all {
            XCTAssertNotNil(release.day, release.date)
            XCTAssertFalse(release.notes.isEmpty, release.date)
            XCTAssertEqual(Set(release.keys).count, release.notes.count, release.date)
            for note in release.notes { XCTAssertFalse(note.title.isEmpty || note.text.isEmpty, release.date) }
        }
    }

    func testAnUpdateShowsEverythingMissedUntilItIsRead() async throws {
        let database = try MailDatabase(directory: nil)
        try await database.set("account", account)
        let first = try notes(["2030-01-01": ["One", "Two"]])
        for _ in 1...2 {
            let unread = try await database.unread(first)
            XCTAssertEqual(unread, first)
        }
        try await database.markRead(first)
        var unread = try await database.unread(first)
        XCTAssertEqual(unread, [])

        let later = try notes(["2030-01-03": ["Four"], "2030-01-02": ["Three"], "2030-01-01": ["New", "One", "Two"]])
        unread = try await database.unread(later)
        XCTAssertEqual(titles(unread), [["Four"], ["Three"], ["New"]])
        try await database.markRead(unread)
        unread = try await database.unread(later)
        XCTAssertEqual(unread, [])
    }

    func testANewInstallStartsWithNothingToRead() async throws {
        let database = try MailDatabase(directory: nil)
        let first = try notes(["2030-01-01": ["One"]])
        var unread = try await database.unread(first)
        XCTAssertEqual(unread, [])
        try await database.set("account", account)
        unread = try await database.unread(first)
        XCTAssertEqual(unread, [])
        unread = try await database.unread(notes(["2030-01-02": ["Two"], "2030-01-01": ["One"]]))
        XCTAssertEqual(titles(unread), [["Two"]])
        try await database.erase()
        unread = try await database.unread(first)
        XCTAssertEqual(unread, [])
    }
}
