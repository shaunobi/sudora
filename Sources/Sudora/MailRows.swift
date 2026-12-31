import SwiftUI
import SudoraCore

enum MailDate {
    static func later(_ value: Date) -> String {
        let time = value.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDateInToday(value) { return "Today, " + time }
        let year = Calendar.current.isDate(value, equalTo: .now, toGranularity: .year)
        return value.formatted(year ? .dateTime.weekday().month().day() : .dateTime.weekday().month().day().year()) + ", " + time
    }

    static func brief(_ value: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(value) { return value.formatted(date: .omitted, time: .shortened) }
        if calendar.isDateInTomorrow(value) { return "tomorrow" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: .now), to: value).day ?? 7
        return value.formatted(days < 7 ? .dateTime.weekday(.wide) : .dateTime.month(.abbreviated).day())
    }

    static func label(_ value: Date, expanded: Bool = false) -> String {
        let time = value.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDateInToday(value) { return time }
        let sameYear = Calendar.current.isDate(value, equalTo: .now, toGranularity: .year)
        let day = sameYear ? value.formatted(.dateTime.month(.abbreviated).day())
            : value.formatted(.dateTime.month(.abbreviated).day().year())
        return expanded ? day + "  ·  " + time : day
    }
}

private struct Initials: View {
    let name: String
    let size: CGFloat

    var body: some View {
        let letters = name.split(separator: " ").prefix(2).compactMap(\.first)
        let inks: [Color] = [.deepTurquoise, .violet, .ink, .rose]
        let ink = inks[name.utf8.reduce(0) { $0 + Int($1) } % inks.count]
        Text(String(letters).uppercased())
            .font(.system(size: size * 0.34, weight: .semibold, design: .rounded))
            .foregroundStyle(ink)
            .frame(width: size, height: size)
            .background(ink.opacity(0.12), in: Circle())
            .accessibilityHidden(true)
    }
}

struct UnreadDot: View {
    let unread: Bool
    var selected = false

    var body: some View {
        let ink = selected ? Color.ink : Color.deepTurquoise
        Circle().strokeBorder(ink, lineWidth: 1.5).background(Circle().fill(unread ? ink : .clear))
            .frame(width: 9, height: 9)
            .accessibilityElement()
            .accessibilityLabel(unread ? "Unread" : "Read")
    }
}

struct UnreadBadge: View {
    static let size: CGFloat = 17
    let count: Int
    var selected = false

    var body: some View {
        let ink = selected ? Color.ink : Color.deepTurquoise
        Circle().strokeBorder(ink, lineWidth: 1.5)
            .background(Circle().fill(count > 0 ? ink : .clear))
            .overlay { label.foregroundStyle(.white) }
            .frame(width: Self.size, height: Self.size)
            .accessibilityElement()
            .accessibilityLabel(count == 0 ? "Read" : "\(count) unread")
    }

    @ViewBuilder private var label: some View {
        if count > 9 {
            Image(systemName: "plus").font(.system(size: 10, weight: .heavy))
        } else if count > 1 {
            Text(count.formatted()).font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
        }
    }
}

struct QueuedMark: View {
    let text: String
    let symbol: String
    let fill: Color
    var ink = Color.white

    init?(_ messages: [MailMessage]) {
        if let move = messages.lazy.compactMap(\.move).first {
            (text, symbol, fill) = switch move {
            case .archive: ("Archive", "archivebox.fill", .violet)
            case .delete: ("Delete", "trash.fill", .rose)
            case .spam: ("Spam", "xmark.bin.fill", .ink)
            case .inbox: ("Not spam", "tray.fill", .deepTurquoise)
            }
        } else if let state = messages.lazy.compactMap(\.draft).first(where: { $0 != .sent }) {
            (text, symbol) = switch state {
            case .waiting: ("Waiting to send", "clock.fill")
            case .sending: ("Sending", "paperplane.fill")
            default: ("Draft", "pencil")
            }
            (fill, ink) = (state == .writing ? .paleTurquoise : .amber, .ink)
        } else { return nil }
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
            Text(text)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(ink)
        .padding(.horizontal, 6).frame(height: 17)
        .background(fill, in: Capsule())
        .fixedSize()
        .help(text == "Draft" ? "Not finished. Press \(MailAction.edit.key) to edit it." : "Waiting. Press \(MailAction.sync.key) to review and sync.")
    }
}

