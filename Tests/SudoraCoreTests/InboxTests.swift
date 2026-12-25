import Foundation
import XCTest
import SudoraCore

final class InboxTests: XCTestCase {
    func testReadThroughIsOneReversibleWalkAcrossEveryThread() throws {
        var inbox = try Inbox(navigation: .readThrough)
        let expected = inbox.threads.reversed().flatMap { $0.messages.reversed() }.map(\.id)
        let before = inbox.threads.flatMap(\.messages)
        XCTAssertEqual(inbox.message.id, expected.first)
        XCTAssertFalse(inbox.canStep(.backward))
        XCTAssertFalse(inbox.step(.backward))
        for id in expected.dropFirst() {
            XCTAssertTrue(inbox.canStep(.forward))
            XCTAssertTrue(inbox.step(.forward))
            XCTAssertEqual(inbox.message.id, id)
        }
        XCTAssertFalse(inbox.canStep(.forward))
        XCTAssertFalse(inbox.step(.forward))
        XCTAssertEqual(inbox.message.id, expected.last)
        for id in expected.reversed().dropFirst() {
            XCTAssertTrue(inbox.step(.backward))
            XCTAssertEqual(inbox.message.id, id)
        }
        let after = inbox.threads.flatMap(\.messages)
        XCTAssertEqual(after.map(\.unread), before.map(\.unread))
        XCTAssertEqual(after.map(\.isNew), before.map(\.isNew))
        XCTAssertEqual(after.map(\.tagged), before.map(\.tagged))
        XCTAssertFalse(inbox.canUndo)
    }

    func testSkipTargetsOldestInBothDirectionsAndBracketsStayInThread() throws {
        var inbox = try Inbox(navigation: .readThrough)
        XCTAssertEqual(inbox.message.id, "feedback-3")
        XCTAssertFalse(inbox.moveMessage(1))
        XCTAssertFalse(inbox.moveThread(1))
        XCTAssertTrue(inbox.step(.forward))
        XCTAssertEqual(inbox.message.id, "feedback-2")
        XCTAssertTrue(inbox.moveThread(-1))
        XCTAssertEqual(inbox.message.id, "training-2")
        XCTAssertTrue(inbox.moveThread(1))
        XCTAssertEqual(inbox.message.id, "feedback-3")
        inbox.selectMessage("feedback-1")
        XCTAssertFalse(inbox.moveMessage(-1))
        let before = inbox.message.date
        XCTAssertTrue(inbox.step(.forward))
        XCTAssertEqual(inbox.message.id, "training-2")
        XCTAssertLessThan(inbox.message.date, before)
        XCTAssertTrue(inbox.step(.backward))
        XCTAssertEqual(inbox.message.id, "feedback-1")
        inbox.selectThread("timeline")
        XCTAssertEqual(inbox.message.id, inbox.thread.messages.last?.id)
        XCTAssertFalse(inbox.moveThread(-1))
    }

    func testReadThroughDecisionsAdvanceOneMessageAcrossBoundaryAndUndo() throws {
        var inbox = try Inbox(navigation: .readThrough)
        inbox.selectMessage("visit-2")
        XCTAssertNotNil(inbox.decide(.unreadNext))
        XCTAssertEqual(inbox.message.id, "visit-1")
        XCTAssertNotNil(inbox.decide(.readNext))
        XCTAssertEqual(inbox.thread.id, "forecast")
        XCTAssertEqual(inbox.message.id, inbox.thread.messages.last?.id)
        XCTAssertNotNil(inbox.decide(.undo))
        XCTAssertEqual(inbox.message.id, "visit-1")
        XCTAssertTrue(inbox.message.isNew)
        XCTAssertNotNil(inbox.decide(.undo))
        XCTAssertEqual(inbox.message.id, "visit-2")
        XCTAssertTrue(inbox.message.isNew)
        inbox.selectMessage("visit-3")
        XCTAssertTrue(inbox.message.sent)
        XCTAssertNil(inbox.decide(.unreadNext))
        XCTAssertEqual(inbox.message.id, "visit-3")
        XCTAssertTrue(inbox.step(.forward))
        XCTAssertEqual(inbox.message.id, "visit-2")
        inbox.selectMessage("timeline-1")
        XCTAssertNotNil(inbox.decide(.unreadNext))
        XCTAssertEqual(inbox.message.id, "timeline-1")
        XCTAssertFalse(inbox.message.isNew)
        XCTAssertTrue(inbox.message.unread)
    }

