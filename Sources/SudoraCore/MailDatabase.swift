import Foundation

struct Arrival: Sendable {
    var uid: UInt32 = 0
    var key = ""
    var name = ""
    var address = ""
    var date = Date.now
    var unread = false
    var deleted = false
    var sent = false
    var preview = ""
    var guess: AppGuess?
    var sender = Sender.person
    var automatic = false
    var content = MessageContent()
}

public actor MailDatabase {
    private let db: SQLite
    private let journal: URL?
    private var companies: [String: String] = [:]

    public init(directory: URL?) throws {
        if let directory {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let file = directory.appendingPathComponent("mail.sqlite")
            db = try SQLite(path: file.path)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            journal = directory.appendingPathComponent("decisions.jsonl")
        } else {
            db = try SQLite(path: ":memory:")
            journal = nil
        }
        try db.script("""
        PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA secure_delete=ON;
        CREATE TABLE IF NOT EXISTS meta(name TEXT PRIMARY KEY, value BLOB);
        CREATE TABLE IF NOT EXISTS folders(id INTEGER PRIMARY KEY, path TEXT UNIQUE, name TEXT, role TEXT,
            validity TEXT, signature TEXT, seeded INTEGER DEFAULT 0);
        CREATE TABLE IF NOT EXISTS messages(id INTEGER PRIMARY KEY, folder INTEGER, uid INTEGER, key TEXT, thread INTEGER,
            subject TEXT, name TEXT, address TEXT, date REAL, sent INTEGER, unread INTEGER, deleted INTEGER,
            preview TEXT, attachments INTEGER, guess BLOB, UNIQUE(folder, uid));
        CREATE INDEX IF NOT EXISTS message_thread ON messages(thread);
        CREATE INDEX IF NOT EXISTS message_key ON messages(key);
        CREATE INDEX IF NOT EXISTS message_address ON messages(address);
        CREATE TABLE IF NOT EXISTS contents(id INTEGER PRIMARY KEY, value BLOB);
        CREATE TABLE IF NOT EXISTS links(message TEXT PRIMARY KEY, thread INTEGER);
        CREATE INDEX IF NOT EXISTS link_thread ON links(thread);
        CREATE TABLE IF NOT EXISTS local(key TEXT PRIMARY KEY, new INTEGER DEFAULT 0);
        CREATE TABLE IF NOT EXISTS changes(folder INTEGER, key TEXT, unread INTEGER, move TEXT, PRIMARY KEY(folder, key));
        CREATE TABLE IF NOT EXISTS drafts(id TEXT PRIMARY KEY, value BLOB, updated REAL);
        CREATE TABLE IF NOT EXISTS people(email TEXT PRIMARY KEY, name TEXT, written INTEGER);
        CREATE TABLE IF NOT EXISTS parties(message INTEGER, domain TEXT, sender INTEGER);
        CREATE INDEX IF NOT EXISTS party_message ON parties(message);
        CREATE INDEX IF NOT EXISTS party_domain ON parties(domain);
        CREATE TABLE IF NOT EXISTS later(key TEXT PRIMARY KEY, until REAL, newest REAL);
        CREATE VIRTUAL TABLE IF NOT EXISTS search USING fts5(subject, people, body, content='', contentless_delete=1);
        """)
        for (table, column) in [("messages", "automatic"), ("later", "reply")]
        where try db.rows("SELECT 1 FROM pragma_table_info(?) WHERE name=?", table, column, map: { $0.int(0) }).isEmpty {
            try db.script("ALTER TABLE \(table) ADD COLUMN \(column) INTEGER DEFAULT 0")
        }
        if try db.rows("SELECT 1 FROM pragma_table_info('messages') WHERE name='kind'", map: { $0.int(0) }).isEmpty {
            try db.script("ALTER TABLE messages ADD COLUMN kind INTEGER")
            if try db.rows("SELECT 1 FROM messages LIMIT 1", map: { $0.int(0) }).isEmpty {
                try db.run("INSERT INTO meta VALUES('sorting',?)", JSONEncoder().encode(Self.rules))
            }
        }
    }

    public func value<T: Decodable>(_ name: String, as type: T.Type = T.self) throws -> T? {
        try db.rows("SELECT value FROM meta WHERE name=?", name) { try JSONDecoder().decode(T.self, from: $0.data(0)) }.first
    }

    public func set<T: Encodable>(_ name: String, _ value: T) throws {
        try db.run("INSERT OR REPLACE INTO meta VALUES(?,?)", name, JSONEncoder().encode(value))
    }

    public func erase() throws {
        let read: Set<String>? = try value(Self.notesRead)
        try db.transaction {
            for table in ["meta", "folders", "messages", "contents", "links", "local", "changes", "drafts", "people", "parties", "later", "search"] {
                try db.run("DELETE FROM \(table)")
            }
        }
        companies = [:]
        try set("sorting", Self.rules)
        if let read { try set(Self.notesRead, read) }
        try db.script("VACUUM")
    }

    public func folders() throws -> [MailFolder] {
        try db.rows("""
        SELECT id, path, name, role FROM folders ORDER BY CASE role WHEN 'inbox' THEN 0 WHEN 'sent' THEN 1 WHEN 'drafts' THEN 2
        WHEN 'archive' THEN 3 WHEN 'other' THEN 4 WHEN 'junk' THEN 5 ELSE 6 END, name COLLATE NOCASE
        """) {
            MailFolder(id: $0.int(0), path: $0.text(1), name: $0.text(2), role: .init(rawValue: $0.text(3)) ?? .other)
        }
    }

    func setFolders(_ found: [(path: String, name: String, role: MailFolder.Role)]) throws {
        try db.transaction {
            let paths = Set(found.map(\.path))
            for folder in try folders() where !paths.contains(folder.path) {
                try clear(folder.id)
                try db.run("DELETE FROM changes WHERE folder=?", folder.id)
                try db.run("DELETE FROM folders WHERE id=?", folder.id)
            }
            for folder in found {
                try db.run("""
                INSERT INTO folders(path, name, role) VALUES(?,?,?)
                ON CONFLICT(path) DO UPDATE SET name=excluded.name, role=excluded.role
                """, folder.path, folder.name, folder.role.rawValue)
            }
        }
    }

    func state(of folder: Int64) throws -> (validity: String?, signature: String?, seeded: Bool) {
        try db.rows("SELECT validity, signature, seeded FROM folders WHERE id=?", folder) {
            ($0.optionalText(0), $0.optionalText(1), $0.bool(2))
        }.first ?? (nil, nil, false)
    }

    func reset(_ folder: Int64, validity: String) throws {
        try db.transaction {
            try clear(folder)
            try db.run("UPDATE folders SET validity=?, signature=NULL WHERE id=?", validity, folder)
        }
    }

    func finish(_ folder: Int64, signature: String?) throws {
        try db.run("UPDATE folders SET signature=?, seeded=1 WHERE id=?", signature, folder)
    }

    private func clear(_ folder: Int64) throws {
        try db.run("DELETE FROM search WHERE rowid IN (SELECT id FROM messages WHERE folder=?)", folder)
        try db.run("DELETE FROM contents WHERE id IN (SELECT id FROM messages WHERE folder=?)", folder)
        try db.run("DELETE FROM parties WHERE message IN (SELECT id FROM messages WHERE folder=?)", folder)
        try db.run("DELETE FROM messages WHERE folder=?", folder)
    }

    func reconcile(_ folder: Int64, server: [UInt32: Set<String>]) throws -> (missing: [UInt32], changed: Bool) {
        try db.transaction {
            var known = Set<UInt32>()
            var changed = false
            for row in try db.rows("SELECT id, uid, unread, deleted, key FROM messages WHERE folder=?", folder, map: {
                (id: $0.int(0), uid: UInt32($0.int(1)), unread: $0.bool(2), deleted: $0.bool(3), key: $0.text(4))
            }) {
                guard let flags = server[row.uid] else {
                    try remove(row.id)
                    changed = true
                    continue
                }
                known.insert(row.uid)
                let unread = !flags.contains("\\seen"), deleted = flags.contains("\\deleted")
                guard unread != row.unread || deleted != row.deleted else { continue }
                changed = true
                try db.run("UPDATE messages SET unread=?, deleted=? WHERE id=?", unread, deleted, row.id)
                if !unread { try db.run("UPDATE local SET new=0 WHERE key=?", row.key) }
            }
            try db.run("""
            UPDATE changes SET unread=NULL WHERE folder=? AND unread=
                (SELECT unread FROM messages m WHERE m.folder=changes.folder AND m.key=changes.key)
            """, folder)
            try db.run("""
            DELETE FROM changes WHERE folder=? AND (unread IS NULL AND move IS NULL
                OR key NOT IN (SELECT key FROM messages WHERE folder=?))
            """, folder, folder)
            return (server.keys.filter { !known.contains($0) }.sorted(by: >), changed)
        }
    }

    private func remove(_ id: Int64) throws {
        try db.run("DELETE FROM search WHERE rowid=?", id)
        try db.run("DELETE FROM contents WHERE id=?", id)
        try db.run("DELETE FROM parties WHERE message=?", id)
        try db.run("DELETE FROM messages WHERE id=?", id)
    }

    func insert(_ arrivals: [Arrival], into folder: Int64, freshSince: Date) throws {
        let encoder = JSONEncoder()
        try db.transaction {
            for a in arrivals {
                let thread = try link(a)
                try db.run("""
                INSERT OR IGNORE INTO messages(folder, uid, key, thread, subject, name, address, date, sent, unread, deleted,
                    preview, attachments, guess, automatic) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                """, folder, a.uid, a.key, thread, a.content.subject, a.name, a.address, a.date.timeIntervalSince1970,
                    a.sent, a.unread, a.deleted, a.preview, !a.content.attachments.isEmpty, a.guess.map(encoder.encode), a.automatic)
                let id = db.lastID
                try save(a, as: id)
                try sort(id, a.address, a.content, a.sender)
                if !a.sent, a.unread, a.date >= freshSince {
                    try db.run("INSERT OR IGNORE INTO local(key, new) VALUES(?,1)", a.key)
                }
                for person in a.sent ? a.content.to + a.content.cc : [Address(name: a.name, email: a.address)] {
                    try db.run("""
                    INSERT INTO people VALUES(?,?,?) ON CONFLICT(email) DO UPDATE SET written=written+excluded.written,
                        name=CASE WHEN name='' THEN excluded.name ELSE name END
                    """, person.email.lowercased(), person.name, a.sent)
                }
            }
        }
    }

    func packed() throws -> [Int64: [UInt32]] {
        let rows = try db.rows("""
        SELECT m.folder, m.uid, c.value FROM contents c JOIN messages m ON m.id=c.id
        WHERE CAST(c.value AS TEXT) LIKE '%ms-tnef%' OR CAST(c.value AS TEXT) LIKE '%win%.dat%'
        """) { try ($0.int(0), UInt32($0.int(1)), JSONDecoder().decode(MessageContent.self, from: $0.data(2))) }
        return Dictionary(grouping: rows.filter { $0.2.parts.contains(where: \.isWinmail) }, by: \.0).mapValues { $0.map(\.1) }
    }

    func update(_ arrivals: [Arrival], in folder: Int64) throws {
        try db.transaction {
            for a in arrivals {
                guard let id = try db.rows("SELECT id FROM messages WHERE folder=? AND uid=?", folder, a.uid, map: { $0.int(0) }).first else { continue }
                try db.run("UPDATE messages SET preview=?, attachments=? WHERE id=?", a.preview, !a.content.attachments.isEmpty, id)
                try save(a, as: id)
            }
        }
    }

    private func save(_ a: Arrival, as id: Int64) throws {
        try db.run("INSERT OR REPLACE INTO contents VALUES(?,?)", id, JSONEncoder().encode(a.content))
        let people = [Address(name: a.name, email: a.address)] + a.content.to + a.content.cc
        try db.run("INSERT OR REPLACE INTO search(rowid, subject, people, body) VALUES(?,?,?,?)",
                   id, a.content.subject, people.map(\.full).joined(separator: " "), a.content.text)
    }

    private func sort(_ id: Int64, _ address: String, _ content: MessageContent, _ sender: Sender) throws {
        try db.run("UPDATE messages SET kind=? WHERE id=?", sender.rawValue, id)
        try db.run("DELETE FROM parties WHERE message=?", id)
        let from = Company.domain(address)
        for domain in Set((content.to + content.cc).map { Company.domain($0.email) }).union([from]) {
            try db.run("INSERT INTO parties VALUES(?,?,?)", id, domain, domain == from)
        }
    }

    private static let rules = 1

    public func sortSavedMail() async throws {
        if try value("sorting", as: Int.self) != Self.rules {
            try db.run("UPDATE messages SET kind=NULL")
            try set("sorting", Self.rules)
        }
        while true {
            let batch = try db.rows("""
            SELECT m.id, m.address, c.value FROM messages m JOIN contents c ON c.id=m.id WHERE m.kind IS NULL ORDER BY m.id DESC LIMIT 500
            """) { try ($0.int(0), $0.text(1), JSONDecoder().decode(MessageContent.self, from: $0.data(2))) }
            guard !batch.isEmpty else { return }
            try db.transaction {
                for (id, address, content) in batch {
                    try sort(id, address, content, Sender.classify(address, content))
                }
            }
            await Task.yield()
        }
    }

    public func sorting(own: String, now: Date = .now) throws -> Sorting {
        var sorting = Sorting()
        guard try value("sorting", as: Int.self) == Self.rules,
              try db.rows("SELECT 1 FROM messages WHERE kind IS NULL LIMIT 1", map: { $0.int(0) }).isEmpty else { return sorting }
        let ownDomain = Company.domain(own)
        let familiar = """
        senders AS (SELECT lower(address) address, COUNT(*) received FROM messages WHERE sent=0 GROUP BY 1),
            familiar AS MATERIALIZED (SELECT email FROM people JOIN senders ON address=email WHERE written>0 AND written*10>=received),
            unanswered AS MATERIALIZED (SELECT address FROM senders WHERE received>=10 AND address NOT IN (SELECT email FROM familiar))
        """
        let known = "lower(m.address) IN (SELECT email FROM familiar)"
        let clients = try db.rows("""
        WITH \(familiar), mail AS MATERIALIZED (SELECT p.domain, p.sender, m.id, m.thread, m.date, m.sent, m.kind=0 OR \(known) AS person
                FROM parties p JOIN messages m ON m.id=p.message
                WHERE m.deleted=0 AND m.date>?1),
            written AS (SELECT domain, MAX(date) last FROM mail WHERE sent=1 GROUP BY domain
                HAVING COUNT(DISTINCT id)>=4 AND COUNT(DISTINCT CAST(date/2629800 AS INTEGER))>=2),
            received AS (SELECT domain, MAX(date) last FROM mail WHERE sent=0 AND sender=1 GROUP BY domain HAVING AVG(person)>0.5),
            answered AS (SELECT domain, COUNT(*) threads FROM (SELECT domain FROM mail GROUP BY domain, thread
                HAVING MAX(sent)=1 AND MAX(sent=0 AND sender=1)=1) GROUP BY domain)
        SELECT domain FROM written JOIN received USING(domain) JOIN answered USING(domain)
        WHERE MAX(written.last, received.last)>?2 AND threads>=2
        """, now.timeIntervalSince1970 - 730 * 86400, now.timeIntervalSince1970 - 60 * 86400) { $0.text(0) }
            .filter { $0 != ownDomain && !Company.personal.contains($0) }
        if companies.isEmpty { companies = try value("companies") ?? [:] }
        let unnamed = clients.filter { companies[$0] == nil }
        for domain in unnamed {
            companies[domain] = Company.name(domain, in: try db.rows("""
            SELECT m.subject, c.value FROM parties p JOIN messages m ON m.id=p.message JOIN contents c ON c.id=m.id
            WHERE p.domain=? AND p.sender=1 AND m.sent=0 ORDER BY m.date DESC LIMIT 200
            """, domain) { try $0.text(0) + "\n" + JSONDecoder().decode(MessageContent.self, from: $0.data(1)).text })
        }
        if !unnamed.isEmpty { try set("companies", companies) }
        let active = Set(clients)
        for (thread, domain) in try db.rows("""
        WITH \(familiar) SELECT DISTINCT m.thread, p.domain FROM parties p JOIN messages m ON m.id=p.message JOIN folders f ON f.id=m.folder
        WHERE m.deleted=0 AND f.role IN ('inbox','sent') AND (m.sent=1 OR m.kind!=1 OR \(known))
        """, map: { (String($0.int(0)), $0.text(1)) }) where active.contains(domain) {
            sorting.places[thread, default: []].insert(domain)
        }
        for row in try db.rows("""
        WITH \(familiar) SELECT m.thread, MAX(m.sent), MAX(m.sent=0 AND m.kind=0), MAX(m.sent=0 AND m.kind!=2 AND \(known)),
            MAX(m.kind=1),
            MAX(m.kind=2 OR m.sent=0 AND lower(m.address) IN (SELECT address FROM unanswered)), MIN(m.sent)
        FROM messages m JOIN folders f ON f.id=m.folder WHERE m.deleted=0 AND f.role IN ('inbox','sent') GROUP BY m.thread
        """, map: { (thread: String($0.int(0)), replied: $0.bool(1), person: $0.bool(2), known: $0.bool(3),
                     newsletter: $0.bool(4), machine: $0.bool(5), started: $0.bool(6)) }) {
            if sorting.places[row.thread] == nil, !row.started {
                let personal = row.replied && row.person || row.known
                let place: MailInbox = personal ? .other : row.newsletter ? .newsletters : row.machine ? .notifications : .other
                sorting.places[row.thread] = [place.id]
            }
            if row.replied { sorting.places[row.thread, default: []].insert(MailInbox.sent.id) }
        }
        let found: [MailInbox] = clients.map { MailInbox(id: $0, name: companies[$0] ?? $0) }
        sorting.inboxes = [.all, .sent]
        sorting.inboxes += found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        sorting.inboxes += [.newsletters, .notifications, .other]
        return sorting
    }

    private func link(_ a: Arrival) throws -> Int64 {
        var ids = Set(a.content.references)
        ids.insert(a.content.messageID.isEmpty ? a.key : a.content.messageID)
        var threads = Set<Int64>()
        for id in ids {
            threads.formUnion(try db.rows("SELECT thread FROM links WHERE message=?", id) { $0.int(0) })
        }
        let thread = try threads.min() ?? db.rows("SELECT COALESCE(MAX(thread),0)+1 FROM links") { $0.int(0) }[0]
        for other in threads where other != thread {
            try db.run("UPDATE messages SET thread=? WHERE thread=?", thread, other)
            try db.run("UPDATE links SET thread=? WHERE thread=?", thread, other)
        }
        for id in ids { try db.run("INSERT OR REPLACE INTO links VALUES(?,?)", id, thread) }
        return thread
    }

    private static let columns = """
    m.key, m.folder, m.name, m.address, m.date, m.preview, m.sent, m.attachments, m.guess, m.unread,
    COALESCE(l.new,0), c.unread, c.move, m.thread, m.subject, f.role
    """
    private static let joins = """
    messages m JOIN folders f ON f.id=m.folder LEFT JOIN local l ON l.key=m.key
    LEFT JOIN changes c ON c.folder=m.folder AND c.key=m.key
    """

    public func threads(in folder: MailFolder, now: Date = .now) throws -> [MailThread] {
        let rows = try db.rows("""
        SELECT \(Self.columns), m.thread IN (SELECT thread FROM messages WHERE folder=?1 AND deleted=0)
        FROM \(Self.joins) WHERE m.deleted=0 AND (m.folder=?1 OR (?2 AND f.role='sent'))
        AND m.thread IN (SELECT thread FROM messages WHERE folder=?1 AND deleted=0
            UNION SELECT s.thread FROM messages s JOIN folders sf ON sf.id=s.folder WHERE ?3 AND s.deleted=0
            GROUP BY s.thread HAVING SUM(sf.role!='sent')=0
            AND COUNT(DISTINCT s.key)=(SELECT COUNT(*) FROM links WHERE thread=s.thread))
        ORDER BY m.folder=?1 DESC, m.date DESC
        """, folder.id, ![.trash, .junk, .drafts].contains(folder.role), folder.role == .inbox) { row in
            try Self.message(row, movable: (row.int(1) == folder.id || !row.bool(16)) && ![.trash, .drafts].contains(folder.role))
        }
        return Self.group(rows, later: folder.role == .inbox ? try later(now) : [:])
    }

    public func sentThreads(besides shown: [MailThread], now: Date = .now) throws -> [MailThread] {
        let rows = try db.rows("""
        SELECT \(Self.columns) FROM \(Self.joins) WHERE m.deleted=0 AND f.role NOT IN ('trash','junk','drafts')
        AND m.thread IN (SELECT m.thread FROM messages m JOIN folders f ON f.id=m.folder WHERE m.deleted=0 AND f.role='sent')
        AND m.thread NOT IN (SELECT m.thread FROM messages m JOIN folders f ON f.id=m.folder WHERE m.deleted=0 AND f.role='inbox')
        ORDER BY m.date DESC
        """) { row in try Self.message(row, movable: ["other", "archive"].contains(row.text(15))) }
        let known = Set(shown.map(\.id))
        return Self.group(rows, later: try later(now).filter(\.value.isWait)).filter { !known.contains($0.id) }
    }

    public func search(_ text: String, now: Date = .now) throws -> [MailThread] {
        let words = text.split(whereSeparator: \.isWhitespace).map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"*" }
        guard !words.isEmpty else { return [] }
        let rows = try db.rows("""
        SELECT \(Self.columns) FROM \(Self.joins) WHERE m.deleted=0 AND f.role NOT IN ('trash','junk') AND m.thread IN (
            SELECT thread FROM messages WHERE deleted=0 AND id IN (SELECT rowid FROM search WHERE search MATCH ?)
            GROUP BY thread ORDER BY MAX(date) DESC LIMIT 200)
        ORDER BY f.role='inbox' DESC, m.date DESC
        """, words.joined(separator: " ")) { row in
            try Self.message(row, movable: ["inbox", "other", "archive"].contains(row.text(15)))
        }
        return Self.group(rows, later: try later(now))
    }

    private static func message(_ row: SQLite.Row, movable: Bool) throws -> (thread: Int64, subject: String, message: MailMessage) {
        let guess = row.data(8)
        let unread = row.bool(9)
        return (row.int(13), row.text(14), MailMessage(
            id: row.text(0), folder: row.int(1), name: row.text(2), address: row.text(3),
            date: Date(timeIntervalSince1970: row.double(4)), preview: row.text(5), sent: row.bool(6), movable: movable,
            hasAttachments: row.bool(7), guess: guess.isEmpty ? nil : try JSONDecoder().decode(AppGuess.self, from: guess),
            unreadOnServer: unread,
            flags: .init(isNew: row.bool(10), unread: row.optionalInt(11).map { $0 != 0 } ?? unread,
                         move: row.optionalText(12).flatMap(Move.init(rawValue:)))))
    }

    private static let reply = """
    m.sent=0 AND m.automatic=0 AND f.role!='junk' AND NOT EXISTS (SELECT 1 FROM messages own WHERE own.key=m.key AND own.sent=1)
    """

    private func later(_ now: Date) throws -> [Int64: Later] {
        let rows = try db.rows("""
        SELECT m.thread, l.until, l.newest, l.reply,
            MAX(CASE WHEN m.sent=0 AND (l.reply=0 OR \(Self.reply)) THEN m.date ELSE 0 END),
            MAX(CASE WHEN l.reply=0 OR m.sent=1 AND f.role!='drafts' THEN m.date ELSE 0 END)
        FROM messages m JOIN folders f ON f.id=m.folder
        JOIN (SELECT k.thread, MAX(until) until, newest, reply FROM later JOIN messages k USING(key) GROUP BY k.thread) l
        ON l.thread=m.thread WHERE m.deleted=0 GROUP BY m.thread
        """) { row in
            func date(_ i: Int32) -> Date { Date(timeIntervalSince1970: row.double(i)) }
            return (row.int(0), Later.state(until: date(1), newestThen: date(2), newestReceived: date(4), newest: date(5), forReply: row.bool(3), now: now))
        }
        return Dictionary(uniqueKeysWithValues: rows.compactMap { id, state in state.map { (id, $0) } })
    }

    public func push(_ thread: MailThread, until: Date?, forReply: Bool = false) throws {
        try setLater(thread.messages.map(\.id), until, forReply: forReply)
    }

    public func wait(forReplyTo sent: String, answering: String?, until: Date?) throws {
        try setLater([sent] + (answering.map { [$0] } ?? []), until, forReply: true)
    }

    private func setLater(_ keys: [String], _ until: Date?, forReply: Bool) throws {
        try db.transaction {
            var newest = 0.0
            for key in keys {
                try forget(key)
                newest = try max(newest, db.rows("""
                SELECT COALESCE(MAX(m.date),0) FROM messages m JOIN folders f ON f.id=m.folder
                WHERE m.deleted=0 AND m.thread=(SELECT thread FROM messages WHERE key=? LIMIT 1) AND \(forReply ? Self.reply : "m.sent=0")
                """, key) { $0.double(0) }[0])
            }
            guard let until else { return }
            for key in keys { try db.run("INSERT INTO later(key, until, newest, reply) VALUES(?,?,?,?)", key, until.timeIntervalSince1970, newest, forReply) }
        }
    }

    private func forget(_ key: String, ifDueBy date: Date = .distantFuture) throws {
        try db.run("""
        DELETE FROM later WHERE until<=?2 AND (key=?1 OR key IN
            (SELECT key FROM messages WHERE thread=(SELECT thread FROM messages WHERE key=?1 LIMIT 1)))
        """, key, date.timeIntervalSince1970)
    }

    private static func group(_ rows: [(thread: Int64, subject: String, message: MailMessage)], later: [Int64: Later]) -> [MailThread] {
        var seen = Set<String>()
        var order: [Int64] = []
        var groups: [Int64: (subject: String, date: Date, messages: [MailMessage])] = [:]
        for row in rows where seen.insert(row.message.id).inserted {
            if groups[row.thread] == nil {
                order.append(row.thread)
                groups[row.thread] = (row.subject, row.message.date, [])
            }
            groups[row.thread]!.messages.append(row.message)
        }
        return order.compactMap { id in
            guard let group = groups[id] else { return nil }
            let subject = Outgoing.bare(group.subject)
            return MailThread(id: String(id), subject: subject.isEmpty ? "(No subject)" : subject, messages: group.messages, later: later[id])
        }
    }

    public func contents(_ thread: MailThread) throws -> [String: MessageContent] {
        var result: [String: MessageContent] = [:]
        for message in thread.messages {
            result[message.id] = try content(message.id, folder: message.folder)
        }
        return result
    }

    public func content(_ key: String, folder: Int64) throws -> MessageContent? {
        try db.rows("SELECT c.value FROM contents c JOIN messages m ON m.id=c.id WHERE m.key=? AND m.folder=? LIMIT 1",
                    key, folder) { try JSONDecoder().decode(MessageContent.self, from: $0.data(0)) }.first
    }

    func location(_ key: String, folder: Int64) throws -> [UInt32] {
        try db.rows("SELECT uid FROM messages WHERE key=? AND folder=? AND deleted=0 ORDER BY uid DESC", key, folder) { UInt32($0.int(0)) }
    }

    public func newest(inThreadOf key: String) throws -> Date? {
        try db.rows("SELECT MAX(date) FROM messages WHERE sent=0 AND deleted=0 AND thread=(SELECT thread FROM messages WHERE key=? LIMIT 1)", key) {
            Date(timeIntervalSince1970: $0.double(0))
        }.first
    }

    public func save(_ output: Inbox.Output) throws {
        try db.transaction {
            for m in output.edited {
                try db.run("INSERT OR REPLACE INTO local(key, new) VALUES(?,?)", m.id, m.isNew)
                try db.run("DELETE FROM changes WHERE folder=? AND key=?", m.folder, m.id)
                if m.queued {
                    try db.run("INSERT INTO changes VALUES(?,?,?,?)", m.folder, m.id,
                               m.unread == m.unreadOnServer ? nil : m.unread, m.move?.rawValue)
                }
            }
        }
        guard let journal, !output.decisions.isEmpty else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        var lines = Data()
        for decision in output.decisions { lines += try encoder.encode(decision) + [10] }
        if !FileManager.default.fileExists(atPath: journal.path) {
            FileManager.default.createFile(atPath: journal.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        let file = try FileHandle(forWritingTo: journal)
        defer { try? file.close() }
        try file.seekToEnd()
        try file.write(contentsOf: lines)
    }

    public func changes() throws -> [QueuedChange] {
        try db.rows("""
        SELECT c.folder, c.key, m.subject, m.name, m.address, c.unread, c.move FROM changes c
        JOIN messages m ON m.folder=c.folder AND m.key=c.key WHERE m.deleted=0
        GROUP BY c.folder, c.key ORDER BY c.move IS NULL, c.move, m.date DESC
        """) {
            QueuedChange(folder: $0.int(0), key: $0.text(1), subject: $0.text(2), name: $0.text(3), address: $0.text(4),
                         unread: $0.optionalInt(5).map { $0 != 0 }, move: $0.optionalText(6).flatMap(Move.init(rawValue:)))
        }
    }

    func applied(_ change: QueuedChange) throws {
        try db.transaction {
            if let move = change.move {
                if move != .inbox { try forget(change.key, ifDueBy: move == .archive ? .now : .distantFuture) }
                for id in try db.rows("SELECT id FROM messages WHERE folder=? AND key=?", change.folder, change.key, map: { $0.int(0) }) {
                    try remove(id)
                }
                try db.run("DELETE FROM changes WHERE folder=? AND key=?", change.folder, change.key)
            } else if let unread = change.unread {
                try db.run("UPDATE messages SET unread=? WHERE folder=? AND key=?", unread, change.folder, change.key)
                try db.run("DELETE FROM changes WHERE folder=? AND key=? AND unread=? AND move IS NULL",
                           change.folder, change.key, unread)
            }
        }
    }

    public func people(matching text: String) throws -> [Address] {
        guard !text.isEmpty else { return [] }
        let pattern = text.replacingOccurrences(of: "%", with: "") + "%"
        return try db.rows("""
        SELECT name, email FROM people WHERE email LIKE ?1 OR name LIKE ?1 OR name LIKE '% ' || ?1
        ORDER BY written DESC, email LIMIT 6
        """, pattern) { Address(name: $0.text(0), email: $0.text(1)) }
    }

    public func drafts() throws -> [Draft] {
        try db.rows("SELECT value FROM drafts ORDER BY updated DESC") { try JSONDecoder().decode(Draft.self, from: $0.data(0)) }
    }

    public func save(_ draft: Draft) throws {
        try db.run("INSERT OR REPLACE INTO drafts VALUES(?,?,?)", draft.id.uuidString, JSONEncoder().encode(draft),
                   Date.now.timeIntervalSince1970)
    }

    public func contains(_ key: String) throws -> Bool {
        try !db.rows("SELECT 1 FROM messages WHERE key=? AND deleted=0 LIMIT 1", key) { $0.int(0) }.isEmpty
    }

    public func deleteDraft(_ id: UUID) throws {
        try db.run("DELETE FROM drafts WHERE id=?", id.uuidString)
    }
}
