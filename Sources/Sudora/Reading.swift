import SudoraCore

struct Reading: Sendable {
    let quoted: QuotedText?
    let remoteImages: Bool
    private let source: String?

    static func prepare(_ thread: MailThread, _ contents: [String: MessageContent]) async -> [String: Reading] {
        let loaded = thread.messages.compactMap { message in contents[message.id].map { (message.id, $0) } }
        return await Task.detached {
            let quotes = QuotedText.find(newestFirst: loaded.map(\.1))
            return Dictionary(zip(loaded, quotes).map { item, quoted in
                (item.0, Reading(quoted: quoted, remoteImages: item.1.html.map(HTMLText.hasRemoteImages) == true, source: item.1.html))
            }) { first, _ in first }
        }.value
    }

    func folded(_ html: String) -> String? {
        guard source == html, let quoted else { return nil }
        return quoted.before + "<span data-sudora-quote=\"start\"></span>" + quoted.quote + "<span data-sudora-quote=\"end\"></span>" + quoted.after
    }

    func summary(of content: MessageContent, open: Bool) -> String {
        guard let quoted, !open else { return content.text }
        let parts = [quoted.before, quoted.after].map { source != nil ? HTMLText.plain($0) : $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        return parts[0] + "\n\n•••\n\n" + parts[1]
    }
}