    func testStartingOrSwitchingPathsKeepsReviewFlagsAndTags() throws {
        var inbox = try Inbox()
        let events = try [XCTUnwrap(inbox.decide(.tag)), XCTUnwrap(inbox.decide(.unreadNext))]
        inbox.start(.readThrough)
        XCTAssertEqual(inbox.message.id, "feedback-3")
        var restored = try Inbox(events: events, navigation: .readThrough)
        XCTAssertEqual(restored.message.id, "feedback-3")
        restored.selectMessage("visit-2")
        XCTAssertTrue(restored.message.tagged)
        XCTAssertFalse(restored.message.isNew)
        XCTAssertTrue(restored.message.unread)
        restored.start(.triage)
        XCTAssertEqual(restored.message.id, "drawings-1")
        restored.start(.triage)
        XCTAssertEqual(restored.message.id, "drawings-1")
        restored.selectThread("visit")
        XCTAssertEqual(restored.message.id, "visit-1")
        XCTAssertTrue(restored.step(.forward))
        XCTAssertEqual(restored.message.id, "forecast-1")
        restored.start(.readThrough)
        restored.step(.forward)
        restored = try Inbox(navigation: restored.navigation)
        XCTAssertEqual(restored.navigation, .readThrough)
        XCTAssertEqual(restored.message.id, "feedback-3")
        XCTAssertEqual(restored.taggedCount, 0)
    }

    func testStartupUsesOldestNewMessageEvenInsideAnotherThreadsTimeline() throws {
        let inbox = try Inbox()
        XCTAssertEqual(inbox.threads.count, 18)
        XCTAssertEqual(inbox.unreadCount, 10)
        XCTAssertEqual(inbox.newCount, 6)
        XCTAssertEqual(inbox.threads.first?.id, "timeline")
        XCTAssertEqual(inbox.thread.id, "visit")
        XCTAssertEqual(inbox.thread.messages.first?.id, "visit-1")
        XCTAssertEqual(inbox.message.id, "visit-2")
        XCTAssertTrue(inbox.message.isNew)
    }

    func testMovingAndTaggingPreserveNewAndUnread() throws {
        var inbox = try Inbox()
        XCTAssertTrue(inbox.moveThread(1))
        XCTAssertEqual(inbox.message.id, "research-1")
        XCTAssertFalse(inbox.moveMessage(-1))
        inbox.moveThread(-1)
        XCTAssertEqual(inbox.message.id, "visit-2")
        XCTAssertTrue(inbox.moveMessage(-1))
        XCTAssertEqual(inbox.message.id, "visit-1")
        XCTAssertFalse(inbox.moveMessage(-1))
        XCTAssertTrue(inbox.moveMessage(1))
        XCTAssertEqual(inbox.message.id, "visit-2")
        inbox.decide(.tag)
        XCTAssertTrue(inbox.message.tagged)
        XCTAssertTrue(inbox.message.isNew)
        XCTAssertTrue(inbox.message.unread)
        XCTAssertEqual(inbox.taggedCount, 1)
        XCTAssertEqual(inbox.newCount, 6)
        XCTAssertEqual(inbox.unreadCount, 10)
        inbox.selectMessage("timeline-1")
        inbox.decide(.undo)
        XCTAssertEqual(inbox.message.id, "visit-2")
        XCTAssertFalse(inbox.message.tagged)
        XCTAssertFalse(inbox.canUndo)
    }

    func testTriageNavigationFollowsNewWithoutChangingFlags() throws {
        var inbox = try Inbox()
        let before = inbox.threads.flatMap(\.messages)
        let order = ["visit-2", "drawings-1", "research-1", "visit-1", "forecast-1", "timeline-1"]
        XCTAssertEqual(inbox.message.id, order.first)
        XCTAssertFalse(inbox.step(.backward))
        for id in order.dropFirst() {
            XCTAssertTrue(inbox.step(.forward))
            XCTAssertEqual(inbox.message.id, id)
        }
        XCTAssertFalse(inbox.step(.forward))
        for id in order.reversed().dropFirst() {
            XCTAssertTrue(inbox.step(.backward))
            XCTAssertEqual(inbox.message.id, id)
        }
        let after = inbox.threads.flatMap(\.messages)
        XCTAssertEqual(after.map(\.isNew), before.map(\.isNew))
        XCTAssertEqual(after.map(\.unread), before.map(\.unread))
        XCTAssertFalse(inbox.canUndo)
        XCTAssertNotNil(inbox.decide(.toggleRead))
        XCTAssertTrue(inbox.step(.forward))
        XCTAssertEqual(inbox.message.id, "drawings-1")
        XCTAssertFalse(inbox.step(.backward))
        XCTAssertTrue(inbox.moveThread(-1))
        XCTAssertEqual(inbox.message.id, "research-1")
        XCTAssertTrue(inbox.moveThread(-1))
        XCTAssertEqual(inbox.message.id, "visit-1")
        XCTAssertNotNil(inbox.decide(.toggleRead))
        XCTAssertTrue(inbox.moveThread(1))
        XCTAssertTrue(inbox.moveThread(-1))
        XCTAssertEqual(inbox.message.id, "visit-1", "No new arrival means use the latest reply.")
    }

