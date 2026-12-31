import SwiftUI
import SudoraCore

@MainActor
struct InboxScreen: View {
    @ObservedObject var mail: MailStore
    @AppStorage("Sudora.listWidth") var listWidth = 0.0
    @State var resizing: CGFloat?
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if let problem = mail.problem {
                HStack {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").textSelection(.enabled)
                    Button("Dismiss") { mail.problem = nil }.buttonStyle(.link)
                }
                .font(.callout)
                .foregroundStyle(Color.rose)
                .padding(10)
            }
            switch mail.phase {
            case .opening: ProgressView("Opening mail…").frame(maxWidth: .infinity, maxHeight: .infinity)
            case .setup: SetupScreen(mail: mail)
            case .ready, .sample: glassWorkspace(mail.inbox)
            }
        }
        .tint(.deepTurquoise)
        .preferredColorScheme(.light)
        .background(KeyListener(press: press))
        .toolbar { if mail.phase == .ready || mail.phase == .sample { tools } }
        .sheet(item: $mail.panel, onDismiss: mail.didDismissPanel) { panel in
            Group {
                switch panel {
                case .commands: CommandChooser(mail: mail)
                case .folders: FolderChooser(mail: mail)
                case .push: LaterChooser(mail: mail)
                case .pushed: PushedChooser(mail: mail)
                case .review(let changes, let sending, let dates): ReviewPanel(changes: changes, sending: sending, dates: dates, mail: mail)
                case .calendar: CalendarPanel(mail: mail)
                case .whatsNew(let news): WhatsNewPanel(news: news, mail: mail)
                case .evidence: if let guess = mail.inbox?.message.guess { evidence(guess) }
                }
            }
            .tint(.deepTurquoise)
        }
        .alert(item: $mail.question) { question in
            switch question {
            case .removeAccount:
                Alert(title: Text("Remove the account from this Mac?"),
                      message: Text("This erases the downloaded mail, drafts, unsynced changes and decision history on this Mac. Mail on the server isn’t touched."),
                      primaryButton: .destructive(Text("Remove")) { mail.removeAccount() }, secondaryButton: .cancel())
            case .discard(let draft):
                Alert(title: Text("Delete this unsent message?"), message: Text("It can’t be recovered."),
                      primaryButton: .destructive(Text("Delete")) { mail.remove(draft) }, secondaryButton: .cancel())
            }
        }
        .onOpenURL { mail.write(to: $0) }
    }

    @ToolbarContentBuilder private var tools: some ToolbarContent {
        ToolbarItemGroup(placement: .automatic) {
            let status = mail.phase == .sample ? "Not connected" : mail.status
            if !status.isEmpty {
                Text(status)
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: 230).padding(.horizontal, 9)
                    .help(status)
            }
            if mail.phase == .sample { Button("Sign in…") { mail.leaveSample() } }
            if mail.queued > 0 || mail.syncing {
                SyncButton(action: MailAction.sync, count: mail.queued, syncing: mail.syncing, enabled: mail.canPerform(.sync)) { mail.perform(.sync) }
            }
            Button { mail.perform(MailAction.undo) } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                .help(MailAction.undo.hint).disabled(!mail.canPerform(MailAction.undo))
            Button { mail.perform(.compose) } label: { Label("New message", systemImage: "square.and.pencil") }
                .help(MailAction.compose.hint).disabled(!mail.canPerform(.compose))
            Menu { MailActionItems(mail: mail) } label: { Label("Actions", systemImage: "ellipsis.circle") }
                .help("All mail actions and their shortcuts")
            Button { mail.perform(.commands) } label: { Label("Commands", systemImage: "command") }
                .help(MailAction.commands.hint)
        }
    }

    func threads(_ inbox: Inbox?) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if mail.searching {
                    TextField("Search all mail", text: $mail.query)
                        .textFieldStyle(.plain).font(.title2.bold())
                        .focused($searchFocused)
                        .onAppear { searchFocused = true }
                        .onSubmit { searchFocused = false }
                        .onExitCommand { mail.endSearch() }
                } else {
                    if let title = mail.title {
                        Button { mail.perform(.folders) } label: { Text(title).font(.title2.bold()).lineLimit(1) }
                            .buttonStyle(.plain)
                            .help(MailAction.folders.hint)
                    }
                }
                if let inbox {
                    HStack(spacing: 5) {
                        UnreadDot(unread: inbox.unreadCount > 0)
                        Text(inbox.unreadCount.formatted()).font(.title3.weight(.medium).monospacedDigit())
                    }
                    .fixedSize()
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(inbox.unreadCount) unread")
                }
                Spacer(minLength: 0)
                if mail.searching { Button("Done") { mail.endSearch() } }
                else if let sender = mail.arrived.values.first {
                    Text(mail.arrived.count == 1 ? "New from \(sender)" : "\(mail.arrived.count) new messages")
                        .font(.callout.weight(.medium)).lineLimit(1)
                        .foregroundStyle(Color.ink)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Color.turquoise, in: .capsule)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.3), value: mail.arrived)
            .padding(.horizontal, 17).frame(height: 74)
            if mail.inboxes.count > 1 { InboxTabs(mail: mail) }
            Divider()
            if let inbox { ThreadList(inbox: inbox, mail: mail) } else {
                Text(mail.searching ? mail.query.isEmpty ? "Type to search. Return moves to the results." : "No messages"
                     : mail.title != nil ? "No messages"
                     : mail.open == .unread ? "Nothing unread. Press \(MailAction.previousInbox.key) for all your mail."
                     : "Nothing here. Press \(MailAction.nextInbox.key) for the next inbox.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center).padding(24)
                    .frame(maxHeight: .infinity)
            }
        }
    }

    func messages(_ inbox: Inbox) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                let editor = mail.editor
                ForEach(inbox.thread.messages.filter { editor == nil || $0.id != inbox.message.id }) { message in
                    let focused = message.id == mail.current?.id
                    MessageRow(message: message, focused: focused, mail: mail)
                        .background {
                            if focused { ScrollProbe(handle: mail.reader, messageID: message.id) }
                        }
                }
            }
            .frame(maxWidth: .infinity)
            .coordinateSpace(.named(MessageRow.space))
        }
        .scrollIndicators(.never)
    }

    func shortcuts(_ inbox: Inbox?) -> some View {
        HStack(spacing: 16) {
            if mail.editor != nil {
                KeyHint(WritingAction.queue, text: "Queue to send")
                KeyHint(WritingAction.bold, text: "Bold")
                KeyHint(WritingAction.link, text: "Link")
                KeyHint(WritingAction.close, text: "Close and keep the draft")
                KeyHint(WritingAction.attach, text: "Attach")
            } else {
                if mail.canPerform(.edit) { KeyHint(MailAction.edit, text: "Edit draft") }
                KeyHint(MailAction.down, .up, text: "Threads")
                if mail.skipsRead { KeyHint(MailAction.downUnread, .upUnread, text: "Unread") }
                if mail.inboxes.count > 1 { KeyHint(MailAction.nextInbox, text: "Next inbox") }
                KeyHint(MailAction.toggleRead, text: "Read or unread")
                KeyHint(MailAction.archive, text: "Archive")
                KeyHint(MailAction.delete, text: "Delete")
                KeyHint(MailAction.push, text: mail.waitsForReply ? "Wait for reply" : "Push to later")
                KeyHint(MailAction.reply, text: "Reply")
                if mail.canPerform(.maybe) { KeyHint(MailAction.accept, .maybe, .decline, text: "Answer") }
                else if mail.canPerform(.accept) { KeyHint(MailAction.accept, text: "Update guest list") }
                KeyHint(MailAction.sync, text: "Sync")
                KeyHint(MailAction.search, text: "Search")
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) {
                        KeyHint(MailAction.pageDown, text: "Page down")
                        KeyHint(MailAction.spam, text: "Spam")
                        KeyHint(MailAction.folders, text: "Folders")
                        KeyHint(MailAction.older, .newer, text: "In thread")
                    }
                    Color.clear.frame(width: 0, height: 1)
                }
            }
            Spacer()
            if mail.editor != nil {
                Button { mail.perform(WritingAction.commands) } label: { KeyHint(WritingAction.commands, text: "Commands") }.buttonStyle(.plain)
            } else {
                Button { mail.perform(MailAction.commands) } label: { KeyHint(MailAction.commands, text: "Commands") }.buttonStyle(.plain)
            }
        }
        .font(.callout)
        .lineLimit(1)
        .padding(.horizontal, 16)
        .frame(height: 38)
    }

    private func press(_ press: KeyPress) -> Bool {
        guard !mail.isModal else { return false }
        if mail.editor != nil, let action = WritingAction.matching(press.key), mail.canPerform(action) {
            if !press.repeating || action.repeatable { mail.perform(action) }
            return true
        }
        guard !press.typing, let action = MailAction.matching(press.key) else { return false }
        if !mail.canPerform(action) {
            if [.nextInbox, .previousInbox].contains(action) { return false }
            if [.goBack, .edit].contains(action) { return mail.editor == nil && !press.fullScreen }
        }
        if !press.repeating || action.repeatable && !press.late { mail.perform(action, repeating: press.repeating) }
        return true
    }

    private func evidence(_ guess: AppGuess) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Sending app").font(.title2.bold())
            Text(guess.app == "Unknown" ? "Unknown" : guess.confidence + " · " + guess.app).font(.headline)
            Text(guess.evidence).textSelection(.enabled)
            Text("This is a guess from the message’s hidden details. It never changes how mail is displayed or sent.")
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Done") { mail.panel = nil }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 435)
    }
}

