import SwiftUI
import SudoraCore

private enum SampleDate {
    static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = format
        return formatter
    }
    static let day = formatter("yyyy-MM-dd")
    static let clock = formatter("h:mm a")
    static let date = formatter("MMM d")
    static func label(_ value: Date, expanded: Bool = false) -> String {
        let time = clock.string(from: value)
        if day.string(from: value) == "2026-04-23" { return time }
        let stamp = date.string(from: value)
        return expanded ? stamp + "  ·  " + time : stamp
    }
}

private struct Initials: View {
    let name: String
    let size: CGFloat

    var body: some View {
        let letters = name.split(separator: " ").prefix(2).compactMap(\.first)
        let inks: [Color] = [.teal, .indigo, .brown, .purple, .blue]
        let ink = inks[name.utf8.reduce(0) { $0 + Int($1) } % inks.count]
        Text(String(letters).uppercased())
            .font(.system(size: size * 0.34, weight: .semibold, design: .rounded))
            .foregroundStyle(ink)
            .frame(width: size, height: size)
            .background(ink.opacity(0.13), in: Circle())
            .accessibilityHidden(true)
    }
}

struct UnreadDot: View {
    var onBlue = false

    var body: some View {
        Circle().fill(onBlue ? Color.white : Color.blue).frame(width: 8, height: 8)
            .accessibilityLabel("Unread")
    }
}

private struct Indicators: View {
    let messages: [MailMessage]
    var onBlue = false

    private var ink: Color {
        onBlue ? .white : .blue
    }

    var body: some View {
        if messages.contains(where: \.tagged) {
            Image(systemName: "tag.fill").font(.caption).foregroundStyle(ink)
                .accessibilityLabel("Tagged")
        }
        let fresh = messages.filter(\.isNew).count
        if fresh > 0 {
            Text(fresh > 1 ? "\(fresh) new" : "New").font(.caption.weight(.semibold))
                .foregroundStyle(ink).padding(.horizontal, 6).padding(.vertical, 2)
                .background(ink.opacity(onBlue ? 0.21 : 0.11), in: Capsule())
        }
        if messages.contains(where: \.unread) { UnreadDot(onBlue: onBlue) }
    }
}

struct ThreadRow: View {
    let thread: MailThread
    let selected: Bool
    @State private var hovered = false

    var body: some View {
        let latest = thread.messages[0]
        let detail = selected ? Color.white.opacity(0.91) : Color.secondary
        HStack(alignment: .top, spacing: 10) {
            Initials(name: latest.name, size: 34)
                .background(selected ? Color.white : Color.clear, in: Circle())
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(latest.sent ? "Me" : latest.name)
                        .font(.system(size: 14, weight: .semibold))
                    Spacer(minLength: 1)
                    Indicators(messages: thread.messages, onBlue: selected)
                    Text(SampleDate.label(latest.date))
                        .font(.caption).foregroundStyle(detail).layoutPriority(1)
                }
                HStack(spacing: 5) {
                    Text(thread.subject)
                        .font(.system(size: 13, weight: thread.messages.contains(where: \.unread) ? .semibold : .regular))
                    if thread.messages.count > 1 {
                        Text(thread.messages.count.description)
                            .font(.caption.monospacedDigit()).foregroundStyle(detail)
                            .padding(.horizontal, 5).background(detail.opacity(0.13), in: Capsule())
                    }
                }
                Text(latest.body.replacingOccurrences(of: "\n", with: " "))
                    .font(.system(size: 13)).foregroundStyle(detail)
            }
            .lineLimit(1)
        }
        .foregroundStyle(selected ? Color.white : Color.primary)
        .padding(.vertical, 15)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 17, style: .continuous)
                    .fill(Color.blue.gradient)
                    .shadow(color: .blue.opacity(0.22), radius: 5, y: 2)
            } else {
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color.primary.opacity(hovered ? 0.045 : 0))
            }
        }
        .overlay(alignment: .bottom) {
            if !selected { Divider().padding(.leading, 60) }
        }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }
}

struct MessageRow: View {
    let message: MailMessage
    let focused: Bool
    let select: () -> Void
    let evidence: () -> Void
    let toggleRead: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: focused ? 18 : 7) {
            Button(action: select) {
                HStack(spacing: 11) {
                    Initials(name: message.name, size: focused ? 39 : 31)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(message.sent ? "Me" : message.name)
                                .font(.system(size: focused ? 15 : 14, weight: .semibold))
                            Indicators(messages: [message])
                            Spacer(minLength: 4)
                            Text(SampleDate.label(message.date, expanded: true))
                                .foregroundStyle(.secondary).font(.callout)
                        }
                        HStack(spacing: 8) {
                            if focused {
                                Text(message.address).textSelection(.disabled)
                            } else {
                                Text(message.body.replacingOccurrences(of: "\n", with: " "))
                            }
                            if let guess = message.guess {
                                Text(guess.app == "Unknown" ? "Unknown app" : guess.confidence + " · " + guess.app)
                                    .font(.caption).layoutPriority(1)
                                    .help(guess.evidence)
                            }
                        }
                        .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    if !focused {
                        Image(systemName: "chevron.right")
                            .font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(focused ? .isSelected : [])
            if focused {
                Text(message.body)
                    .font(.system(size: 16))
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .frame(maxWidth: 675, alignment: .leading)
                    .padding(.leading, 50)
                if message.guess != nil {
                    HStack(spacing: 16) {
                        Button(action: evidence) {
                            Label("Sending app evidence", systemImage: "info.circle")
                        }
                        Button(action: toggleRead) {
                            Label(message.unread ? "Mark read" : "Mark unread",
                                  systemImage: message.unread ? "envelope.open" : "envelope")
                        }
                        .help("Toggle read status in place (M)")
                    }
                    .font(.callout)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 50)
                }
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, focused ? 24 : 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .leading) {
            if focused {
                Rectangle().fill(Color.blue).frame(width: 3).padding(.vertical, 12)
            }
        }
        .overlay(alignment: .bottom) { Divider() }
    }
}
