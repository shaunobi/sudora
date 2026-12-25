import Foundation
import SudoraCore
import XCTest

final class DecisionTests: XCTestCase {
    func testReviewCapturesInputBeforeAdvancingAndRetractsByID() throws {
        var inbox = try Inbox()
        let id = UUID()
        let time = Date(timeIntervalSince1970: 1_800_000_000)
        let original = inbox.message
        let ids = inbox.thread.messages.map(\.id)
        let review = try XCTUnwrap(inbox.decide(.unreadNext, id: id, at: time))
        XCTAssertEqual(review.id, id)
        XCTAssertEqual(review.timestamp, time)
        XCTAssertEqual(review.source, "sample-v1")
        XCTAssertEqual(review.context.navigation, .triage)
        XCTAssertEqual(review.context.messageID, original.id)
        XCTAssertEqual(review.context.threadMessageIDs, ids)
        XCTAssertTrue(review.context.before.isNew)
        XCTAssertFalse(review.after.isNew)
        XCTAssertTrue(review.after.unread)
        XCTAssertNotEqual(inbox.message.id, original.id)

        inbox.step(.forward)
        let undo = try XCTUnwrap(inbox.decide(.undo))
        XCTAssertEqual(undo.undoOf, id)
        XCTAssertEqual(undo.context.messageID, original.id)
        XCTAssertEqual(undo.after, review.context.before)
        let correction = try XCTUnwrap(inbox.decide(.readNext))
        let tag = try XCTUnwrap(inbox.decide(.tag))
        XCTAssertEqual(Decision.actuals(in: [review, undo, correction, tag]), [correction, tag])
    }

    func testNavigationAndUnchangedFlagsDoNotCreateLabelsOrUndoSteps() throws {
        var inbox = try Inbox(navigation: .readThrough)
        let start = inbox.message.id
        XCTAssertNil(inbox.decide(.readNext))
        XCTAssertNotEqual(inbox.message.id, start)
        XCTAssertNil(inbox.decide(.undo))
        inbox.moveMessage(1)
        let tag = try XCTUnwrap(inbox.decide(.tag))
        XCTAssertEqual(tag.context.anchorID, "feedback-2")
        XCTAssertEqual(tag.context.messageID, start)
        XCTAssertFalse(tag.context.before.tagged)
        XCTAssertTrue(tag.after.tagged)
        XCTAssertEqual(try XCTUnwrap(inbox.decide(.undo)).undoOf, tag.id)
        XCTAssertNil(inbox.decide(.undo))
    }

    func testLocalJournalRestoresFlagsRepairsInterruptedAppendAndResets() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = DecisionJournal(directory: directory)
        var inbox = try await journal.open(navigation: .triage)
        let message = inbox.message
        let tag = try XCTUnwrap(inbox.decide(.tag))
        let status = try XCTUnwrap(inbox.decide(.toggleRead))
        try await journal.append(tag)
        try await journal.append(status)
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: directory,
                                                                         includingPropertiesForKeys: nil).first)
        let data = try Data(contentsOf: file)
        let text = String(decoding: data, as: UTF8.self)
        for field in [message.address, message.name, message.body, inbox.thread.subject, "headers", "html"] {
            XCTAssertFalse(text.contains(field))
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
        try (data + Data("{\"id\"".utf8)).write(to: file)

        let reopened = DecisionJournal(directory: directory)
        var restored = try await reopened.open(navigation: .triage)
        XCTAssertEqual(try Data(contentsOf: file), data)
        restored.selectMessage(message.id)
        XCTAssertTrue(restored.message.tagged)
        XCTAssertFalse(restored.message.unread)
        XCTAssertFalse(restored.message.isNew)
        let untag = try XCTUnwrap(restored.decide(.tag))
        try await reopened.append(untag)
        let events = try await reopened.read()
        XCTAssertEqual(events.map(\.id), [tag.id, status.id, untag.id])
        let reset = try await reopened.open(navigation: .triage, reset: true)
        XCTAssertEqual(reset.message.id, message.id)
        XCTAssertTrue(reset.message.isNew)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        _ = try await reopened.open(navigation: .triage, reset: true)
    }

    func testCompleteCorruptEntryIsReportedAndPreserved() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = DecisionJournal(directory: directory)
        var inbox = try Inbox()
        try await journal.append(XCTUnwrap(inbox.decide(.tag)))
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: directory,
                                                                         includingPropertiesForKeys: nil).first)
        let damaged = try Data(contentsOf: file) + Data("bad row\n".utf8)
        try damaged.write(to: file)
        do {
            _ = try await journal.open(navigation: .triage)
            XCTFail("Expected a decoding error")
        } catch is DecodingError {}
        XCTAssertEqual(try Data(contentsOf: file), damaged)
    }
}
