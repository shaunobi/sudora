import SwiftUI
import SudoraCore

extension InboxScreen {
    func glassWorkspace(_ inbox: Inbox?) -> some View {
        GeometryReader { bounds in
            let inset: CGFloat = 17
            let width = min(430, max(300, (bounds.size.width - 3 * inset) * 0.315))

            VStack(spacing: 11) {
                HStack(spacing: inset) {
                    threads(inbox)
                        .frame(width: width)
                        .clipShape(.rect(cornerRadius: 24))
                        .glassEffect(.regular, in: .rect(cornerRadius: 24))

                    VStack(spacing: 0) {
                        if let inbox {
                            GlassSubject(inbox: inbox, mail: mail)
                                .padding(.horizontal, 22)
                                .frame(height: 74)

                            messages(inbox)
                                .background(Color.white)

                            GlassActions(inbox: inbox, mail: mail, reader: mail.reader)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 13)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.white.opacity(0.76))
                    .clipShape(.rect(cornerRadius: 24))
                    .overlay {
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .strokeBorder(.white.opacity(0.62))
                            .allowsHitTesting(false)
                    }
                    .shadow(color: .ink.opacity(0.08), radius: 12, y: 5)
                }
                shortcuts(inbox)
                    .glassEffect(.regular, in: .capsule)
            }
            .padding(.horizontal, inset)
            .padding(.top, 10)
            .padding(.bottom, 12)
            .background(GlassBackdrop().ignoresSafeArea())
        }
    }
}

private struct GlassBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if reduceTransparency {
            Color.paleTurquoise
        } else {
            LinearGradient(colors: [.white, .paleTurquoise.opacity(0.45), .paleTurquoise.opacity(0.7), Color(white: 0.97)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .background(.white)
                .overlay {
                    RadialGradient(colors: [.turquoise.opacity(0.22), .clear],
                                   center: .bottomLeading, startRadius: 20, endRadius: 610)
                }
        }
    }
}

@MainActor
private struct GlassSubject: View {
    let inbox: Inbox
    @ObservedObject var mail: MailStore

    var body: some View {
        let messages = inbox.thread.messages
        let index = messages.firstIndex { $0.id == inbox.message.id } ?? 0
        let ordinal = inbox.navigation == .readThrough ? messages.count - index : index + 1
        HStack(spacing: 12) {
            Text(inbox.thread.subject)
                .font(.system(size: 24, weight: .semibold))
                .lineLimit(1)
                .help(inbox.thread.subject)
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                icon(.tag, inbox.message.tagged ? "tag.fill" : "tag")
                icon(.toggleRead, inbox.message.unread ? "envelope.open" : "envelope.badge")
                Divider().frame(height: 18)
                Text("\(ordinal) of \(messages.count)")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                icon(.forward, "chevron.up")
                icon(.backward, "chevron.down")
            }
            .fixedSize()
            .padding(.vertical, 4)
            .padding(.horizontal, 10)
            .glassEffect(.regular, in: .capsule)
        }
    }

    private func icon(_ action: MailAction, _ symbol: String) -> some View {
        Button { mail.perform(action) } label: {
            Image(systemName: symbol).frame(width: 25, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!mail.canPerform(action))
        .accessibilityLabel(action.title)
        .help(action.hint)
    }
}

@MainActor
private struct GlassActions: View {
    let inbox: Inbox
    @ObservedObject var mail: MailStore
    @ObservedObject var reader: ScrollHandle

    private var walk: Bool { inbox.navigation == .readThrough }
    private var context: Bool { inbox.contextAnchorID != nil }

    private var pageAction: MailAction { reader.moreBelow || inbox.canPage(.forward) ? .pageDown : .forward }

    private var pageLabel: String {
        if reader.moreBelow { return "Read more" }
        if inbox.canPage(.forward) { return "Newer reply" }
        if !inbox.canStep(.forward) { return "End" }
        return inbox.nextIsUnread ? "Next unread" : "Next"
    }

    var body: some View {
        GlassEffectContainer(spacing: 5) {
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    history
                    Spacer(minLength: 4)
                    pager
                }
                HStack(spacing: 10) {
                    if walk {
                        Text("\(inbox.thread.messages.count) in thread").foregroundStyle(.secondary)
                    } else {
                        Button { mail.perform(.startTriage) } label: {
                            Text("\(inbox.unreadCount.formatted()) unread left")
                        }
                        .buttonStyle(.plain)
                        .disabled(inbox.unreadCount == 0)
                        .help(MailAction.startTriage.hint)
                    }
                    Spacer(minLength: 4)
                    decisions
                }
            }
        }
        .controlSize(.large)
        .lineLimit(1)
    }

    private var history: some View {
        HStack(spacing: 6) {
            historyButton(.older, "Older", "chevron.left")
            historyButton(.newer, "Newer", "chevron.right")
            if context {
                Divider().frame(height: 16)
                historyButton(.returnToAnchor, "Return", "arrow.uturn.backward")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .glassEffect(.regular, in: .capsule)
    }

    private func historyButton(_ action: MailAction, _ name: String, _ symbol: String) -> some View {
        Button { mail.perform(action) } label: {
            Label(name, systemImage: symbol)
                .font(.callout)
                .frame(minHeight: 26)
                .padding(.horizontal, 3)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!mail.canPerform(action))
        .help(action.hint)
    }

    private var pager: some View {
        HStack(spacing: 8) {
            Button { mail.perform(.pageUp) } label: {
                Label("Page up", systemImage: "arrow.up.to.line").labelStyle(.iconOnly)
            }
            .disabled(!reader.moreAbove && !inbox.canPage(.backward))
            .help(MailAction.pageUp.hint)
            Button { mail.perform(pageAction) } label: {
                Label(pageLabel, systemImage: "arrow.down.to.line")
            }
            .disabled(!reader.moreBelow && !inbox.canStep(.forward))
            .help(pageAction.hint)
        }
        .buttonStyle(.glass)
    }

    private var decisions: some View {
        HStack(spacing: 9) {
            button(.archive, inbox.thread.move == .archive ? "Keep in folder" : "Archive", "archivebox")
            button(.delete, inbox.thread.move == .delete ? "Don’t delete" : "Delete", "trash")
            button(.toggleRead, inbox.message.unread ? "Mark read" : "Mark unread",
                   inbox.message.unread ? "envelope.open" : "envelope.badge")
            Button { mail.perform(.reply) } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }
                .buttonStyle(.glassProminent)
                .tint(.deepTurquoise)
                .disabled(!mail.canPerform(.reply))
                .help(MailAction.reply.hint)
        }
    }

    private func button(_ action: MailAction, _ name: String, _ symbol: String) -> some View {
        Button { mail.perform(action) } label: { Label(name, systemImage: symbol) }
            .buttonStyle(.glass)
            .disabled(!mail.canPerform(action))
            .help(action.hint)
    }
}
