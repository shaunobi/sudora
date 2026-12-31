import Foundation

public struct CalendarChange: Codable, Equatable, Identifiable, Sendable {
    public struct Post: Codable, Equatable, Identifiable, Sendable {
        public enum State: String, Codable, Sendable { case waiting, sending, sent }
        public var id = UUID()
        public let mail: EventMail
        public var state = State.waiting
    }

    struct File: Codable, Equatable, Sendable {
        let url: URL
        let tag: String
    }

    public let uid: String
    public internal(set) var calendar: URL
    var file: File?
    var extras: [File] = []
    var settles: [String]?
    var base: String?
    var stored: String?
    var text: String?
    public var tellsGuests = true
    public internal(set) var saved = false
    public internal(set) var posts: [Post] = []
    public internal(set) var googleTells: [Address]?
    public internal(set) var warning: String?
    public var id: String { uid }

    public var before: CalendarEvent? { base.flatMap(Meeting.init)?.main }
    public var after: CalendarEvent? { text.flatMap(Meeting.init)?.main }
    public var isNew: Bool { base == nil && file == nil }
    public var deletes: Bool { text == nil }
    public var extraCopies: Int { extras.count }
}

public struct CalendarNotice: Codable, Equatable, Sendable {
    let key: String
    let text: String
    let sender: Address
    let date: Date
}

public struct CalendarUpdate: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case invitation, changed, cancelled, reply(Guest.Status), proposal }
    public let id: String
    public let kind: Kind
    public let event: CalendarEvent
    public let who: Address
    public let warning: String?
    let uid: String
    let key: EventTime?
    let text: String?
}

public struct GuestAnswer: Equatable, Sendable {
    public enum State: Sendable { case open, queued, recorded, replaced, changed, missing, notMine }
    public let guest: Guest
    public let state: State
    public let event: CalendarEvent?
    public let update: CalendarUpdate?
    public var proposes: Bool { update?.kind == .proposal }
}