private struct LaterMark: View {
    let later: Later

    private var text: String {
        switch later {
        case .pushed(let date): "Pushed until " + MailDate.brief(date)
        case .returned: "Returned"
        case .waiting(let date): "Waiting until " + MailDate.brief(date)
        case .unanswered: "No reply"
        }
    }

    private var help: String {
        switch later {
        case .pushed(let date): "Comes back \(MailDate.later(date)), or when someone replies. Press \(MailAction.push.key) to take it back."
        case .returned: "Back from later. Press \(MailAction.toggleRead.key) when you’re done with it, or \(MailAction.push.key) to push it again."
        case .waiting(let date): "Comes back if there’s no reply by \(MailDate.later(date)). Press \(MailAction.push.key) to change the date."
        case .unanswered: "Nobody replied in time. Press \(MailAction.toggleRead.key) when you’re done with it, or \(MailAction.push.key) to wait again."
        }
    }

    var body: some View {
        let back = switch later { case .returned, .unanswered: true; default: false }
        Label(text, systemImage: back ? "clock.arrow.circlepath" : "clock.fill")
            .labelStyle(.titleAndIcon)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Color.ink)
            .padding(.horizontal, 6).frame(height: 17)
            .background(back ? Color.amber : Color.paleTurquoise, in: Capsule())
            .fixedSize()
            .help(help)
    }
}

private struct Indicators: View {
    let messages: [MailMessage]
    var selected = false
    var counting = false

    var body: some View {
        let ink = selected ? Color.ink : Color.deepTurquoise
        if messages.contains(where: \.hasAttachments) {
            Image(systemName: "paperclip").font(.caption).foregroundStyle(ink).accessibilityLabel("Has attachments")
        }
        QueuedMark(messages)
        if counting { UnreadBadge(count: messages.count(where: \.unread), selected: selected) }
        else { UnreadDot(unread: messages.contains(where: \.unread), selected: selected) }
    }
}

struct ThreadRow: View {
    static let height: CGFloat = 89
    let thread: MailThread
    let selected: Bool
    var arrived = false
    @State private var hovered = false

    var body: some View {
        let latest = thread.messages[0]
        let detail = selected ? Color.ink.opacity(0.85) : Color.secondary
        let weight = thread.messages.contains(where: \.unread) ? Font.Weight.semibold : .regular
        HStack(alignment: .top, spacing: 10) {
            Initials(name: latest.name, size: 34)
                .background(selected ? Color.white : Color.clear, in: Circle())
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(latest.sent ? "Me" : latest.name)
                        .font(.system(size: 14, weight: weight))
                    Spacer(minLength: 1)
                    Indicators(messages: thread.messages, selected: selected, counting: true)
                    Text(MailDate.label(latest.date))
                        .font(.caption).foregroundStyle(detail).layoutPriority(1)
                }
                HStack(spacing: 5) {
                    Text(thread.subject)
                        .font(.system(size: 13, weight: weight))
                        .strikethrough(thread.move == .delete)
                    if thread.messages.count > 1 {
                        Text(thread.messages.count.description)
                            .font(.caption.monospacedDigit()).foregroundStyle(detail)
                            .padding(.horizontal, 5).background(detail.opacity(0.13), in: Capsule())
                    }
                }
                HStack(spacing: 6) {
                    Text(latest.preview).font(.system(size: 13)).foregroundStyle(detail)
                    if let later = thread.later {
                        Spacer(minLength: 0)
                        LaterMark(later: later)
                    }
                }
            }
            .lineLimit(1)
        }
        .foregroundStyle(selected ? Color.ink : Color.primary)
        .padding(.vertical, 15)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: Self.height)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 17, style: .continuous)
                    .fill(Color.turquoise)
                    .shadow(color: .turquoise.opacity(0.25), radius: 5, y: 2)
            } else {
                RoundedRectangle(cornerRadius: 14)
                    .fill(arrived ? Color.turquoise.opacity(0.35) : Color.primary.opacity(hovered ? 0.045 : 0))
                    .animation(.easeInOut(duration: 0.6), value: arrived)
            }
        }
        .overlay(alignment: .bottom) {
            if !selected { Divider().padding(.leading, 60) }
        }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }
}

@MainActor
struct ThreadList: View {
    let inbox: Inbox
    @ObservedObject var mail: MailStore
    @State private var visible = CGRect.zero
    @State private var position = ScrollPosition()
    @State private var revealing: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var still
    private static let inset: CGFloat = 7
    private static let glide = 0.2

