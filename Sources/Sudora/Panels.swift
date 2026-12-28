import SwiftUI
import SudoraCore

struct Choice: Identifiable {
    let id: String
    let title: String
    let detail: String
    var enabled = true
    let act: @MainActor () -> Void
}

@MainActor
struct Chooser: View {
    let prompt: String
    let choices: [Choice]
    let close: () -> Void
    @State private var query = ""
    @State private var index = 0
    @FocusState private var focused: Bool

    private var matches: [Choice] {
        choices.filter { query.isEmpty || ($0.title + " " + $0.detail).localizedCaseInsensitiveContains(query) }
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
        Chooser(prompt: "Find a command", choices: MailAction.allCases.map { action in
            Choice(id: action.title, title: action == .unreadOnly ? mail.title(of: action) : action.title, detail: action.shortcut, enabled: mail.enabled(action)) { mail.choose(action) }
        }) { mail.panel = nil }
    }
}

@MainActor
struct FolderChooser: View {
    @ObservedObject var mail: MailStore

    var body: some View {
        Chooser(prompt: "Go to a folder or unsent draft", choices: mail.folders.map { folder in
            Choice(id: "folder \(folder.id)", title: folder.name, detail: "") { mail.go(to: folder) }
        } + mail.drafts.map { draft in
            Choice(id: draft.id.uuidString, title: draft.subject.isEmpty ? "(No subject)" : draft.subject, detail: "Unsent draft") { mail.write(draft) }
        }) { mail.panel = nil }
    }
}

@MainActor
struct ReviewPanel: View {
    let changes: [QueuedChange]
    @ObservedObject var mail: MailStore

    private func section(_ title: String, _ items: [QueuedChange], _ color: Color, _ symbol: String) -> some View {
        Group {
            if !items.isEmpty {
                Label("\(title) (\(items.count.formatted()))", systemImage: symbol)
                    .font(.headline).foregroundStyle(color).padding(.top, 10)
                ForEach(items) { change in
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
            Text("Save \(changes.count.formatted()) \(changes.count == 1 ? "change" : "changes") to the mail server?").font(.title2.bold())
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    section("Move to Trash", changes.filter { $0.move == .delete }, .rose, "trash.fill")
                    section("Archive", changes.filter { $0.move == .archive }, .violet, "archivebox.fill")
                    section("Mark read", changes.filter { $0.move == nil && $0.unread == false }, .deepTurquoise, "envelope.open.fill")
                    section("Mark unread", changes.filter { $0.move == nil && $0.unread == true }, .deepTurquoise, "envelope.badge.fill")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let problem = mail.applyProblem { Label(problem, systemImage: "info.circle").foregroundStyle(.secondary) }
            HStack {
                Spacer()
                Button("Not yet") { mail.panel = nil }.keyboardShortcut(.cancelAction)
                Button("Save changes") { mail.apply(changes) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(mail.applyProblem != nil || changes.isEmpty)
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
