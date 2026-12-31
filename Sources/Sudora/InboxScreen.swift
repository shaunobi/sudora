import SwiftUI
import SudoraCore

@MainActor
struct MailActionItems: View {
    @ObservedObject var mail: MailStore

    var body: some View {
        ForEach(MailAction.Group.allCases, id: \.self) { group in
            Menu(group.rawValue) {
                ForEach(MailAction.allCases.filter { $0.group == group }, id: \.self) { action in
                    Button(action.hint) { mail.perform(action) }
                        .disabled(!mail.canPerform(action))
                }
            }
        }
    }
}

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
        .background(MailKeys(mail: mail))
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
                      message: Text("This erases the downloaded mail, drafts, unsaved changes and decision history on this Mac. Mail on the server isn’t touched."),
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
            Picker("Navigation", selection: Binding(
                get: { mail.mode },
                set: { mail.perform($0 == .readThrough ? .startReadThrough : .startTriage) }
            )) {
                Text("Triage").tag(Inbox.Navigation.triage)
                Text("Read through").tag(Inbox.Navigation.readThrough)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .help("Triage lists unread threads and keeps them until you save with $. Read through lists every thread by date. The other tabs always list every thread.")
            if mail.queued > 0 {
                Button { mail.perform(.save) } label: {
                    Text("Save \(mail.queued.formatted())  $").fontWeight(.semibold).foregroundStyle(Color.ink)
                }
                .buttonStyle(.borderedProminent)
                .tint(.amber)
                .disabled(!mail.canPerform(.save))
                .help(MailAction.save.hint)
            }
            Button { mail.perform(.undo) } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                .help(MailAction.undo.hint).disabled(!mail.canPerform(.undo))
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
                     : mail.open != .all ? "Nothing here. Press Tab for the next inbox."
                     : mail.unreadOnly ? "Nothing unread. Press ⌥R to read through all your mail." : "No messages")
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
                hint("⌘↩", "Queue to send")
                hint("⌘B", "Bold")
                hint("⌘K", "Link")
                hint("Esc", "Close and keep the draft")
                hint("⇧⌘A", "Attach")
            } else {
            if mail.canPerform(.edit) { hint("↩", "Edit draft") }
            hint("K J", inbox?.contextAnchorID != nil ? "In thread" : "Messages")
            if mail.inboxes.count > 1 { hint("Tab", "Next inbox") }
            hint("U", "Read or unread")
            hint("E", "Archive")
            hint("D", "Delete")
            hint("P", mail.waitsForReply ? "Wait for reply" : "Push to later")
            hint("R", "Reply")
            if mail.canPerform(.maybe) { hint("Y M N", "Answer") } else if mail.canPerform(.accept) { hint("Y", "Update guest list") }
            hint("$", "Save")
            hint("/", "Search")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                    hint("!", "Spam")
                    hint("G", "Folders")
                    hint("[ ]", "In thread")
                    hint("↑↓", "Scroll")
                }
                Color.clear.frame(width: 0, height: 1)
            }
            }
            Spacer()
            if mail.editor == nil {
                Button { mail.perform(.commands) } label: { hint("⌘K", "Commands") }
                    .buttonStyle(.plain)
            }
        }
        .font(.callout)
        .lineLimit(1)
        .padding(.horizontal, 16)
        .frame(height: 38)
    }

    private func hint(_ key: String, _ description: String) -> some View {
        HStack(spacing: 5) {
            Text(key).font(.system(.caption, design: .monospaced).weight(.medium))
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(Color.secondary.opacity(0.11), in: RoundedRectangle(cornerRadius: 4))
            Text(description).foregroundStyle(.secondary)
        }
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
                    InboxTab(name: mail.name(inbox), unread: mail.unread[inbox.id] ?? 0, selected: inbox == mail.open) { mail.show(inbox) }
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
