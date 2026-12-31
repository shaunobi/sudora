import SwiftUI
import SudoraCore

struct Choice: Identifiable {
    let id: String
    let title: String
    let detail: String
    var enabled = true
    let act: @MainActor () -> Void

    @MainActor static func list<A: KeyedAction>(_ all: A.Type, where fits: (A) -> Bool, act: @escaping @MainActor (A) -> Void) -> [Choice] {
        A.allCases.filter { fits($0) && $0.title != MailAction.commands.title }.map { action in
            Choice(id: action.title, title: action.title, detail: action.shortcut) { act(action) }
        }
    }
}

@MainActor
struct Chooser: View {
    let prompt: String
    let choices: [Choice]
    var typed: ((String) -> Choice?)?
    let close: () -> Void
    @State private var query = ""
    @State private var index = 0
    @FocusState private var focused: Bool

    private var matches: [Choice] {
        (typed?(query)).map { [$0] } ?? choices.filter { query.isEmpty || ($0.title + " " + $0.detail).localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "magnifyingglass")
                TextField(prompt, text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($focused)
                    .onChange(of: query) { index = 0 }
                    .onKeyPress(.upArrow) { index = max(0, index - 1); return .handled }
                    .onKeyPress(.downArrow) { index = max(0, min(index + 1, matches.count - 1)); return .handled }
                    .onSubmit { if matches.indices.contains(index), matches[index].enabled { matches[index].act() } }
                Button("Close", action: close).keyboardShortcut(.cancelAction)
            }
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 2) {
                        if matches.isEmpty { Text("Nothing matches").padding() }
                        ForEach(Array(matches.enumerated()), id: \.element.id) { i, choice in
                            Button(action: choice.act) {
                                HStack {
                                    Text(choice.title).lineLimit(1)
                                    Spacer()
                                    Text(choice.detail).foregroundStyle(.secondary)
                                }
                                .padding(9)
                                .contentShape(Rectangle())
                                .background(i == index ? Color.paleTurquoise.opacity(0.7) : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                            .disabled(!choice.enabled)
                            .id(i)
                        }
                    }
                }
                .onChange(of: index) { proxy.scrollTo(index) }
                .onChange(of: query) { proxy.scrollTo(0) }
            }
        }
        .padding(20)
        .frame(width: 535, height: 470)
        .onAppear { focused = true }
    }
}

@MainActor
struct CommandChooser: View {
    @ObservedObject var mail: MailStore

    var body: some View {
        Chooser(prompt: "Find a command", choices: choices) { mail.panel = nil }
    }

    private var choices: [Choice] {
        let actions: [Choice] = if mail.editor != nil {
            Choice.list(WritingAction.self, where: { mail.writer?.canPerform($0) == true }) { action in mail.choose { mail.perform(action) } }
        } else {
            Choice.list(MailAction.self, where: mail.enabled) { action in mail.choose { mail.perform(action) } }
        }
        return actions + Choice.list(ScreenAction.self, where: { $0 != .mail && mail.events?.can($0) == true }) { action in mail.choose { mail.events?.perform(action) } }
    }
}

@MainActor
struct LaterChooser: View {
    @ObservedObject var mail: MailStore

    var body: some View {
        let choices: [Choice] = Later.suggestions().map { choice($0.name, $0.date) }
        let examples = "Try “fri 2pm”, “3 days” or “jan 5”"
        Chooser(prompt: (mail.waitsForReply ? "If no reply by when? " : "When? ") + examples, choices: choices, typed: typed) { mail.panel = nil }
    }

    private func typed(_ text: String) -> Choice? {
        guard let date = Later.date(from: text) else { return nil }
        return choice(MailDate.later(date), date)
    }

    private func choice(_ name: String, _ date: Date) -> Choice {
        Choice(id: name, title: name, detail: name == MailDate.later(date) ? "" : MailDate.later(date)) { mail.push(until: date) }
    }
}

@MainActor
struct PushedChooser: View {
    @ObservedObject var mail: MailStore

    var body: some View {
        let prompt: String = mail.pushed.isEmpty ? "Nothing is pushed or waiting" : "Bring a pushed thread back, or stop waiting for a reply"
        let choices: [Choice] = mail.pushed.map { thread in
            let date = thread.later.map { MailDate.later($0.date) } ?? ""
            return Choice(id: thread.id, title: thread.subject, detail: thread.waitingUntil == nil ? date : "If no reply, " + date) { mail.bringBack(thread) }
        }
        Chooser(prompt: prompt, choices: choices) { mail.panel = nil }
    }
}

@MainActor
struct FolderChooser: View {
    @ObservedObject var mail: MailStore

    private var inboxes: [Choice] {
        mail.inboxes.filter { ![.all, .unread, .sent].contains($0) }.map { inbox in
            let unread = mail.unread[inbox.id] ?? 0
            return Choice(id: "inbox " + inbox.id, title: inbox.name, detail: unread > 0 ? "\(unread.formatted()) unread" : "") {
                mail.panel = nil
                mail.show(inbox)
            }
        }
    }

