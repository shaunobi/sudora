import SudoraCore
import SwiftUI

@MainActor
struct MainScreen: View {
    @ObservedObject var mail: MailStore
    @ObservedObject var calendar: CalendarStore

    var body: some View {
        Group {
            if calendar.settingsOpen { SettingsScreen(mail: mail, calendar: calendar) } else if calendar.showing { CalendarScreen(calendar: calendar, mail: mail) } else { InboxScreen(mail: mail) }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Picker("Screen", selection: Binding { calendar.settingsOpen ? nil : calendar.showing } set: { if let next = $0 { calendar.switchTo(mail: !next) } }) {
                    Label("Mail", systemImage: "envelope").tag(Bool?.some(false))
                    Label("Calendar", systemImage: "calendar").tag(Bool?.some(true))
                }
                .pickerStyle(.segmented).labelsHidden()
                .help("Mail (\(ScreenAction.mail.key)) or Calendar (\(ScreenAction.calendar.key))")
            }
        }
    }
}

@MainActor
struct CalendarScreen: View {
    @ObservedObject var calendar: CalendarStore
    @ObservedObject var mail: MailStore
    @FocusState private var searchFocused: Bool
    @State private var width: CGFloat = 1230

    var body: some View {
        VStack(spacing: 0) {
            if let problem = calendar.problem {
                HStack {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").textSelection(.enabled)
                    Button("Dismiss") { calendar.problem = nil }.buttonStyle(.link)
                }
                .font(.callout).foregroundStyle(Color.rose).padding(10)
            }
            VStack(spacing: 11) {
                HStack(spacing: 17) {
                    if width >= 1080 || calendar.editing == nil && calendar.event == nil {
                        side.frame(width: 250)
                            .clipShape(.rect(cornerRadius: 24))
                            .glassEffect(.regular, in: .rect(cornerRadius: 24))
                    }
                    HStack(spacing: 0) {
                        VStack(spacing: 0) {
                            heading.padding(.horizontal, 22).frame(height: 74)
                            content.background(Color.white)
                        }
                        if let editing = calendar.editing {
                            Divider()
                            EventEditor(edit: editing, calendar: calendar).id(editing.id).frame(width: 350).background(Color.white)
                        } else if let event = calendar.event {
                            Divider()
                            EventDetails(event: event, one: calendar.selection, calendar: calendar).frame(width: 310).background(Color.white)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.white.opacity(0.76))
                    .clipShape(.rect(cornerRadius: 24))
                    .overlay { RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.white.opacity(0.62)).allowsHitTesting(false) }
                    .shadow(color: .ink.opacity(0.08), radius: 12, y: 5)
                }
                shortcuts.glassEffect(.regular, in: .capsule)
            }
            .padding(.horizontal, 17).padding(.top, 10).padding(.bottom, 12)
        }
        .background {
            LinearGradient(colors: [.white, .paleTurquoise.opacity(0.45), .paleTurquoise.opacity(0.7), Color(white: 0.97)], startPoint: .topLeading, endPoint: .bottomTrailing)
                .background(.white).ignoresSafeArea()
        }
        .tint(.deepTurquoise)
        .preferredColorScheme(.light)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .background(KeyListener(press: press))
        .toolbar { tools }
        .sheet(item: $calendar.panel, onDismiss: calendar.didDismissPanel) { CalendarSheet(panel: $0, calendar: calendar).tint(.deepTurquoise) }
        .sheet(item: $mail.panel) { panel in
            Group {
                if case .whatsNew(let news) = panel { WhatsNewPanel(news: news, mail: mail) } else { CalendarPanel(mail: mail) }
            }
            .tint(.deepTurquoise)
        }
        .onOpenURL { calendar.switchTo(mail: true); mail.write(to: $0) }
    }

