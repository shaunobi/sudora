import Foundation
import XCTest
@testable import SudoraCore

final class SortingTests: XCTestCase {
    private let own = "robin@studio.example"
    private var uid: UInt32 = 0

    private func mail(_ thread: String, from: String, to: String, daysAgo: Double, text: String = "Hello there.", subject: String = "Hello",
                      headers: [(name: String, value: String)] = []) -> Arrival {
        uid += 1
        var a = Arrival()
        (a.uid, a.key, a.address, a.name) = (uid, "m\(uid)", from, from)
        a.sent = from == own
        a.unread = !a.sent
        a.date = .now.addingTimeInterval(-daysAgo * 86400)
        a.content.messageID = a.key
        a.content.references = [thread]
        a.content.subject = subject
        a.content.text = text
        a.content.to = [Address(email: to)]
        a.sender = Sender.classify(from, a.content, headers: headers)
        return a
    }

    private func sort(_ mail: [Arrival]) async throws -> (Sorting, [MailThread], MailDatabase) {
        let database = try MailDatabase(directory: nil)
        try await database.setFolders([("INBOX", "Inbox", .inbox), ("Sent", "Sent", .sent)])
        let folders = try await database.folders()
        for folder in folders {
            try await database.insert(mail.filter { $0.sent == (folder.role == .sent) }, into: folder.id, freshSince: .distantPast)
        }
        return (try await database.sorting(own: own), try await database.threads(in: folders[0]), database)
    }

    private func exchange(with person: String, text: String = "Thanks!", daysAgo: Double = 1) -> [Arrival] {
        (0..<4).flatMap { i in
            let thread = "\(person)-\(i)", day = daysAgo + Double(i) * 20
            return [mail(thread, from: person, to: own, daysAgo: day + 1, text: text, subject: "Plan"),
                    mail(thread, from: own, to: person, daysAgo: day, subject: "Plan")]
        }
    }

    func testCompaniesWrittenWithRegularlyBecomeInboxes() async throws {
        let elena = "elena@atlasroofing.example"
        var received: [Arrival] = exchange(with: elena, text: "Thanks!\nElena Park | Atlas Roofing, Inc.")
        received += exchange(with: "sam@gmail.com")
        received += exchange(with: "old@quiet.example", daysAgo: 100)
        received += exchange(with: "kim@studio.example")
        received.append(mail("once", from: "ann@stranger.example", to: own, daysAgo: 1))
        let (sorting, threads, _) = try await sort(received)
        XCTAssertEqual(sorting.inboxes.map(\.name), ["All", "Unread", "Sent", "Atlas Roofing", "Newsletters", "Notifications", "Other"])
        let client = threads.filter { sorting.holds($0.id, in: sorting.inboxes[3]) }
        XCTAssertEqual(client.count, 4)
        XCTAssertTrue(client.allSatisfy { sorting.holds($0.id, in: .sent) }, "A thread you answered is also in Sent.")
    }

    func testEveryReceivedThreadHasAnInboxBesidesAll() async throws {
        var received: [Arrival] = exchange(with: "sam@gmail.com")
        received += [
            mail("news", from: "ann@weekly.example", to: own, daysAgo: 1, headers: [("list-unsubscribe", "<https://weekly.example>")]),
            mail("receipt", from: "no-reply@shop.example", to: own, daysAgo: 1),
            mail("pitch", from: "ann@stranger.example", to: own, daysAgo: 1),
            mail("away", from: "sam@gmail.com", to: own, daysAgo: 1, subject: "Automatic reply: Plan"),
            mail("group", from: "sam@gmail.com", to: "team@studio.example", daysAgo: 1, headers: [("list-id", "team")]),
        ]
        for i in 0..<12 { received.append(mail("report-\(i)", from: "reports@studio.example", to: own, daysAgo: 1)) }
        let (sorting, threads, _) = try await sort(received)
        func count(_ inbox: MailInbox) -> Int { threads.count { sorting.holds($0.id, in: inbox) } }
        XCTAssertEqual([MailInbox.all, .unread, .sent, .newsletters, .notifications, .other].map(count), [21, 21, 4, 1, 14, 6])
        XCTAssertEqual(sorting.unread(in: threads)[MailInbox.other.id], 6)
        XCTAssertEqual(sorting.occupied(by: [], keeping: .other), [.all, .unread, .sent, .other])
    }

    func testAllAndSentHoldThreadsThatLeftTheInbox() async throws {
        let elena = "elena@atlasroofing.example"
        let received: [Arrival] = [mail("kept", from: elena, to: own, daysAgo: 3), mail("kept", from: own, to: elena, daysAgo: 2),
                                   mail("gone", from: elena, to: own, daysAgo: 5), mail("gone", from: own, to: elena, daysAgo: 4)]
        let filed = mail("filed", from: elena, to: own, daysAgo: 6)
        var (sorting, _, database) = try await sort(received.filter { $0.key != "m3" })
        try await database.setFolders([("INBOX", "Inbox", .inbox), ("Sent", "Sent", .sent), ("Work", "Work", .other), ("Trash", "Trash", .trash)])
        for folder in try await database.folders() where [.other, .trash].contains(folder.role) {
            try await database.insert([folder.role == .other ? filed : mail("trashed", from: elena, to: own, daysAgo: 7)], into: folder.id, freshSince: .distantPast)
        }
        let folders = try await database.folders()
        let main = try await database.threads(in: folders[0])
        let sent = try await database.otherThreads(besides: main)
        XCTAssertEqual(main.count, 1, "An answered thread that left the inbox isn’t in the main list.")
        XCTAssertEqual(sent.map { $0.messages.map(\.id) }, [["m4"], ["m5"]], "Mail in other folders is there, but not Trash.")
        sorting.outside = Set(sent.map(\.id))
        XCTAssertEqual((main + sent).map { sorting.holds($0.id, in: .sent) }, [true, true, false])
        XCTAssertTrue(sent.allSatisfy { sorting.holds($0.id, in: .all) && !sorting.holds($0.id, in: .unread) })
        let unread = sorting.unread(in: main + sent)
        XCTAssertEqual([unread["all"], unread["unread"]], [2, 1], "Unread counts only the inbox.")
    }

    func testSavedMailIsSortedOnce() async throws {
        let (_, _, database) = try await sort([mail("receipt", from: "no-reply@shop.example", to: own, daysAgo: 1)])
        try await database.set("sorting", 0)
        let before = try await database.sorting(own: own)
        XCTAssertEqual(before.inboxes, [.all, .unread])
        try await database.sortSavedMail()
        let after = try await database.sorting(own: own)
        XCTAssertEqual(after.inboxes.count, 6)
        XCTAssertEqual(after.places.values.first, [MailInbox.notifications.id])
    }

    func testCompanyNamesComeFromTheirMail() {
        XCTAssertEqual(Company.name("atlas-roofing.example", in: ["www.atlas-roofing.example\natlas roofing\nAtlas Roofing Inc"]), "Atlas Roofing")
        XCTAssertEqual(Company.name("mail.abcd.example", in: ["A B C D", "ABCD Ltd"]), "ABCD")
        XCTAssertEqual(Company.name("northwind.example", in: ["Hello"]), "Northwind")
    }
}
