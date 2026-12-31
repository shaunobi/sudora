import Foundation

public struct Invitation: Equatable, Sendable {
    public enum Answer: String, Codable, Sendable {
        case accept = "ACCEPTED", maybe = "TENTATIVE", decline = "DECLINED"

        var word: String { switch self { case .accept: "Accepted"; case .maybe: "Tentative"; case .decline: "Declined" } }
        var phrase: String { self == .maybe ? "tentatively accepted" : word.lowercased() }
    }

    public let method: String
    public let uid: String
    public let title: String
    public let place: String
    public let organizer: Address?
    public let guests: Int
    public let start: Date?
    public let end: Date?
    public let allDay: Bool
    public let repeats: Bool
    public let zoneNote: String?
    let people: [Guest]
    let lines: [String]
    let recurrenceID: String?

    public var isRequest: Bool { method == "REQUEST" }
    public var isCancelled: Bool { method == "CANCEL" }
    public var isAnswer: Bool { method == "REPLY" || proposes }
    public var proposes: Bool { method == "COUNTER" }

    public func answer(from sender: Address) -> Guest? { isAnswer ? Self.answer(in: people, from: sender) : nil }

    static func answer(in people: [Guest], from sender: Address) -> Guest? {
        let theirs = people.filter { $0.id == sender.email.lowercased() }
        return theirs.first { $0.status != .waiting } ?? theirs.first ?? people.first
    }

    public init?(_ text: String) {
        lines = Self.unfold(text)
        guard let event = Self.blocks("VEVENT", lines).first else { return nil }
        func value(_ name: String) -> String? {
            event.first { Self.name($0) == name }.map(Self.value)
        }
        guard let uid = value("UID"), !uid.isEmpty else { return nil }
        self.uid = uid
        method = (lines.first { Self.name($0) == "METHOD" }.map(Self.value) ?? "").uppercased()
        title = Self.unescape(value("SUMMARY") ?? "Meeting")
        place = Self.unescape(value("LOCATION") ?? "")
        recurrenceID = event.first { Self.name($0) == "RECURRENCE-ID" }
        repeats = value("RRULE") != nil
        organizer = event.first { Self.name($0) == "ORGANIZER" }.flatMap(Self.person)
        guests = event.filter { Self.name($0) == "ATTENDEE" }.count
        people = event.filter { Self.name($0) == "ATTENDEE" }.compactMap(Guest.init)
        let first = event.first { Self.name($0) == "DTSTART" }.map(Self.moment)
        let last = event.first { Self.name($0) == "DTEND" }.map(Self.moment)
        start = first?.date
        end = last?.date
        allDay = first?.allDay ?? false
        zoneNote = first?.unknownZone.map { "The time zone “\($0)” isn’t recognized. The time shown may be wrong." }
    }

