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
    @State private var height: CGFloat = 0
    @StateObject private var writing = WritingController()
    @FocusState private var focus: Field?

    enum Field { case to, cc, bcc, subject, link }

    var body: some View {
        editor
            .onAppear {
                writing.save = { mail.savePicture($0, in: draft.id) }
                writing.addToQuote = { draft.quote?.pictures.append($0) }
                writing.attach = add
            }
            .task {
                guard draft.to.isEmpty else { return }
                for delay in [0, 50, 200] {
                    try? await Task.sleep(for: .milliseconds(delay))
                    if Task.isCancelled || focus != nil && delay > 0 { return }
                    focus = .to
                }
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
            GeometryReader { area in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        WritingEditor(draft: $draft, controller: writing, focused: !draft.to.isEmpty) { height = $0 }
                            .frame(height: max(height, draft.quote == nil ? area.size.height - 32 : 88))
                        if let quote = draft.quote {
                            HStack(alignment: .firstTextBaseline) {
                                Text(quote.intro).foregroundStyle(.secondary).textSelection(.enabled)
                                Spacer(minLength: 12)
                                Button("Leave out") { draft.quote = nil; writing.focus() }.buttonStyle(.link)
                                    .help("Send without the original message")
                            }
                            QuotedMail(quote: quote, images: mail.imagesAllowed.contains(draft.replyingTo ?? ""),
                                       inline: mail.inline[draft.key(own: mail.own.email)] ?? [:], controller: writing) { draft.quote?.edit($0) }
                                .equatable()
                        }
                    }
                    .padding(16)
                }
            }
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
            if writing.link != nil { linkField }
            Divider()
            HStack(spacing: 12) {
                Button { choosing = true } label: { Label("Attach…", systemImage: "paperclip") }
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                Button("Delete") { mail.question = .discard(draft) }
                Divider().frame(height: 18)
                HStack(spacing: 2) {
                    format("Bold (⌘B)", "bold", writing.marks.contains(.bold)) { writing.toggle(.bold) }
                    format("Italic (⌘I)", "italic", writing.marks.contains(.italic)) { writing.toggle(.italic) }
                    format("Underline (⌘U)", "underline", writing.marks.contains(.underline)) { writing.toggle(.underline) }
                    format("Bulleted list (⇧⌘8)", "list.bullet", writing.list == .bullet) { writing.toggle(.bullet) }
                    format("Numbered list (⇧⌘7)", "list.number", writing.list == .number) { writing.toggle(.number) }
                    format("Link (⌘K)", "link", writing.link != nil) { writing.editLink() }
                }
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

    private func format(_ name: String, _ symbol: String, _ on: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Image(systemName: symbol).frame(width: 28, height: 24)
                .background(on ? Color.paleTurquoise : .clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .help(name).accessibilityLabel(name).accessibilityAddTraits(on ? .isSelected : [])
    }

    private var linkField: some View {
        HStack(spacing: 12) {
            Text("Link").foregroundStyle(.secondary)
            TextField("Link", text: Binding { writing.link ?? "" } set: { writing.link = $0 }, prompt: Text("example.com"))
                .labelsHidden().textFieldStyle(.roundedBorder).focused($focus, equals: .link)
                .onAppear { focus = .link }
                .onSubmit { finishLink() }
            Button("Done", action: finishLink)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    private func finishLink() {
        let typed = writing.link?.trimmingCharacters(in: .whitespaces) ?? ""
        if typed.isEmpty || Writing.link(typed) != nil { writing.finishLink(typed) }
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
        if writing.link != nil { writing.finishLink(nil) }
        else if !suggestions.isEmpty { suggestions = [] } else {
            Task {
                await finishQuote()
                mail.typed(draft)
                mail.closeEditor()
            }
        }
    }

    private func queue() {
        Task {
            await finishQuote()
            problems = await mail.queue(draft)
        }
    }

    private func finishQuote() async {
        if let page = await writing.unsavedQuote() { draft.quote?.edit(page) }
    }
}

private struct QuotedMail: View, @MainActor Equatable {
    let quote: Quote
    let images: Bool
    let inline: [String: String]
    let controller: WritingController
    let edited: (String) -> Void
    @State private var height: CGFloat = 60

    static func == (a: Self, b: Self) -> Bool { a.images == b.images && a.inline == b.inline }

    var body: some View {
        DesignedMail(page: HTMLText.page(quote.original, images: images, inline: inline, editable: true), images: images,
                     controller: controller, edited: edited, mailto: { _ in }, pictured: { _ in }) { height = $0 }
            .frame(height: height)
            .padding(.leading, 12)
            .overlay(alignment: .leading) { Rectangle().fill(Color.secondary.opacity(0.3)).frame(width: 2) }
            .accessibilityLabel("Original message")
    }
}
