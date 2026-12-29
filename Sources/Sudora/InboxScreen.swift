import SwiftUI
import SudoraCore

@MainActor
struct MailActionItems: View {
    @ObservedObject var mail: MailStore

    var body: some View {
        ForEach(MailAction.Group.allCases, id: \.self) { group in
            Menu(group.rawValue) {
                ForEach(MailAction.allCases.filter { $0.group == group }, id: \.self) { action in
                    Button(mail.title(of: action)) { mail.perform(action) }
                        .disabled(!mail.canPerform(action))
                }
            }
        }
    }
}

@MainActor
struct InboxScreen: View {
    @ObservedObject var mail: MailStore
    @Environment(\.openWindow) private var openWindow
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
                case .review(let changes): ReviewPanel(changes: changes, mail: mail)
                case .calendar: CalendarPanel(mail: mail)
                case .evidence: if let guess = mail.inbox?.message.guess { evidence(guess) }
                }
            }
            .tint(.deepTurquoise)
        }
        .alert(item: $mail.question) { question in
            switch question {
            case .removeAccount:
                Alert(title: Text("Remove the account from this Mac?"),
                      message: Text("This erases the downloaded mail, drafts, tags, unsaved changes and decision history on this Mac. Mail on the server isn’t touched."),
                      primaryButton: .destructive(Text("Remove")) { mail.removeAccount() }, secondaryButton: .cancel())
            case .answer(let invitation, let answer):
                Alert(title: Text(answer == .accept ? "Accept “\(invitation.title)”?" : "Decline “\(invitation.title)”?"),
                      message: Text("Sudora will email your reply to \(invitation.organizer?.full ?? "the organizer")"
                                    + (answer == .accept ? " and add the meeting to \(mail.calendar?.name ?? "your calendar")." : ".")),
                      primaryButton: .default(Text(answer == .accept ? "Accept" : "Decline")) { mail.confirm(invitation, answer) },
                      secondaryButton: .cancel())
            }
        }
        .onOpenURL { mail.write(to: $0) }
        .onChange(of: mail.composing) {
            if let id = mail.composing { openWindow(id: "compose", value: id) }
            mail.composing = nil
        }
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
                .help("Triage goes through new mail from oldest to newest. Read through visits every message.")
            }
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
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    if mail.searching {
                        TextField("Search all mail", text: $mail.query)
                            .textFieldStyle(.plain).font(.title2.bold())
                            .focused($searchFocused)
                            .onAppear { searchFocused = true }
                            .onSubmit { searchFocused = false }
                            .onExitCommand { mail.endSearch() }
                    } else {
                        Button { mail.perform(.folders) } label: {
                            HStack(spacing: 6) {
                                Text(mail.title).font(.title2.bold()).lineLimit(1)
                                if mail.phase == .ready { Image(systemName: "chevron.down").font(.caption.bold()) }
                            }
                        }
                        .buttonStyle(.plain)
                        .help(MailAction.folders.hint)
                    }
                    HStack(spacing: 5) {
                        if let inbox {
                            UnreadDot()
                            if mail.unreadOnly == nil || mail.searching { Text("\(inbox.unreadCount.formatted()) unread") }
                            if inbox.taggedCount > 0, mail.unreadOnly == nil { Text("·"); Text("\(inbox.taggedCount.formatted()) tagged") }
                        } else {
                            Text(mail.searching && mail.query.isEmpty ? "Type to search. Return moves to the results."
                                 : mail.unreadOnly != nil && !mail.searching ? "Nothing unread" : "No messages")
                        }
                        if mail.unreadOnly != nil, !mail.searching {
                            Button { mail.perform(.unreadOnly) } label: {
                                HStack(spacing: 4) {
                                    Text((mail.inbox.map { $0.unreadCount.formatted() + " unread" } ?? "Unread") + " only").fontWeight(.medium).lineLimit(1)
                                    Image(systemName: "xmark").font(.caption2.bold())
                                }
                                .foregroundStyle(Color.deepTurquoise)
                                .padding(.horizontal, 8).padding(.vertical, 2)
                                .background(Color.paleTurquoise, in: .capsule)
                            }
                            .buttonStyle(.plain)
                            .help(mail.title(of: .unreadOnly))
                            .accessibilityLabel(mail.title(of: .unreadOnly))
                        }
                    }
                    .foregroundStyle(.secondary)
                }
                Spacer()
                if let inbox, inbox.unreadCount > 0, !mail.searching {
                    Button { mail.perform(.startTriage) } label: {
                        HStack(spacing: 5) {
                            Text("Oldest").fontWeight(.semibold)
                            Image(systemName: "arrow.up.right")
                        }
                        .padding(.vertical, 4)
                    }
                    .help("Go to the oldest unread message")
                    .accessibilityLabel("Go to the oldest of \(inbox.unreadCount) unread messages")
                }
                if mail.searching { Button("Done") { mail.endSearch() } }
            }
            .padding(.horizontal, 17).frame(height: 86)
            Divider()
            if let inbox { rows(inbox) } else { Spacer() }
        }
    }

    private func rows(_ inbox: Inbox) -> some View {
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
            .onChange(of: inbox.thread.id, initial: true) { proxy.scrollTo(inbox.thread.id) }
            .onChange(of: mail.revealList) { proxy.scrollTo(inbox.thread.id) }
        }
    }

    func messages(_ inbox: Inbox) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(inbox.thread.messages) { message in
                    let focused = message.id == inbox.message.id
                    MessageRow(message: message, focused: focused, mail: mail)
                        .background {
                            if focused { ScrollProbe(handle: mail.reader, messageID: message.id) }
                        }
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    func shortcuts(_ inbox: Inbox?) -> some View {
        HStack(spacing: 16) {
            hint("K J", inbox?.contextAnchorID != nil ? "In thread" : "Messages")
            hint("U", "Unread")
            hint("E", "Archive")
            hint("D", "Delete")
            hint("R", "Reply")
            hint("$", "Save changes")
            hint("/", "Search")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                    hint("G", "Folders")
                    hint("[ ]", "In thread")
                    hint("↑↓", "Scroll")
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
