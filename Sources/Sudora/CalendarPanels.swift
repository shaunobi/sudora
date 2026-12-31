import AuthenticationServices
import SudoraCore
import SwiftUI

@MainActor
struct CalendarSheet: View {
    let panel: CalendarStore.Panel
    @ObservedObject var calendar: CalendarStore

    private func close() { calendar.panel = nil }

    var body: some View {
        switch panel {
        case .commands:
            Chooser(prompt: "Find a command", choices: commands, close: close)
        case .connect: ConnectCalendar(calendar: calendar)
        case .calendars:
            Chooser(prompt: "Show or hide a calendar", choices: calendar.calendars.map { info in
                Choice(id: info.url.absoluteString, title: info.name, detail: info.visible ? "Shown" : "Hidden") { calendar.toggle(info) }
            }, close: close)
        case .goTo: DateChooser(calendar: calendar)
        case .scope(let question): scope(question)
        case .cleanUp(let count, let unclear): cleaned(count, unclear)
        case .review(let changes): CalendarReview(changes: changes, calendar: calendar)
        }
    }

    private var commands: [Choice] {
        let mail = Choice.list(ScreenAction.self, where: { $0 != .calendar && calendar.can($0) }) { action in calendar.choose { calendar.perform(action) } }
        if calendar.editing != nil {
            return Choice.list(EventAction.self, where: { calendar.editor?.can($0) == true }) { action in calendar.choose { calendar.editor?.perform(action) } } + mail
        }
        var choices = Choice.list(CalendarAction.self, where: calendar.canPerform) { action in calendar.choose { calendar.perform(action) } } + mail
        choices.append(Choice(id: "connect", title: "Connect a calendar account…", detail: "") { calendar.choose { calendar.panel = .connect } })
        for other in calendar.others {
            choices.append(Choice(id: other.id, title: "Disconnect \(other.user)", detail: "") { calendar.choose { calendar.disconnect(other) } })
        }
        choices.append(Choice(id: "whatsNew", title: MailAction.whatsNew.title, detail: "") { calendar.choose { calendar.mail.panel = .whatsNew(ReleaseNotes.all) } })
        return choices
    }

    private func scope(_ question: CalendarStore.Question) -> some View {
        let options: [(String, Meeting.Scope)] = [("This event", .one)] + (question.following ? [("This and following events", .following)] : []) + [("All events", .all)]
        return VStack(alignment: .leading, spacing: 16) {
            Text(question.title).font(.title3.bold()).lineLimit(2)
            Text("This event repeats. Which events do you mean?").foregroundStyle(.secondary)
            VStack(spacing: 8) {
                ForEach(Array(options.enumerated()), id: \.offset) { i, option in
                    Button { calendar.choose { question.act(option.1) } } label: { Text("\(i + 1)  \(option.0)").frame(maxWidth: .infinity) }
                        .controlSize(.large)
                        .keyboardShortcut(KeyEquivalent(Character(String(i + 1))), modifiers: [])
                }
            }
            HStack {
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
            }
        }
        .padding(24).frame(width: 360)
    }

    private func cleaned(_ count: Int, _ unclear: Int) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(count == 0 ? unclear == 0 ? "No duplicate copies" : "No copies to remove" : "\(count.formatted()) extra \(count == 1 ? "copy" : "copies") found").font(.title3.bold())
            if count > 0 || unclear == 0 { Text(count == 0 ? "Every event is stored once in your calendars."
                 : "Your calendar holds the same events more than once. Sudora keeps the newest copy of each and deletes the rest when you sync with \(CalendarAction.sync.key). Nobody is notified. Undo takes this back.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            if unclear > 0 {
                Label("\(unclear.formatted()) \(unclear == 1 ? "event was" : "events were") left alone because \(unclear == 1 ? "its" : "their") copies have different dates or answers. If an event shows a warning, open it, check the date, then choose “Ignore the other copies”.",
                      systemImage: "exclamationmark.triangle.fill")
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack { Spacer(); Button("Done", action: close).keyboardShortcut(.defaultAction) }
        }
        .padding(24).frame(width: 420)
        .background { Button("Close", action: close).keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true) }
    }
}

@MainActor
private struct DateChooser: View {
    @ObservedObject var calendar: CalendarStore
    @State private var date = Date.now

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Go to date").font(.title3.bold())
            DatePicker("Date", selection: $date, displayedComponents: [.date]).labelsHidden().datePickerStyle(.field)
            HStack {
                Spacer()
                Button("Cancel") { calendar.panel = nil }.keyboardShortcut(.cancelAction)
                Button("Go") { calendar.choose { calendar.go(to: date) } }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 300)
        .onAppear { date = calendar.date }
    }
}

@MainActor
struct CalendarReview: View {
    let changes: [CalendarChange]
    @ObservedObject var calendar: CalendarStore

    private var posts: [CalendarChange.Post] { changes.flatMap(\.posts).filter { $0.state != .sent } }
    private var saves: Int { changes.count { !$0.saved } }
    private var problem: String? { !posts.isEmpty && calendar.mail.phase != .ready ? "Sign in to your mail account first, so guests can be told." : nil }

    private var title: String {
        let sync = "\(saves.formatted()) calendar \(saves == 1 ? "change" : "changes")"
        let send = "\(posts.count.formatted()) \(posts.count == 1 ? "message" : "messages")"
        return posts.isEmpty ? "Sync \(sync)?" : saves == 0 ? "Send \(send)?" : "Sync \(sync) and send \(send)?"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title2.bold())
            ScrollView { LazyVStack(spacing: 8) { ForEach(changes) { CalendarChangeRow(change: $0, calendars: calendar.calendars) } } }
            if let problem { Label(problem, systemImage: "info.circle").foregroundStyle(.secondary) }
            HStack {
                Spacer()
                Button("Not yet") { (calendar.mail.quitting, calendar.panel) = (false, nil) }.keyboardShortcut(.cancelAction)
                Button(posts.isEmpty ? "Sync" : saves == 0 ? "Send" : "Sync and send") {
                    calendar.sync(changes)
                    calendar.mail.quitWhenSynced()
                }
                    .keyboardShortcut(.defaultAction).disabled(problem != nil)
            }
        }
        .padding(24)
        .frame(width: 600, height: 480)
    }
}

