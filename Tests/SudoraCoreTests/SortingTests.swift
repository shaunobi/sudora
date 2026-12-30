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
        XCTAssertEqual(sorting.inboxes.map(\.name), ["All", "Important", "Atlas Roofing", "Newsletters", "Notifications", "Other"])
        let client = threads.filter { sorting.holds($0.id, in: sorting.inboxes[2]) }
        XCTAssertEqual(client.count, 4)
        XCTAssertTrue(client.allSatisfy { sorting.holds($0.id, in: .important) }, "A client’s thread can also be important.")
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
        XCTAssertEqual([MailInbox.all, .important, .newsletters, .notifications, .other].map(count), [21, 5, 1, 14, 1])
        XCTAssertEqual(sorting.unread(in: threads)[MailInbox.other.id], 1)
        XCTAssertEqual(sorting.occupied(by: [], keeping: .other), [.all, .important, .other])
    }

    func testSavedMailIsSortedOnce() async throws {
        let (_, _, database) = try await sort([mail("receipt", from: "no-reply@shop.example", to: own, daysAgo: 1)])
        try await database.set("sorting", 0)
        let before = try await database.sorting(own: own)
        XCTAssertEqual(before.inboxes, [.all])
        try await database.sortSavedMail()
        let after = try await database.sorting(own: own)
        XCTAssertEqual(after.inboxes.count, 5)
        XCTAssertEqual(after.places.values.first, [MailInbox.notifications.id])
    }

    func testCompanyNamesComeFromTheirMail() {
        XCTAssertEqual(Company.name("atlas-roofing.example", in: ["www.atlas-roofing.example\natlas roofing\nAtlas Roofing Inc"]), "Atlas Roofing")
        XCTAssertEqual(Company.name("mail.abcd.example", in: ["A B C D", "ABCD Ltd"]), "ABCD")
        XCTAssertEqual(Company.name("northwind.example", in: ["Hello"]), "Northwind")
    }
}
