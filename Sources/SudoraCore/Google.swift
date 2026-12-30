import CryptoKit
import Foundation

// https://developers.google.com/identity/protocols/oauth2/native-app
public struct Google: Sendable {
    public static let client = "415874526130-iml8tohgkikhh37i4a26sjntv2nnoarm.apps.googleusercontent.com"

    static let signedOut = "Google signed Sudora out. Press ⌘K, choose “Connect a calendar account…” and sign in with Google again."

    let client: String
    let api: URL, dav: URL, token: URL

    init(client: String, api: URL, dav: URL, token: URL) { (self.client, self.api, self.dav, self.token) = (client, api, dav, token) }

    public init() {
        self.init(client: Self.client, api: URL(string: "https://www.googleapis.com/calendar/v3/")!,
                  dav: URL(string: "https://apidata.googleusercontent.com/caldav/v2/")!, token: URL(string: "https://oauth2.googleapis.com/token")!)
    }

    public struct Request: Sendable {
        public let page: URL
        public let scheme: String
        let verifier: String, state: String
    }

    private static func web(_ data: Data) -> String {
        data.base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
    }

    private static func random() -> String { web(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }) }

    private func link(_ scheme: String) -> String { scheme + ":/signin" }

    public func request() -> Request {
        let scheme = client.split(separator: ".").reversed().joined(separator: "."), verifier = Self.random(), state = Self.random()
        var page = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        page.queryItems = [
            "client_id": client, "redirect_uri": link(scheme), "response_type": "code", "scope": "https://www.googleapis.com/auth/calendar",
            "code_challenge": Self.web(Data(SHA256.hash(data: Data(verifier.utf8)))), "code_challenge_method": "S256", "state": state
        ].sorted { $0.key < $1.key }.map(URLQueryItem.init)
        return Request(page: page.url!, scheme: scheme, verifier: verifier, state: state)
    }

    public func finish(_ request: Request, with answer: URL) async throws -> GoogleSession {
        let items = URLComponents(url: answer, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard value("state") == request.state, let code = value("code") else {
            throw MailError.missing(value("error") == "access_denied" ? "Google wasn’t allowed to share the calendar with Sudora." : "Google didn’t finish signing in. Try again.")
        }
        let reply = try await exchange(["code": code, "code_verifier": request.verifier, "grant_type": "authorization_code", "redirect_uri": link(request.scheme)])
        guard let refresh = reply.refresh_token else { throw MailError.missing("Google didn’t finish signing in. Try again.") }
        return GoogleSession(self, refresh: refresh, reply)
    }

    struct Reply: Decodable, Sendable { let access_token: String, expires_in: Double, refresh_token: String? }

    fileprivate func exchange(_ fields: [String: String]) async throws -> Reply {
        var request = URLRequest(url: token, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(fields.merging(["client_id": client]) { $1 }.map { $0.key + "=" + Self.encode($0.value) }.sorted().joined(separator: "&").utf8)
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 400 || status == 401 { throw MailError.signIn(Self.signedOut) }
        guard status == 200 else { throw MailError.refused("Google couldn’t be reached (\(status)).") }
        return try JSONDecoder().decode(Reply.self, from: data)
    }

    static func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~"))!
    }

    func events(_ id: String) -> URL { URL(string: dav.absoluteString + Self.encode(id) + "/events/")! }
}

public actor GoogleSession {
    nonisolated let google: Google
    public nonisolated let refresh: String
    private var access = "", expires = Date.distantPast

    public init(refresh: String) { (google, self.refresh) = (Google(), refresh) }

    init(_ google: Google, refresh: String, _ reply: Google.Reply? = nil) {
        (self.google, self.refresh) = (google, refresh)
        if let reply { (access, expires) = (reply.access_token, .now.addingTimeInterval(reply.expires_in - 60)) }
    }

    func header(replacing old: String? = nil) async throws -> String {
        if expires < .now || old == "Bearer " + access {
            let reply = try await google.exchange(["grant_type": "refresh_token", "refresh_token": refresh])
            (access, expires) = (reply.access_token, .now.addingTimeInterval(reply.expires_in - 60))
        }
        return "Bearer " + access
    }
}

