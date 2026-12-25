import SwiftUI
import SudoraCore

extension InboxScreen {
    func glassWorkspace(_ inbox: Inbox) -> some View {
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
                        GlassSubject(inbox: inbox, mail: mail)
                            .padding(.horizontal, 22)
                            .frame(height: 74)

                        messages(inbox)
                            .background(Color.white)

                        GlassActions(inbox: inbox, mail: mail, reader: mail.reader)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 13)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.white.opacity(0.76))
                    .clipShape(.rect(cornerRadius: 24))
                    .overlay {
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .strokeBorder(.white.opacity(0.62))
                            .allowsHitTesting(false)
                    }
                    .shadow(color: .indigo.opacity(0.09), radius: 12, y: 5)
                }
                shortcuts(inbox)
                    .glassEffect(.regular, in: .capsule)
            }
            .padding(.horizontal, inset)
            .padding(.top, 10)
            .padding(.bottom, 12)
            .background(GlassBackdrop().ignoresSafeArea())
        }
        .preferredColorScheme(.light)
    }
}

private struct GlassBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if reduceTransparency {
            Color(red: 0.90, green: 0.94, blue: 1)
        } else {
            LinearGradient(colors: [
                Color(red: 1, green: 0.79, blue: 0.79),
                Color(red: 0.73, green: 0.68, blue: 1),
                Color(red: 0.48, green: 0.60, blue: 1),
                Color(red: 0.17, green: 0.69, blue: 1)
            ], startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay {
                RadialGradient(colors: [.cyan.opacity(0.96), .white.opacity(0.38), .clear],
                               center: .bottomLeading, startRadius: 20, endRadius: 610)
            }
            .overlay {
                RadialGradient(colors: [.white.opacity(0.93), .cyan.opacity(0.48), .clear],
                               center: .topTrailing, startRadius: 0, endRadius: 590)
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
                icon(.toggleRead, inbox.message.unread ? "envelope.open" : "envelope")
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

    private var pageLabel: String {
        if reader.moreBelow { return "Read more" }
        if !inbox.canStep(.forward) { return "End" }
        if context { return "Newer reply" }
        return walk ? "Continue" : "Next new"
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
                            Label("\(inbox.newCount) new left", systemImage: "sparkle")
                        }
                        .buttonStyle(.plain)
                        .disabled(inbox.newCount == 0)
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
            .disabled(!reader.moreAbove && !inbox.canStep(.backward))
            .help(MailAction.pageUp.hint)
            Button { mail.perform(.pageDown) } label: {
                Label(pageLabel, systemImage: "arrow.down.to.line")
            }
            .disabled(!reader.moreBelow && !inbox.canStep(.forward))
            .help(MailAction.pageDown.hint)
        }
        .buttonStyle(.glass)
    }

    @ViewBuilder private var decisions: some View {
        if inbox.message.sent {
            Text("Sent message").foregroundStyle(.secondary)
        } else {
            let advance = (walk || context) ? inbox.canStep(.forward) :
                inbox.newCount > (inbox.message.isNew ? 1 : 0)
            HStack(spacing: 9) {
                Button(advance ? "Unread & next" : "Keep unread") { mail.perform(.unreadNext) }
                    .buttonStyle(.glass)
                    .help(MailAction.unreadNext.hint)
                Button(advance ? "Read & next" : "Mark read") { mail.perform(.readNext) }
                    .buttonStyle(.glassProminent)
                    .tint(.blue)
                    .help(MailAction.readNext.hint)
            }
        }
    }
}
