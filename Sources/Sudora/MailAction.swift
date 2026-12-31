struct MailKey: Equatable {
    let key: String
    var shift = false
    var option = false
    var command = false

    init(_ key: String, shift: Bool = false, option: Bool = false, command: Bool = false) {
        self.key = key
        self.shift = shift
        self.option = option
        self.command = command
    }

    var label: String {
        (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "") + key
    }
}

enum MailAction: CaseIterable {
    case forward, backward, newest, oldest, upThread, downThread, older, newer, returnToAnchor
    case nextInbox, previousInbox
    case pageDown, pageUp, jumpDown, jumpUp, down, up, freePageDown, freePageUp
    case listDown, listUp, listPageDown, listPageUp
    case toggleRead, push, pushed, archive, delete, spam, undo, save
    case compose, edit, reply, replyAll, forwardMail
    case images, senderImages, quote, openAttachment, accept, maybe, decline, sender
    case search, folders, startReadThrough, startTriage, refresh, commands, whatsNew, calendar, changeSignIn, removeAccount

    enum Group: String, CaseIterable {
        case navigate = "Navigate"
        case reader = "Reader"
        case list = "Thread list"
        case message = "Message"
        case write = "Write"
        case mailbox = "Mailbox"
    }

    private struct Spec {
        let group: Group
        let name: String
        let keys: [MailKey]
        init(_ group: Group, _ name: String, _ keys: MailKey...) {
            self.group = group
            self.name = name
            self.keys = keys
        }
    }

    private var spec: Spec {
        switch self {
        case .forward: Spec(.navigate, "Next message", MailKey("K"))
        case .backward: Spec(.navigate, "Previous message", MailKey("J"))
        case .newest: Spec(.navigate, "Go to newest message", MailKey("Home"))
        case .oldest: Spec(.navigate, "Go to oldest message", MailKey("End"))
        case .upThread: Spec(.navigate, "Next thread up", MailKey("K", shift: true))
        case .downThread: Spec(.navigate, "Previous thread down", MailKey("J", shift: true))
        case .older: Spec(.navigate, "Older message in this thread", MailKey("["))
        case .newer: Spec(.navigate, "Newer message in this thread", MailKey("]"))
        case .returnToAnchor: Spec(.navigate, "Return to reading position", MailKey("Esc"))
        case .nextInbox: Spec(.navigate, "Next inbox", MailKey("Tab"))
        case .previousInbox: Spec(.navigate, "Previous inbox", MailKey("Tab", shift: true))
        case .pageDown: Spec(.reader, "Page down towards older messages in this thread", MailKey("Page Down"))
        case .pageUp: Spec(.reader, "Page up towards newer messages in this thread", MailKey("Page Up"))
        case .jumpDown: Spec(.reader, "Jump down to the older message in this thread", MailKey("Page Down", shift: true))
        case .jumpUp: Spec(.reader, "Jump up to the newer message in this thread", MailKey("Page Up", shift: true))
        case .down: Spec(.reader, "Scroll conversation down", MailKey("↓"))
        case .up: Spec(.reader, "Scroll conversation up", MailKey("↑"))
        case .freePageDown: Spec(.reader, "Page conversation down", MailKey("Page Down", option: true))
        case .freePageUp: Spec(.reader, "Page conversation up", MailKey("Page Up", option: true))
        case .listDown: Spec(.list, "Scroll thread list down", MailKey("↓", shift: true))
        case .listUp: Spec(.list, "Scroll thread list up", MailKey("↑", shift: true))
        case .listPageDown: Spec(.list, "Page thread list down")
        case .listPageUp: Spec(.list, "Page thread list up")
        case .toggleRead: Spec(.message, "Mark read or unread", MailKey("U"))
        case .push: Spec(.message, "Push to later, or wait for a reply…", MailKey("P"))
        case .pushed: Spec(.mailbox, "Show pushed and waiting threads…", MailKey("P", shift: true))
        case .archive: Spec(.message, "Archive thread", MailKey("E"))
        case .delete: Spec(.message, "Delete thread or unsent message", MailKey("D"), MailKey("⌫"))
        case .spam: Spec(.message, "Mark thread as spam or not spam", MailKey("!"))
        case .undo: Spec(.message, "Undo last change", MailKey("Z", command: true))
        case .images: Spec(.message, "Load images in this message", MailKey("V"))
        case .senderImages: Spec(.message, "Always load images from this sender, or stop", MailKey("V", shift: true))
        case .quote: Spec(.reader, "Show or hide quoted text", MailKey("."))
        case .openAttachment: Spec(.message, "Open first attachment", MailKey("O"))
        case .accept: Spec(.message, "Accept invitation or update the guest list, or take it back", MailKey("Y"))
        case .maybe: Spec(.message, "Answer maybe or take it back", MailKey("M"))
        case .decline: Spec(.message, "Decline invitation or take it back", MailKey("N"))
        case .sender: Spec(.message, "Show sending app", MailKey("I"))
        case .compose: Spec(.write, "New message", MailKey("C"), MailKey("N", command: true))
        case .edit: Spec(.write, "Edit unsent message", MailKey("↩"))
        case .reply: Spec(.write, "Reply", MailKey("R"))
        case .replyAll: Spec(.write, "Reply all", MailKey("A"))
        case .forwardMail: Spec(.write, "Forward", MailKey("F"))
        case .save: Spec(.mailbox, "Save changes and send waiting messages…", MailKey("$"))
        case .search: Spec(.mailbox, "Search all mail", MailKey("/"))
        case .folders: Spec(.mailbox, "Go to folder or draft…", MailKey("G"))
        case .startReadThrough: Spec(.mailbox, "Show every thread", MailKey("R", option: true))
        case .startTriage: Spec(.mailbox, "Show only unread threads", MailKey("T", option: true))
        case .refresh: Spec(.mailbox, "Check for new mail", MailKey("R", command: true))
        case .commands: Spec(.mailbox, "Find commands and shortcuts", MailKey("K", command: true), MailKey("?"))
        case .whatsNew: Spec(.mailbox, "Show what’s new")
        case .calendar: Spec(.mailbox, "Connect a calendar…")
        case .changeSignIn: Spec(.mailbox, "Change sign-in or servers…")
        case .removeAccount: Spec(.mailbox, "Remove account from this Mac…")
        }
    }

    var title: String { spec.name }
    var group: Group { spec.group }
    var shortcut: String { spec.keys.map(\.label).joined(separator: " or ") }
    var hint: String { spec.keys.isEmpty ? title : "\(title) (\(shortcut))" }

    static func matching(_ key: MailKey) -> MailAction? {
        allCases.first { $0.spec.keys.contains(key) }
    }

    var repeatable: Bool {
        switch self {
        case .forward, .backward, .upThread, .downThread, .down, .up, .freePageDown, .freePageUp, .listDown, .listUp, .listPageDown, .listPageUp: true
        default: false
        }
    }

    var worksWithoutMail: Bool {
        [.compose, .folders, .pushed, .startReadThrough, .startTriage, .search, .refresh, .save, .commands, .whatsNew, .calendar, .changeSignIn, .removeAccount].contains(self)
    }
}
