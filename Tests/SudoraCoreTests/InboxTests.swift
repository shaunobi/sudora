import Foundation
import XCTest
@testable import SudoraCore

final class InboxTests: XCTestCase {
    private func sample() throws -> Inbox { try XCTUnwrap(Inbox(threads: SampleMail().threads)) }

    private func assertCounts(_ inbox: Inbox, file: StaticString = #filePath, line: UInt = #line) {
        let all = inbox.threads.flatMap(\.messages)
        XCTAssertEqual([inbox.unreadCount, inbox.queuedCount],
                       [all.filter(\.unread).count, all.filter(\.queued).count], file: file, line: line)
    }

    func testOpensOnTheNewestThread() throws {
        let inbox = try sample()
        XCTAssertEqual(inbox.threads.count, 18)
        XCTAssertEqual(inbox.threads.map { $0.messages[0].date }, inbox.threads.map { $0.messages[0].date }.sorted(by: >))
        XCTAssertEqual(inbox.threadIndex, 0)
        XCTAssertEqual([inbox.unreadCount, inbox.queuedCount], [10, 0])
    }

    func testMovingNeverMarksRead() throws {
        var inbox = try sample()
        while inbox.step(.down) {}
        while inbox.step(.up, unread: true) {}
        inbox.moveMessage(1)
        inbox.page(.down)
        inbox.selectThread("timeline")
        XCTAssertEqual([inbox.unreadCount, inbox.queuedCount], [10, 0])
        let output = inbox.take()
        XCTAssertTrue(output.edited.isEmpty && output.decisions.isEmpty)
    }

    func testMarkingReadOrUnreadAlwaysMovesOn() throws {
        let rows = [thread("low", [("l1", 1, true)]), thread("mid", [("m1", 2, true), ("m2", 3, false), ("m3", 4, true)]),
                    thread("seen", [("s1", 5, false)]), thread("top", [("t1", 6, true)])]
        var inbox = try XCTUnwrap(Inbox(threads: rows))
        func press() -> String { inbox.decide(.toggleRead); return inbox.message.id }
        XCTAssertEqual([press(), press(), press(), press()], ["s1", "m1", "m3", "l1"], "A thread’s other unread messages come first.")
        XCTAssertEqual(inbox.changes.map(\.key), ["t1", "s1", "m3", "m1"])
        XCTAssertEqual(press(), "l1", "It stays at the end of the list.")
        XCTAssertTrue(inbox.step(.up))
        XCTAssertEqual(press(), "s1", "It moves the way you were going.")
        XCTAssertEqual(press(), "t1")
        inbox.decide(.undo)
        XCTAssertEqual(inbox.message.id, "s1")
        inbox.markRead("m2")
        XCTAssertEqual(inbox.message.id, "s1", "Answering a message marks it read without moving.")
        assertCounts(inbox)
    }

    func testUnreadListOnlyGrowsUntilItStartsOver() throws {
        let all = try SampleMail().threads
        var list = UnreadFilter()
        var inbox = try XCTUnwrap(Inbox(threads: list.threads(all)))
        let ids = inbox.threads.map(\.id)
        XCTAssertEqual(ids, all.filter { $0.messages.contains(where: \.unread) }.map(\.id))
        inbox.decide(.toggleRead)
        inbox.decide(.archive)
        XCTAssertTrue(inbox.refresh(list.threads(inbox.threads)))
        XCTAssertEqual(inbox.threads.map(\.id), ids)
        while inbox.step(.up) {}
        XCTAssertEqual(inbox.thread.id, ids[0], "K stops at mail read since.")

        var later = UnreadFilter()
        let read = marked(all, unread: ["visit-1"])
        XCTAssertEqual(list.threads(read).map(\.id), ids)
        XCTAssertTrue(inbox.refresh(later.threads(read), startingOver: true))
        XCTAssertEqual(inbox.threads.count, 1)
        XCTAssertEqual(inbox.message.id, "visit-1")
        XCTAssertFalse(inbox.canStep(.up) || inbox.canStep(.down))
    }

