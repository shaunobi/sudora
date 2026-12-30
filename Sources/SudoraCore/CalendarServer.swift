import Foundation

public struct CalendarSettings: Codable, Equatable, Sendable {
    public var user: String
    public var calendar: URL
    public var name: String
    public var google: Bool?
    public var id: String { user + " " + calendar.deletingLastPathComponent().absoluteString }

    public init(user: String, calendar: URL, name: String, google: Bool? = nil) {
        self.user = user
        self.calendar = CalendarServer.current(calendar)
        self.name = name
        self.google = google
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(user: try values.decode(String.self, forKey: .user), calendar: try values.decode(URL.self, forKey: .calendar), name: try values.decode(String.self, forKey: .name),
                  google: try values.decodeIfPresent(Bool.self, forKey: .google))
    }
}

public struct CalendarServer: Sendable {
    public struct Found: Hashable, Identifiable, Sendable {
        public let url: URL
        public let name: String
        public var id: URL { url }
    }

    private let password: String
    let google: GoogleSession?

    public init(user: String, password: String) {
        (self.password, google) = ("Basic " + Data("\(user):\(password)".utf8).base64EncodedString(), nil)
    }

    public init(_ google: GoogleSession) { (password, self.google) = ("", google) }

    private final class SameHost: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            guard let from = task.originalRequest?.url, let to = request.url,
                  from.host == to.host, from.scheme == to.scheme, from.port == to.port else { return nil }
            var next = request
            next.httpMethod = task.originalRequest?.httpMethod
            next.httpBody = task.originalRequest?.httpBody
            next.setValue(task.originalRequest?.value(forHTTPHeaderField: "Authorization"), forHTTPHeaderField: "Authorization")
            return next
        }
    }

    func request(_ method: String, _ url: URL, depth: String? = nil, body: String? = nil,
                         headers: [String: String] = [:]) async throws -> (data: Data, response: HTTPURLResponse) {
        guard url.scheme == "https" || ["localhost", "127.0.0.1"].contains(url.host) else { throw MailError.insecure }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = method
        request.httpBody = body.map { Data($0.utf8) }
        var pass = try await google?.header() ?? password
        request.setValue(pass, forHTTPHeaderField: "Authorization")
        if body != nil { request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type") }
        if let depth { request.setValue(depth, forHTTPHeaderField: "Depth") }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let session = URLSession(configuration: .ephemeral, delegate: SameHost(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var (data, response) = try await session.data(for: request)
        if let google, (response as? HTTPURLResponse)?.statusCode == 401 {
            pass = try await google.header(replacing: pass)
            request.setValue(pass, forHTTPHeaderField: "Authorization")
            (data, response) = try await session.data(for: request)
        }
        guard let http = response as? HTTPURLResponse else { throw MailError.closed }
        if http.statusCode == 401, google != nil { throw MailError.signIn(Google.signedOut) }
        if http.statusCode == 401 { throw MailError.signIn("Check the calendar user name and password.") }
        return (data, http)
    }

    // CalDavBackend::getCalendarObjectByUID in ownCloud 10.16 misses existing copies when events are saved through /remote.php/caldav/.
    static func current(_ url: URL) -> URL {
        URL(string: url.absoluteString.replacing("/remote.php/caldav", with: "/remote.php/dav", maxReplacements: 1)) ?? url
    }

    func find(_ properties: String, at url: URL, depth: String = "0", required: Bool = false) async throws -> [(href: URL, node: XMLElement)] {
        let body = """
        <?xml version="1.0"?><d:propfind xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav"><d:prop>\(properties)</d:prop></d:propfind>
        """
        let (data, response) = try await request("PROPFIND", url, depth: depth, body: body)
        guard response.statusCode == 207 else {
            if required { throw MailError.refused("The calendar couldn’t be read (\(response.statusCode)).") }
            return []
        }
        return try Self.responses(data, relativeTo: response.url ?? url)
    }

    static func responses(_ data: Data, relativeTo url: URL) throws -> [(href: URL, node: XMLElement)] {
        let document = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever])
        return try document.nodes(forXPath: "//*[local-name()='response']").compactMap { node in
            guard let element = node as? XMLElement,
                  let href = try element.nodes(forXPath: "*[local-name()='href']").first?.stringValue,
                  let target = URL(string: href.trimmingCharacters(in: .whitespacesAndNewlines), relativeTo: url)?.absoluteURL,
                  target.host == url.host, target.scheme == url.scheme, target.port == url.port else { return nil }
            return (target, element)
        }
    }

    static func href(_ name: String, in node: XMLElement, relativeTo url: URL) throws -> URL? {
        try node.nodes(forXPath: ".//*[local-name()='\(name)']/*[local-name()='href']").first?.stringValue
            .flatMap { URL(string: $0, relativeTo: url)?.absoluteURL }
            .flatMap { $0.host == url.host && $0.scheme == url.scheme && $0.port == url.port ? $0 : nil }
    }

    public func calendars(at address: String) async throws -> [Found] {
        let typed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let base = URL(string: typed.contains("://") ? typed : "https://" + typed), base.host != nil else {
            throw MailError.missing("Enter the address of your calendar server.")
        }
        var folder = base.path.hasSuffix("/") ? String(base.path.dropLast()) : base.path
        if let old = folder.range(of: "/remote.php/caldav") { folder = String(folder[..<old.lowerBound]) }
        var candidates = [base]
        if !folder.contains("remote.php") && !folder.contains("dav") {
            candidates = ["\(folder)/remote.php/dav/", "/.well-known/caldav", folder + "/"].compactMap { URL(string: $0, relativeTo: base)?.absoluteURL }
        }
        for url in candidates {
            guard let root = try await find("<d:current-user-principal/>", at: url).first,
                  let principal = try Self.href("current-user-principal", in: root.node, relativeTo: root.href),
                  let person = try await find("<c:calendar-home-set/>", at: principal).first,
                  let home = try Self.href("calendar-home-set", in: person.node, relativeTo: person.href) else { continue }
            let found = try await find("<d:displayname/><d:resourcetype/><c:supported-calendar-component-set/><d:current-user-privilege-set/>",
                                       at: home, depth: "1")
            return try found.compactMap { item in
                guard try !item.node.nodes(forXPath: ".//*[local-name()='resourcetype']/*[local-name()='calendar']").isEmpty else { return nil }
                let kinds = try item.node.nodes(forXPath: ".//*[local-name()='comp']/@name").compactMap(\.stringValue)
                let rights = try item.node.nodes(forXPath: ".//*[local-name()='privilege']/*").compactMap(\.localName)
                guard kinds.isEmpty || kinds.contains("VEVENT"),
                      rights.isEmpty || !Set(rights).isDisjoint(with: ["write", "all", "bind"]) else { return nil }
                let name = try item.node.nodes(forXPath: ".//*[local-name()='displayname']").first?.stringValue ?? ""
                return Found(url: item.href, name: name.isEmpty ? item.href.lastPathComponent : name)
            }
        }
        throw MailError.missing("No calendars were found at that address.")
    }

    func copies(of uid: String, in calendar: URL) async throws -> [Copy] {
        let query = """
        <?xml version="1.0"?><c:calendar-query xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">
        <d:prop><d:getetag/><c:calendar-data/></d:prop><c:filter><c:comp-filter name="VCALENDAR"><c:comp-filter name="VEVENT">
        <c:prop-filter name="UID"><c:text-match collation="i;octet">\(HTMLText.escape(uid))</c:text-match></c:prop-filter>
        </c:comp-filter></c:comp-filter></c:filter></c:calendar-query>
        """
        let (data, response) = try await request("REPORT", calendar, depth: "1", body: query)
        guard response.statusCode == 207 else { throw MailError.refused("The calendar couldn’t be read (\(response.statusCode)).") }
        return try Self.copies(data, relativeTo: calendar).filter { Meeting($0.text)?.uid == uid }
            .sorted { Meeting($0.text)!.version > Meeting($1.text)!.version }
    }

    #if CHANGES
    func save(_ invitation: Invitation, answer: Invitation.Answer, own: String, in calendar: URL) async throws {
        var existing = try await copies(of: invitation.uid, in: calendar).first
        if existing == nil {
            for other in try await overview(near: calendar).calendars where other.writable && !other.shared && other.url != calendar {
                existing = try await copies(of: invitation.uid, in: other.url).first
                if existing != nil { break }
            }
        }
        if answer == .decline && existing == nil { return }
        let text = invitation.stored(own: own, answer: answer, existing: existing?.text)
        try await put(text, at: existing?.url ?? calendar.appendingPathComponent(MailMessage.key(invitation.uid) + ".ics"), tag: existing?.tag)
    }
    #endif
}
