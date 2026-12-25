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

    var body: some View {
        VStack(spacing: 0) {
            if let problem = mail.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .padding(10)
            }
            if let inbox = mail.inbox {
                glassWorkspace(inbox)
            } else if mail.problem == nil {
                ProgressView("Opening inbox…")
            } else {
                Button("Reset sample inbox…") { mail.confirmReset = true }
            }
        }
        .tint(.blue)
        .background(MailKeys(mail: mail))
        .toolbar {
            ToolbarItemGroup(placement: .automatic) {
                Text("Sample inbox").foregroundStyle(.secondary)
                if let inbox = mail.inbox {
                    Picker("Navigation", selection: Binding(
                        get: { inbox.navigation },
                        set: { mail.perform($0 == .readThrough ? .startReadThrough : .startTriage) }
                    )) {
                        Text("Triage").tag(Inbox.Navigation.triage)
                        Text("Read through").tag(Inbox.Navigation.readThrough)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .help("Triage starts at the oldest new arrival. Read through starts at the beginning of the oldest thread.")
                }
                Button { mail.perform(.undo) } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                }
                .help("Undo last mail change (⌘Z)")
                .disabled(!mail.canPerform(.undo))
                Menu {
                    MailActionItems(mail: mail)
                } label: {
                    Label("Actions", systemImage: "ellipsis.circle")
                }
                .help("All mail actions and their shortcuts")
                Button { mail.perform(.commands) } label: {
                    Label("Commands", systemImage: "command")
                }
                .help("Commands and shortcuts (⌘K or ?)")
                .disabled(mail.inbox == nil)
            }
        }
        .sheet(item: $mail.panel, onDismiss: mail.didDismissPanel) { panel in
            if let inbox = mail.inbox {
                switch panel {
                case .commands: CommandChooser(inbox: inbox, mail: mail)
                case .evidence:
                    if let guess = inbox.message.guess { evidence(guess) }
                }
            }
        }
        .alert("Reset the sample inbox?", isPresented: $mail.confirmReset) {
            Button("Cancel", role: .cancel) {}
            Button("Reset", role: .destructive) { mail.open(reset: true) }
        } message: {
            Text("Restore the original messages and flags and erase this sample inbox’s local decision history.")
        }
    }

    func threads(_ inbox: Inbox) -> some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Inbox").font(.title2.bold())
                    HStack(spacing: 5) {
                        UnreadDot()
                        Text("\(inbox.unreadCount) unread")
                        Text("·")
                        Text("\(inbox.taggedCount) tagged")
                    }
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Button { mail.perform(.startTriage) } label: {
                    HStack(spacing: 5) {
                        Text("\(inbox.newCount) new").fontWeight(.semibold)
                        Image(systemName: "arrow.up.right")
                    }
                    .padding(.vertical, 4)
                }
                .disabled(inbox.newCount == 0)
                .help("Start triage at the oldest new message")
                .accessibilityLabel("Start triage at the oldest of \(inbox.newCount) new messages")
            }
            .padding(.horizontal, 17).frame(height: 86)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(inbox.threads) { thread in
                            Button { mail.selectThread(thread.id) } label: {
                                ThreadRow(thread: thread, selected: thread.id == inbox.thread.id)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(thread.id == inbox.thread.id ? .isSelected : [])
                            .id(thread.id)
                        }
                    }
                    .padding(7)
                    .background(ScrollProbe(handle: mail.list))
                }
                .onChange(of: inbox.thread.id, initial: true) {
                    proxy.scrollTo(inbox.thread.id)
                }
                .onChange(of: mail.revealList) { proxy.scrollTo(inbox.thread.id) }
            }
        }
    }

    func messages(_ inbox: Inbox) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(inbox.thread.messages) { message in
                    let focused = message.id == inbox.message.id
                    MessageRow(message: message, focused: focused) {
                        mail.selectMessage(message.id)
                    } evidence: {
                        mail.perform(.sender)
                    } toggleRead: {
                        mail.perform(.toggleRead)
                    }
                    .background {
                        if focused { ScrollProbe(handle: mail.reader, messageID: message.id) }
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    func shortcuts(_ inbox: Inbox) -> some View {
        HStack(spacing: 16) {
            hint("K J", inbox.contextAnchorID != nil ? "In thread" : inbox.navigation == .readThrough ? "Messages" : "New mail")
            hint("⇧K ⇧J", "Threads")
            hint("[ ]", "Context")
            hint("Space", "Tag")
            hint("U", "Unread")
            hint("N", "Read")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                    hint("↑↓", "Scroll mail")
                    hint("⇧↑↓", "Scroll list")
                }
                Color.clear.frame(width: 0, height: 1)
            }
            Spacer()
            Button { mail.perform(.commands) } label: { hint("⌘K", "Commands") }
                .buttonStyle(.plain)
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
            Text(guess.app == "Unknown" ? "Unknown" : guess.confidence + " · " + guess.app)
                .font(.headline)
            Text(guess.evidence).textSelection(.enabled)
            Text("This guess belongs to one message. It never changes how mail is displayed or sent.")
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
private struct CommandChooser: View {
    let inbox: Inbox
    @ObservedObject var mail: MailStore
    @State private var query = ""
    @State private var index = 0
    @FocusState private var focused: Bool

    private var choices: [MailAction] {
        MailAction.allCases.filter {
            query.isEmpty || $0.hint.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "magnifyingglass")
                TextField("Find a command", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($focused)
                    .onChange(of: query) { index = 0 }
                    .onKeyPress(.upArrow) {
                        index = max(0, index - 1)
                        return .handled
                    }
                    .onKeyPress(.downArrow) {
                        index = max(0, min(index + 1, choices.count - 1))
                        return .handled
                    }
                    .onSubmit {
                        if choices.indices.contains(index) { choose(choices[index]) }
                    }
                Button("Close") { mail.panel = nil }.keyboardShortcut(.cancelAction)
            }
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 2) {
                        if choices.isEmpty { Text("No matching commands").padding() }
                        ForEach(Array(choices.enumerated()), id: \.element) { i, action in
                            Button { choose(action) } label: {
                                HStack {
                                    Text(action.title)
                                    Spacer()
                                    Text(action.shortcut).foregroundStyle(.secondary)
                                }
                                .padding(9)
                                .contentShape(Rectangle())
                                .background(i == index ? Color.blue.opacity(0.12) : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                            .disabled(!MailStore.enabled(action, in: inbox))
                            .id(i)
                        }
                    }
                }
                .onChange(of: index) { proxy.scrollTo(index) }
                .onChange(of: query) { proxy.scrollTo(0) }
            }
            Text("Page Down reads ahead. At the end, press it again for the next message. Brackets browse context. Esc returns to your place.")
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 535, height: 470)
        .onAppear { focused = true }
    }

    private func choose(_ action: MailAction) {
        mail.choose(action)
    }
}