@MainActor
private struct InboxTabs: View {
    @ObservedObject var mail: MailStore
    @State private var position = ScrollPosition()
    @State private var frames: [String: CGRect] = [:]
    @State private var width: CGFloat = 0
    @State private var content: CGFloat = 0

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(mail.inboxes) { inbox in
                    InboxTab(name: inbox.name, unread: mail.unread[inbox.id] ?? 0, selected: inbox == mail.open) { mail.show(inbox) }
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("tabs")) } action: { frames[inbox.id] = $0 }
                }
            }
            .padding(.horizontal, 14)
            .coordinateSpace(.named("tabs"))
        }
        .scrollIndicators(.never)
        .scrollPosition($position)
        .onScrollGeometryChange(for: CGSize.self) { CGSize(width: $0.containerSize.width, height: $0.contentSize.width) } action: { _, new in
            (width, content) = (new.width, new.height)
        }
        .onChange(of: mail.open) { _, open in
            guard let frame = frames[open.id] else { return }
            let x = min(max(0, frame.midX - width / 2), max(0, content - width))
            withAnimation(.easeOut(duration: 0.2)) { position.scrollTo(x: x) }
        }
        .padding(.bottom, 12)
    }
}

private struct InboxTab: View {
    let name: String
    let unread: Int
    let selected: Bool
    let open: () -> Void

