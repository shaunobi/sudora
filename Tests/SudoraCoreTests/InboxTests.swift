import Foundation
import XCTest
@testable import SudoraCore

final class InboxTests: XCTestCase {
    private func sample(_ navigation: Inbox.Navigation = .triage) throws -> Inbox {
        try XCTUnwrap(Inbox(threads: SampleMail().threads, navigation: navigation))
    }

    private func assertCounts(_ inbox: Inbox, file: StaticString = #filePath, line: UInt = #line) {
        let all = inbox.threads.flatMap(\.messages)
        XCTAssertEqual([inbox.unreadCount, inbox.queuedCount],
                       [all.filter(\.unread).count, all.filter(\.queued).count], file: file, line: line)
    }

    func testOpensOldestUnreadMessageWithNewestThreadOnTop() throws {
        let inbox = try sample()
        XCTAssertEqual(inbox.threads.count, 18)
        XCTAssertEqual(inbox.threads.map { $0.messages[0].date }, inbox.threads.map { $0.messages[0].date }.sorted(by: >))
        XCTAssertEqual(inbox.message.id, "training-1")
        XCTAssertEqual([inbox.unreadCount, inbox.queuedCount], [10, 0])
    }

    func testMovingNeverMarksReadAndMarkingReadKeepsThePlace() throws {
        for navigation in [Inbox.Navigation.triage, .readThrough] {
            var inbox = try sample(navigation)
            while inbox.step(.forward) {}
            while inbox.step(.backward) {}
            inbox.moveThread(1)
            inbox.moveMessage(1)
            inbox.page(.backward)
            inbox.selectThread("timeline")
            XCTAssertEqual([inbox.unreadCount, inbox.queuedCount], [10, 0])
            let output = inbox.take()
            XCTAssertTrue(output.edited.isEmpty && output.decisions.isEmpty)
        }
        var inbox = try sample()
        inbox.step(.forward)
        XCTAssertNotNil(inbox.decide(.toggleRead))
        XCTAssertEqual(inbox.message.id, "contract-1")
        XCTAssertFalse(inbox.message.unread || inbox.message.isNew)
        XCTAssertTrue(inbox.thread.queued)
        inbox.decide(.toggleRead)
        XCTAssertFalse(inbox.message.queued, "Unread again matches the server, so nothing is queued.")
        assertCounts(inbox)
    }

    func testTriageListOnlyGrowsUntilItStartsOver() throws {
        let all = try SampleMail().threads
        var list = UnreadFilter()
        var inbox = try XCTUnwrap(Inbox(threads: list.threads(all), unreadOnly: true))
        let ids = inbox.threads.map(\.id)
        XCTAssertEqual(ids, all.filter { $0.messages.contains(where: \.unread) }.map(\.id))
        let first = inbox.message.id
        inbox.decide(.toggleRead)
        inbox.step(.forward)
        inbox.decide(.archive)
        XCTAssertTrue(inbox.refresh(list.threads(inbox.threads), unreadOnly: true))
        XCTAssertEqual(inbox.threads.map(\.id), ids)
        while inbox.step(.backward) {}
        XCTAssertEqual(inbox.message.id, first, "J stays within the unread list, including mail read since.")

        var later = UnreadFilter()
        let read = marked(all, unread: ["visit-1"])
        XCTAssertEqual(list.threads(read).map(\.id), ids)
        XCTAssertTrue(inbox.refresh(later.threads(read), unreadOnly: true, startingOver: true))
        XCTAssertEqual(inbox.threads.count, 1)
        XCTAssertEqual(inbox.message.id, "visit-1")
        XCTAssertFalse(inbox.canStep(.forward) || inbox.canStep(.backward))
    }

    func testOpeningAndQuittingChangesNothing() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try MailDatabase(directory: folder)
        for navigation in [Inbox.Navigation.triage, .readThrough] {
            var inbox = try sample(navigation)
            XCTAssertTrue(inbox.refresh(inbox.threads))
            let output = inbox.take()
            XCTAssertTrue(output.edited.isEmpty)
            XCTAssertTrue(output.decisions.isEmpty)
            try await database.save(output)
        }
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