    private var drawn: Range<Int> {
        let count = inbox.threads.count
        let first = min(count, max(0, Int(visible.minY / ThreadRow.height) - 4))
        return first..<min(count, first + Int(visible.height / ThreadRow.height) + 10)
    }

    var body: some View {
        ScrollView {
            ZStack(alignment: .top) {
                Color.clear.frame(height: CGFloat(inbox.threads.count) * ThreadRow.height)
                ForEach(drawn.map { (index: $0, thread: inbox.threads[$0]) }, id: \.thread.id) { index, thread in
                    Button { mail.selectThread(thread.id) } label: {
                        ThreadRow(thread: thread, selected: index == inbox.threadIndex,
                                  arrived: thread.messages.contains { mail.arrived[$0.id] != nil })
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(index == inbox.threadIndex ? .isSelected : [])
                    .offset(y: CGFloat(index) * ThreadRow.height)
                    .animation(mail.listReveal.gliding && !still ? .easeOut(duration: Self.glide) : nil, value: index)
                }
            }
            .padding(Self.inset)
            .background(ScrollProbe(handle: mail.list))
        }
        .scrollPosition($position)
        .onScrollGeometryChange(for: CGRect.self) { $0.visibleRect } action: { old, new in
            visible = new
            if old.height != new.height { reveal() }
        }
        .onAppear { reveal() }
        .onChange(of: inbox.threadIndex) { old, _ in if destination(old, margin: 0) == nil { reveal() } }
        .onChange(of: mail.listReveal) { _, now in now.gliding ? glide() : reveal() }
    }

    private var margin: Int { visible.height > 3 * ThreadRow.height + 2 * Self.inset ? 1 : 0 }

    private func glide() {
        revealing?.cancel()
        revealing = Task {
            try? await Task.sleep(for: .milliseconds(10))
            guard !Task.isCancelled, visible.height > 0 else { return }
            let view = CGRect(x: 0, y: mail.list.resting, width: visible.width, height: visible.height)
            if let y = destination(inbox.threadIndex, margin: margin, in: view) { mail.list.glide(to: y, over: Self.glide) }
        }
    }

    private func destination(_ index: Int, margin: Int, in view: CGRect? = nil) -> CGFloat? {
        let visible = view ?? visible
        let top = CGFloat(max(0, index - margin)) * ThreadRow.height
        let bottom = CGFloat(min(inbox.threads.count, index + margin + 1)) * ThreadRow.height + 2 * Self.inset
        if top < visible.minY - 1 { return top }
        return bottom > visible.maxY + 1 ? bottom - visible.height : nil
    }

    private func reveal() {
        revealing?.cancel()
        guard !settle() else { return }
        revealing = Task {
            for delay in [20, 50, 100, 200, 400] {
                try? await Task.sleep(for: .milliseconds(delay))
                if Task.isCancelled || settle() { return }
            }
        }
    }

    private func settle() -> Bool {
        guard visible.height > 0 else { return false }
        guard let y = destination(inbox.threadIndex, margin: margin) else { return true }
        position.scrollTo(y: y)
        return false
    }
}

@MainActor
struct MessageRow: View {
    static let space = "messages"
    let message: MailMessage
    let focused: Bool
    @ObservedObject var mail: MailStore
    @State private var near = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button { mail.selectMessage(message.id) } label: { header }
                .buttonStyle(.plain)
                .accessibilityAddTraits(focused ? .isSelected : [])
            details.padding(.leading, 72).padding(.trailing, 22)
        }
        .padding(.bottom, 22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Divider() }
        .overlay {
            if focused { Rectangle().strokeBorder(Color.turquoise, lineWidth: 2).allowsHitTesting(false) }
        }
        .overlay(alignment: .leading) {
            if focused { Rectangle().fill(Color.turquoise).frame(width: 7) }
        }
        .onGeometryChange(for: Bool.self) { row in
            guard let view = row.bounds(of: .scrollView) else { return false }
            return view.insetBy(dx: 0, dy: -view.height).intersects(CGRect(origin: .zero, size: row.size))
        } action: { near = $0 }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { mail.reader.moved(message.id, $0) }
        .onDisappear { mail.reader.moved(message.id, nil) }
        .onChange(of: near && mail.contents[message.id] != nil, initial: true) { _, ready in if ready { mail.loadInline(message) } }
    }

    private var header: some View {
        HStack(spacing: 11) {
            Initials(name: message.name, size: 39)
                .background(focused ? Color.white : Color.clear, in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(message.sent ? "Me" : message.name)
                        .font(.system(size: 15, weight: .semibold))
                    Indicators(messages: [message])
                    Spacer(minLength: 4)
                    Text(MailDate.label(message.date, expanded: true))
                        .foregroundStyle(.secondary).font(.callout)
                }
                HStack(spacing: 8) {
                    Text(recipients)
                    if let guess = message.guess, guess.app != "Unknown" {
                        Text(guess.confidence + " · " + guess.app)
                            .font(.caption).layoutPriority(1)
                            .help(guess.evidence)
                    }
                }
                .foregroundStyle(.secondary)
            }
            .lineLimit(1)
        }
        .padding(.horizontal, 22).padding(.vertical, 14)
        .background(focused ? Color.paleTurquoise.opacity(0.6) : Color.clear)
        .contentShape(Rectangle())
    }

    private var recipients: String {
        guard let content = mail.contents[message.id] else { return message.address }
        let people = (content.to + content.cc).map(\.label)
        return people.isEmpty ? message.address : message.address + "  →  " + people.joined(separator: ", ")
    }

    @ViewBuilder private var details: some View {
        if let content = mail.contents[message.id] {
            if let invitation = mail.invitation(message.id) { InvitationCard(message: message, invitation: invitation, queued: mail.answer(to: message.id)?.answer, mail: mail) }
            if mail.readings[message.id]?.remoteImages == true, message.draft == nil { images }
            MailBody(id: message.id, content: content, reading: mail.readings[message.id], images: mail.showsImages(message.id),
                     inline: mail.inline[message.id] ?? [:], near: near || focused, mail: mail)
            if !content.attachments.isEmpty { attachments(content.attachments) }
            if message.draft != nil, mail.inbox?.message.id == message.id, mail.canPerform(.edit) {
                HStack {
                    Button("Edit (\(MailAction.edit.key))") { mail.perform(.edit) }
                    Button("Delete (\(MailAction.delete.key))") { mail.perform(.delete) }
                }
            }
        } else {
            ProgressView().controlSize(.small)
        }
    }

    private var images: some View {
        HStack(spacing: 10) {
            Image(systemName: "photo").accessibilityHidden(true)
            if mail.alwaysShowsImages(message), mail.showsImages(message.id) {
                Text("Images from this sender always load.")
                Button("Stop (\(MailAction.senderImages.key))") { mail.alwaysShowImages(message) }
            } else {
                if !mail.showsImages(message.id) {
                    Text("Images from the internet are blocked.")
                    Button("Load images (\(MailAction.images.key))") { mail.showImages(message) }
                }
                if mail.folder?.role != .junk { Button("Always from this sender (\(MailAction.senderImages.key))") { mail.alwaysShowImages(message) } }
            }
        }
        .buttonStyle(.link).font(.callout).foregroundStyle(.secondary)
    }

    private func attachments(_ parts: [MessagePart]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(parts) { part in
                HStack(spacing: 8) {
                    Button { mail.open(part, of: message) } label: {
                        Label(part.name, systemImage: "paperclip").lineLimit(1)
                    }
                    .help("Open \(part.name)")
                    Text(Int64(part.bytes).formatted(.byteCount(style: .file)))
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Save to Downloads") { mail.open(part, of: message, saving: true) }
                        .buttonStyle(.link)
                }
            }
        }
        .font(.callout)
    }
}