    @ToolbarContentBuilder private var tools: some ToolbarContent {
        ToolbarItem(placement: .automatic) {
            if !calendar.status.isEmpty, !calendar.downloading {
                Text(calendar.status).font(.callout).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: 300).padding(.horizontal, 9).help(calendar.status)
            }
        }
        ToolbarItem(placement: .automatic) {
            Picker("View", selection: Binding { calendar.layout } set: { calendar.show($0) }) {
                ForEach(CalendarStore.Layout.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().help("Day, week, month or list (1 to 4)")
        }
        ToolbarItem(placement: .automatic) {
            if calendar.queued > 0 || mail.eventsSyncing {
                SyncButton(action: CalendarAction.sync, count: calendar.queued, syncing: mail.eventsSyncing, enabled: calendar.canPerform(.sync)) { calendar.perform(.sync) }
            }
        }
        ToolbarItemGroup(placement: .automatic) {
            Button { calendar.perform(.undo) } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                .help(CalendarAction.undo.hint).disabled(!calendar.canPerform(.undo))
            Button { calendar.perform(.new) } label: { Label("New event", systemImage: "plus") }
                .help(CalendarAction.new.hint).disabled(!calendar.canPerform(.new))
            Menu { CalendarActionItems(calendar: calendar) } label: { Label("Actions", systemImage: "ellipsis.circle") }
                .help("All calendar actions and their shortcuts")
            Button { calendar.perform(.commands) } label: { Label("Commands", systemImage: "command") }.help(CalendarAction.commands.hint)
        }
    }

    private var title: String {
        let range = calendar.range, last = range.upperBound.addingTimeInterval(-1)
        switch calendar.layout {
        case .day: return calendar.date.formatted(.dateTime.weekday(.wide).day().month(.wide).year())
        case .month: return calendar.date.formatted(.dateTime.month(.wide).year())
        case .week, .agenda: return (range.lowerBound..<last).formatted(.interval.day().month(.abbreviated).year())
        }
    }

    private var heading: some View {
        HStack(spacing: 12) {
            if calendar.searching {
                TextField("Search events", text: $calendar.query)
                    .textFieldStyle(.plain).font(.title2.bold()).focused($searchFocused)
                    .onAppear { searchFocused = true }
                    .onSubmit { searchFocused = false }
                    .onExitCommand { calendar.endSearch() }
                Button("Done") { calendar.endSearch() }
            } else {
                Text(title).font(.system(size: 24, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    arrow(.back, "chevron.left")
                    Button("Today") { calendar.perform(.today) }.buttonStyle(.plain).help(CalendarAction.today.hint).padding(.horizontal, 4)
                    arrow(.forward, "chevron.right")
                    Divider().frame(height: 18)
                    arrow(.search, "magnifyingglass")
                }
                .fixedSize().padding(.vertical, 4).padding(.horizontal, 10)
                .glassEffect(.regular, in: .capsule)
            }
        }
    }

    private func arrow(_ action: CalendarAction, _ symbol: String) -> some View {
        Button { calendar.perform(action) } label: { Image(systemName: symbol).frame(width: 25, height: 26).contentShape(.rect) }
            .buttonStyle(.plain).disabled(!calendar.canPerform(action)).accessibilityLabel(action.title).help(action.hint)
    }

    @ViewBuilder private var content: some View {
        if calendar.searching { AgendaList(calendar: calendar) } else if !calendar.connected && calendar.calendars.isEmpty {
            VStack(spacing: 14) {
                Image(systemName: "calendar").font(.system(size: 40)).foregroundStyle(Color.deepTurquoise)
                Text("Connect a calendar").font(.title2.bold())
                Text("Works with Google, ownCloud, Nextcloud and other CalDAV servers.").foregroundStyle(.secondary)
                Button("Connect…") { calendar.panel = .connect }.buttonStyle(.borderedProminent).disabled(mail.phase == .opening)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            switch calendar.layout {
            case .day: TimeGrid(days: [calendar.date], calendar: calendar)
            case .week: TimeGrid(days: (0..<7).map { Calendar.current.date(byAdding: .day, value: $0, to: calendar.range.lowerBound)! }, calendar: calendar)
            case .month: MonthGrid(calendar: calendar)
            case .agenda: AgendaList(calendar: calendar)
            }
        }
    }

    private var side: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                SmallMonth(calendar: calendar)
                if !calendar.updates.isEmpty { updates }
                if !calendar.calendars.isEmpty || !calendar.waiting.isEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Calendars").font(.headline)
                        ForEach(calendar.calendars) { info in
                            if !calendar.others.isEmpty, info.account != calendar.calendars.prefix(while: { $0.id != info.id }).last?.account {
                                account(calendar.others.first { $0.id == info.account }?.user ?? calendar.mail.calendar?.user ?? "")
                            }
                            Button { calendar.toggle(info) } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: info.visible ? "checkmark.square.fill" : "square").foregroundStyle(calendar.color(info.url))
                                    Text(info.name).lineLimit(1)
                                    Spacer(minLength: 0)
                                    if info.shared { Image(systemName: "person.2").font(.caption).foregroundStyle(.secondary).help("Shared with you") }
                                }
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(info.name), \(info.visible ? "shown" : "hidden")")
                        }
                        ForEach(calendar.waiting, id: \.id) { other in
                            if !calendar.others.isEmpty { account(other.user) }
                            if let failure = calendar.failures[other.id] {
                                Label(failure, systemImage: "exclamationmark.triangle.fill").font(.caption).fixedSize(horizontal: false, vertical: true)
                                Button("Try again") { Task { await calendar.load(other) } }.buttonStyle(.link).font(.callout)
                            } else { loading("Loading calendars…") }
                        }
                        if calendar.downloading, calendar.waiting.isEmpty { loading(calendar.status).padding(.top, 4) }
                    }
                }
            }
            .padding(17)
        }
        .scrollIndicators(.never)
    }

    private func account(_ user: String) -> some View {
        Text(user).font(.caption).foregroundStyle(.secondary).lineLimit(1).padding(.top, 4)
    }

    private func loading(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            ProgressView().controlSize(.mini)
            Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var updates: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Updates").font(.headline)
                Text(calendar.updates.count.formatted()).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                if calendar.updates.count(where: { if case .reply = $0.kind { true } else { false } }) > 1 {
                    Button("Accept replies") { calendar.applyReplies() }.buttonStyle(.link).font(.callout).disabled(Stage.current == .reading)
                        .help("Record every reply in the guest lists. They’re synced with \(CalendarAction.sync.key).")
                }
            }
            ForEach(calendar.updates) { update in
                Button { calendar.select(update) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: update.symbol).foregroundStyle(update.warning == nil ? Color.deepTurquoise : .rose).frame(width: 16)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(update.headline).font(.callout.weight(.medium)).lineLimit(2)
                            Text(update.event.title + " · " + update.event.start.date.formatted(.dateTime.month(.abbreviated).day())).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(7)
                    .background(calendar.update == update ? Color.paleTurquoise.opacity(0.7) : .clear, in: .rect(cornerRadius: 8))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var shortcuts: some View {
        HStack(spacing: 16) {
            if calendar.editing != nil {
                KeyHint(EventAction.queue, text: "Queue to sync")
                KeyHint(EventAction.close, text: "Cancel")
            } else {
                KeyHint(CalendarAction.next, .previous, text: "Events")
                KeyHint(CalendarAction.back, .forward, text: calendar.layout.rawValue)
                KeyHint(CalendarAction.today, text: "Today")
                KeyHint(CalendarAction.new, text: "New")
                KeyHint(CalendarAction.edit, text: "Edit")
                KeyHint(CalendarAction.delete, text: "Delete")
                KeyHint(CalendarAction.accept, .maybe, .decline, text: "Answer")
                KeyHint(CalendarAction.sync, text: "Sync")
                KeyHint(CalendarAction.search, text: "Search")
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) {
                        KeyHint(CalendarAction.day, .week, .month, .agenda, text: "Views")
                        KeyHint(CalendarAction.updates, text: "Updates")
                        KeyHint(CalendarAction.goTo, text: "Go to date")
                    }
                    Color.clear.frame(width: 0, height: 1)
                }
            }
            Spacer()
            Button { calendar.panel = .commands } label: {
                KeyHint(calendar.editing == nil ? CalendarAction.commands.key : EventAction.commands.key, "Commands")
            }
            .buttonStyle(.plain)
        }
        .font(.callout).lineLimit(1).padding(.horizontal, 16).frame(height: 38)
    }

    private func press(_ press: KeyPress) -> Bool {
        guard !calendar.isModal else { return false }
        if calendar.editing != nil {
            guard let action = EventAction.matching(press.key), let editor = calendar.editor, editor.can(action) else { return false }
            if !press.repeating { editor.perform(action) }
            return true
        }
        guard !press.typing, let action = CalendarAction.matching(press.key) else { return false }
        if action == .close, !calendar.canPerform(.close) { return !press.fullScreen }
        if !press.repeating || action.repeatable { calendar.perform(action) }
        return true
    }
}