    func testOpensOnTheOldestUnreadEvenWhenNothingIsNew() throws {
        let all = try SampleMail().threads
        var inbox = try XCTUnwrap(Inbox(threads: marked(all, unread: ["visit-1", "drawings-1", "timeline-1"])))
        XCTAssertFalse(inbox.threads.flatMap(\.messages).contains(where: \.isNew))
        XCTAssertEqual(inbox.message.id, "drawings-1")
        XCTAssertTrue(inbox.message.unread)
        XCTAssertTrue(inbox.refresh(marked(all, unread: ["visit-1", "timeline-1"])))
        XCTAssertEqual(inbox.message.id, "visit-1", "Mail read elsewhere moves the starting place on.")
        XCTAssertTrue(inbox.step(.forward))
        XCTAssertEqual(inbox.message.id, "timeline-1")
        let read = try XCTUnwrap(Inbox(threads: marked(all, unread: [])))
        XCTAssertEqual(read.message.id, read.threads[0].messages[0].id)
        let results = try XCTUnwrap(Inbox(threads: marked(all, unread: ["drawings-1"]), atOldestUnread: false))
        XCTAssertEqual(results.message.id, results.threads[0].messages[0].id)
    }

    func testTriageWalksTheSameUnreadMailInBothDirectionsThenContinues() throws {
        var inbox = try sample()
        let order = ["training-1", "contract-1", "checkin-1", "brief-1", "drawings-1", "research-1", "visit-2", "visit-1", "forecast-1", "timeline-1"]
        for id in order.dropFirst() {
            XCTAssertTrue(inbox.nextIsUnread)
            XCTAssertTrue(inbox.step(.forward))
            XCTAssertEqual(inbox.message.id, id)
        }
        XCTAssertFalse(inbox.canStep(.forward))
        for id in order.reversed().dropFirst() {
            XCTAssertTrue(inbox.step(.backward))
            XCTAssertEqual(inbox.message.id, id)
        }
        XCTAssertTrue(inbox.step(.backward), "Older mail stays reachable after the last unread message.")
        assertCounts(inbox)
    }

    private func thread(_ id: String, _ messages: [(id: String, hour: Double, unread: Bool)]) -> MailThread {
        MailThread(id: id, subject: id, messages: messages.map {
            MailMessage(id: $0.id, folder: 1, name: "Ada", address: "ada@example.com", date: Date(timeIntervalSince1970: $0.hour * 3600),
                        preview: "", sent: false, movable: true, hasAttachments: false, guess: nil, unreadOnServer: $0.unread,
                        flags: .init(isNew: false, unread: $0.unread))
        })
    }

    func testThreadsGoFromBottomToTopAndHoldStillWhileOpen() throws {
        let rows = [thread("low", [("l1", 1, true), ("l2", 6, true)]), thread("mid", [("m1", 7, false)]), thread("top", [("t1", 2, true), ("t2", 9, true)])]
        var draft = Draft()
        (draft.replyingTo, draft.started) = ("m1", Date(timeIntervalSince1970: 7.5 * 3600))
        let own = Address(email: "me@example.com")
        let key = draft.key(own: own.email)
        var inbox = try XCTUnwrap(Inbox(threads: rows.adding([draft], own: own, startingThreads: true)))
        var seen = [inbox.message.id]
        while inbox.step(.forward) { seen.append(inbox.message.id) }
        XCTAssertEqual(seen, ["l1", "l2", key, "t1", "t2"])

        inbox.selectMessage("l2")
        var reply = Draft()
        (reply.replyingTo, reply.started) = ("l2", Date(timeIntervalSince1970: 20 * 3600))
        XCTAssertTrue(inbox.refresh(rows.adding([draft, reply], own: own, startingThreads: true)))
        XCTAssertEqual(inbox.threads.map(\.id), ["top", "mid", "low"], "The open thread doesn’t move.")
        XCTAssertTrue(inbox.step(.forward))
        XCTAssertTrue(inbox.step(.forward))
        XCTAssertEqual(inbox.message.id, key)
        XCTAssertEqual(inbox.threads.map(\.id), ["low", "top", "mid"], "It moves up when it’s left.")
        inbox.markRead("l2")
        XCTAssertEqual(inbox.message.id, key)
        XCTAssertEqual(inbox.changes.map(\.key), ["l2"])
        XCTAssertNotNil(inbox.decide(.undo))
        XCTAssertTrue(inbox.changes.isEmpty)
    }