@MainActor
private struct InvitationCard: View {
    let message: MailMessage
    let invitation: Invitation
    let queued: Invitation.Answer?
    @ObservedObject var mail: MailStore

    private var time: String {
        guard let start = invitation.start else { return "Time not given" }
        if invitation.allDay { return start.formatted(date: .complete, time: .omitted) }
        guard let end = invitation.end, end > start else { return start.formatted(date: .complete, time: .shortened) }
        let sameDay = Calendar.current.isDate(start, inSameDayAs: end)
        return start.formatted(date: .complete, time: .shortened) + " – "
            + end.formatted(date: sameDay ? .omitted : .complete, time: .shortened)
    }

    private func answer(_ answer: Invitation.Answer, _ title: String, _ action: MailAction) -> some View {
        Button { mail.perform(action) } label: {
            if queued == answer { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
        .buttonStyle(.bordered)
        .tint(queued == answer ? .deepTurquoise : nil)
        .accessibilityAddTraits(queued == answer ? .isSelected : [])
        .disabled(!mail.canPerform(action)).help(action.hint)
    }

    private var guest: Guest? { invitation.answer(from: Address(name: message.name, email: message.address)) }
    private var found: GuestAnswer? { mail.guestAnswers[message.id] }

    private func name(_ guest: Guest) -> String { guest.id == message.address.lowercased() && !message.name.isEmpty ? message.name : guest.address.label }

    private var outcome: String {
        guard let found else { return mail.events?.connected == true ? "" : "Connect a calendar to record this answer." }
        switch found.state {
        case .open: return found.proposes ? "Press \(MailAction.reply.key) to reply, or change the time in the calendar." : found.update?.warning ?? ""
        case .queued: return "Synced when you press \(MailAction.sync.key). \(MailAction.accept.key) takes it back."
        case .recorded where found.guest.status == .waiting: return "This message doesn’t include an answer."
        case .recorded: return "Your calendar already shows this answer."
        case .replaced: return "\(name(found.guest)) sent a newer answer."
        case .changed: return "The event has changed since this answer."
        case .missing: return "This event isn’t on your calendar."
        case .notMine: return "Someone else organizes this event."
        }
    }

    private var recording: some View {
        HStack(spacing: 10) {
            if let found, !found.proposes, found.state == .open || found.state == .queued {
                Button { mail.clicked(message.id); mail.perform(.accept) } label: {
                    if found.state == .queued { Label("Update guest list", systemImage: "checkmark") } else { Text("Update guest list (\(MailAction.accept.key))") }
                }
                .buttonStyle(.bordered).tint(found.state == .queued ? .deepTurquoise : nil)
                .disabled(Stage.current == .reading)
                .accessibilityAddTraits(found.state == .queued ? .isSelected : [])
            }
            if found?.state == .open, found?.update?.warning != nil { Label(outcome, systemImage: "exclamationmark.triangle.fill").font(.callout) }
            else if found?.state == .recorded { Label(outcome, systemImage: "checkmark").font(.callout).foregroundStyle(.secondary) }
            else { Text(outcome).font(.callout).foregroundStyle(.secondary) }
            if let event = found?.event { Button("Show in calendar") { mail.events?.show(event) }.buttonStyle(.link).font(.callout) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let guest {
                Label { Text(name(guest) + (invitation.proposes ? " suggests another time" : ": " + guest.status.word.lowercased())) } icon: {
                    Image(systemName: invitation.proposes ? "clock.arrow.2.circlepath" : guest.status.symbol).foregroundStyle(guest.status.color)
                }
                .font(.headline)
                Text(found?.event?.title ?? invitation.title).fontWeight(.medium)
            } else {
                Label(invitation.title, systemImage: invitation.isCancelled ? "calendar.badge.minus" : "calendar")
                    .font(.headline)
            }
            Text(time + (invitation.repeats ? "  ·  Repeats" : ""))
            if !invitation.place.isEmpty { Text(invitation.place).foregroundStyle(.secondary).textSelection(.enabled) }
            if !invitation.isAnswer, let organizer = invitation.organizer {
                Text("From \(organizer.label)  ·  \(invitation.guests) \(invitation.guests == 1 ? "guest" : "guests")").foregroundStyle(.secondary)
            }
            if let note = invitation.zoneNote { Label(note, systemImage: "exclamationmark.triangle").font(.callout) }
            if invitation.isAnswer {
                recording.frame(minHeight: 26).padding(.top, 3)
            } else if invitation.isCancelled {
                Text("This meeting was cancelled.").fontWeight(.medium)
            } else if invitation.isRequest {
                HStack(spacing: 10) {
                    answer(.accept, "Accept", .accept)
                    answer(.maybe, "Maybe", .maybe)
                    answer(.decline, "Decline", .decline)
                    if let queued {
                        Text("Your reply waits until you press \(MailAction.sync.key). Press \((queued == .accept ? MailAction.accept : queued == .maybe ? .maybe : .decline).key) again to take it back.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 3)
            }
        }
        .padding(16)
        .frame(maxWidth: 560, alignment: .leading)
        .background(Color.paleTurquoise.opacity(0.4), in: RoundedRectangle(cornerRadius: 14))
    }
}