    func testContextReturnsToExactAnchorOrRejoinsByStepping() throws {
        var inbox = try Inbox()
        XCTAssertTrue(inbox.selectMessage("research-1"))
        XCTAssertFalse(inbox.moveMessage(-1))
        XCTAssertNil(inbox.contextAnchorID)
        XCTAssertTrue(inbox.moveMessage(1))
        XCTAssertTrue(inbox.moveMessage(1))
        XCTAssertFalse(inbox.moveMessage(1))
        XCTAssertEqual(inbox.message.id, "research-3")
        XCTAssertEqual(inbox.contextAnchorID, "research-1")
        XCTAssertFalse(inbox.step(.backward))
        XCTAssertTrue(inbox.step(.forward))
        XCTAssertEqual(inbox.message.id, "research-2")
        XCTAssertTrue(inbox.step(.forward))
        XCTAssertEqual(inbox.message.id, "research-1")
        XCTAssertNil(inbox.contextAnchorID)
        XCTAssertTrue(inbox.step(.forward))
        XCTAssertEqual(inbox.message.id, "visit-1")
        XCTAssertTrue(inbox.browseMessage("visit-4"))
        XCTAssertFalse(inbox.browseMessage("research-1"))
        XCTAssertTrue(inbox.returnToAnchor())
        XCTAssertEqual(inbox.message.id, "visit-1")
        XCTAssertNil(inbox.contextAnchorID)
        XCTAssertFalse(inbox.returnToAnchor())
        XCTAssertEqual(inbox.newCount, 6)
        XCTAssertEqual(inbox.unreadCount, 10)
        XCTAssertFalse(inbox.canUndo)
    }

    func testDecisionsAndExplicitJumpsDuringContext() throws {
        var inbox = try Inbox()
        inbox.moveMessage(-1)
        XCTAssertEqual(inbox.contextAnchorID, "visit-2")
        XCTAssertFalse(inbox.step(.forward), "Do not leave context at the thread boundary.")
        XCTAssertTrue(inbox.step(.backward))
        XCTAssertNil(inbox.contextAnchorID)
        inbox.browseMessage("visit-4")
        XCTAssertNotNil(inbox.decide(.unreadNext))
        XCTAssertEqual(inbox.message.id, "visit-3")
        XCTAssertEqual(inbox.contextAnchorID, "visit-2")
        XCTAssertNotNil(inbox.decide(.undo))
        XCTAssertEqual(inbox.message.id, "visit-4")
        XCTAssertTrue(inbox.moveThread(1))
        XCTAssertNil(inbox.contextAnchorID)
        inbox.moveMessage(1)
        inbox.start(.readThrough)
        XCTAssertNil(inbox.contextAnchorID)
        inbox.moveMessage(-1)
        XCTAssertEqual(inbox.contextAnchorID, "feedback-3")
        XCTAssertTrue(inbox.selectThread("research"))
        XCTAssertNil(inbox.contextAnchorID)
    }

    func testSmartPagesOverlapAndClampWithinTheFocusedMessage() {
        let letter = CGRect(x: 0, y: 100, width: 800, height: 1350)
        func page(_ direction: Inbox.Direction, _ top: CGFloat) -> CGFloat? {
            let viewport = CGRect(x: 0, y: top, width: 800, height: 600)
            return SmartPager.destination(direction: direction, viewport: viewport, message: letter)
        }
        XCTAssertNil(page(.backward, 100))
        XCTAssertEqual(page(.forward, 100), 500)
        XCTAssertEqual(page(.forward, 500), 850)
        XCTAssertNil(page(.forward, 850))
        XCTAssertNil(page(.forward, 849.7), "Pixel rounding must not strand the reader.")
        XCTAssertEqual(page(.backward, 850), 450)
        XCTAssertEqual(page(.backward, 450), 100)
    }