    func testNothingInUnreadIsJumpedOver() throws {
        let rows = [thread("low", [("l1", 1, true)]), thread("mid", [("m1", 2, true), ("m2", 3, false), ("m3", 4, false)]),
                    thread("seen", [("s1", 4.5, false), ("s2", 5, false)]), thread("top", [("t1", 6, true)])]
        func walk(_ inbox: inout Inbox, _ direction: Inbox.Direction) -> [String] {
            var seen = [inbox.message.id]
            while inbox.step(direction) { seen.append(inbox.message.id) }
            return seen
        }
        var inbox = try XCTUnwrap(Inbox(threads: rows, unreadOnly: true))
        XCTAssertEqual(walk(&inbox, .forward), ["l1", "m1", "s2", "t1"], "A thread that was read elsewhere is still a stop.")
        inbox.selectMessage("m3")
        inbox.decide(.toggleRead)
        inbox.selectMessage("m1")
        XCTAssertTrue(inbox.step(.forward))
        XCTAssertEqual(inbox.message.id, "m3", "A message marked unread is a stop at once.")
        inbox.decide(.toggleRead)
        for action in [Decision.Action.delete, .spam, .archive] {
            inbox.selectMessage("l1")
            _ = inbox.step(.forward)
            inbox.decide(action)
            XCTAssertEqual(inbox.message.id, "s2")
            XCTAssertTrue(inbox.step(.backward))
            XCTAssertEqual(inbox.message.id, "m3")
            XCTAssertNotNil(inbox.thread.move)
            inbox.moveToEnd(.backward)
            XCTAssertEqual(walk(&inbox, .forward), ["l1", "m1", "m3", "s2", "t1"])
            XCTAssertEqual(walk(&inbox, .backward), ["t1", "s2", "m3", "m1", "l1"])
            inbox.selectMessage("m1")
            inbox.decide(action)
            XCTAssertNil(inbox.thread.move, "The same key takes it back.")
            XCTAssertEqual(inbox.message.id, "m1")
        }
        XCTAssertTrue(inbox.changes.isEmpty)
        inbox.selectMessage("l1")
        inbox.decide(.delete)
        inbox.selectMessage("m1")
        inbox.decide(.delete)
        XCTAssertEqual(inbox.message.id, "s2", "Deleting moves on to a thread that hasn’t been handled.")
    }

    func testNewestFirstTriageKeepsGoingDown() throws {
        var list = UnreadFilter()
        var inbox = try XCTUnwrap(Inbox(threads: list.threads(SampleMail().threads), unreadOnly: true))
        inbox.moveToEnd(.forward)
        XCTAssertEqual(inbox.message.id, "timeline-1")
        XCTAssertFalse(inbox.canStep(.forward))
        XCTAssertEqual(inbox.unreadCount, 10)
        inbox.step(.backward)
        XCTAssertEqual(inbox.message.id, "forecast-1")
        inbox.decide(.archive)
        XCTAssertEqual(inbox.message.id, "visit-1", "Archiving continues in the same direction.")
        inbox.moveToEnd(.backward)
        XCTAssertEqual(inbox.message.id, "training-1")
        inbox.decide(.archive)
        XCTAssertEqual(inbox.message.id, "contract-1")

        var all = try sample(.readThrough)
        all.moveToEnd(.forward)
        XCTAssertEqual(all.message.id, all.threads[0].messages[0].id)
        all.moveToEnd(.backward)
        XCTAssertEqual(all.message.id, all.threads.last?.messages.last?.id)
        XCTAssertTrue(all.take().edited.isEmpty)
    }

