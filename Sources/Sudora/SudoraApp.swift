import AppKit
import SwiftUI

#if !arch(arm64)
#error("Sudora requires Apple silicon.")
#endif

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let mail = MailStore()
    lazy var calendar = CalendarStore(mail: mail)

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        Task.detached(priority: .background) { await Homebrew.update(log: MailStore.home.appendingPathComponent("updates.log")) }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            mail.settle()
            await mail.applying?.value
            await calendar.applying?.value
            await mail.pending?.value
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

@main
@MainActor struct SudoraApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("Sudora", id: "inbox") {
            MainScreen(mail: appDelegate.mail, calendar: appDelegate.calendar)
                .frame(minWidth: 900, minHeight: 470)
        }
        .defaultSize(width: 1230, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Mail") {
                MailActionItems(mail: appDelegate.mail)
            }
            CommandMenu("Calendar") {
                CalendarActionItems(calendar: appDelegate.calendar)
            }
            CommandGroup(before: .toolbar) {
                Button("Mail") { appDelegate.calendar.switchTo(mail: true) }.keyboardShortcut(for: .mail)
                Button("Calendar") { appDelegate.calendar.switchTo(mail: false) }.keyboardShortcut(for: .calendar)
            }
        }
    }
}
