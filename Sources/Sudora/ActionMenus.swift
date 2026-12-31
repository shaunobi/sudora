import SudoraCore
import SwiftUI

@MainActor
struct MailActionItems: View {
    @ObservedObject var mail: MailStore

    var body: some View {
        ForEach(MailAction.Group.allCases, id: \.self) { group in
            Menu(group.rawValue) {
                ForEach(MailAction.allCases.filter { $0.group == group }, id: \.self) { action in
                    Button(action.hint) { mail.perform(action) }.disabled(!mail.canPerform(action))
                }
            }
        }
    }
}

@MainActor
struct CalendarActionItems: View {
    @ObservedObject var calendar: CalendarStore

    var body: some View {
        ForEach(CalendarAction.Group.allCases, id: \.self) { group in
            Menu(group.rawValue) {
                ForEach(CalendarAction.allCases.filter { $0.group == group }, id: \.self) { action in
                    Button(action.hint) { calendar.perform(action) }.disabled(!calendar.canPerform(action))
                }
            }
        }
    }
}

extension View {
    func keyboardShortcut(for action: ScreenAction) -> some View {
        let modifiers: [Character: EventModifiers] = ["⌃": .control, "⌥": .option, "⇧": .shift, "⌘": .command]
        let used = action.key.dropLast().reduce(into: EventModifiers()) { $0.formUnion(modifiers[$1] ?? []) }
        return keyboardShortcut(KeyEquivalent(Character(action.key.suffix(1).lowercased())), modifiers: used)
    }
}
