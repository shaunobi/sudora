enum Shortcuts {
    static let screens: [ScreenAction: [String]] = [
        .mail: ["⌘1"], .calendar: ["⌘2"], .settings: ["⌘,"]
    ]

    static let mail: [MailAction: [String]] = [
        .down: ["J", "↓"], .up: ["K", "↑"], .downUnread: ["⇧J", "⇧↓"], .upUnread: ["⇧K", "⇧↑"], .newest: ["Home"], .oldest: ["End"],
        .older: ["["], .newer: ["]"], .goBack: ["Esc"], .nextInbox: ["Tab"], .previousInbox: ["⇧Tab"],
        .pageDown: ["Space", "Page Down"], .pageUp: ["⇧Space", "Page Up"], .jumpDown: ["⇧Page Down"], .jumpUp: ["⇧Page Up"],
        .freePageDown: ["⌥Page Down"], .freePageUp: ["⌥Page Up"], .quote: ["."],
        .toggleRead: ["U"], .push: ["P"], .archive: ["E"], .delete: ["D", "⌫"], .spam: ["!"], .undo: ["⌘Z"],
        .images: ["V"], .senderImages: ["⇧V"], .openAttachment: ["O"], .accept: ["Y"], .maybe: ["M"], .decline: ["N"], .sender: ["I"],
        .compose: ["C", "⌘N"], .edit: ["↩"], .reply: ["R"], .replyAll: ["A"], .forward: ["F"],
        .sync: ["$"], .pushed: ["⇧P"], .search: ["/"], .folders: ["G"], .refresh: ["⌘R"], .commands: ["⌘K", "?"]
    ]

    static let mailWriting: [WritingAction: [String]] = [
        .queue: ["⌘↩"], .close: ["Esc"], .attach: ["⇧⌘A"],
        .bold: ["⌘B"], .italic: ["⌘I"], .underline: ["⌘U"], .strike: ["⇧⌘X"], .bullets: ["⇧⌘8"], .numbers: ["⇧⌘7"], .link: ["⌘K"],
        .paste: ["⌘V"], .undo: ["⌘Z"], .redo: ["⇧⌘Z"], .commands: ["⇧⌘K"]
    ]

    static let calendar: [CalendarAction: [String]] = [
        .next: ["J", "↓"], .previous: ["K", "↑"], .forward: ["→", "]", "Page Down"], .back: ["←", "[", "Page Up"],
        .today: ["T"], .goTo: ["G"], .day: ["1"], .week: ["2"], .month: ["3"], .agenda: ["4"],
        .new: ["C", "⌘N"], .edit: ["↩", "E"], .delete: ["D", "⌫"], .accept: ["Y"], .maybe: ["M"], .decline: ["N"], .link: ["O"], .write: ["R"],
        .sync: ["$"], .undo: ["⌘Z"], .updates: ["U"], .search: ["/"], .calendars: ["L"], .refresh: ["⌘R"], .commands: ["⌘K", "?"], .close: ["Esc"]
    ]

    static let calendarWriting: [EventAction: [String]] = [
        .queue: ["⌘↩"], .close: ["Esc"], .useFreeTime: ["⇧⌘F"], .commands: ["⌘K"]
    ]
}
