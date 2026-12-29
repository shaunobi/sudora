import AppKit
import Sparkle
import SwiftUI

#if !arch(arm64)
#error("Sudora requires Apple silicon.")
#endif

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let mail = MailStore()
    let updater = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") == nil ? nil
        : SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            mail.settle()
            await mail.applying?.value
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
                .frame(minWidth: 900, minHeight: 470)
        }
        .defaultSize(width: 1230, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appInfo) {
                if let updater = appDelegate.updater {
                    Button("Check for Updates…") { updater.checkForUpdates(nil) }
                }
            }
            CommandMenu("Mail") {
                MailActionItems(mail: appDelegate.mail)
            }
        }
    }
}
