import AppKit
import SudoraCore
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
        let shuttingDown = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil
        Task {
            mail.settle()
            await mail.applying?.value
            await calendar.applying?.value
            let waiting = mail.quitting || shuttingDown ? 0 : await mail.unsynced()
            let answer = waiting > 0 ? askToSync(waiting) : .alertFirstButtonReturn
            await mail.pending?.value
            sender.reply(toApplicationShouldTerminate: answer == .alertFirstButtonReturn)
            if answer == .alertSecondButtonReturn { syncAndQuit() }
        }
        return .terminateLater
    }

    private func askToSync(_ waiting: Int) -> NSApplication.ModalResponse {
        NSApp.windows.first { $0.styleMask.contains(.closable) }?.makeKeyAndOrderFront(nil)
        let alert = NSAlert()
        alert.messageText = "Sync before quitting?"
        alert.informativeText = "\(waiting.formatted()) \(waiting == 1 ? "change hasn’t" : "changes haven’t") been synced. If you quit now, \(waiting == 1 ? "it waits" : "they wait") on this Mac."
        for title in ["Quit without syncing", "Sync and quit…", "Cancel"] { alert.addButton(withTitle: title) }
        alert.buttons[2].keyEquivalent = "\u{1B}"
        return alert.runModal()
    }

    private func syncAndQuit() {
        if mail.phase == .ready {
            calendar.switchTo(mail: true)
            mail.closeEditor()
            mail.quitting = mail.canPerform(.sync)
            mail.perform(.sync)
        } else {
            mail.quitting = calendar.canPerform(.sync)
            calendar.perform(.sync)
        }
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
            CommandGroup(replacing: .appSettings) {
                Button(ScreenAction.settings.title) { appDelegate.calendar.perform(.settings) }.keyboardShortcut(for: .settings)
            }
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
