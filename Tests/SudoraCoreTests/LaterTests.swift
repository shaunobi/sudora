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

    func testWaitEndsWithAReplyAndComesBackWithoutOne() async throws {
        let database = try MailDatabase(directory: nil)
        try await database.setFolders([("INBOX", "Inbox", .inbox), ("Sent", "Sent", .sent), ("Junk", "Junk", .junk)])
        let folders = try await database.folders()
        let (inbox, sent, junk) = (folders[0].id, folders[1].id, folders.first { $0.role == .junk }!.id)
        try await database.insert([arrival(1, minutesAgo: 60)], into: inbox, freshSince: .distantPast)
        try await database.insert([arrival(2, minutesAgo: 30, sent: true)], into: sent, freshSince: .distantPast)
        let until = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 + 3600).rounded())
        try await database.push(try await database.threads(in: folders[0])[0], until: until, forReply: true)
        var now = try await state(database)
        XCTAssertEqual(now, .waiting(until: until))

        var away = arrival(3, minutesAgo: 20, unread: true)
        away.automatic = true
        var copy = arrival(2, minutesAgo: 10)
        copy.uid = 4
        try await database.insert([away, copy], into: inbox, freshSince: .distantPast)
        try await database.insert([arrival(5, minutesAgo: 5)], into: junk, freshSince: .distantPast)
        now = try await state(database)
        XCTAssertEqual(now, .waiting(until: until), "Out-of-office replies, copies of your own message and junk aren’t replies.")
        now = try await state(database, now: until)
        XCTAssertEqual(now, .unanswered(until))

        try await database.insert([arrival(6, minutesAgo: 1)], into: inbox, freshSince: .distantPast)
        now = try await state(database, now: until)
        XCTAssertNil(now, "A reply ends the wait.")
    }

    func testWaitSetWhileQueuedStartsWhenSent() async throws {
        let database = try MailDatabase(directory: nil)
        try await database.setFolders([("INBOX", "Inbox", .inbox), ("Sent", "Sent", .sent)])
        let folders = try await database.folders()
        let own = Address(name: "Robin", email: "robin@studio.example")
        let until = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 + 3600).rounded())
        var draft = Draft()
        (draft.subject, draft.state, draft.queuedAt, draft.wait) = ("Plan", .waiting, .now, until)
        XCTAssertEqual([MailThread]().adding([draft], own: own, startingThreads: true)[0].later, .waiting(until: until))
        draft.wait = .now.addingTimeInterval(-60)
        XCTAssertNil([MailThread]().adding([draft], own: own, startingThreads: true)[0].later)
        XCTAssertTrue(Outgoing.review(draft, newestReply: nil).warnings.contains { $0.contains("has passed") })

        try await database.wait(forReplyTo: "m2", answering: "m1", until: until)
        try await database.insert([arrival(2, minutesAgo: 0, sent: true, thread: "new")], into: folders[1].id, freshSince: .distantPast)
        var found = try await database.sentThreads(besides: [])
        XCTAssertEqual(found.map(\.later), [.waiting(until: until)], "The mark is there as soon as the sent copy is.")
        found = try await database.sentThreads(besides: [], now: until)
        XCTAssertEqual(found.map(\.returned), [until])
        try await database.wait(forReplyTo: "m2", answering: nil, until: nil)
        found = try await database.sentThreads(besides: [])
        XCTAssertEqual(found.map(\.later), [nil])
    }

    func testArchivingEndsOnlyAWaitThatIsOver() async throws {
        for (move, due, kept) in [(Move.archive, false, true), (.archive, true, false), (.delete, false, false)] {
            let database = try MailDatabase(directory: nil)
            try await database.setFolders([("INBOX", "Inbox", .inbox), ("Sent", "Sent", .sent)])
            let folders = try await database.folders()
            try await database.insert([arrival(1, minutesAgo: 60)], into: folders[0].id, freshSince: .distantPast)
            try await database.insert([arrival(2, minutesAgo: 30, sent: true)], into: folders[1].id, freshSince: .distantPast)
            let thread = try await database.threads(in: folders[0])[0]
            try await database.push(thread, until: .now.addingTimeInterval(due ? -60 : 3600), forReply: true)
            let change = QueuedChange(folder: folders[0].id, key: "m1", subject: "", name: "", address: "", unread: nil, move: move)
            try await database.applied(change)
            let left = try await database.sentThreads(besides: [])
            XCTAssertEqual(left[0].later != nil, kept, "\(move) \(due)")
        }
    }

    func testAutomaticRepliesAreToldFromFailedDelivery() {
        let auto = [(name: "auto-submitted", value: "auto-replied")]
        XCTAssertTrue(Sender.isAutomaticReply("elena@atlas.example", MessageContent(), headers: auto))
        XCTAssertFalse(Sender.isAutomaticReply("mailer-daemon@atlas.example", MessageContent(), headers: auto))
        XCTAssertFalse(Sender.isAutomaticReply("billing@atlas.example", MessageContent()))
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

    func testPushedThreadStaysInThePath() throws {
        var rows = try SampleMail().threads
        let id = try XCTUnwrap(rows.firstIndex { $0.id == "contract" })
        rows[id].later = .pushed(until: .distantFuture)
        var list = UnreadFilter()
        var inbox = try XCTUnwrap(Inbox(threads: list.threads(rows), unreadOnly: true))
        XCTAssertEqual(inbox.message.id, "training-1")
        inbox.decide(.delete)
        XCTAssertNotEqual(inbox.thread.id, "contract", "Deleting moves on to a thread that hasn’t been handled.")
        XCTAssertTrue(inbox.step(.backward))
        XCTAssertEqual(inbox.thread.id, "contract", "J goes back to the pushed thread.")
        XCTAssertTrue(inbox.step(.backward))
        XCTAssertEqual(inbox.message.id, "training-1")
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
