import Foundation

public struct CalendarInfo: Codable, Equatable, Identifiable, Sendable {
    public let url: URL
    public let name: String
    public let color: String?
    public let writable: Bool
    public let shared: Bool
    public var visible = true
    var owner: String?
    var tag: String?
    public internal(set) var account: String?
    public var id: URL { url }
}

extension CalendarServer {
    struct Copy: Sendable {
        let url: URL
        let tag: String
        let text: String
        var saved: Date?
    }

    struct Overview: Sendable {
        var calendars: [CalendarInfo] = []
        var outbox: URL?
        var addresses: [String] = []
        var staysQuiet = false
        var sendsInvitations = false
    }

    private static func text(_ name: String, in node: XMLElement) throws -> String? {
        try node.nodes(forXPath: "*[local-name()='propstat'][contains(*[local-name()='status'],' 200')]/*[local-name()='prop']/*[local-name()='\(name)']")
            .first?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func copies(_ data: Data, relativeTo url: URL) throws -> [Copy] {
        try responses(data, relativeTo: url).compactMap { item in
            guard let text = try item.node.nodes(forXPath: ".//*[local-name()='calendar-data']").first?.stringValue, !text.isEmpty else { return nil }
            return Copy(url: item.href, tag: try self.text("getetag", in: item.node) ?? "*", text: text,
                        saved: try self.text("getlastmodified", in: item.node).flatMap { MailText.formatter("EEE, dd MMM yyyy HH:mm:ss zzz").date(from: $0) })
        }
    }

    func tag(of calendar: URL) async throws -> String? {
        guard let item = try await find("<d:sync-token/><x:getctag xmlns:x=\"http://calendarserver.org/ns/\"/>", at: calendar).first else { return nil }
        return try Self.text("sync-token", in: item.node) ?? Self.text("getctag", in: item.node)
    }

    func overview(near calendar: URL) async throws -> Overview {
        if let google { return try await overview(google) }
        let home = calendar.deletingLastPathComponent()
        let items = try await find("""
        <d:displayname/><d:resourcetype/><c:supported-calendar-component-set/><d:current-user-privilege-set/><d:sync-token/>
        <x:getctag xmlns:x="http://calendarserver.org/ns/"/><x:calendar-color xmlns:x="http://apple.com/ns/ical/"/>
        <x:owner-principal xmlns:x="http://owncloud.org/ns"/><d:owner/><d:current-user-principal/>
        """, at: home, depth: "1")
        guard !items.isEmpty else { throw MailError.missing("The calendars couldn’t be read. Connect the calendar again.") }
        var result = Overview()
        let me = try items.lazy.compactMap { try Self.href("current-user-principal", in: $0.node, relativeTo: $0.href) }.first
        for item in items {
            guard try !item.node.nodes(forXPath: ".//*[local-name()='resourcetype']/*[local-name()='calendar' or local-name()='subscribed']").isEmpty else { continue }
            let kinds = try item.node.nodes(forXPath: ".//*[local-name()='comp']/@name").compactMap(\.stringValue)
            guard kinds.isEmpty || kinds.contains("VEVENT") else { continue }
            let rights = Set(try item.node.nodes(forXPath: ".//*[local-name()='privilege']/*").compactMap(\.localName))
            let owner = try Self.href("owner", in: item.node, relativeTo: item.href)
            let lender = try Self.text("owner-principal", in: item.node) ?? ""
            let name = try Self.text("displayname", in: item.node) ?? ""
            result.calendars.append(CalendarInfo(
                url: item.href, name: name.isEmpty ? item.href.lastPathComponent : name, color: try Self.text("calendar-color", in: item.node),
                writable: rights.isEmpty || !rights.isDisjoint(with: ["write", "all", "write-content"]),
                shared: !lender.isEmpty || owner != nil && me != nil && owner?.path != me?.path,
                owner: lender.isEmpty ? owner?.lastPathComponent : lender.split(separator: "/").last.map(String.init),
                tag: try Self.text("sync-token", in: item.node) ?? Self.text("getctag", in: item.node)))
        }
        if let me, let person = try await find("<c:calendar-user-address-set/><c:schedule-outbox-URL/>", at: me).first {
            result.outbox = try Self.href("schedule-outbox-URL", in: person.node, relativeTo: person.href)
            result.addresses = try person.node.nodes(forXPath: ".//*[local-name()='calendar-user-address-set']/*[local-name()='href']").compactMap(\.stringValue)
            // Sabre\CalDAV\Schedule\Plugin::scheduleReply skips all scheduling when Schedule-Reply is F.
            result.staysQuiet = person.node.rootDocument?.rootElement()?.namespaces?.contains { $0.stringValue == "http://sabredav.org/ns" } == true
        }
        result.sendsInvitations = !result.staysQuiet && result.outbox != nil
        return result
    }

    func tags(in calendar: URL, since token: String?) async throws -> (changed: [URL: String], removed: [URL], complete: Bool) {
        let body = """
        <?xml version="1.0"?><d:sync-collection xmlns:d="DAV:"><d:sync-token>\(HTMLText.escape(token ?? ""))</d:sync-token>
        <d:sync-level>1</d:sync-level><d:prop><d:getetag/></d:prop></d:sync-collection>
        """
        if let token, token.contains("/"), case let (data, response) = try await request("REPORT", calendar, body: body), response.statusCode == 207 {
            var changed: [URL: String] = [:], removed: [URL] = []
            for item in try Self.responses(data, relativeTo: calendar) {
                if let tag = try Self.text("getetag", in: item.node) { changed[item.href] = tag }
                else if try item.node.nodes(forXPath: "*[local-name()='status'][contains(.,' 404')]").first != nil { removed.append(item.href) }
            }
            return (changed, removed, false)
        }
        var changed: [URL: String] = [:]
        for item in try await find("<d:getetag/><d:resourcetype/>", at: calendar, depth: "1", required: true) where item.href.path != calendar.path {
            if let tag = try Self.text("getetag", in: item.node) { changed[item.href] = tag }
        }
        return (changed, [], true)
    }

    func files(in calendar: URL, during range: Range<Date>) async throws -> [Copy] {
        let ends = [range.lowerBound, range.upperBound].map { EventTime($0, zone: .gmt).value() }
        let (data, response) = try await request("REPORT", calendar, depth: "1", body: """
        <?xml version="1.0"?><c:calendar-query xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">
        <d:prop><d:getetag/><d:getlastmodified/><c:calendar-data/></d:prop><c:filter><c:comp-filter name="VCALENDAR"><c:comp-filter name="VEVENT">
        <c:time-range start="\(ends[0])" end="\(ends[1])"/></c:comp-filter></c:comp-filter></c:filter></c:calendar-query>
        """)
        return response.statusCode == 207 ? try Self.copies(data, relativeTo: calendar) : []
    }

    func files(_ urls: [URL], in calendar: URL) async throws -> [Copy] {
        let list = urls.map { "<d:href>\(HTMLText.escape($0.path(percentEncoded: true)))</d:href>" }.joined()
        let (data, response) = try await request("REPORT", calendar, depth: "1", body: """
        <?xml version="1.0"?><c:calendar-multiget xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">
        <d:prop><d:getetag/><d:getlastmodified/><c:calendar-data/></d:prop>\(list)</c:calendar-multiget>
        """)
        guard response.statusCode == 207 else { throw MailError.refused("The calendar couldn’t be read (\(response.statusCode)).") }
        return try Self.copies(data, relativeTo: calendar)
    }

    struct Busy: Sendable {
        let address: Address
        let times: [Range<Date>]?
    }

    func busy(_ people: [Address], in range: Range<Date>, from own: String, outbox: URL) async throws -> [Busy] {
        let text = Invitation.write(["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Sudora//EN", "METHOD:REQUEST", "BEGIN:VFREEBUSY",
            "UID:" + UUID().uuidString, "DTSTAMP:" + EventTime(.now, zone: .gmt).value(),
            "DTSTART:" + EventTime(range.lowerBound, zone: .gmt).value(), "DTEND:" + EventTime(range.upperBound, zone: .gmt).value(),
            "ORGANIZER:" + own] + people.map { "ATTENDEE:mailto:" + $0.email } + ["END:VFREEBUSY", "END:VCALENDAR"])
        let (data, response) = try await request("POST", outbox, body: text, headers: ["Content-Type": "text/calendar; charset=utf-8"])
        guard response.statusCode == 200 else { return people.map { Busy(address: $0, times: nil) } }
        let answers = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever]).nodes(forXPath: "//*[local-name()='response']")
        return try people.map { person in
            let answer = try answers.first { node in
                let who = try node.nodes(forXPath: "*[local-name()='recipient']").first?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return Component.address("X:" + who) == person.email.lowercased()
            }
            guard let text = try answer?.nodes(forXPath: "*[local-name()='calendar-data']").first?.stringValue, let root = Component(text) else {
                return Busy(address: person, times: nil)
            }
            let lines = root.children.first { $0.name == "VFREEBUSY" }?.all("FREEBUSY").filter { !$0.uppercased().contains("FBTYPE=FREE") } ?? []
            let times = lines.flatMap { Invitation.value($0).split(separator: ",") }.compactMap { piece -> Range<Date>? in
                let ends = piece.split(separator: "/").map(String.init)
                guard ends.count == 2, let start = EventTime(ends[0], zone: .gmt)?.date else { return nil }
                let end = EventTime(ends[1], zone: .gmt)?.date ?? CalendarEvent.seconds(ends[1]).map { start.addingTimeInterval($0) }
                return end.flatMap { $0 > start ? start..<$0 : nil }
            }
            return Busy(address: person, times: times)
        }
    }

    #if CHANGES
    struct Outdated: LocalizedError {
        var errorDescription: String? { "The event changed on the server while it was being saved. Try again." }
    }

    func put(_ text: String, at url: URL, tag: String?) async throws {
        var headers = ["Content-Type": "text/calendar; charset=utf-8", "Schedule-Reply": "F"]
        // Google supports no If* header except If-Match: https://developers.google.com/workspace/calendar/caldav/v2/guide
        if let tag { headers["If-Match"] = tag } else if google == nil { headers["If-None-Match"] = "*" }
        let (_, response) = try await request("PUT", url, body: text, headers: headers)
        if response.statusCode == 412 { throw Outdated() }
        guard (200..<300).contains(response.statusCode) else {
            throw MailError.refused("The event couldn’t be saved to the calendar (\(response.statusCode)).")
        }
    }

    func delete(_ url: URL, tag: String) async throws {
        let (_, response) = try await request("DELETE", url, headers: ["Schedule-Reply": "F", "If-Match": tag])
        if response.statusCode == 412 { throw Outdated() }
        guard (200..<300).contains(response.statusCode) || [404, 410].contains(response.statusCode) else {
            throw MailError.refused("The event couldn’t be deleted from the calendar (\(response.statusCode)).")
        }
    }

    func move(_ url: URL, to calendar: URL) async throws -> URL {
        let target = URL(string: calendar.absoluteString + (calendar.absoluteString.hasSuffix("/") ? "" : "/")
                         + (url.absoluteString.split(separator: "/").last.map(String.init) ?? ""))!
        let (_, response) = try await request("MOVE", url, headers: ["Destination": target.absoluteString, "Overwrite": "F", "Schedule-Reply": "F"])
        guard (200..<300).contains(response.statusCode) else {
            throw MailError.refused("The event couldn’t be moved to the other calendar (\(response.statusCode)).")
        }
        return target
    }
    #endif
}