@MainActor
struct CalendarChangeRow: View {
    let change: CalendarChange
    let calendars: [CalendarInfo]

    private var answers: [Guest] {
        let before = change.before?.guests ?? []
        return (change.after?.guests ?? []).filter { guest in before.contains { $0.id == guest.id && $0.status != guest.status } }
    }

    private var word: (String, String, Color) {
        if change.deletes { return ("Delete", "trash.fill", .rose) }
        if change.isNew { return ("Add", "plus.circle.fill", .deepTurquoise) }
        return ("Change", "pencil.circle.fill", .violet)
    }

    var body: some View {
        let (verb, symbol, color) = word, event = change.after ?? change.before
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label(verb, systemImage: symbol).font(.headline).foregroundStyle(color)
                Spacer()
                Text(calendars.first { $0.url == change.calendar }?.name ?? "").foregroundStyle(.secondary)
            }
            if let event {
                Text(event.title.isEmpty ? "(No title)" : event.title).fontWeight(.semibold)
                Text(EventWords.when(event).replacingOccurrences(of: "\n", with: ", ") + (event.rule.map { " · " + $0.summary(from: event.start) } ?? "")).foregroundStyle(.secondary)
                if let before = change.before, change.after != nil, before.start != event.start || before.end != event.end {
                    Text("Was " + EventWords.when(before).replacingOccurrences(of: "\n", with: ", ")).foregroundStyle(.secondary)
                }
            }
            ForEach(answers) { Label($0.address.label + ": " + $0.status.word.lowercased(), systemImage: $0.status.symbol) }
            if change.saved { Label("Already synced. Only the messages are left.", systemImage: "checkmark") }
            if change.extraCopies > 0 {
                Label("Also deletes \(change.extraCopies) duplicate \(change.extraCopies == 1 ? "copy" : "copies")", systemImage: "square.on.square.dashed")
            }
            ForEach(change.posts.filter { $0.state != .sent }) { post in
                VStack(alignment: .leading, spacing: 3) {
                    Label(post.mail.subject, systemImage: "paperplane.fill").foregroundStyle(Color.deepTurquoise)
                    Text("To " + post.mail.recipients.map(\.full).joined(separator: ", ")).textSelection(.enabled)
                }
                .padding(.top, 3)
            }
            if let told = change.googleTells, !told.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Label("Google emails these people about it", systemImage: "paperplane.fill").foregroundStyle(Color.deepTurquoise)
                    Text("To " + told.map(\.full).joined(separator: ", ")).textSelection(.enabled)
                }
                .padding(.top, 3)
            }
            if let warning = change.warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color.ink).padding(6).background(Color.amber.opacity(0.45), in: .rect(cornerRadius: 8))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: .rect(cornerRadius: 10))
    }
}

@MainActor
struct ConnectCalendar: View {
    @ObservedObject var calendar: CalendarStore
    @State private var address = ""
    @State private var user = ""
    @State private var password = ""
    @State private var found: [CalendarServer.Found] = []
    @State private var chosen: CalendarServer.Found?
    @State private var working = false
    @State private var problem: String?
    @State private var task: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Connect a calendar account").font(.title2.bold())
            Button { run { try await calendar.connectGoogle() } } label: { Text("Sign in with Google").frame(maxWidth: .infinity) }.controlSize(.large).disabled(working)
            if working, found.isEmpty, address.isEmpty { Text("Finish signing in on Google’s page.").foregroundStyle(.secondary) }
            Text("Google hasn’t reviewed Sudora yet, so it may show a warning first. Choose Advanced, then continue to Sudora. [Privacy policy](https://sudora.app/privacy)")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("Or connect ownCloud, Nextcloud or another CalDAV server:")
            Form {
                TextField("Server address", text: $address, prompt: Text("cloud.example.com"))
                TextField("User name", text: $user)
                SecureField("Password", text: $password)
                if !found.isEmpty {
                    Picker("New events go on", selection: $chosen) { ForEach(found) { Text($0.name).tag(Optional($0)) } }
                }
            }
            .disabled(working)
            if let problem { Text(problem).foregroundStyle(Color.rose) }
            HStack {
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { if working { task?.cancel(); calendar.cancelSignIn() }; calendar.panel = nil }.keyboardShortcut(.cancelAction)
                Button(found.isEmpty ? "Find calendars" : "Connect", action: next).keyboardShortcut(.defaultAction)
                    .disabled(working || address.isEmpty || user.isEmpty || password.isEmpty)
            }
        }
        .padding(24).frame(width: 480)
        .onChange(of: address + user + password) { found = [] }
    }

    private func next() {
        run {
            if let chosen, !found.isEmpty { try await calendar.connect(chosen, user: user, password: password); return }
            found = try await CalendarServer(user: user, password: password).calendars(at: address)
            chosen = found.first { $0.name.lowercased() == "personal" } ?? found.first
            if found.isEmpty { problem = "No calendars you can add to were found." }
        }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        (working, problem) = (true, nil)
        task = Task {
            do { try await work() } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
                problem = "Google sign-in was closed. If Google blocked access, Sudora may have reached the 100 people Google allows before its review."
            } catch { problem = error.localizedDescription }
            working = false
        }
    }
}
