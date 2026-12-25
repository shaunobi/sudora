import AppKit
import SwiftUI

#if !arch(arm64)
#error("Sudora requires Apple silicon.")
#endif

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let mail = MailStore()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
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
            InboxScreen(mail: appDelegate.mail)
                .frame(minWidth: 900, minHeight: 520)
        }
        .defaultSize(width: 1230, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Mail") {
                MailActionItems(mail: appDelegate.mail)
            }
        }

        WindowGroup("New message", id: "compose", for: UUID.self) { $id in
            if let id { ComposeWindow(id: id, mail: appDelegate.mail) }
        }
        .defaultSize(width: 720, height: 640)
        .restorationBehavior(.disabled)
    }
}
