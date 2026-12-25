import SwiftUI
import SudoraCore
import UniformTypeIdentifiers

@MainActor
struct ComposeWindow: View {
    let id: UUID
    @ObservedObject var mail: MailStore
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Draft?
    @State private var review: Outgoing.Review?
    @State private var checking = false
    @State private var sending = false
    @State private var problem: String?
    @State private var choosing = false
    @State private var saving: Task<Void, Never>?
    @State private var suggestions: [Address] = []
    @State private var confirmDiscard = false
    @FocusState private var focus: Field?

    enum Field { case to, cc, bcc, subject, body }

    var body: some View {
        Group {
            if let binding = Binding($draft) { editor(binding) } else { Text("This draft is no longer here.").padding(40) }
        }
        .frame(minWidth: 620, minHeight: 460)
        .tint(.deepTurquoise)
        .preferredColorScheme(.light)
        .navigationTitle(draft.map { $0.subject.isEmpty ? "New message" : $0.subject } ?? "New message")
        .onAppear {
            draft = mail.drafts.first { $0.id == id }
            focus = draft?.to.isEmpty == false ? .body : .to
        }
        .onDisappear {
            saving?.cancel()
            guard let draft, mail.drafts.contains(where: { $0.id == id }) else { return }
            if draft.isBlank { mail.discard(id) } else { mail.keep(draft) }
        }
        .onChange(of: draft) {
            saving?.cancel()
            saving = Task {
                try? await Task.sleep(for: .milliseconds(600))
                if !Task.isCancelled, let draft { mail.keep(draft) }
            }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            if case .success(let files) = result { add(files) }
        }
        .sheet(isPresented: Binding(get: { review != nil }, set: { if !$0 { review = nil } })) {
            if let review, let draft { final(review, draft) }
        }
        .confirmationDialog("Discard this draft?", isPresented: $confirmDiscard) {
            Button("Discard draft", role: .destructive) { mail.discard(id); dismiss() }
        }
    }

    private func add(_ files: [URL]) {
        guard var value = draft else { return }
        for file in files {
            let scoped = file.startAccessingSecurityScopedResource()
            mail.attach([file], to: &value)
            if scoped { file.stopAccessingSecurityScopedResource() }
        }
        draft = value
    }

    private func editor(_ draft: Binding<Draft>) -> some View {
        VStack(spacing: 0) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 9) {
                people("To", draft.to, .to)
                people("Cc", draft.cc, .cc)
                people("Bcc", draft.bcc, .bcc)
                GridRow {
                    Text("Subject").foregroundStyle(.secondary)
                    TextField("Subject", text: draft.subject, prompt: Text("")).labelsHidden().focused($focus, equals: .subject)
                }
            }
            .textFieldStyle(.plain)
            .padding(16)
            Divider()
            TextEditor(text: draft.body)
                .font(.system(size: 16)).lineSpacing(3)
                .scrollContentBackground(.hidden)
                .focused($focus, equals: .body)
                .padding(12)
                .accessibilityLabel("Message")
            if !draft.wrappedValue.files.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(draft.wrappedValue.files) { file in
                            HStack(spacing: 6) {
                                Label(file.name, systemImage: "paperclip")
                                Button { draft.wrappedValue.files.removeAll { $0.id == file.id } } label: { Image(systemName: "xmark.circle.fill") }
                                    .buttonStyle(.plain).accessibilityLabel("Remove \(file.name)")
                            }
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Color.paleTurquoise.opacity(0.6), in: Capsule())
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                }
            }
            Divider()
            HStack(spacing: 12) {
                Button { choosing = true } label: { Label("Attach…", systemImage: "paperclip") }
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                Button("Discard…") { confirmDiscard = true }
                Spacer()
                if checking { ProgressView().controlSize(.small) }
                Button("Review and send (⌘↩)", action: check)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(checking || sending)
            }
            .padding(14)
        }
        .background(.white)
        .dropDestination(for: URL.self) { files, _ in add(files); return true }
    }

    @ViewBuilder private func people(_ title: String, _ text: Binding<String>, _ field: Field) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                TextField(title, text: text, prompt: Text("")).labelsHidden().focused($focus, equals: field)
                    .onChange(of: text.wrappedValue) {
                        guard focus == field else { return }
                        let word = last(text.wrappedValue)
                        Task { suggestions = word.count < 2 || word.contains("<") ? [] : await mail.people(word) }
                    }
                    .onKeyPress(.tab) {
                        guard focus == field, let first = suggestions.first else { return .ignored }
                        accept(first, text)
                        return .handled
                    }
                if focus == field {
                    ForEach(Array(suggestions.enumerated()), id: \.element) { i, person in
                        Button { accept(person, text) } label: {
                            HStack { Text(person.full); if i == 0 { Text("Tab").font(.caption).foregroundStyle(.secondary) } }
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(i == 0 ? Color.paleTurquoise.opacity(0.6) : .clear, in: RoundedRectangle(cornerRadius: 5))
                    }
                }
            }
        }
        .onChange(of: focus) { suggestions = [] }
    }

    private func last(_ text: String) -> String {
        (text.split(separator: ",", omittingEmptySubsequences: false).last ?? "").trimmingCharacters(in: .whitespaces)
    }

    private func accept(_ person: Address, _ text: Binding<String>) {
        let kept = text.wrappedValue.split(separator: ",", omittingEmptySubsequences: false).dropLast()
            .map { $0.trimmingCharacters(in: .whitespaces) }
        text.wrappedValue = (kept + [Outgoing.join([person])]).joined(separator: ", ") + ", "
        suggestions = []
    }

    private func check() {
        guard let draft else { return }
        checking = true
        problem = nil
        mail.keep(draft)
        Task {
            review = await mail.check(draft)
            checking = false
        }
    }

    private func final(_ review: Outgoing.Review, _ draft: Draft) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Send this message?").font(.title2.bold())
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                line("From", mail.settings?.email ?? "")
                ForEach([("To", draft.to), ("Cc", draft.cc), ("Bcc", draft.bcc)], id: \.0) { title, field in
                    if !Address.list(field).isEmpty { line(title, Address.list(field).map(\.full).joined(separator: "\n")) }
                }
                line("Subject", draft.subject.isEmpty ? "(No subject)" : draft.subject)
                if !draft.files.isEmpty { line("Attached", draft.files.map(\.name).joined(separator: "\n")) }
            }
            ScrollView { Text(draft.body).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
                .padding(10).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            ForEach(review.blocking, id: \.self) { Label($0, systemImage: "xmark.octagon.fill").foregroundStyle(Color.rose) }
            ForEach(review.warnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color.ink).padding(8).background(Color.amber.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
            }
            if let text = problem ?? mail.sendProblem { Text(text).foregroundStyle(Color.rose).textSelection(.enabled) }
            HStack {
                if sending { ProgressView().controlSize(.small); Text("Sending…") }
                Spacer()
                Button("Keep editing") { self.review = nil }.keyboardShortcut(.cancelAction).disabled(sending)
                Button("Send") { send(draft) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(sending || !review.blocking.isEmpty || mail.sendProblem != nil)
            }
        }
        .padding(24)
        .frame(width: 560, height: 520)
        .tint(.deepTurquoise)
        .interactiveDismissDisabled(sending)
    }

    private func line(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled)
        }
    }

    private func send(_ draft: Draft) {
        sending = true
        problem = nil
        Task {
            do {
                try await mail.send(draft)
                review = nil
                dismiss()
            } catch { problem = error.localizedDescription }
            sending = false
        }
    }
}
