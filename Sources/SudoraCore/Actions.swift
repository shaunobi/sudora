public protocol KeyedAction: CaseIterable, Hashable, Sendable {
    static var keys: [Self: [String]] { get }
    var title: String { get }
}

extension KeyedAction {
    public static func matching(_ key: String) -> Self? { allCases.first { keys[$0]?.contains(key) == true } }
    public var key: String { Self.keys[self]?.first ?? "" }
    public var shortcut: String { (Self.keys[self] ?? []).joined(separator: " or ") }
    public var hint: String { key.isEmpty ? title : "\(title) (\(shortcut))" }
}

public enum ScreenAction: KeyedAction {
    case mail, calendar, settings

    public static var keys: [Self: [String]] { Shortcuts.screens }
    public var title: String {
        switch self {
        case .mail: "Go to mail"
        case .calendar: "Go to calendar"
        case .settings: "Settings…"
        }
    }
}

public enum MailAction: KeyedAction {
    case down, up, downUnread, upUnread, newest, oldest, older, newer, goBack, nextInbox, previousInbox
    case pageDown, pageUp, jumpDown, jumpUp, freePageDown, freePageUp, quote
    case toggleRead, push, archive, delete, spam, undo, images, senderImages, openAttachment, accept, maybe, decline, sender
    case compose, edit, reply, replyAll, forward
    case sync, pushed, search, folders, refresh, commands, whatsNew, calendar, changeSignIn, removeAccount

    public enum Group: String, CaseIterable, Sendable {
        case navigate = "Navigate"
        case reader = "Reader"
        case message = "Message"
        case write = "Write"
        case mailbox = "Mailbox"
    }

    public static var keys: [Self: [String]] { Shortcuts.mail }

    private var spec: (group: Group, title: String) {
        switch self {
        case .down: (.navigate, "Next thread down")
        case .up: (.navigate, "Next thread up")
        case .downUnread: (.navigate, "Next unread thread down")
        case .upUnread: (.navigate, "Next unread thread up")
        case .newest: (.navigate, "Go to newest thread")
        case .oldest: (.navigate, "Go to oldest thread")
        case .older: (.navigate, "Older message in this thread")
        case .newer: (.navigate, "Newer message in this thread")
        case .goBack: (.navigate, "Return to reading position")
        case .nextInbox: (.navigate, "Next inbox")
        case .previousInbox: (.navigate, "Previous inbox")
        case .pageDown: (.reader, "Page down towards older messages in this thread")
        case .pageUp: (.reader, "Page up towards newer messages in this thread")
        case .jumpDown: (.reader, "Jump down to the older message in this thread")
        case .jumpUp: (.reader, "Jump up to the newer message in this thread")
        case .freePageDown: (.reader, "Page conversation down")
        case .freePageUp: (.reader, "Page conversation up")
        case .quote: (.reader, "Show or hide quoted text")
        case .toggleRead: (.message, "Mark read or unread")
        case .push: (.message, "Push to later, or wait for a reply…")
        case .archive: (.message, "Archive thread")
        case .delete: (.message, "Delete thread or unsent message")
        case .spam: (.message, "Mark thread as spam or not spam")
        case .undo: (.message, "Undo last change")
        case .images: (.message, "Load images in this message")
        case .senderImages: (.message, "Always load images from this sender, or stop")
        case .openAttachment: (.message, "Open first attachment")
        case .accept: (.message, "Accept invitation or update the guest list, or take it back")
        case .maybe: (.message, "Answer maybe or take it back")
        case .decline: (.message, "Decline invitation or take it back")
        case .sender: (.message, "Show sending app")
        case .compose: (.write, "New message")
        case .edit: (.write, "Edit unsent message")
        case .reply: (.write, "Reply")
        case .replyAll: (.write, "Reply all")
        case .forward: (.write, "Forward")
        case .sync: (.mailbox, "Sync changes and send waiting messages…")
        case .pushed: (.mailbox, "Show pushed and waiting threads…")
        case .search: (.mailbox, "Search all mail")
        case .folders: (.mailbox, "Go to folder or draft…")
        case .refresh: (.mailbox, "Check for new mail")
        case .commands: (.mailbox, "Find commands and shortcuts")
        case .whatsNew: (.mailbox, "Show what’s new")
        case .calendar: (.mailbox, "Connect a calendar…")
        case .changeSignIn: (.mailbox, "Change sign-in or servers…")
        case .removeAccount: (.mailbox, "Remove account from this Mac…")
        }
    }