    var body: some View {
        let ink: Color = selected ? .ink : .secondary
        let fill: Color = selected ? .turquoise : .primary.opacity(0.05)
        Button(action: open) {
            label.foregroundStyle(ink)
                .padding(.horizontal, 10).frame(height: 26)
                .background(fill, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(name), \(unread) unread")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var label: some View {
        HStack(spacing: 5) {
            Text(name).fontWeight(selected ? .semibold : .regular)
            if unread > 0 {
                Text(unread.formatted()).font(.caption.weight(.medium).monospacedDigit()).opacity(0.75)
            }
        }
        .font(.callout).lineLimit(1).fixedSize()
    }
}

struct SyncButton<Action: KeyedAction>: View {
    let action: Action
    let count: Int
    let syncing: Bool
    let enabled: Bool
    let act: () -> Void

    var body: some View {
        Button(action: act) {
            HStack(spacing: 6) {
                Text("\(action.key) sync").fontWeight(.semibold)
                ZStack {
                    Text(count.formatted()).monospacedDigit().opacity(syncing ? 0 : 1)
                    if syncing { ProgressView().controlSize(.mini).transition(.opacity) }
                }
            }
            .foregroundStyle(Color.ink)
        }
        .buttonStyle(.borderedProminent).tint(.amber)
        .disabled(!enabled && !syncing)
        .animation(.easeInOut(duration: 0.2), value: syncing)
        .help(syncing ? "Syncing…" : action.hint)
        .accessibilityLabel(syncing ? "Syncing" : "Sync \(count.formatted()) \(count == 1 ? "change" : "changes")")
    }
}