    func testSmartPagerExcludesSurroundingReplies() {
        let viewport = CGRect(x: 0, y: 500, width: 800, height: 600)
        let visible = CGRect(x: 0, y: 580, width: 800, height: 400)
        let clipped = CGRect(x: 0, y: 850, width: 800, height: 400)
        XCTAssertNil(SmartPager.destination(direction: .forward, viewport: viewport, message: visible))
        XCTAssertNil(SmartPager.destination(direction: .backward, viewport: viewport, message: visible))
        XCTAssertEqual(SmartPager.destination(direction: .forward, viewport: viewport, message: clipped), 650)
        XCTAssertEqual(SmartPager.destination(direction: .forward, viewport: viewport, message: .zero), 500)
    }

    func testLeaveUnreadAndAdvanceGloballyInArrivalOrder() throws {
        var inbox = try Inbox()
        var events = try [XCTUnwrap(inbox.decide(.unreadNext))]
        XCTAssertEqual(inbox.unreadCount, 10)
        XCTAssertEqual(inbox.newCount, 5)
        for id in ["drawings-1", "research-1", "visit-1", "forecast-1", "timeline-1"] {
            XCTAssertEqual(inbox.message.id, id)
            events.append(try XCTUnwrap(inbox.decide(.readNext)))
        }
        XCTAssertEqual(inbox.message.id, "timeline-1")
        XCTAssertEqual(inbox.newCount, 0)
        XCTAssertEqual(inbox.unreadCount, 5)
        XCTAssertFalse(inbox.oldestNew())
        XCTAssertNil(inbox.decide(.readNext))
        XCTAssertEqual(inbox.message.id, "timeline-1")
        inbox.selectMessage("visit-2")
        XCTAssertTrue(inbox.message.unread)
        XCTAssertFalse(inbox.message.isNew)
        let other = try Inbox(events: events)
        XCTAssertEqual(other.message.id, "timeline-1")
        XCTAssertEqual(other.newCount, 0)
        XCTAssertEqual(other.unreadCount, 5)
    }

    func testReviewUndoReturnsToExactMessageAndFlags() throws {
        var inbox = try Inbox()
        inbox.decide(.tag)
        inbox.decide(.unreadNext)
        inbox.decide(.readNext)
        inbox.moveThread(1)
        XCTAssertNotNil(inbox.decide(.undo))
        XCTAssertEqual(inbox.message.id, "drawings-1")
        XCTAssertTrue(inbox.message.isNew)
        XCTAssertTrue(inbox.message.unread)
        XCTAssertNotNil(inbox.decide(.undo))
        XCTAssertEqual(inbox.message.id, "visit-2")
        XCTAssertTrue(inbox.message.tagged)
        XCTAssertTrue(inbox.message.isNew)
        XCTAssertTrue(inbox.message.unread)
        XCTAssertNotNil(inbox.decide(.undo))
        XCTAssertFalse(inbox.message.tagged)
        XCTAssertNil(inbox.decide(.undo))
    }

    func testCountersMatchMessagesAcrossEditsUndoAndReplay() throws {
        var inbox = try Inbox()
        var events: [Decision] = []
        for action in [Decision.Action.tag, .unreadNext, .toggleRead, .tag, .undo, .undo, .readNext] {
            events.append(try XCTUnwrap(inbox.decide(action)))
            let replay = try Inbox(events: events)
            let messages = inbox.threads.flatMap(\.messages)
            let expected = [messages.filter(\.isNew).count, messages.filter(\.unread).count, messages.filter(\.tagged).count]
            XCTAssertEqual([inbox.newCount, inbox.unreadCount, inbox.taggedCount], expected)
            XCTAssertEqual([replay.newCount, replay.unreadCount, replay.taggedCount], expected)
        }
    }

    func testMarkReadInPlaceAndNeverReviveNewByMarkingUnread() throws {
        var inbox = try Inbox()
        inbox.decide(.toggleRead)
        XCTAssertEqual(inbox.message.id, "visit-2")
        XCTAssertFalse(inbox.message.isNew)
        XCTAssertFalse(inbox.message.unread)
        inbox.decide(.toggleRead)
        XCTAssertTrue(inbox.message.unread)
        XCTAssertFalse(inbox.message.isNew)
        XCTAssertTrue(inbox.oldestNew())
        XCTAssertEqual(inbox.message.id, "drawings-1")
    }

