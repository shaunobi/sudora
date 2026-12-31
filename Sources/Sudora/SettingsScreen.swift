import SudoraCore
import SwiftUI

@MainActor
struct SettingsScreen: View {
    @ObservedObject var mail: MailStore
    @ObservedObject var calendar: CalendarStore
    @StateObject private var writing = WritingController()

    var body: some View {
        Group {
            if mail.phase == .setup { SetupScreen(mail: mail) } else { page }
        }
        .tint(.deepTurquoise)
        .preferredColorScheme(.light)
        .background(KeyListener(press: press))
        .sheet(item: $mail.panel) { _ in CalendarPanel(mail: mail).tint(.deepTurquoise) }
        .sheet(item: $calendar.panel, onDismiss: calendar.didDismissPanel) { CalendarSheet(panel: $0, calendar: calendar).tint(.deepTurquoise) }
        .alert(item: $mail.question, content: mail.alert)
        .onChange(of: mail.phase) { if mail.phase == .setup, mail.settings == nil { calendar.switchTo(mail: true) } }
        .onOpenURL { calendar.switchTo(mail: true); mail.write(to: $0) }
    }

    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                HStack {
                    Text("Settings").font(.largeTitle.bold())
                    Spacer()
                    Button("Done") { calendar.closeSettings() }.help("Close settings (\(WritingAction.close.key))")
                }
                ForEach([mail.problem, calendar.problem].compactMap(\.self), id: \.self) { problem in
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.rose).textSelection(.enabled)
                }
                section("Account") { account }
                section("Calendars") { calendars }
                section("Images") { images }
                section("Signature") { SignatureEditor(mail: mail, writing: writing) }
            }
            .padding(36)
            .frame(width: 720)
            .background(.white, in: RoundedRectangle(cornerRadius: 24))
            .padding(40)
            .frame(maxWidth: .infinity)
        }
        .background(Color.paleTurquoise)
    }

    private func section(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title3.bold())
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var account: some View {
        if let settings = mail.settings, mail.phase == .ready {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 7) {
                row("Your name", settings.name)
                row("Email address", settings.email)
                row("User name", settings.user)
                row("Password", "Saved in the Mac’s Keychain")
                row("Incoming (IMAP)", server(settings.incoming))
                row("Outgoing (SMTP)", server(settings.outgoing))
            }
            HStack(spacing: 12) {
                Button(MailAction.changeSignIn.title) { mail.perform(.changeSignIn) }
                Button(MailAction.removeAccount.title) { mail.perform(.removeAccount) }
            }
        } else {
            HStack {
                Text("You’re looking at sample mail.").foregroundStyle(.secondary)
                Spacer()
                Button("Sign in…") { mail.leaveSample() }
            }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled)
        }
    }

    private func server(_ server: Server) -> String {
        let security = switch server.security {
        case .tls: "TLS"
        case .startTLS: "STARTTLS"
        case .none: "no encryption"
        }
        return "\(server.host), port \(server.port), \(security)"
    }

    @ViewBuilder private var calendars: some View {
        if mail.phase == .ready {
            HStack {
                Text(mail.calendar.map { "Meetings you accept in mail go on “\($0.name)” (\($0.user))." } ?? "No calendar is set for meetings you accept in mail.")
                Spacer()
                Button(mail.calendar == nil ? "Connect…" : "Change…") { mail.perform(.calendar) }
            }
        }
        ForEach(calendar.others, id: \.id) { other in
            HStack {
                Text(other.user)
                Spacer()
                Button("Disconnect") { calendar.disconnect(other) }.accessibilityLabel("Disconnect \(other.user)")
            }
        }
        Button("Connect a calendar account…") { calendar.panel = .connect }
    }

    @ViewBuilder private var images: some View {
        Text(mail.imageSenders.isEmpty ? "Images from the internet stay blocked until you load them. Press \(MailAction.senderImages.key) in a message to always load them from its sender."
             : "Images always load in mail from these senders:")
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        ForEach(mail.imageSenders.sorted(), id: \.self) { sender in
            HStack {
                Text(sender)
                Spacer()
                Button("Remove") { mail.stopImages(from: sender) }.accessibilityLabel("Remove \(sender)")
            }
        }
    }

    private func press(_ press: KeyPress) -> Bool {
        guard mail.phase != .setup, !calendar.isModal, mail.question == nil, let action = WritingAction.matching(press.key) else { return false }
        if action == .close {
            if writing.link != nil { writing.finishLink(nil) } else { calendar.closeSettings() }
            return true
        }
        guard action.formats, writing.canPerform(action) else { return false }
        if !press.repeating || action.repeatable { writing.perform(action) }
        return true
    }
}

@MainActor
private struct SignatureEditor: View {
    @ObservedObject var mail: MailStore
    @ObservedObject var writing: WritingController
    @State private var draft = Draft()
    @State private var signature = Signature()
    @State private var height: CGFloat = 0
    @State private var ready = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Added to new messages, replies and forwards, below what you write and above the quoted message.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Picker("Write it as", selection: Binding { signature.usesHTML } set: { signature.useHTML($0) }) {
                Text("Formatted text").tag(false)
                Text("HTML").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            if signature.usesHTML {
                TextEditor(text: $signature.source)
                    .font(.system(size: 13, design: .monospaced)).autocorrectionDisabled()
                    .scrollContentBackground(.hidden)
                    .frame(height: 170).modifier(Field())
                    .accessibilityLabel("Signature HTML")
                Text("Preview").font(.headline)
                SignatureView(page: signature.page(aboveQuote: true)).modifier(Field())
            } else if ready {
                VStack(alignment: .leading, spacing: 0) {
                    WritingEditor(draft: $draft, controller: writing, focused: false) { height = $0 }
                        .frame(height: max(height, 90))
                    if writing.link != nil { LinkField(writing: writing).padding(.vertical, 8) }
                    Divider()
                    FormatBar(writing: writing).padding(.top, 8)
                }
                .modifier(Field())
            }
        }
        .onAppear {
            signature = mail.signature
            (draft.rich, draft.body) = (signature.writing, signature.writing.text)
            ready = true
        }
        .onChange(of: draft) { signature.writing = draft.rich ?? Writing(plain: draft.body) }
        .onChange(of: signature) { mail.sign(with: signature) }
    }

    private struct Field: ViewModifier {
        func body(content: Content) -> some View {
            content.padding(10).overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.3)) }
        }
    }
}
