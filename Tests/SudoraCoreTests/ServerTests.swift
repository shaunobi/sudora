import Foundation
import XCTest
@testable import SudoraCore

final class PracticeServer: @unchecked Sendable {
    struct State: Decodable {
        struct Message: Decodable { let uid: Int, flags: [String], raw: String }
        struct Sent: Decodable { let to: [String], data: String }
        let log: [String], sent: [Sent], events: [String: String], folders: [String: [Message]]
    }

    private let process = Process()
    private let input = Pipe()
    let ports: [Int]
    let password = "pa\"ss\\word"
    var web: URL { URL(string: "http://127.0.0.1:\(ports[2])/")! }

    init(_ arguments: String...) throws {
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("practice_server.py").path] + arguments
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        ports = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
            .split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
    }

    deinit { process.terminate() }

    var settings: AccountSettings {
        AccountSettings(name: "Robin Davis", email: "robin@studio.example", user: "robin@studio.example",
                        incoming: Server(host: "127.0.0.1", port: ports[0], security: .none),
                        outgoing: Server(host: "127.0.0.1", port: ports[1], security: .none))
    }

    func post(_ text: String, path: String = "", folder: String = "INBOX", flags: String = "", date: String? = nil) async throws {
        var request = URLRequest(url: web.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.httpBody = Data(text.utf8)
        request.setValue(folder, forHTTPHeaderField: "X-Folder")
        request.setValue(flags, forHTTPHeaderField: "X-Flags")
        if let date { request.setValue(date, forHTTPHeaderField: "X-Date") }
        _ = try await URLSession.shared.data(for: request)
    }

    func mail(_ id: String, _ subject: String, from: String = "Elena Park <elena@atlas.example>", minutes: Double = 0,
              extra: String = "", body: String = "Hello there.", folder: String = "INBOX", flags: String = "") async throws {
        let date = MailText.formatter("EEE, d MMM yyyy HH:mm:ss Z").string(from: Date.now.addingTimeInterval(minutes * 60 - 3600))
        try await post("Message-ID: <\(id)>\nDate: \(date)\nFrom: \(from)\nTo: robin@studio.example\nSubject: \(subject)\n\(extra)"
                       + (extra.lowercased().contains("content-type") ? "\n" : "Content-Type: text/plain; charset=utf-8\n\n") + body,
                       folder: folder, flags: flags)
    }

    func state() async throws -> State {
        try await JSONDecoder().decode(State.self, from: URLSession.shared.data(from: web).0)
    }
}

final class SecureServer: @unchecked Sendable {
    private let process = Process()
    let address: Server