extension CalendarServer {
    private struct List: Decodable {
        struct Item: Decodable { let id: String, summary: String?, summaryOverride: String?, backgroundColor: String?, accessRole: String, primary: Bool? }
        let items: [Item]?, nextPageToken: String?
    }

    private func list(_ session: GoogleSession) async throws -> [List.Item] {
        var items: [List.Item] = [], page: String?
        repeat {
            let more = page.map { "&pageToken=" + Google.encode($0) } ?? ""
            let (data, response) = try await request("GET", URL(string: session.google.api.absoluteString + "users/me/calendarList?maxResults=250" + more)!)
            guard response.statusCode == 200 else { throw MailError.refused("Google’s list of calendars couldn’t be read (\(response.statusCode)).") }
            let list = try JSONDecoder().decode(List.self, from: data)
            items += list.items ?? []
            page = list.nextPageToken
        } while page != nil
        return items
    }

    public func googleAccount() async throws -> CalendarSettings {
        guard let google, let main = try await list(google).first(where: { $0.primary == true }) else { throw MailError.missing("This Google account has no calendar.") }
        return CalendarSettings(user: main.id, calendar: google.google.events(main.id), name: main.summary ?? main.id, google: true)
    }

    func overview(_ session: GoogleSession) async throws -> Overview {
        var result = Overview()
        for item in try await list(session) where item.accessRole != "freeBusyReader" {
            let url = session.google.events(item.id), group = item.id.hasSuffix("calendar.google.com")
            result.calendars.append(CalendarInfo(
                url: url, name: item.summaryOverride ?? item.summary ?? item.id, color: item.backgroundColor,
                writable: ["owner", "writer"].contains(item.accessRole), shared: item.accessRole != "owner",
                owner: group ? nil : item.id, tag: try await tag(of: url)))
        }
        result.sendsInvitations = true
        return result
    }

    // https://developers.google.com/workspace/calendar/api/v3/reference/freebusy/query
    func googleBusy(_ people: [Address], in range: Range<Date>, _ session: GoogleSession) async throws -> [Busy] {
        struct Question: Encodable { struct Item: Encodable { let id: String }; let timeMin: String, timeMax: String, items: [Item] }
        struct Answer: Decodable {
            struct Span: Decodable { let start: String, end: String }
            struct Person: Decodable { let busy: [Span]?; let errors: [Problem]? }
            struct Problem: Decodable { let reason: String? }
            let calendars: [String: Person]
        }
        var result: [Busy] = []
        for start in stride(from: 0, to: people.count, by: 50) {
            let some = people[start..<min(start + 50, people.count)]
            let body = try JSONEncoder().encode(Question(timeMin: range.lowerBound.formatted(.iso8601), timeMax: range.upperBound.formatted(.iso8601), items: some.map { .init(id: $0.email) }))
            let (data, response) = try await request("POST", session.google.api.appendingPathComponent("freeBusy"), body: String(decoding: body, as: UTF8.self), headers: ["Content-Type": "application/json"])
            guard response.statusCode == 200 else { throw MailError.refused("Google’s busy times couldn’t be read (\(response.statusCode)).") }
            let answer = try JSONDecoder().decode(Answer.self, from: data)
            let known = Dictionary(answer.calendars.map { ($0.key.lowercased(), $0.value) }) { $1 }
            func date(_ text: String) -> Date? { try? Date(text, strategy: .iso8601) }
            result += some.map { person in
                guard let found = known[person.email.lowercased()], found.errors?.isEmpty != false else { return Busy(address: person, times: nil) }
                return Busy(address: person, times: (found.busy ?? []).compactMap { span in
                    guard let start = date(span.start), let end = date(span.end), start < end else { return nil }
                    return start..<end
                })
            }
        }
        return result
    }
}