    func testOpeningAndQuittingChangesNothing() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try MailDatabase(directory: folder)
        var inbox = try sample()
        XCTAssertTrue(inbox.refresh(inbox.threads))
        let output = inbox.take()
        XCTAssertTrue(output.edited.isEmpty)
        XCTAssertTrue(output.decisions.isEmpty)
        try await database.save(output)
        let changes = try await database.changes()
        XCTAssertTrue(changes.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("decisions.jsonl").path))
    }

    private func marked(_ threads: [MailThread], unread: Set<String>) -> [MailThread] {
        threads.map { thread in
            MailThread(id: thread.id, subject: thread.subject, messages: thread.messages.map { m in
                MailMessage(id: m.id, folder: m.folder, name: m.name, address: m.address, date: m.date, preview: m.preview, sent: m.sent,
                            movable: m.movable, hasAttachments: false, guess: nil, unreadOnServer: unread.contains(m.id),
                            flags: .init(isNew: false, unread: unread.contains(m.id)))
            })
        }
    }

    func testKeepsItsPlaceUnlessToldToStartAtTheTop() throws {
        let rows = [thread("low", [("l1", 1, true)]), thread("top", [("t1", 2, true), ("t2", 3, true), ("t3", 4, false)])]
        var inbox = try XCTUnwrap(Inbox(threads: rows))
        XCTAssertEqual(inbox.message.id, "t1", "A thread opens on its oldest unread message.")
        let more = rows + [thread("new", [("n1", 9, true)])]
        XCTAssertTrue(inbox.refresh(more))
        XCTAssertEqual(inbox.message.id, "t1")
        inbox.step(.up)
        XCTAssertTrue(inbox.refresh(more, atTop: true))
        XCTAssertEqual(inbox.message.id, "n1")
        XCTAssertEqual(inbox.heading, .down)
        inbox.step(.down)
        XCTAssertTrue(inbox.refresh([more[0], more[2]]))
        XCTAssertEqual(inbox.message.id, "n1", "A thread that’s gone gives way to its newer neighbor.")
    }

    func testStepsThroughEveryThreadOrOnlyUnreadOnes() throws {
        var inbox = try sample()
        let all = inbox.threads.map(\.id)
        func walk(_ direction: Inbox.Direction, unread: Bool) -> [String] {
            var seen = [inbox.thread.id]
            while inbox.step(direction, unread: unread) { seen.append(inbox.thread.id) }
            return seen
        }
        XCTAssertEqual(walk(.down, unread: false), all)
        XCTAssertEqual(walk(.up, unread: false), all.reversed())
        let unread = inbox.threads.filter { $0.messages.contains(where: \.unread) }.map(\.id)
        XCTAssertLessThan(unread.count, all.count)
        XCTAssertEqual(walk(.down, unread: true).filter { $0 != all[0] }, unread.filter { $0 != all[0] })
        inbox.selectThread(all[all.count - 1])
        XCTAssertEqual(walk(.up, unread: true).dropFirst(), unread.reversed().filter { $0 != all[all.count - 1] }[...])
        assertCounts(inbox)
    }

    private func thread(_ id: String, _ messages: [(id: String, hour: Double, unread: Bool)]) -> MailThread {
        MailThread(id: id, subject: id, messages: messages.map {
            MailMessage(id: $0.id, folder: 1, name: "Ada", address: "ada@example.com", date: Date(timeIntervalSince1970: $0.hour * 3600),
                        preview: "", sent: false, movable: true, hasAttachments: false, guess: nil, unreadOnServer: $0.unread,
                        flags: .init(isNew: false, unread: $0.unread))
        })
    }

    func testOpenThreadHoldsStillUntilItIsLeft() throws {
        let rows = [thread("low", [("l1", 1, true), ("l2", 6, true)]), thread("mid", [("m1", 7, false)]), thread("top", [("t1", 2, true), ("t2", 9, true)])]
        let own = Address(email: "me@example.com")
        var inbox = try XCTUnwrap(Inbox(threads: rows))
        inbox.selectMessage("l2")
        var reply = Draft()
        (reply.replyingTo, reply.started) = ("l2", Date(timeIntervalSince1970: 20 * 3600))
        XCTAssertTrue(inbox.refresh(rows.adding([reply], own: own, startingThreads: true)))
        XCTAssertEqual(inbox.threads.map(\.id), ["top", "mid", "low"], "The open thread doesn’t move.")
        XCTAssertTrue(inbox.step(.up))
        XCTAssertEqual(inbox.message.id, "m1")
        XCTAssertEqual(inbox.threads.map(\.id), ["low", "top", "mid"], "It moves up when it’s left.")
        inbox.markRead("l2")
        XCTAssertEqual(inbox.message.id, "m1")
        XCTAssertEqual(inbox.changes.map(\.key), ["l2"])
        XCTAssertNotNil(inbox.decide(.undo))
        XCTAssertTrue(inbox.changes.isEmpty)
    }

    func testHandledThreadsStayInThePath() throws {
        let rows = [thread("low", [("l1", 1, true)]), thread("mid", [("m1", 2, true)]), thread("seen", [("s1", 5, false)]), thread("top", [("t1", 6, true)])]
        var inbox = try XCTUnwrap(Inbox(threads: rows))
        for action in [Decision.Action.delete, .spam, .archive] {
            inbox.selectMessage("t1")
            inbox.step(.down)
            inbox.decide(action)
            XCTAssertEqual(inbox.message.id, "m1")
            XCTAssertTrue(inbox.step(.up))
            XCTAssertEqual(inbox.message.id, "s1")
            XCTAssertNotNil(inbox.thread.move)
            inbox.decide(action)
            XCTAssertNil(inbox.thread.move, "The same key takes it back.")
            XCTAssertEqual(inbox.message.id, "s1")
        }
        XCTAssertTrue(inbox.changes.isEmpty)
        inbox.selectMessage("m1")
        inbox.decide(.delete)
        inbox.selectMessage("t1")
        inbox.step(.down)
        inbox.decide(.delete)
        XCTAssertEqual(inbox.message.id, "l1", "Deleting moves on to a thread that hasn’t been handled.")
    }

    func testActingKeepsGoingTheSameWay() throws {
        var inbox = try sample()
        let ids = inbox.threads.map(\.id)
        inbox.step(.down)
        inbox.decide(.archive)
        XCTAssertEqual(inbox.thread.id, ids[2])
        inbox.moveToEnd(.down)
        XCTAssertEqual(inbox.thread.id, ids[17])
        inbox.decide(.archive)
        XCTAssertEqual(inbox.thread.id, ids[16], "From the bottom it goes up.")
        inbox.moveToEnd(.up)
        XCTAssertEqual(inbox.thread.id, ids[0])
    }

    func testArchiveAndDeleteQueueTheThreadAdvanceAndUndo() throws {
        var inbox = try sample()
        let thread = inbox.thread.id
        _ = inbox.take()
        let decision = try XCTUnwrap(inbox.decide(.delete))
        XCTAssertEqual(decision.context.threadID, thread)
        XCTAssertNotEqual(inbox.thread.id, thread)
        let queued = try XCTUnwrap(inbox.threads.first { $0.id == thread })
        XCTAssertEqual(queued.move, .delete)
        XCTAssertTrue(queued.messages.allSatisfy { ($0.move == .delete) == $0.movable })
        XCTAssertTrue(inbox.take().edited.contains { $0.move == .delete })
        assertCounts(inbox)

        while inbox.thread.id != thread { XCTAssertTrue(inbox.step(.up), "K goes back to the deleted thread.") }
        XCTAssertNotNil(inbox.decide(.undo))
        XCTAssertEqual(inbox.thread.id, thread)
        XCTAssertNil(inbox.thread.move)
        inbox.decide(.archive)
        inbox.selectThread(thread)
        inbox.decide(.archive)
        XCTAssertNil(inbox.thread.move, "The same key takes the thread off the list.")
        XCTAssertEqual(inbox.thread.id, thread)
        assertCounts(inbox)
    }

    func testOlderDraftsStillOpen() throws {
        var draft = Draft()
        draft.subject = "Kept"
        var stored = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(draft)) as? [String: Any])
        (stored["state"], stored["queuedAt"]) = (nil, nil)
        let read = try JSONDecoder().decode(Draft.self, from: JSONSerialization.data(withJSONObject: stored))
        XCTAssertEqual(read.subject, "Kept")
        XCTAssertEqual(read.status, .writing)
    }

    func testBracketsKeepAPlaceToReturnTo() throws {
        var inbox = try sample()
        inbox.selectMessage("research-1")
        XCTAssertFalse(inbox.moveMessage(-1))
        XCTAssertTrue(inbox.moveMessage(1))
        XCTAssertTrue(inbox.moveMessage(1))
        XCTAssertEqual(inbox.contextAnchorID, "research-1")
        XCTAssertTrue(inbox.returnToAnchor())
        XCTAssertEqual(inbox.message.id, "research-1")
        XCTAssertNil(inbox.contextAnchorID)
    }

    func testRefreshKeepsPlaceAndPicksUpNewMail() throws {
        var inbox = try sample()
        inbox.selectMessage("research-1")
        inbox.markRead("research-1")
        var rows = inbox.threads
        let model = rows[0].messages[0]
        let fresh = MailMessage(id: "fresh", folder: 0, name: "Ada", address: "ada@example.com", date: model.date.addingTimeInterval(9),
                                preview: "", sent: false, movable: true, hasAttachments: false, guess: nil, unreadOnServer: true,
                                flags: .init(isNew: true, unread: true))
        rows.append(MailThread(id: "fresh", subject: "Fresh", messages: [fresh]))
        XCTAssertTrue(inbox.refresh(rows))
        XCTAssertEqual(inbox.message.id, "research-1")
        XCTAssertEqual(inbox.threads.first?.id, "fresh")
        XCTAssertTrue(inbox.canUndo)
        rows.removeAll { $0.id == "research" }
        XCTAssertTrue(inbox.refresh(rows))
        XCTAssertFalse(inbox.canUndo)
        XCTAssertFalse(inbox.refresh([]))
        assertCounts(inbox)
    }

    func testDecisionsExcludeRetractedChanges() throws {
        var inbox = try sample()
        inbox.decide(.archive)
        inbox.decide(.undo)
        inbox.decide(.toggleRead)
        let decisions = inbox.take().decisions
        XCTAssertEqual(decisions.map(\.action), [.archive, .undo, .toggleRead])
        XCTAssertEqual(Decision.actuals(in: decisions).map(\.action), [.toggleRead])
        XCTAssertTrue(inbox.take().decisions.isEmpty)
    }

    func testPagingStaysInTheThread() throws {
        var inbox = try sample()
        let thread = try XCTUnwrap(inbox.threads.first { $0.messages.count > 2 })
        inbox.selectThread(thread.id)
        while inbox.page(.down) {}
        XCTAssertEqual(inbox.message.id, thread.messages.last?.id)
        var visited = [inbox.message.id]
        while inbox.page(.up) { visited.append(inbox.message.id) }
        XCTAssertEqual(visited, thread.messages.reversed().map(\.id))
        XCTAssertFalse(inbox.canPage(.up))
        XCTAssertNil(inbox.contextAnchorID, "Paging doesn’t set a place to return to.")
    }

    func testSmartPagesOverlapAndClampWithinTheFocusedMessage() {
        let letter = CGRect(x: 0, y: 100, width: 800, height: 1350)
        func page(_ direction: Inbox.Direction, _ top: CGFloat) -> CGFloat? {
            SmartPager.destination(direction: direction, viewport: CGRect(x: 0, y: top, width: 800, height: 600), message: letter)
        }
        XCTAssertNil(page(.up, 100))
        XCTAssertNil(page(.up, 100 - SmartPager.peek), "The strip of the message above counts as the top.")
        XCTAssertNil(page(.down, 850 + SmartPager.peek))
        XCTAssertEqual(page(.down, 100), 500)
        XCTAssertEqual(page(.down, 500), 850)
        XCTAssertNil(page(.down, 849.7), "Pixel rounding must not strand the reader.")
        XCTAssertEqual(page(.up, 850), 450)
        XCTAssertEqual(page(.up, 450), 100)
    }
}