    var body: some View {
        Chooser(prompt: "Go to an inbox, folder or unsent draft", choices: inboxes + mail.folders.map { folder in
            Choice(id: "folder \(folder.id)", title: folder.name, detail: "") { mail.go(to: folder) }
        } + mail.drafts.filter { [.writing, .waiting].contains($0.status) }.map { draft in
            Choice(id: draft.id.uuidString, title: draft.subject.isEmpty ? "(No subject)" : draft.subject, detail: draft.status == .waiting ? "Waiting to send" : "Unsent draft") { mail.write(draft) }
        }) { mail.panel = nil }
    }
}

extension MailStore {
    func alert(_ question: Question) -> Alert {
        switch question {
        case .removeAccount:
            Alert(title: Text("Remove the account from this Mac?"),
                  message: Text("This erases the downloaded mail, drafts, signature, unsynced changes and decision history on this Mac. Mail on the server isn’t touched."),
                  primaryButton: .destructive(Text("Remove")) { self.removeAccount() }, secondaryButton: .cancel())
        case .discard(let draft):
            Alert(title: Text("Delete this unsent message?"), message: Text("It can’t be recovered."),
                  primaryButton: .destructive(Text("Delete")) { self.remove(draft) }, secondaryButton: .cancel())
        }
    }
}