    init(silent: Bool) throws {
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", """
        import socket, ssl, subprocess, sys, tempfile, time
        listener = socket.create_server(("127.0.0.1", 0))
        with tempfile.TemporaryDirectory() as folder:
            pem = folder + "/server.pem"
            subprocess.run(["/usr/bin/openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2",
                            "-subj", "/CN=mail.example.com", "-keyout", pem, "-out", folder + "/cert.pem"],
                           check=True, stderr=subprocess.DEVNULL)
            context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            context.load_cert_chain(folder + "/cert.pem", pem)
        print(listener.getsockname()[1], flush=True)
        client, _ = listener.accept()
        if sys.argv[1] == "silent": time.sleep(60)
        lines = client.makefile("rb")
        client.sendall(b"* OK ready\\r\\n")
        tag = lines.readline().split()[0]
        client.sendall(b"* CAPABILITY IMAP4rev1 STARTTLS AUTH=PLAIN\\r\\n" + tag + b" OK done\\r\\n")
        tag = lines.readline().split()[0]
        client.sendall(tag + b" OK go\\r\\n")
        try: context.wrap_socket(client, server_side=True)
        except OSError: pass
        time.sleep(60)
        """, silent ? "silent" : "refuse"]
        process.standardOutput = output
        try process.run()
        let port = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
        address = Server(host: "127.0.0.1", port: Int(port.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0, security: .startTLS)
    }

    deinit { process.terminate() }
}

final class Reports: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    private var names: [String] = []
    var failures: [String] { lock.withLock { values } }
    var arrivals: [String] { lock.withLock { names } }
    func add(_ event: MailAccount.Event) {
        if case .arrived(let mail) = event { lock.withLock { names += mail.values } }
        if case .failed(let text) = event { lock.withLock { values.append(text) } }
    }
}

final class ServerTests: XCTestCase {
    private func account(_ server: PracticeServer) throws -> (MailAccount, MailDatabase, Reports) {
        let database = try MailDatabase(directory: nil)
        let reports = Reports()
        return (MailAccount(settings: server.settings, password: server.password, database: database) { reports.add($0) }, database, reports)
    }

    private func inbox(_ database: MailDatabase) async throws -> [MailThread] {
        let folder = try await database.folders().first { $0.role == .inbox }
        return try await database.threads(in: XCTUnwrap(folder))
    }

    private func opened(_ threads: [MailThread]) throws -> Inbox { try XCTUnwrap(Inbox(threads: threads)) }

    private let designed = """
    --a\nContent-Type: multipart/alternative; boundary=b\n\n--b\nContent-Type: text/plain; charset=iso-8859-1
    Content-Transfer-Encoding: quoted-printable\n\nCaf=E9 menu\n--b\nContent-Type: text/html; charset=utf-8\n\n<p>Café <img src="cid:pic@x"></p>\n--b--
    --a\nContent-Type: image/png; name=pic.png\nContent-ID: <pic@x>\nContent-Disposition: inline; filename=pic.png\nContent-Transfer-Encoding: base64\n\niVBORw0K
    --a\nContent-Type: application/pdf\nContent-Disposition: attachment; filename="menu, spring.pdf"\nContent-Transfer-Encoding: base64\n\nJVBERi0x\n--a--
    """

    func testReadingNeverChangesTheMailbox() async throws {
        let server = try PracticeServer()
        try await server.mail("one@x", "Lunch", body: "Shall we?")
        try await server.mail("two@x", "Re: Lunch", from: "robin@studio.example", minutes: 1, extra: "In-Reply-To: <one@x>\n",
                              folder: "INBOX.Sent", flags: "\\Seen")
        try await server.mail("three@x", "=?utf-8?q?Men=C3=BC?=", minutes: 2,
                              extra: "MIME-Version: 1.0\nContent-Type: multipart/mixed; boundary=a\n", body: designed)
        let before = try await server.state().folders.mapValues { $0.map(\.flags) }
        let (account, database, reports) = try account(server)
        await account.refresh()
        XCTAssertEqual(reports.failures, [])

        let folders = try await database.folders()
        XCTAssertEqual(folders.map(\.name), ["Inbox", "Sent", "Entwürfe", "Trash"])
        let threads = try await inbox(database)
        XCTAssertEqual(threads.map(\.subject), ["Menü", "Lunch"])
        XCTAssertEqual(threads[1].messages.map(\.sent), [true, false])
        XCTAssertEqual(threads[1].messages.map(\.movable), [false, true])
        XCTAssertTrue(threads[1].messages[1].isNew)

        let menu = threads[0].messages[0]
        let content = try await database.contents(threads[0])[menu.id]!
        XCTAssertEqual(content.text, "Café menu")
        XCTAssertEqual(content.attachments.map(\.name), ["menu, spring.pdf"])
        let file = try await account.data(for: content.attachments[0], of: menu)
        XCTAssertEqual(String(decoding: file, as: UTF8.self), "%PDF-1")

        let found = try await database.search("caf men")
        XCTAssertEqual(found.map(\.subject), ["Menü"])
        let nothing = try await database.search("\"unbalanced (")
        XCTAssertTrue(nothing.isEmpty)

        let state = try await server.state()
        XCTAssertEqual(state.folders.mapValues { $0.map(\.flags) }, before)
        for command in state.log {
            XCTAssertTrue(["LIST", "STATUS", "EXAMINE", "FETCH"].contains { command.hasPrefix($0) }, command)
            XCTAssertFalse(command.contains("BODY["), "Only peeking leaves mail unread.")
        }
        await account.refresh()
        let again = try await server.state().log.dropFirst(state.log.count)
        XCTAssertTrue(again.allSatisfy { !$0.hasPrefix("FETCH") }, "Unchanged folders are not read again.")
    }

    func testNewMailRemovalReadElsewhereAndRenumbering() async throws {
        let server = try PracticeServer()
        try await server.mail("one@x", "One")
        try await server.mail("two@x", "Two", minutes: 1)
        let (account, database, reports) = try account(server)
        await account.refresh()
        let first = try await inbox(database)
        var view = try XCTUnwrap(Inbox(threads: first))
        view.decide(.toggleRead)
        try await database.save(view.take())
        let queued = try await database.changes()
        XCTAssertEqual(queued.map(\.unread), [false])

        try await server.post("1", path: "flags", flags: "\\Seen")
        try await server.post("2", path: "flags", flags: "\\Seen \\Deleted")
        try await server.mail("three@x", "Three", minutes: 2, extra: "References: <one@x>\n")
        await account.refresh()
        let threads = try await inbox(database)
        XCTAssertEqual(threads.count, 1)
        XCTAssertEqual(threads[0].messages.count, 2)
        XCTAssertFalse(threads[0].messages[1].queued)
        let left = try await database.changes()
        XCTAssertTrue(left.isEmpty, "Mail read elsewhere needs no change.")

        try await server.post("", path: "renumber")
        await account.refresh()
        let after = try await inbox(database)
        XCTAssertEqual(after[0].messages.count, 2)
        XCTAssertEqual(reports.failures, [])
    }

    func testServerPushesNewMailWithoutChangingTheMailbox() async throws {
        let server = try PracticeServer()
        try await server.mail("one@x", "One")
        let (account, database, reports) = try account(server)
        let watching = Task { await account.watch(renewing: .milliseconds(300)) }
        func wait(_ done: () async throws -> Bool) async throws {
            for _ in 0..<100 where try await !done() { try await Task.sleep(for: .milliseconds(50)) }
        }
        try await wait { try await server.state().log.filter { $0 == "IDLE" }.count > 1 }
        XCTAssertEqual(reports.arrivals, [], "Mail already there at launch isn’t announced.")
        try await server.mail("two@x", "Two", minutes: 1)
        try await wait { reports.arrivals.count == 1 }
        XCTAssertEqual(reports.arrivals.count, 1)
        let threads = try await inbox(database)
        XCTAssertEqual(threads.map(\.subject), ["Two", "One"])
        XCTAssertEqual(reports.failures, [])
        let state = try await server.state()
        XCTAssertTrue(state.folders["INBOX"]!.allSatisfy(\.flags.isEmpty))
        watching.cancel()
        await account.close()
        await watching.value
    }

    func testWinmailFilesAreUnpackedInNewAndSavedMail() async throws {
        let server = try PracticeServer()
        let (account, database, reports) = try account(server)
        func post(_ id: String, _ data: [UInt8]) async throws {
            try await server.mail(id, "Plans", extra: "MIME-Version: 1.0\nContent-Type: multipart/mixed; boundary=b\n", body: """
            --b
            Content-Type: text/plain; charset=utf-8

            Hello zebra.
            --b
            Content-Type: application/ms-tnef; name="winmail.dat"
            Content-Disposition: attachment; filename="winmail.dat"
            Content-Transfer-Encoding: base64

            \(Data(data).base64EncodedString())
            --b--
            """)
        }
        try await post("good@x", PackedMail.sample)
        try await post("bad@x", [1, 2, 3])
        await account.refresh()
        func read(_ id: String) async throws -> (MailMessage, MessageContent) {
            let threads = try await inbox(database)
            let message = try XCTUnwrap(threads.flatMap(\.messages).first { $0.id == MailMessage.key(id) })
            let content = try await database.content(message.id, folder: message.folder)
            return (message, try XCTUnwrap(content))
        }
        let (message, content) = try await read("good@x")
        XCTAssertEqual(content.text, "Hello zebra.")
        XCTAssertTrue(content.html?.contains("Café") == true)
        XCTAssertEqual(content.attachments.map(\.name), ["Größe 2027.xlsx"])
        XCTAssertEqual(content.pictures.map(\.name), ["pic.png"])
        XCTAssertEqual(Set(content.parts.map(\.id)).count, 2)
        for (part, bytes) in zip(content.parts, [Data("numbers".utf8), Data([1, 2, 3])]) {
            let data = try await account.data(for: part, of: message)
            XCTAssertEqual(data, bytes)
        }
        let (_, damaged) = try await read("bad@x")
        XCTAssertEqual(damaged.attachments.map(\.name), ["winmail.dat"])

        var old = Arrival()
        old.uid = try await database.location(message.id, folder: message.folder)[0]
        old.content.parts = damaged.parts
        try await database.update([old], in: message.folder)
        try await database.set("winmail", 0)
        await account.refresh()
        let (again, unpacked) = try await read("good@x")
        XCTAssertEqual(again, message)
        XCTAssertEqual(unpacked, content)
        let found = try await database.search("zebra")
        XCTAssertEqual(found.flatMap(\.messages).count, 2)
        XCTAssertEqual(reports.failures, [])
    }

    func testWrongPasswordIsExplainedWithoutRepeatingIt() async throws {
        let server = try PracticeServer()
        do {
            try await MailAccount.check(server.settings, password: "wrong-one")
            XCTFail("Signed in with the wrong password.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("sign-in"))
            XCTAssertFalse(error.localizedDescription.contains("wrong-one"))
        }
        XCTAssertThrowsError(try Wire(Server(host: "mail.example.com", port: 143, security: .none)))
    }

    func testSignInStopsWhenTheCertificateIsRefusedAfterSTARTTLS() async throws {
        let server = try SecureServer(silent: false)
        do {
            _ = try await IMAPClient(server: server.address, user: "robin", password: "secret")
            XCTFail("Sudora signed in to a server it can’t trust.")
        } catch let error as MailError {
            switch error {
            case .untrusted, .wrongName: break
            default: XCTFail("\(error)")
            }
        }
    }

    func testSilentServerGivesUp() async throws {
        let server = try SecureServer(silent: true)
        let wire = try Wire(server.address, patience: .seconds(1))
        do {
            _ = try await wire.line()
            XCTFail("A silent server answered.")
        } catch { XCTAssertEqual(error as? MailError, .slow) }
    }

    func testCalendarsAreFound() async throws {
        let server = try PracticeServer()
        let calendars = try await CalendarServer(user: "robin", password: server.password).calendars(at: server.web.absoluteString)
        XCTAssertEqual(calendars.map(\.name), ["Personal"])
        let old = try await CalendarServer(user: "robin", password: server.password).calendars(at: server.web.absoluteString + "remote.php/caldav/calendars/robin/personal")
        XCTAssertEqual(old, calendars, "The old ownCloud address makes a new copy each time an event is saved.")
        let saved = #"{"user":"robin","name":"Personal","calendar":"https:\/\/cloud.example\/remote.php\/caldav\/calendars\/robin\/personal\/"}"#
        XCTAssertEqual(try JSONDecoder().decode(CalendarSettings.self, from: Data(saved.utf8)).calendar.absoluteString,
                       "https://cloud.example/remote.php/dav/calendars/robin/personal/")
    }

    #if !CHANGES
    func testReadingVersionRefusesEveryChange() async throws {
        let server = try PracticeServer()
        try await server.mail("one@x", "One")
        let (account, database, _) = try account(server)
        await account.refresh()
        let rows = try await inbox(database)
        var view = try XCTUnwrap(Inbox(threads: rows))
        view.decide(.delete)
        try await database.save(view.take())
        let changes = try await database.changes()
        XCTAssertEqual(changes.count, 1)
        do { _ = try await account.apply(changes); XCTFail() } catch { XCTAssertTrue(error is Stage.Refusal) }
        var draft = Draft()
        draft.to = "robin@studio.example"
        do { _ = try await account.send(draft); XCTFail() } catch { XCTAssertTrue(error is Stage.Refusal) }
        let state = try await server.state()
        XCTAssertTrue(state.sent.isEmpty)
        XCTAssertEqual(state.folders["INBOX"]?.count, 1)
    }
    #endif

    #if CHANGES
    func testReviewedChangesReachTheServer() async throws {
        for arguments in [[], ["--no-move"]] {
            let server = try arguments.isEmpty ? PracticeServer() : PracticeServer("--no-move")
            try await server.mail("read@x", "Read", minutes: 0)
            try await server.mail("file@x", "File", minutes: 1)
            try await server.mail("bin@x", "Bin", minutes: 2)
            try await server.mail("late@x", "Late", minutes: 3)
            let (account, database, reports) = try account(server)
            await account.refresh()
            let rows = try await inbox(database)
            var view = try XCTUnwrap(Inbox(threads: rows))
            view.moveToEnd(.down)
            view.decide(.toggleRead)
            view.decide(.archive)
            view.decide(.delete)
            view.decide(.delete)
            try await database.save(view.take())
            let reviewed = try await database.changes()
            XCTAssertEqual(reviewed.compactMap(\.move), [.archive, .delete, .delete])

            view.decide(.undo)
            try await database.save(view.take())
            let outcome = try await account.apply(reviewed)
            XCTAssertEqual(outcome.applied, 3)
            XCTAssertEqual(outcome.problems.count, 1, "A change made after the review waits.")
            let state = try await server.state()
            XCTAssertEqual(state.folders["INBOX"]?.count, 2)
            XCTAssertEqual(state.folders["INBOX"]?.first?.flags, ["\\Seen"])
            XCTAssertEqual(state.folders["INBOX.Archive"]?.count, 1)
            XCTAssertEqual(state.folders["INBOX.Trash"]?.count, 1)
            await account.refresh()
            let threads = try await inbox(database)
            XCTAssertEqual(threads.map(\.subject), ["Late", "Read"])
            XCTAssertEqual(reports.failures, [])
        }
    }

    func testSpamGoesToJunkAndComesBack() async throws {
        let server = try PracticeServer()
        try await server.mail("win@x", "You won")
        let (account, database, reports) = try account(server)
        await account.refresh()
        var view = try await opened(inbox(database))
        XCTAssertEqual(view.decide(.spam)?.action, .spam)
        XCTAssertEqual(view.thread.move, .spam)
        view.decide(.spam)
        XCTAssertNil(view.thread.move, "The same key takes it back.")
        view.decide(.spam)
        try await database.save(view.take())
        var outcome = try await account.apply(database.changes())
        XCTAssertEqual(outcome.applied, 1)
        await account.refresh()
        var left = try await inbox(database)
        XCTAssertTrue(left.isEmpty)
        let folders = try await database.folders()
        let junk = try XCTUnwrap(folders.first { $0.role == .junk })
        view = try await opened(database.threads(in: junk))
        XCTAssertEqual(view.decide(.notSpam)?.after.move, .inbox)
        try await database.save(view.take())
        outcome = try await account.apply(database.changes())
        XCTAssertEqual(outcome.problems, [])
        await account.refresh()
        left = try await inbox(database)
        XCTAssertEqual(left.map(\.subject), ["You won"])
        XCTAssertEqual(reports.failures, [])
        let state = try await server.state()
        XCTAssertTrue(state.sent.isEmpty, "Marking spam never sends anything.")
    }

    func testQueuedMessageBecomesItsOwnThreadOnceSent() async throws {
        let server = try PracticeServer()
        try await server.mail("one@x", "One")
        let (account, database, _) = try account(server)
        await account.refresh()
        let own = Address(name: "Robin Davis", email: server.settings.email)
        var draft = Draft()
        (draft.to, draft.subject, draft.body, draft.state) = ("you@b.example", "Plan", "Hello", .waiting)
        try await database.save(draft)
        let kept = try await database.drafts()
        XCTAssertEqual(kept, [draft])
        let rows = try await inbox(database).adding(kept, own: own, startingThreads: true)
        let local = try XCTUnwrap(Inbox(threads: rows))
        XCTAssertEqual(local.threads.map(\.subject), ["Plan", "One"])
        XCTAssertEqual(local.queuedCount, 1)
        XCTAssertTrue(local.changes.isEmpty)
        var state = try await server.state()
        XCTAssertTrue(state.sent.isEmpty)

        _ = try await account.send(draft)
        await account.refresh()
        let sent = try await inbox(database)
        XCTAssertEqual(sent.first { $0.subject == "Plan" }?.messages.map(\.id), [draft.key(own: own.email)])
        XCTAssertEqual(sent.adding(kept, own: own, startingThreads: true).count, 2, "The sent copy replaces the local one.")
        var list = UnreadFilter(keeping: [draft.key(own: own.email)])
        XCTAssertEqual(Set(list.threads(sent).map(\.subject)), ["One", "Plan"])

        try await server.mail("answer@x", "Re: Plan", minutes: 90, extra: "References: <\(draft.messageID(own: own.email))>\n")
        await account.refresh()
        var view = try await opened(inbox(database))
        XCTAssertEqual(view.threads[0].messages.count, 2)
        view.selectThread(view.threads[0].id)
        view.decide(.archive)
        try await database.save(view.take())
        _ = try await account.apply(database.changes())
        await account.refresh()
        let left = try await inbox(database)
        XCTAssertEqual(left.map(\.subject), ["One"], "An archived conversation doesn’t come back because of a sent reply.")
        state = try await server.state()
        XCTAssertEqual(state.sent.map(\.to), [["you@b.example"]])
    }

    func testSentMailCanBeDeletedFromTheMainList() async throws {
        let server = try PracticeServer()
        try await server.mail("mine@x", "Mine", from: "robin@studio.example", folder: "INBOX.Sent")
        try await server.mail("reply@x", "Re: Gone", from: "robin@studio.example", extra: "References: <gone@x>\n", folder: "INBOX.Sent")
        let (account, database, _) = try account(server)
        await account.refresh()
        var view = try await opened(inbox(database))
        XCTAssertEqual(view.threads.map(\.subject), ["Mine"])
        XCTAssertNil(view.decide(.spam))
        XCTAssertNotNil(view.decide(.delete))
        try await database.save(view.take())
        let outcome = try await account.apply(database.changes())
        XCTAssertEqual(outcome.applied, 1)
        await account.refresh()
        let left = try await inbox(database)
        XCTAssertTrue(left.isEmpty)
    }

    func testChangesStopWhenTheFolderWasReplaced() async throws {
        let server = try PracticeServer()
        try await server.mail("one@x", "One")
        let (account, database, _) = try account(server)
        await account.refresh()
        let rows = try await inbox(database)
        var view = try XCTUnwrap(Inbox(threads: rows))
        view.decide(.delete)
        try await database.save(view.take())
        try await server.post("", path: "renumber")
        let outcome = try await account.apply(database.changes())
        XCTAssertEqual(outcome.applied, 0)
        let state = try await server.state()
        XCTAssertEqual(state.folders["INBOX"]?.count, 1)
    }

    func testSendingWithAttachmentThenReadingItBack() async throws {
        let server = try PracticeServer()
        let (account, database, reports) = try account(server)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Größe \(UUID().uuidString).txt")
        try Data("weights".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        var draft = Draft()
        draft.to = "Robin <robin@studio.example>"
        draft.bcc = "quiet@b.example"
        draft.subject = "Très bien"
        draft.body = "Line one\n.\n.dots stay\nTrailing space \nEnd — ok"
        draft.files = [.init(url: file, type: "text/plain")]
        let warning = try await account.send(draft)
        XCTAssertNil(warning)
        let state = try await server.state()
        XCTAssertEqual(state.sent.map(\.to), [["robin@studio.example", "quiet@b.example"]])
        XCTAssertFalse(state.sent[0].data.contains("quiet"))
        XCTAssertTrue(state.folders["INBOX.Sent"]?.first?.raw.contains("Bcc: quiet@b.example") == true)
        await account.refresh()
        let threads = try await inbox(database)
        let message = try XCTUnwrap(threads.first?.messages.first)
        let content = try await database.contents(threads[0])[message.id]!
        XCTAssertEqual(threads[0].subject, "Très bien")
        XCTAssertEqual(threads[0].messages.count, 1, "The Sent copy and the delivered copy are one message.")
        XCTAssertEqual(content.text, draft.body)
        XCTAssertEqual(content.attachments.map(\.name), [file.lastPathComponent])
        let data = try await account.data(for: content.attachments[0], of: message)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "weights")
        XCTAssertEqual(reports.failures, [])

        draft.to = "nobody@b.example"
        do { _ = try await account.send(draft); XCTFail() } catch { XCTAssertTrue(error.localizedDescription.contains("No such person")) }
    }

    func testAnsweringAnInvitationRepliesAndFillsTheCalendar() async throws {
        let server = try PracticeServer()
        try await server.mail("meet@x", "Invitation", extra: "Content-Type: text/calendar; method=REQUEST; charset=utf-8\n",
                              body: FormatTests.invitation.replacingOccurrences(of: "\r", with: ""))
        let (account, database, _) = try account(server)
        await account.refresh()
        let threads = try await inbox(database)
        let message = threads[0].messages[0]
        let contents = try await database.contents(threads[0])
        let content = try XCTUnwrap(contents[message.id])
        let own = Address(name: "Robin Davis", email: server.settings.email)
        let calendar = try await CalendarServer(user: "robin", password: server.password).calendars(at: server.web.absoluteString)[0]
        let settings = CalendarSettings(user: "robin", calendar: calendar.url, name: calendar.name)
        for (i, answer) in [Invitation.Answer.accept, .maybe, .decline].enumerated() {
            let draft = try XCTUnwrap(Outgoing.answer(answer, to: message, content: content, own: own))
            XCTAssertEqual(draft.recipients, [try XCTUnwrap(Invitation(content.calendar ?? "")?.organizer)])
            try await database.save(draft)
            let kept = try await database.drafts()
            XCTAssertEqual(kept.first { $0.id == draft.id }, draft)
            let shown = threads.adding([draft], own: own, startingThreads: true)
            XCTAssertEqual(shown.map(\.messages.count), [2], "The reply waits in the invitation’s thread.")
            let before = try await server.state()
            XCTAssertEqual(before.sent.count, i, "Queueing sends nothing.")
            if answer == .accept { XCTAssertTrue(before.events.isEmpty) }
            _ = try await account.send(draft, calendar: settings, calendarPassword: server.password)
            let state = try await server.state()
            XCTAssertEqual(state.events.count, 1)
            XCTAssertTrue(state.events.values.first!.contains("PARTSTAT=\(answer.rawValue)"))
        }
        let state = try await server.state()
        XCTAssertEqual(state.sent.count, 3)
        XCTAssertTrue(state.sent[0].data.contains("method=REPLY"))
    }
    #endif
}