@MainActor
private struct SmallMonth: View {
    @ObservedObject var calendar: CalendarStore
    @State private var month: Date?

    var body: some View {
        let dates = Calendar.current, shown = month ?? calendar.date, days = CalendarLayout.grid(around: shown)
        let full = Set(calendar.loaded.map { dates.startOfDay(for: $0.start) })
        VStack(spacing: 6) {
            HStack {
                Text(shown.formatted(.dateTime.month(.wide).year())).font(.headline)
                Spacer()
                turn(-1, "chevron.left", "Previous month", shown)
                turn(1, "chevron.right", "Next month", shown)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 1) {
                ForEach(0..<7, id: \.self) { Text(days[$0].formatted(.dateTime.weekday(.narrow))).font(.caption2).foregroundStyle(.secondary) }
                ForEach(days, id: \.self) { day in
                    let today = dates.isDateInToday(day), inView = calendar.range.contains(day) && calendar.layout != .month && calendar.layout != .agenda
                    Button { calendar.go(to: day) } label: {
                        VStack(spacing: 1) {
                            Text(day.formatted(.dateTime.day())).font(.callout.monospacedDigit().weight(today ? .bold : .regular))
                            Circle().fill(full.contains(day) ? Color.deepTurquoise : .clear).frame(width: 3.5, height: 3.5)
                        }
                        .foregroundStyle(dates.isDate(day, equalTo: shown, toGranularity: .month) ? Color.ink : .secondary)
                        .frame(maxWidth: .infinity, minHeight: 27)
                        .background(today ? Color.turquoise : inView ? Color.paleTurquoise.opacity(0.65) : .clear, in: .rect(cornerRadius: 6))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(day.formatted(date: .complete, time: .omitted))
                }
            }
        }
        .onChange(of: calendar.date) { month = nil }
    }

    private func turn(_ by: Int, _ symbol: String, _ name: String, _ shown: Date) -> some View {
        Button { month = Calendar.current.date(byAdding: .month, value: by, to: shown) } label: { Image(systemName: symbol).frame(width: 20, height: 20).contentShape(.rect) }
            .buttonStyle(.plain).accessibilityLabel(name)
    }
}