    static func unfold(_ text: String) -> [String] {
        var result: [String] = []
        for line in text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n") {
            if line.first == " " || line.first == "\t", !result.isEmpty { result[result.count - 1] += line.dropFirst() }
            else { result.append(String(line)) }
        }
        return result
    }

    static func blocks(_ kind: String, _ lines: [String]) -> [[String]] {
        var result: [[String]] = []
        var current: [String]?
        for line in lines {
            if line.uppercased() == "BEGIN:" + kind { current = [] }
            current?.append(line)
            if line.uppercased() == "END:" + kind, let block = current { result.append(block); current = nil }
        }
        return result
    }

    private static func split(_ line: String) -> (head: Substring, value: Substring) {
        var quoted = false
        for i in line.indices {
            if line[i] == "\"" { quoted.toggle() }
            if line[i] == ":" && !quoted { return (line[..<i], line[line.index(after: i)...]) }
        }
        return (line[...], "")
    }

    static func name(_ line: String) -> String {
        String(line.prefix { $0 != ":" && $0 != ";" }).uppercased()
    }

    static func value(_ line: String) -> String { String(split(line).value) }

    static func parameters(_ line: String) -> [(name: String, value: String)] {
        var pieces: [String] = [""]
        var quoted = false
        for c in split(line).head {
            if c == "\"" { quoted.toggle() }
            if c == ";" && !quoted { pieces.append("") } else { pieces[pieces.count - 1].append(c) }
        }
        return pieces.dropFirst().map { piece in
            let pair = piece.split(separator: "=", maxSplits: 1)
            return (String(pair.first ?? "").uppercased(), pair.count > 1 ? String(pair[1]) : "")
        }
    }

    private static func person(_ line: String) -> Address? {
        let email = value(line).replacing(/^(?i)mailto:/, with: "")
        let name = parameters(line).first { $0.name == "CN" }?.value.replacingOccurrences(of: "\"", with: "") ?? ""
        return email.contains("@") ? Address(name: name, email: email) : nil
    }

    static func unescape(_ text: String) -> String {
        text.replacing(/\\([nN,;\\])/) { $0.1.lowercased() == "n" ? "\n" : String($0.1) }
    }

    private static func moment(_ line: String) -> (date: Date?, allDay: Bool, unknownZone: String?) {
        let value = value(line)
        if value.count == 8 { return (parse(value, "yyyyMMdd", .current), true, nil) }
        if value.hasSuffix("Z") { return (parse(String(value.dropLast()), "yyyyMMdd'T'HHmmss", .gmt), false, nil) }
        guard let id = parameters(line).first(where: { $0.name == "TZID" })?.value.replacingOccurrences(of: "\"", with: "") else {
            return (parse(value, "yyyyMMdd'T'HHmmss", .current), false, nil)
        }
        let suffix = id.split(separator: "/").suffix(2).joined(separator: "/")
        let zone = TimeZone(identifier: id) ?? TimeZone(identifier: suffix) ?? windows[id].flatMap(TimeZone.init(identifier:))
        return (parse(value, "yyyyMMdd'T'HHmmss", zone ?? .current), false, zone == nil ? id : nil)
    }

    private static func parse(_ text: String, _ format: String, _ zone: TimeZone) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = format
        return formatter.date(from: text)
    }

    static let windows = [
        "Eastern Standard Time": "America/New_York", "Central Standard Time": "America/Chicago",
        "Mountain Standard Time": "America/Denver", "US Mountain Standard Time": "America/Phoenix",
        "Pacific Standard Time": "America/Los_Angeles", "Alaskan Standard Time": "America/Anchorage",
        "Hawaiian Standard Time": "Pacific/Honolulu", "Atlantic Standard Time": "America/Halifax",
        "GMT Standard Time": "Europe/London", "Greenwich Standard Time": "Atlantic/Reykjavik",
        "W. Europe Standard Time": "Europe/Berlin", "Central Europe Standard Time": "Europe/Budapest",
        "Romance Standard Time": "Europe/Paris", "Central European Standard Time": "Europe/Warsaw",
        "E. Europe Standard Time": "Europe/Chisinau", "FLE Standard Time": "Europe/Kiev", "GTB Standard Time": "Europe/Bucharest",
        "Israel Standard Time": "Asia/Jerusalem", "South Africa Standard Time": "Africa/Johannesburg",
        "Russian Standard Time": "Europe/Moscow", "Arabian Standard Time": "Asia/Dubai", "India Standard Time": "Asia/Kolkata",
        "SE Asia Standard Time": "Asia/Bangkok", "China Standard Time": "Asia/Shanghai", "Singapore Standard Time": "Asia/Singapore",
        "Tokyo Standard Time": "Asia/Tokyo", "Korea Standard Time": "Asia/Seoul", "AUS Eastern Standard Time": "Australia/Sydney",
        "New Zealand Standard Time": "Pacific/Auckland", "E. South America Standard Time": "America/Sao_Paulo",
        "UTC": "GMT", "tzone://Microsoft/Utc": "GMT"
    ]

    private static func attendee(_ line: String, is own: String) -> Bool {
        name(line) == "ATTENDEE" && value(line).lowercased().replacing(/^mailto:/, with: "") == own.lowercased()
    }

    private static func mine(_ own: String, _ answer: Answer) -> String {
        "ATTENDEE;PARTSTAT=\(answer.rawValue):mailto:\(own)"
    }

    private func answered(_ event: [String], own: String, answer: Answer) -> [String] {
        var result: [String] = []
        for line in event where !Self.attendee(line, is: own) {
            if line.uppercased() == "END:VEVENT" { result.append(Self.mine(own, answer)) }
            if Self.name(line) == "ORGANIZER", !line.uppercased().contains("SCHEDULE-AGENT") {
                let pair = Self.split(line)
                result.append("\(pair.head);SCHEDULE-AGENT=CLIENT:\(pair.value)")
            } else { result.append(line) }
        }
        return result
    }

    func stored(own: String, answer: Answer, existing: String?) -> String {
        let events = Self.blocks("VEVENT", lines).map { answered($0, own: own, answer: answer) }
        let id = { (event: [String]) in event.first { Self.name($0) == "RECURRENCE-ID" }.map(Self.value) }
        var kept: [[String]] = []
        var zones = Self.blocks("VTIMEZONE", lines)
        if recurrenceID != nil, let existing {
            let old = Self.unfold(existing)
            let replaced = Set(events.compactMap(id))
            kept = Self.blocks("VEVENT", old).filter { id($0).map { !replaced.contains($0) } ?? true }
            zones = Self.blocks("VTIMEZONE", old) + zones.filter { zone in
                !Self.blocks("VTIMEZONE", old).contains { $0.first { Self.name($0) == "TZID" } == zone.first { Self.name($0) == "TZID" } }
            }
        }
        return Self.write(["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Sudora//EN"] + zones.flatMap { $0 }
                          + (kept + events).flatMap { $0 } + ["END:VCALENDAR"])
    }

    func reply(own: String, answer: Answer, now: Date = .now) -> String {
        let copied = Set(["UID", "SEQUENCE", "DTSTART", "DTEND", "DURATION", "SUMMARY", "ORGANIZER", "RECURRENCE-ID"])
        let event = Self.blocks("VEVENT", lines)[0].filter { copied.contains(Self.name($0)) }
        let stamp = MailText.formatter("yyyyMMdd'T'HHmmss'Z'").string(from: now)
        return Self.write(["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Sudora//EN", "METHOD:REPLY"]
                          + Self.blocks("VTIMEZONE", lines).flatMap { $0 }
                          + ["BEGIN:VEVENT"] + event + ["DTSTAMP:" + stamp, Self.mine(own, answer), "END:VEVENT", "END:VCALENDAR"])
    }

    static func write(_ lines: [String]) -> String {
        lines.map { line in
            var result = ""
            var width = 0
            for c in line {
                if width + c.utf8.count > 73 { result += "\r\n "; width = 1 }
                result.append(c)
                width += c.utf8.count
            }
            return result + "\r\n"
        }.joined()
    }
}
