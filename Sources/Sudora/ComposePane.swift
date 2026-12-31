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

    enum Field { case to, cc, bcc, subject }

    var body: some View {
        editor
            .onAppear {
                writing.save = { mail.savePicture($0, in: draft.id) }
                writing.addToQuote = { draft.quote?.pictures.append($0) }
                writing.attach = add
                writing.act = act
                mail.writer = writing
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

    private func act(_ action: WritingAction) {
        switch action {
        case .queue: queue()
        case .close: escape()
        case .attach: choosing = true
        case .delete: mail.question = .discard(draft)
        default: break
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
                            .frame(height: max(height, draft.quote == nil && draft.signature == nil ? area.size.height - 32 : 88))
                        if let signature = draft.signature {
                            HStack(alignment: .top, spacing: 12) {
                                SignatureView(page: signature.page(aboveQuote: draft.quote != nil))
                                Button("Leave out") { draft.signature = nil; writing.focus() }.buttonStyle(.link)
                                    .help("Send without your signature")
                            }
                        }
                        if let quote = draft.quote {
                            HStack(alignment: .firstTextBaseline) {
                                Text(quote.intro).foregroundStyle(.secondary).textSelection(.enabled)
                                Spacer(minLength: 12)
                                Button("Leave out") { draft.quote = nil; writing.focus() }.buttonStyle(.link)
                                    .help("Send without the original message")
                            }
                            QuotedMail(quote: quote, images: draft.replyingTo.map(mail.showsImages) == true,
                                       inline: mail.inline[draft.key(own: mail.own.email)] ?? [:], controller: writing) { draft.quote?.edit($0) }
                                .equatable()
                        }
                    }
                    .padding(16)
                    .frame(minHeight: area.size.height, alignment: .top)
                    .background { Color.clear.contentShape(.rect).onTapGesture { writing.focus() } }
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
            if writing.link != nil { LinkField(writing: writing).padding(.horizontal, 16).padding(.vertical, 8) }
            Divider()
            HStack(spacing: 12) {
                Button { act(.attach) } label: { Label("Attach…", systemImage: "paperclip") }.help(WritingAction.attach.hint)
                Button("Delete") { act(.delete) }
                Divider().frame(height: 18)
                FormatBar(writing: writing)
                Spacer()
                Button("Close") { act(.close) }.help(WritingAction.close.hint)
                Button("Queue to send (\(WritingAction.queue.key))") { act(.queue) }
                    .buttonStyle(.borderedProminent)
                    .help("The message waits here until you press \(MailAction.sync.key) to send it.")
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
        let page = HTMLText.page(quote.original, images: images, inline: inline, editable: true)
        DesignedMail(key: page, images: images, controller: controller, edited: edited) { page } pictured: { _ in } measured: { height = $0 }
            .frame(height: height)
            .padding(.leading, 12)
            .overlay(alignment: .leading) { Rectangle().fill(Color.secondary.opacity(0.3)).frame(width: 2) }
            .accessibilityLabel("Original message")
    }
}

struct SignatureView: View {
    let page: String
    @State private var height: CGFloat = 40

    var body: some View {
        let shown = HTMLText.page(page, images: true)
        DesignedMail(key: shown, images: true) { shown } pictured: { _ in } measured: { height = $0 }
            .frame(height: height)
            .allowsHitTesting(false)
            .accessibilityLabel("Signature")
    }
}

@MainActor
struct FormatBar: View {
    @ObservedObject var writing: WritingController

    var body: some View {
        HStack(spacing: 2) {
            format(.bold, "bold", writing.marks.contains(.bold))
            format(.italic, "italic", writing.marks.contains(.italic))
            format(.underline, "underline", writing.marks.contains(.underline))
            format(.bullets, "list.bullet", writing.list == .bullet)
            format(.numbers, "list.number", writing.list == .number)
            format(.link, "link", writing.link != nil)
        }
    }

    private func format(_ action: WritingAction, _ symbol: String, _ on: Bool) -> some View {
        Button { writing.perform(action) } label: {
            Image(systemName: symbol).frame(width: 28, height: 24)
                .background(on ? Color.paleTurquoise : .clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .help(action.hint).accessibilityLabel(action.title).accessibilityAddTraits(on ? .isSelected : [])
    }
}

@MainActor
struct LinkField: View {
    @ObservedObject var writing: WritingController
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 12) {
            Text("Link").foregroundStyle(.secondary)
            TextField("Link", text: Binding { writing.link ?? "" } set: { writing.link = $0 }, prompt: Text("example.com"))
                .labelsHidden().textFieldStyle(.roundedBorder).focused($focused)
                .onAppear { focused = true }
                .onSubmit(finish)
            Button("Done", action: finish)
        }
    }

    private func finish() {
        let typed = writing.link?.trimmingCharacters(in: .whitespaces) ?? ""
        if typed.isEmpty || Writing.link(typed) != nil { writing.finishLink(typed) }
    }
}
