import Foundation

public struct SampleMail: Sendable {
    public let threads: [MailThread]
    public let contents: [String: MessageContent]

    private struct Row: Decodable {
        struct Message: Decodable {
            let id, name, address, body: String
            let date: Date
            let isNew, unread, sent: Bool
            let headers: [String: String]
            let html: String
        }
        let id, subject: String
        let messages: [Message]
    }

    public init() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let rows = try decoder.decode([Row].self, from: Data(PackageResources.inbox_json))
        var contents: [String: MessageContent] = [:]
        threads = rows.map { row in
            MailThread(id: row.id, subject: row.subject, messages: row.messages.map { m in
                var content = MessageContent()
                content.text = m.body
                content.subject = row.subject
                contents[m.id] = content
                return MailMessage(
                    id: m.id, folder: 0, name: m.name, address: m.address, date: m.date,
                    preview: m.body.replacingOccurrences(of: "\n", with: " "), sent: m.sent, movable: !m.sent,
                    hasAttachments: false,
                    guess: m.sent ? nil : AppGuess.classify(headers: m.headers, html: m.html),
                    unreadOnServer: !m.sent && m.unread,
                    flags: .init(isNew: !m.sent && m.isNew, unread: !m.sent && m.unread))
            })
        }
        self.contents = contents
    }
}