    func testReloadRetainsReviewAndTagsButRepositionsOnOldestNew() throws {
        var inbox = try Inbox()
        let events = try [XCTUnwrap(inbox.decide(.tag)), XCTUnwrap(inbox.decide(.unreadNext))]
        inbox.selectMessage("contract-1")
        let saved = try JSONEncoder().encode(events)
        XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains("@"))
        var restored = try Inbox(events: JSONDecoder().decode([Decision].self, from: saved))
        XCTAssertEqual(restored.message.id, "drawings-1")
        XCTAssertFalse(restored.canUndo)
        restored.selectMessage("visit-2")
        XCTAssertFalse(restored.message.isNew)
        XCTAssertTrue(restored.message.unread)
        XCTAssertTrue(restored.message.tagged)
        restored = try Inbox(navigation: restored.navigation)
        XCTAssertEqual(restored.message.id, "visit-2")
        XCTAssertTrue(restored.message.isNew)
        XCTAssertEqual(restored.taggedCount, 0)
    }

    func testSentItemsCannotBeReviewedAsIncoming() throws {
        var inbox = try Inbox()
        inbox.selectMessage("visit-3")
        XCTAssertTrue(inbox.message.sent)
        XCTAssertNil(inbox.message.guess)
        XCTAssertNil(inbox.decide(.unreadNext))
        XCTAssertNil(inbox.decide(.readNext))
        XCTAssertNil(inbox.decide(.toggleRead))
        XCTAssertFalse(inbox.message.unread)
        XCTAssertFalse(inbox.message.isNew)
        XCTAssertFalse(inbox.canUndo)
        XCTAssertEqual(inbox.message.id, "visit-3")
    }

    func testEachReceivedMessageGetsItsOwnHint() throws {
        let inbox = try Inbox()
        for message in inbox.threads.flatMap({ $0.messages }) {
            XCTAssertEqual(message.guess == nil, message.sent)
        }
        XCTAssertEqual(inbox.thread.messages.map { $0.guess?.app },
                       ["Apple Mail", "Outlook", nil, "iOS Mail", "Outlook"])
        XCTAssertEqual(inbox.threads[0].messages.first?.guess?.app, "Gmail")
        let quotedOnly = inbox.threads.first { $0.id == "checkin" }
        XCTAssertEqual(quotedOnly?.messages.first?.guess?.app, "Unknown")
    }

    func testUnsortedArrivalsTiesAndNewReplyAfterRestart() throws {
        let initial = try fixture(["c", "a"])
        var inbox = try Inbox(data: initial)
        XCTAssertEqual(inbox.thread.messages.map { $0.id }, ["c", "a"])
        XCTAssertEqual(inbox.message.id, "a")
        let event = try XCTUnwrap(inbox.decide(.readNext))
        let updated = try fixture(["a", "b", "c"])
        let reloaded = try Inbox(data: updated, events: [event])
        XCTAssertEqual(event.context.threadMessageIDs, ["c", "a"])
        XCTAssertEqual(reloaded.message.id, "b")
        XCTAssertEqual(reloaded.newCount, 2)
        XCTAssertFalse(reloaded.message.unread, "A new arrival can already be read elsewhere")
        var navigation = reloaded
        XCTAssertFalse(navigation.step(.backward), "Skip a reviewed arrival at the same timestamp.")
        XCTAssertTrue(navigation.step(.forward))
        XCTAssertEqual(navigation.message.id, "c")
        XCTAssertFalse(navigation.step(.forward))
        XCTAssertTrue(navigation.step(.backward))
        XCTAssertEqual(navigation.message.id, "b")
        XCTAssertEqual(navigation.newCount, 2)
        XCTAssertEqual(navigation.unreadCount, 0)
    }

    func testInvalidMailboxFailsToLoadWithoutAmbiguousSelection() throws {
        XCTAssertThrowsError(try Inbox(data: Data("[]".utf8)))
        XCTAssertThrowsError(try Inbox(data: fixture([])))
        XCTAssertThrowsError(try Inbox(data: fixture(["a", "a"])))
    }

    private func fixture(_ ids: [String]) throws -> Data {
        let messages: [[String: Any]] = ids.map { id in
            ["id": id, "name": "Test", "address": "test@example.org",
             "date": "2026-04-01T18:56:00Z", "body": "Sample", "isNew": true,
             "unread": false, "sent": false, "headers": [String: String](), "html": ""]
        }
        return try JSONSerialization.data(withJSONObject: [
            ["id": "thread", "subject": "Test", "messages": messages]
        ])
    }
}