    func testReadThroughStartsWithOldestUnreadThreadAndCrossesThreads() throws {
        var inbox = try sample(.readThrough)
        let expected = Array(inbox.threads.reversed().flatMap { $0.messages.reversed() }.map(\.id)
            .drop { $0 != inbox.message.id })
        XCTAssertGreaterThan(expected.count, 5)
        for id in expected.dropFirst() {
            XCTAssertTrue(inbox.step(.forward))
            XCTAssertEqual(inbox.message.id, id)
        }
        XCTAssertFalse(inbox.step(.forward))
        for id in expected.reversed().dropFirst() {
            XCTAssertTrue(inbox.step(.backward))
            XCTAssertEqual(inbox.message.id, id)
        }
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

        while inbox.thread.id != thread { XCTAssertTrue(inbox.step(.backward), "J goes back to the deleted thread.") }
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

    func testSwitchingTheFilterKeepsThePlaceAndTheDateOrder() throws {
        let all = try SampleMail().threads
        let dates = { (inbox: Inbox) in inbox.threads.map { $0.messages[0].date } }
        var list = UnreadFilter()
        var inbox = try XCTUnwrap(Inbox(threads: list.threads(all), unreadOnly: true))
        inbox.selectMessage("research-1")
        inbox.navigate(.readThrough)
        XCTAssertTrue(inbox.refresh(all))
        XCTAssertEqual(inbox.message.id, "research-1")
        XCTAssertEqual(inbox.threads.count, 18)
        XCTAssertEqual(dates(inbox), dates(inbox).sorted(by: >), "Unread threads stay in their place by date.")

        let read = try XCTUnwrap(inbox.threads.dropFirst(2).first { !$0.messages.contains(where: \.unread) })
        inbox.selectThread(read.id)
        inbox.navigate(.triage)
        XCTAssertTrue(inbox.refresh(list.threads(all), unreadOnly: true))
        let expected = inbox.threads.last { $0.messages[0].date > read.messages[0].date } ?? inbox.threads[0]
        XCTAssertEqual(inbox.thread.id, expected.id, "A hidden thread gives way to its nearest newer neighbor.")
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
        XCTAssertFalse(inbox.step(.backward))
        XCTAssertTrue(inbox.returnToAnchor())
        XCTAssertEqual(inbox.message.id, "research-1")
        XCTAssertNil(inbox.contextAnchorID)
    }

    func testRefreshKeepsPlaceAndPicksUpNewMail() throws {
        var inbox = try sample()
        inbox.selectMessage("research-1")
        inbox.decide(.toggleRead)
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
        for navigation in [Inbox.Navigation.triage, .readThrough] {
            var inbox = try sample(navigation)
            let thread = try XCTUnwrap(inbox.threads.first { $0.messages.count > 2 })
            inbox.selectThread(thread.id)
            while inbox.page(.backward) {}
            XCTAssertEqual(inbox.message.id, thread.messages.last?.id)
            var visited = [inbox.message.id]
            while inbox.page(.forward) { visited.append(inbox.message.id) }
            XCTAssertEqual(visited, thread.messages.reversed().map(\.id))
            XCTAssertFalse(inbox.canPage(.forward))
            XCTAssertNil(inbox.contextAnchorID, "Paging doesn’t hold K and J in the thread.")
        }
    }

    func testSmartPagesOverlapAndClampWithinTheFocusedMessage() {
        let letter = CGRect(x: 0, y: 100, width: 800, height: 1350)
        func page(_ direction: Inbox.Direction, _ top: CGFloat) -> CGFloat? {
            SmartPager.destination(direction: direction, viewport: CGRect(x: 0, y: top, width: 800, height: 600), message: letter)
        }
        XCTAssertNil(page(.forward, 100))
        XCTAssertNil(page(.forward, 100 - SmartPager.peek), "The strip of the message above counts as the top.")
        XCTAssertNil(page(.backward, 850 + SmartPager.peek))
        XCTAssertEqual(page(.backward, 100), 500)
        XCTAssertEqual(page(.backward, 500), 850)
        XCTAssertNil(page(.backward, 849.7), "Pixel rounding must not strand the reader.")
        XCTAssertEqual(page(.forward, 850), 450)
        XCTAssertEqual(page(.forward, 450), 100)
    }
}
