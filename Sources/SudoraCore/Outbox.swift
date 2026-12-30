import Foundation

extension Draft {
    public enum State: String, Codable, Sendable { case writing, waiting, sending, sent }

    public var status: State { state ?? .writing }

    func messageID(own: String) -> String {
        id.uuidString.lowercased() + "@" + (own.split(separator: "@").last.map(String.init) ?? "localhost")
    }

    public func key(own: String) -> String { MailMessage.key(messageID(own: own)) }

    public func message(own: Address) -> MailMessage {
        MailMessage(id: key(own: own.email), folder: 0, name: own.label, address: own.email, date: queuedAt ?? started,
                    preview: HTMLText.preview(Outgoing.written(body)), sent: true, movable: false, hasAttachments: !files.isEmpty,
                    guess: nil, unreadOnServer: false, flags: .init(isNew: false, unread: false), draft: status, wait: wait)
    }

    public var content: MessageContent {
        var content = MessageContent()
        (content.text, content.subject) = (text, subject)
        if rich != nil || quote?.html != nil { content.html = html }
        (content.to, content.cc) = (Address.list(to), Address.list(cc) + Address.list(bcc))
        return content
    }
}

extension Outgoing {
    public static func answer(_ answer: Invitation.Answer, to message: MailMessage, content: MessageContent, own: Address) -> Draft? {
        guard let text = content.calendar, let invitation = Invitation(text), let organizer = invitation.organizer else { return nil }
        var draft = Outgoing.draft(.reply, to: message, content: content, own: own.email)
        draft.to = join([organizer])
        draft.subject = (answer == .accept ? "Accepted: " : "Declined: ") + invitation.title
        draft.body = "\(own.label) has \(answer == .accept ? "accepted" : "declined") this invitation."
        draft.quote = nil
        (draft.invitation, draft.answer) = (text, answer)
        (draft.state, draft.queuedAt) = (.waiting, .now)
        return draft
    }
}

extension [MailThread] {
    public func withoutDrafts() -> [MailThread] {
        compactMap { thread in
            guard thread.messages.contains(where: { $0.draft != nil }) else { return thread }
            let messages = thread.messages.filter { $0.draft == nil }
            return messages.isEmpty ? nil : MailThread(id: thread.id, subject: thread.subject, messages: messages, later: thread.saved)
        }
    }

    public func adding(_ drafts: [Draft], own: Address, startingThreads: Bool) -> [MailThread] {
        guard !drafts.isEmpty else { return self }
        var rows = self
        var places: [String: Int] = [:]
        for (i, thread) in rows.enumerated() { for message in thread.messages { places[message.id] = i } }
        for draft in drafts {
            let message = draft.message(own: own)
            guard places[message.id] == nil else { continue }
            if let i = draft.replyingTo.flatMap({ places[$0] }) {
                rows[i] = MailThread(id: rows[i].id, subject: rows[i].subject, messages: rows[i].messages + [message], later: rows[i].saved)
            } else if startingThreads {
                let subject = Outgoing.bare(draft.subject)
                rows.append(MailThread(id: "draft " + draft.id.uuidString, subject: subject.isEmpty ? "New message" : subject, messages: [message]))
            }
        }
        return rows
    }
}
