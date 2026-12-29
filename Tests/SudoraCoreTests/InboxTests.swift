import Foundation
import XCTest
@testable import SudoraCore

final class InboxTests: XCTestCase {
    private func sample(_ navigation: Inbox.Navigation = .triage) throws -> Inbox {
        try XCTUnwrap(Inbox(threads: SampleMail().threads, navigation: navigation))
    }

    private func assertCounts(_ inbox: Inbox, file: StaticString = #filePath, line: UInt = #line) {
        let all = inbox.threads.flatMap(\.messages)
        XCTAssertEqual([inbox.newCount, inbox.unreadCount, inbox.taggedCount, inbox.queuedCount],
                       [all.filter(\.isNew).count, all.filter(\.unread).count, all.filter(\.tagged).count,
                        all.filter(\.queued).count], file: file, line: line)
    }

    func testOpensOldestUnreadMessageWithNewestThreadOnTop() throws {
        let inbox = try sample()
        XCTAssertEqual(inbox.threads.count, 18)
        XCTAssertEqual(inbox.threads.map { $0.messages[0].date }, inbox.threads.map { $0.messages[0].date }.sorted(by: >))
        XCTAssertEqual(inbox.message.id, "training-1")
        XCTAssertEqual([inbox.newCount, inbox.unreadCount, inbox.queuedCount], [6, 10, 0])
    }

    func testEnteringMarksReadAndUnreadSticksWhenLeaving() throws {
        var inbox = try sample()
        XCTAssertTrue(inbox.step(.forward))
        XCTAssertEqual(inbox.message.id, "contract-1")
        XCTAssertFalse(inbox.message.unread, "A message is read as soon as it is entered.")
        XCTAssertFalse(inbox.message.isNew)
        XCTAssertTrue(inbox.message.queued)
        XCTAssertTrue(inbox.thread.queued)
        XCTAssertNotNil(inbox.decide(.toggleRead))
        XCTAssertTrue(inbox.message.unread)
        XCTAssertFalse(inbox.message.queued, "Unread again matches the server, so nothing is queued.")
        inbox.step(.forward)
        let left = try XCTUnwrap(inbox.threads.flatMap(\.messages).first { $0.id == "contract-1" })
        XCTAssertTrue(left.unread)
        assertCounts(inbox)
    }

    func testUnreadFilterKeepsThreadsReadWhileFiltering() throws {
        let all = try SampleMail().threads
        var filter = UnreadFilter()
        let unread = filter.threads(all)
        XCTAssertEqual(unread.map(\.id), all.filter { $0.messages.contains(where: \.unread) }.map(\.id))
        XCTAssertLessThan(unread.count, all.count)
        let read = all.map { thread in
            MailThread(id: thread.id, subject: thread.subject, messages: thread.messages.map { message in
                var message = message
                message.flags.unread = false
                return message
            })
        }
        XCTAssertEqual(filter.threads(read).map(\.id), unread.map(\.id))
        var fresh = UnreadFilter()
        XCTAssertTrue(fresh.threads(read).isEmpty)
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
        XCTAssertEqual(inbox.newCount, 0)
        XCTAssertEqual(inbox.message.id, "drawings-1")
        XCTAssertTrue(inbox.message.unread)
        XCTAssertTrue(inbox.refresh(marked(all, unread: ["visit-1", "timeline-1"])))
        XCTAssertEqual(inbox.message.id, "visit-1", "Mail read elsewhere moves the starting place on.")
        XCTAssertTrue(inbox.step(.forward))
        XCTAssertEqual(inbox.message.id, "timeline-1")
        XCTAssertTrue(inbox.take().edited.allSatisfy { !$0.unread })
        let read = try XCTUnwrap(Inbox(threads: marked(all, unread: [])))
        XCTAssertEqual(read.message.id, read.threads[0].messages[0].id)
        let results = try XCTUnwrap(Inbox(threads: marked(all, unread: ["drawings-1"]), atOldestUnread: false))
        XCTAssertEqual(results.message.id, results.threads[0].messages[0].id)
    }

    func testMailShownAtLaunchStaysUnreadUntilSteppingAway() throws {
        var inbox = try sample()
        XCTAssertTrue(inbox.message.unread)
        inbox.selectThread("timeline")
        XCTAssertEqual(inbox.unreadCount, 9, "Clicking elsewhere leaves unseen mail alone.")
        inbox = try sample()
        inbox.step(.forward)
        XCTAssertEqual(inbox.unreadCount, 8)
        inbox = try sample()
        inbox.decide(.toggleRead)
        inbox.decide(.toggleRead)
        inbox.step(.forward)
        XCTAssertEqual(inbox.unreadCount, 9, "U decides, even for the first message.")
    }

    func testTriageWalksTheSameUnreadMailInBothDirectionsThenContinues() throws {
        var inbox = try sample()
        inbox.open()
        let order = ["training-1", "contract-1", "checkin-1", "brief-1", "visit-2", "drawings-1", "research-1", "visit-1", "forecast-1", "timeline-1"]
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
        XCTAssertEqual(inbox.newCount, 0)
        assertCounts(inbox)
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
        inbox.open()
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

        while inbox.step(.backward) { XCTAssertNotEqual(inbox.thread.id, thread, "Queued threads are skipped.") }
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
        inbox.decide(.tag)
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

    func testDecisionsExcludeOpeningAndRetractedChanges() throws {
        var inbox = try sample()
        inbox.open()
        inbox.decide(.tag)
        inbox.decide(.undo)
        inbox.decide(.toggleRead)
        let decisions = inbox.take().decisions
        XCTAssertEqual(decisions.map(\.action), [.open, .tag, .undo, .toggleRead])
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
        XCTAssertNil(page(.backward, 100))
        XCTAssertEqual(page(.forward, 100), 500)
        XCTAssertEqual(page(.forward, 500), 850)
        XCTAssertNil(page(.forward, 849.7), "Pixel rounding must not strand the reader.")
        XCTAssertEqual(page(.backward, 850), 450)
        XCTAssertEqual(page(.backward, 450), 100)
    }
}
