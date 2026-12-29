#if CHANGES
import Foundation

extension IMAPClient {
    func apply(_ change: QueuedChange, uids: [UInt32], in folder: MailFolder, validity: String?, folders: [MailFolder]) async throws {
        guard !uids.isEmpty else { throw MailError.missing("The message is no longer in its folder.") }
        var target: String?
        if let move = change.move {
            let role: MailFolder.Role = switch move {
            case .archive: .archive
            case .delete: .trash
            case .spam: .junk
            case .inbox: .inbox
            }
            guard folder.role != role else { throw MailError.missing("The message is already there.") }
            target = try await destination(role, folders: folders)
        }
        guard try await select(folder.path, writable: true, again: true) == validity else {
            throw MailError.missing("The folder was replaced on the server. Nothing was changed.")
        }
        let set = Self.set(uids)
        if let unread = change.unread {
            try await command("UID STORE \(set) \(unread ? "-" : "+")FLAGS.SILENT (\\Seen)")
        }
        guard let target else { return }
        if capabilities.contains("MOVE") {
            try await command("UID MOVE \(set) \(Self.quoted(target))")
        } else {
            try await command("UID COPY \(set) \(Self.quoted(target))")
            try await command("UID STORE \(set) +FLAGS.SILENT (\\Deleted)")
            if capabilities.contains("UIDPLUS") { try await command("UID EXPUNGE \(set)") }
        }
    }

    private func destination(_ role: MailFolder.Role, folders: [MailFolder]) async throws -> String {
        if let folder = folders.first(where: { $0.role == role }) { return folder.path }
        let listing = try await self.folders()
        let name = switch role {
        case .archive: "Archive"
        case .trash: "Trash"
        case .junk: "Junk"
        default: "Sent"
        }
        let nested = listing.first { $0.path.uppercased().hasPrefix("INBOX" + $0.delimiter) && !$0.delimiter.isEmpty }
        let path = nested.map { "INBOX" + $0.delimiter + name } ?? name
        if !listing.contains(where: { $0.path == path }) { try await command("CREATE \(Self.quoted(path))") }
        return path
    }

    func saveSent(_ message: Data, folders: [MailFolder]) async throws {
        let path = try await destination(.sent, folders: folders)
        try await command("APPEND \(Self.quoted(path)) (\\Seen) {\(message.count)}", literal: message)
    }
}
#endif
