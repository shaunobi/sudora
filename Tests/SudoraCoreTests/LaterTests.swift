import Foundation
import XCTest
@testable import SudoraCore

final class LaterTests: XCTestCase {
    private func arrival(_ id: UInt32, minutesAgo: Double, sent: Bool = false, unread: Bool = false, thread: String = "plan") -> Arrival {
        var a = Arrival()
        (a.uid, a.key, a.sent, a.unread) = (id, "m\(id)", sent, unread)
        a.date = .now.addingTimeInterval(-minutesAgo * 60)
        a.address = sent ? "robin@studio.example" : "elena@atlas.example"
        a.content.messageID = a.key
        a.content.references = [thread]
        return a
    }

    private func state(_ database: MailDatabase, now: Date = .now) async throws -> Later? {
        let inbox = try await database.folders()[0]
        return try await database.threads(in: inbox, now: now).first { $0.messages.contains { $0.id == "m1" } }?.later
    }

    func testPushedThreadReturnsAtItsTimeOrWithAReply() async throws {
        let database = try MailDatabase(directory: nil)
        try await database.setFolders([("INBOX", "Inbox", .inbox), ("Sent", "Sent", .sent)])
        let folders = try await database.folders()
        try await database.insert([arrival(1, minutesAgo: 60)], into: folders[0].id, freshSince: .distantPast)
        let thread = try await database.threads(in: folders[0])[0]
        let until = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 + 3600).rounded())
        try await database.push(thread, until: until)

        var now = try await state(database)
        XCTAssertEqual(now, .pushed(until: until))
        now = try await state(database, now: until)
        XCTAssertEqual(now, .returned(until))

        try await database.insert([arrival(2, minutesAgo: 30, sent: true)], into: folders[1].id, freshSince: .distantPast)
        now = try await state(database)
        XCTAssertEqual(now, .pushed(until: until), "Your own message doesn’t bring it back.")
        try await database.insert([arrival(3, minutesAgo: 20)], into: folders[0].id, freshSince: .distantPast)
        now = try await state(database)
        XCTAssertNil(now, "A reply brings it back.")

        let current = try await database.threads(in: folders[0])[0]
        try await database.push(current, until: until)
        now = try await state(database)
        XCTAssertEqual(now, .pushed(until: until))
        try await database.push(current, until: nil)
        now = try await state(database)
        XCTAssertNil(now)
        let changes = try await database.changes()
        XCTAssertTrue(changes.isEmpty, "Nothing is saved to the server.")
    }

    func testReturnedThreadIsOnTopAndInTriageUntilSettled() throws {
        var rows = try SampleMail().threads
        let read = try XCTUnwrap(rows.lastIndex { !$0.messages.contains(where: \.unread) })
        rows[read].later = .returned(.distantFuture)
        var list = UnreadFilter()
        var inbox = try XCTUnwrap(Inbox(threads: list.threads(rows), unreadOnly: true))
        XCTAssertEqual(inbox.threads[0].id, rows[read].id)
        while inbox.step(.forward) {}
        XCTAssertEqual(inbox.thread.id, rows[read].id, "K reaches it even though it’s read.")
        inbox.settleReturned()
        XCTAssertNil(inbox.thread.later)
        XCTAssertFalse(inbox.thread.queued)
    }

    func testTypedDates() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let now = Date.now
        func parts(_ text: String) throws -> DateComponents {
            calendar.dateComponents([.month, .day, .hour, .minute, .weekday], from: try XCTUnwrap(Later.date(from: text), text))
        }
        for (text, weekday, hour) in [("fri", 6, 8), ("mon", 2, 8), ("Friday at 2:30pm", 6, 14), ("next week", 2, 8), ("weekend", 7, 8)] {
            let found = try parts(text)
            XCTAssertEqual([found.weekday, found.hour], [weekday, hour], text)
        }
        for text in ["jan 5", "1/5"] {
            let found = try parts(text)
            XCTAssertEqual([found.month, found.day, found.hour], [1, 5, 8], text)
        }
        XCTAssertEqual(try XCTUnwrap(Later.date(from: "2h")).timeIntervalSince(now), 7200, accuracy: 60)
        XCTAssertEqual(try parts("3 days").hour, 8)
        for text in ["", "lunch", "0 days", "fri banana"] { XCTAssertNil(Later.date(from: text), text) }
        for text in ["9am", "5pm", "tom", "tomorrow 9am"] { XCTAssertGreaterThan(try XCTUnwrap(Later.date(from: text), text), now) }
        XCTAssertTrue(Later.suggestions().allSatisfy { $0.date > now })
    }
}
