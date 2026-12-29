import SwiftUI
import SudoraCore
import UniformTypeIdentifiers

@MainActor
struct ComposePane: View {
    @State var draft: Draft
    let mail: MailStore
    @State private var problems: [String] = []
    @State private var choosing = false
    @State private var suggestions: [Address] = []
    @State private var choice = 0
    @State private var caret: TextSelection?
    @FocusState private var focus: Field?

    enum Field { case to, cc, bcc, subject, body }

    var body: some View {
        editor
            .onAppear {
                caret = TextSelection(insertionPoint: Outgoing.endOfWriting(in: draft.body))
                focus = draft.to.isEmpty ? .to : .body
            }
            .onChange(of: draft) { mail.typed(draft) }
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
                if case .success(let files) = result { add(files) }
            }
    }

    private func add(_ files: [URL]) {
        for file in files {
            let scoped = file.startAccessingSecurityScopedResource()
            mail.attach([file], to: &draft)
            if scoped { file.stopAccessingSecurityScopedResource() }
        }
    }

    private var editor: some View {
        VStack(spacing: 0) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 9) {
                people("To", $draft.to, .to)
                people("Cc", $draft.cc, .cc)
                people("Bcc", $draft.bcc, .bcc)
                GridRow {
                    Text("Subject").foregroundStyle(.secondary)
                    TextField("Subject", text: $draft.subject, prompt: Text("")).labelsHidden().focused($focus, equals: .subject)
                }
            }
            .textFieldStyle(.plain)
            .padding(16)
            Divider()
            TextEditor(text: $draft.body, selection: $caret)
                .font(.system(size: 16)).lineSpacing(3)
                .scrollContentBackground(.hidden)
                .focused($focus, equals: .body)
                .padding(12)
                .accessibilityLabel("Message")
            if !draft.files.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(draft.files) { file in
                            HStack(spacing: 6) {
                                Label(file.name, systemImage: "paperclip")
                                Button { draft.files.removeAll { $0.id == file.id } } label: { Image(systemName: "xmark.circle.fill") }
                                    .buttonStyle(.plain).accessibilityLabel("Remove \(file.name)")
                            }
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Color.paleTurquoise.opacity(0.6), in: Capsule())
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                }
            }
            ForEach(problems, id: \.self) { problem in
                Label(problem, systemImage: "xmark.octagon.fill").foregroundStyle(Color.rose)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 4)
            }
            Divider()
            HStack(spacing: 12) {
                Button { choosing = true } label: { Label("Attach…", systemImage: "paperclip") }
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                Button("Delete") { mail.question = .discard(draft) }
                Spacer()
                Button("Close", action: escape).keyboardShortcut(.cancelAction)
                Button("Queue to send (⌘↩)", action: queue)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .help("The message waits here until you press $ to send it.")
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
                        Task {
                            let found = word.count < 2 || word.contains("<") ? [] : await mail.people(word)
                            guard word == last(text.wrappedValue) else { return }
                            (suggestions, choice) = (found, 0)
                        }
                    }
                    .onKeyPress(keys: [.tab, .return, .upArrow, .downArrow], phases: [.down, .repeat]) { press in
                        guard focus == field, suggestions.indices.contains(choice), press.modifiers.isDisjoint(with: [.command, .shift, .option]) else { return .ignored }
                        switch press.key {
                        case .upArrow: choice = max(0, choice - 1)
                        case .downArrow: choice = min(suggestions.count - 1, choice + 1)
                        default: accept(suggestions[choice], text)
                        }
                        return .handled
                    }
                if focus == field {
                    ForEach(Array(suggestions.enumerated()), id: \.element) { i, person in
                        Button { accept(person, text) } label: {
                            HStack { Text(person.full); if i == choice { Text("↩").font(.caption).foregroundStyle(.secondary) } }
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(i == choice ? Color.paleTurquoise.opacity(0.6) : .clear, in: RoundedRectangle(cornerRadius: 5))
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

    private func escape() {
        if suggestions.isEmpty { mail.closeEditor() } else { suggestions = [] }
    }

    private func queue() {
        Task { problems = await mail.queue(draft) }
    }
}