actor CalendarDatabase {
    struct Entry: Sendable {
        let url: URL, calendar: URL, tag: String, text: String, saved: Date
    }

    private let db: SQLite

    init(directory: URL?) throws {
        if let directory {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let file = directory.appendingPathComponent("calendar.sqlite")
            db = try SQLite(path: file.path)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } else { db = try SQLite(path: ":memory:") }
        try db.script("""
        PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA secure_delete=ON;
        CREATE TABLE IF NOT EXISTS meta(name TEXT PRIMARY KEY, value BLOB);
        CREATE TABLE IF NOT EXISTS calendars(url TEXT PRIMARY KEY, position INTEGER, value BLOB, synced TEXT);
        CREATE TABLE IF NOT EXISTS files(url TEXT PRIMARY KEY, calendar TEXT, tag TEXT, uid TEXT, start REAL, finish REAL, waiting INTEGER, words TEXT, value TEXT);
        CREATE INDEX IF NOT EXISTS file_uid ON files(uid);
        CREATE INDEX IF NOT EXISTS file_copies ON files(calendar, uid);
        CREATE INDEX IF NOT EXISTS file_finish ON files(finish, start);
        CREATE TABLE IF NOT EXISTS changes(uid TEXT PRIMARY KEY, value BLOB, position INTEGER);
        CREATE TABLE IF NOT EXISTS notices(key TEXT PRIMARY KEY, value BLOB);
        CREATE TABLE IF NOT EXISTS dismissed(id TEXT PRIMARY KEY);
        """)
        if try db.rows("SELECT 1 FROM pragma_table_info('files') WHERE name='saved'", map: { $0.int(0) }).isEmpty {
            try db.script("ALTER TABLE files ADD COLUMN saved REAL; UPDATE files SET tag=''; UPDATE calendars SET synced=NULL;")
        }
    }

    func value<T: Decodable>(_ name: String, as type: T.Type = T.self) throws -> T? {
        try db.rows("SELECT value FROM meta WHERE name=?", name) { try JSONDecoder().decode(T.self, from: $0.data(0)) }.first
    }

    func set<T: Encodable>(_ name: String, _ value: T) throws {
        try db.run("INSERT OR REPLACE INTO meta VALUES(?,?)", name, JSONEncoder().encode(value))
    }

    func erase() throws {
        for table in ["meta", "calendars", "files", "changes", "notices", "dismissed"] { try db.run("DELETE FROM \(table)") }
        try db.script("VACUUM")
    }

    func calendars() throws -> [CalendarInfo] {
        try db.rows("SELECT value FROM calendars ORDER BY position") { try JSONDecoder().decode(CalendarInfo.self, from: $0.data(0)) }
    }

    func setCalendars(_ found: [CalendarInfo], account: String, at place: Int) throws {
        try db.transaction {
            let old = Dictionary(uniqueKeysWithValues: try calendars().filter { $0.account == account || $0.account == nil && place == 0 }.map { ($0.url, $0) })
            for (url, _) in old where !found.contains(where: { $0.url == url }) {
                try db.run("DELETE FROM files WHERE calendar=?", url.absoluteString)
                try db.run("DELETE FROM calendars WHERE url=?", url.absoluteString)
            }
            for (i, item) in found.enumerated() {
                var item = item
                (item.visible, item.account) = (old[item.url]?.visible ?? true, account)
                try db.run("INSERT INTO calendars VALUES(?,?,?,NULL) ON CONFLICT(url) DO UPDATE SET position=excluded.position, value=excluded.value",
                           item.url.absoluteString, place * 1000 + i, JSONEncoder().encode(item))
            }
        }
    }

    func show(_ calendar: CalendarInfo) throws {
        try db.run("UPDATE calendars SET value=? WHERE url=?", JSONEncoder().encode(calendar), calendar.url.absoluteString)
    }

    func synced(_ calendar: URL) throws -> String? {
        try db.rows("SELECT synced FROM calendars WHERE url=?", calendar.absoluteString) { $0.optionalText(0) }.first ?? nil
    }

    func finish(_ calendar: URL, tag: String?) throws {
        try db.run("UPDATE calendars SET synced=? WHERE url=?", tag, calendar.absoluteString)
    }

    func tags(in calendar: URL) throws -> [URL: String] {
        Dictionary(try db.rows("SELECT url, tag FROM files WHERE calendar=?", calendar.absoluteString) { (URL(string: $0.text(0))!, $0.text(1)) }) { $1 }
    }

    func store(_ copies: [CalendarServer.Copy], in calendar: URL, own: Set<String>) throws {
        let rows = copies.compactMap { copy -> (CalendarServer.Copy, Meeting, (start: Date, end: Date), Bool, String)? in
            guard let meeting = Meeting(copy.text), let span = meeting.span, let main = meeting.main else { return nil }
            let waiting = !main.isOrganized(by: own) && !main.cancelled && main.guest(own)?.status == .waiting
            let words = [main.title, main.place, main.notes, main.organizer?.full ?? ""] + main.guests.map(\.address.full)
            return (copy, meeting, span, waiting, words.joined(separator: "\n").lowercased())
        }
        try db.transaction {
            for (copy, meeting, span, waiting, words) in rows {
                try db.run("INSERT OR REPLACE INTO files VALUES(?,?,?,?,?,?,?,?,?,?)", copy.url.absoluteString, calendar.absoluteString, copy.tag,
                           meeting.uid, span.start.timeIntervalSince1970, min(span.end, .distantFuture).timeIntervalSince1970, waiting, words, copy.text,
                           copy.saved?.timeIntervalSince1970 ?? 0)
            }
        }
    }

    func remove(_ urls: [URL]) throws {
        try db.transaction { for url in urls { try db.run("DELETE FROM files WHERE url=?", url.absoluteString) } }
    }

    private static let columns = "url, calendar, tag, value, saved"

    private func entry(_ row: SQLite.Row) -> Entry {
        Entry(url: URL(string: row.text(0))!, calendar: URL(string: row.text(1))!, tag: row.text(2), text: row.text(3), saved: Date(timeIntervalSince1970: row.double(4)))
    }

    func entries(_ uid: String) throws -> [Entry] {
        try db.rows("SELECT \(Self.columns) FROM files WHERE uid=?", uid, map: entry)
    }

    func entries(in range: Range<Date>) throws -> [Entry] {
        try db.rows("SELECT \(Self.columns) FROM files WHERE finish>=? AND start<=?", range.lowerBound.timeIntervalSince1970 - 86400,
                    range.upperBound.timeIntervalSince1970 + 86400, map: entry)
    }

    func entries(matching text: String) throws -> [Entry] {
        let words = text.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return [] }
        return try db.rows("SELECT \(Self.columns), words FROM files WHERE instr(words, ?)>0 ORDER BY finish DESC LIMIT 400", words[0]) { row in
            (self.entry(row), row.text(5))
        }.filter { item in words.allSatisfy(item.1.contains) }.map(\.0)
    }

    func waiting(after date: Date) throws -> [Entry] {
        try db.rows("SELECT \(Self.columns) FROM files WHERE waiting=1 AND finish>?", date.timeIntervalSince1970, map: entry)
    }

    func repeatedUIDs() throws -> [String] {
        try db.rows("SELECT DISTINCT uid FROM files GROUP BY calendar, uid HAVING count(*)>1") { $0.text(0) }
    }

    func changes() throws -> [CalendarChange] {
        try db.rows("SELECT value FROM changes ORDER BY position") { try JSONDecoder().decode(CalendarChange.self, from: $0.data(0)) }
    }

    func save(_ change: CalendarChange) throws {
        try db.run("""
        INSERT INTO changes VALUES(?,?,(SELECT COALESCE(MAX(position),0)+1 FROM changes)) ON CONFLICT(uid) DO UPDATE SET value=excluded.value
        """, change.uid, JSONEncoder().encode(change))
    }

    func forget(_ uid: String) throws { try db.run("DELETE FROM changes WHERE uid=?", uid) }

    func notices() throws -> [CalendarNotice] {
        try db.rows("SELECT value FROM notices") { try JSONDecoder().decode(CalendarNotice.self, from: $0.data(0)) }.sorted { $0.date < $1.date }
    }

    func add(_ notices: [CalendarNotice]) throws {
        for notice in notices { try db.run("INSERT OR IGNORE INTO notices VALUES(?,?)", notice.key, JSONEncoder().encode(notice)) }
    }

    func dismissed() throws -> Set<String> { Set(try db.rows("SELECT id FROM dismissed") { $0.text(0) }) }
    func dismiss(_ id: String) throws { try db.run("INSERT OR IGNORE INTO dismissed VALUES(?)", id) }
    func restore(_ id: String) throws { try db.run("DELETE FROM dismissed WHERE id=?", id) }

    static func readMail(at file: URL, after last: Int64, now: Date = .now) throws -> (last: Int64, found: [CalendarNotice]) {
        guard FileManager.default.fileExists(atPath: file.path) else { return (0, []) }
        let mail = try SQLite(path: file.path)
        let top = try mail.rows("""
        SELECT COALESCE((SELECT MIN(id)-1 FROM messages WHERE date>? AND id NOT IN (SELECT id FROM contents)), MAX(id), 0) FROM messages
        """, now.timeIntervalSince1970 - 90 * 86400) { $0.int(0) }.first ?? 0
        let found = try mail.rows("""
        SELECT m.key, m.name, m.address, m.date, c.value FROM messages m JOIN contents c ON c.id=m.id JOIN folders f ON f.id=m.folder
        WHERE m.id>? AND m.id<=? AND m.date>? AND m.sent=0 AND f.role NOT IN ('sent','drafts','junk','trash') AND instr(c.value, CAST('"calendar":"' AS BLOB))>0
        """, top < last ? 0 : last, top, now.timeIntervalSince1970 - 90 * 86400) { row -> CalendarNotice? in
            guard let text = try JSONDecoder().decode(MessageContent.self, from: row.data(4)).calendar else { return nil }
            return CalendarNotice(key: row.text(0), text: text, sender: Address(name: row.text(1), email: row.text(2)),
                                  date: Date(timeIntervalSince1970: row.double(3)))
        }
        return (top, found.compactMap(\.self))
    }
}