private struct QuitWhileOpen: NSViewRepresentable {
    final class Probe: NSView {
        override func viewDidMoveToWindow() { window?.preventsApplicationTerminationWhenModal = false }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {}
}

@MainActor
struct WhatsNewPanel: View {
    let news: [ReleaseNotes]
    @ObservedObject var mail: MailStore

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("What’s new").font(.title2.bold())
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    ForEach(news) { release($0) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 440)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("To see this again, press \(MailAction.commands.key) and choose “\(MailAction.whatsNew.title)”.")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Done", action: done).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 560)
        .background { Button("Done", action: done).keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true) }
        .background(QuitWhileOpen())
    }

    private func release(_ release: ReleaseNotes) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(release.name).font(.callout.weight(.medium)).foregroundStyle(Color.deepTurquoise)
            ForEach(release.notes) { note in
                VStack(alignment: .leading, spacing: 3) {
                    Text(note.title).font(.headline)
                    Text(note.text).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func done() { mail.finishReading(news) }
}

@MainActor
struct ReviewPanel: View {
    let changes: [QueuedChange]
    let sending: [Sending]
    let dates: [CalendarChange]
    @ObservedObject var mail: MailStore

    private var ready: [Sending] { sending.filter(\.review.blocking.isEmpty) }
    private var posts: Int { dates.flatMap(\.posts).count { $0.state != .sent } }

    private var title: String {
        let saves = dates.count { !$0.saved }, count = changes.count + saves
        let sync = "\(count.formatted()) \(saves == count ? "calendar " : "")\(count == 1 ? "change" : "changes")" + (saves == 0 ? " with the mail server" : "")
        let messages = ready.count + posts, send = "\(messages.formatted()) \(messages == 1 ? "message" : "messages")"
        return sending.isEmpty && posts == 0 ? "Sync \(sync)?" : count == 0 ? "Send \(send)?" : "Sync \(sync) and send \(send)?"
    }

    private func message(_ item: Sending) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach([("To", item.draft.to), ("Cc", item.draft.cc), ("Bcc", item.draft.bcc)], id: \.0) { title, field in
                let people = Address.list(field)
                if !people.isEmpty {
                    HStack(alignment: .firstTextBaseline) {
                        Text(title).foregroundStyle(.secondary)
                        Text(people.map(\.full).joined(separator: ", ")).textSelection(.enabled)
                    }
                }
            }
            Text(item.draft.subject.isEmpty ? "(No subject)" : item.draft.subject).fontWeight(.semibold)
            Text(item.draft.body.trimmingCharacters(in: .whitespacesAndNewlines)).lineLimit(8).foregroundStyle(.secondary)
            if let answer = item.draft.answer {
                Label(answer != .decline ? "Adds the meeting to \(mail.calendar?.name ?? "your calendar")."
                      : "If the meeting is on your calendar, it’s marked as declined.", systemImage: "calendar")
            }
            if let wait = item.draft.wait, wait > .now { Label("Comes back if there’s no reply by \(MailDate.later(wait)).", systemImage: "clock") }
            if !item.draft.files.isEmpty { Label(item.draft.files.map(\.name).joined(separator: ", "), systemImage: "paperclip") }
            ForEach(item.review.blocking, id: \.self) { Label("Won’t be sent. " + $0, systemImage: "xmark.octagon.fill").foregroundStyle(Color.rose) }
            ForEach(item.review.warnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color.ink).padding(6).background(Color.amber.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    private func rows(_ included: (QueuedChange) -> Bool) -> [(id: String, name: String, subject: String)] {
        changes.filter(included).map { ($0.id, $0.name, $0.subject) }
    }

    private func section(_ title: String, _ items: [(id: String, name: String, subject: String)], _ color: Color, _ symbol: String) -> some View {
        Group {
            if !items.isEmpty {
                Label("\(title) (\(items.count.formatted()))", systemImage: symbol)
                    .font(.headline).foregroundStyle(color).padding(.top, 10)
                ForEach(items, id: \.id) { change in
                    HStack(spacing: 10) {
                        Text(change.name).fontWeight(.medium).frame(width: 150, alignment: .leading)
                        Text(change.subject.isEmpty ? "(No subject)" : change.subject)
                    }
                    .lineLimit(1)
                    .padding(.vertical, 2)
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title2.bold())
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if !sending.isEmpty {
                        Label("Send (\(sending.count.formatted()))", systemImage: "paperplane.fill")
                            .font(.headline).foregroundStyle(Color.deepTurquoise).padding(.top, 10)
                        ForEach(sending) { message($0) }
                    }
                    if !dates.isEmpty {
                        Label("Calendar (\(dates.count.formatted()))", systemImage: "calendar").font(.headline).foregroundStyle(Color.deepTurquoise).padding(.top, 10)
                        ForEach(dates) { CalendarChangeRow(change: $0, calendars: mail.events?.calendars ?? []) }
                    }
                    section("Move to Trash", rows({ $0.move == .delete }), .rose, "trash.fill")
                    section("Archive", rows({ $0.move == .archive }), .violet, "archivebox.fill")
                    section("Move to Junk as spam", rows({ $0.move == .spam }), .ink, "xmark.bin.fill")
                    section("Move to the inbox as not spam", rows({ $0.move == .inbox }), .deepTurquoise, "tray.fill")
                    section("Mark read", rows({ $0.move == nil && $0.unread == false }), .deepTurquoise, "envelope.open.fill")
                    section("Mark unread", rows({ $0.move == nil && $0.unread == true }), .deepTurquoise, "envelope.badge.fill")
                    section("Pushed to later, on this Mac only", mail.pushing.values.map { ($0.id, $0.messages[0].name, $0.subject) }, .ink, "clock.fill")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let problem = mail.applyProblem { Label(problem, systemImage: "info.circle").foregroundStyle(.secondary) }
            HStack {
                Spacer()
                Button("Not yet") { (mail.quitting, mail.panel) = (false, nil) }.keyboardShortcut(.cancelAction)
                Button(sending.isEmpty && posts == 0 ? "Sync" : changes.isEmpty && dates.allSatisfy(\.saved) ? "Send" : "Sync and send") {
                    mail.sync(changes, sending, dates)
                    mail.quitWhenSynced()
                }
                    .keyboardShortcut(.defaultAction)
                    .disabled(mail.applyProblem != nil || changes.isEmpty && ready.isEmpty && dates.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 600, height: 480)
    }
}

@MainActor
struct CalendarPanel: View {
    @ObservedObject var mail: MailStore
    @State private var address = ""
    @State private var user = ""
    @State private var password = ""
    @State private var found: [CalendarServer.Found] = []
    @State private var chosen: CalendarServer.Found?
    @State private var working = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Connect a calendar").font(.title2.bold())
            Text(mail.calendar.map { "Accepted meetings go on “\($0.name)”. Sign in again to change it." }
                 ?? "Meetings you accept are added here. Works with ownCloud, Nextcloud and other CalDAV servers.")
                .foregroundStyle(.secondary)
            Form {
                TextField("Server address", text: $address, prompt: Text("cloud.example.com"))
                TextField("User name", text: $user)
                SecureField("Password", text: $password)
                if !found.isEmpty {
                    Picker("Calendar", selection: $chosen) {
                        ForEach(found) { Text($0.name).tag(Optional($0)) }
                    }
                }
            }
            .disabled(working)
            if let problem { Text(problem).foregroundStyle(Color.rose) }
            HStack {
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { mail.panel = nil }.keyboardShortcut(.cancelAction)
                Button(found.isEmpty ? "Find calendars" : "Connect", action: next)
                    .keyboardShortcut(.defaultAction)
                    .disabled(working || address.isEmpty || user.isEmpty || password.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 480)
        .onChange(of: address + user + password) { found = [] }
    }

    private func next() {
        working = true
        problem = nil
        Task {
            do {
                if let chosen, !found.isEmpty {
                    try await mail.connect(chosen, user: user, password: password)
                } else {
                    found = try await CalendarServer(user: user, password: password).calendars(at: address)
                    chosen = found.first { $0.name.lowercased() == "personal" } ?? found.first
                    if found.isEmpty { problem = "No calendars you can add to were found." }
                }
            } catch { problem = error.localizedDescription }
            working = false
        }
    }
}