    public var title: String { spec.title }
    public var group: Group { spec.group }
    public var repeatable: Bool { [.down, .up, .downUnread, .upUnread, .freePageDown, .freePageUp].contains(self) }
    public var worksWithoutMail: Bool {
        [.compose, .folders, .pushed, .search, .refresh, .sync, .commands, .whatsNew, .calendar, .changeSignIn, .removeAccount].contains(self)
    }
}

public enum WritingAction: KeyedAction {
    case queue, close, attach, delete, bold, italic, underline, strike, bullets, numbers, link, paste, undo, redo, commands

    public static var keys: [Self: [String]] { Shortcuts.mailWriting }
    public var title: String {
        switch self {
        case .queue: "Queue to send"
        case .close: "Close and keep the draft"
        case .attach: "Attach files…"
        case .delete: "Delete this draft…"
        case .bold: "Bold"
        case .italic: "Italic"
        case .underline: "Underline"
        case .strike: "Strikethrough"
        case .bullets: "Bulleted list"
        case .numbers: "Numbered list"
        case .link: "Link"
        case .paste: "Paste"
        case .undo: "Undo"
        case .redo: "Redo"
        case .commands: "Find commands and shortcuts"
        }
    }
    public var formats: Bool { [.bold, .italic, .underline, .strike, .bullets, .numbers, .link, .paste, .undo, .redo].contains(self) }
    public var repeatable: Bool { [.paste, .undo, .redo].contains(self) }
}

public enum CalendarAction: KeyedAction {
    case next, previous, forward, back, today, goTo, day, week, month, agenda
    case new, edit, delete, accept, maybe, decline, link, write
    case sync, undo, updates, search, calendars, refresh, cleanUp, ignoreCopies, commands, close

    public enum Group: String, CaseIterable, Sendable { case go = "Go", event = "Event", calendar = "Calendar" }

    public static var keys: [Self: [String]] { Shortcuts.calendar }

    private var spec: (group: Group, title: String) {
        switch self {
        case .next: (.go, "Next event")
        case .previous: (.go, "Previous event")
        case .forward: (.go, "Next day, week or month")
        case .back: (.go, "Previous day, week or month")
        case .today: (.go, "Go to today")
        case .goTo: (.go, "Go to date…")
        case .day: (.go, "Show a day")
        case .week: (.go, "Show a week")
        case .month: (.go, "Show a month")
        case .agenda: (.go, "Show a list")
        case .new: (.event, "New event")
        case .edit: (.event, "Edit event or apply update")
        case .delete: (.event, "Delete event")
        case .accept: (.event, "Accept invitation")
        case .maybe: (.event, "Answer maybe")
        case .decline: (.event, "Decline invitation")
        case .link: (.event, "Open the event’s link")
        case .write: (.event, "Write to everyone invited")
        case .sync: (.calendar, "Sync changes and send invitations…")
        case .undo: (.calendar, "Undo last change")
        case .updates: (.calendar, "Next invitation or update")
        case .search: (.calendar, "Search events")
        case .calendars: (.calendar, "Show or hide calendars…")
        case .refresh: (.calendar, "Check for changes")
        case .cleanUp: (.calendar, "Clean up duplicate copies…")
        case .ignoreCopies: (.event, "Ignore the event’s other copies")
        case .commands: (.calendar, "Find commands and shortcuts")
        case .close: (.calendar, "Close event or search")
        }
    }

    public var title: String { spec.title }
    public var group: Group { spec.group }
    public var repeatable: Bool { [.next, .previous, .forward, .back].contains(self) }
}

public enum EventAction: KeyedAction {
    case queue, close, useFreeTime, commands

    public static var keys: [Self: [String]] { Shortcuts.calendarWriting }
    public var title: String {
        switch self {
        case .queue: "Queue to sync"
        case .close: "Cancel"
        case .useFreeTime: "Use the next time everyone is free"
        case .commands: "Find commands and shortcuts"
        }
    }
}
