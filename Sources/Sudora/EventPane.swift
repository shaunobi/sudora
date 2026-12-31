import SudoraCore
import SwiftUI

extension Guest.Status {
    var word: String {
        switch self {
        case .waiting: "No answer yet"
        case .accepted: "Accepted"
        case .tentative: "Maybe"
        case .declined: "Declined"
        case .delegated: "Sent someone else"
        }
    }

    var symbol: String {
        switch self {
        case .waiting: "circle.dotted"
        case .accepted: "checkmark.circle.fill"
        case .tentative: "questionmark.circle.fill"
        case .declined: "xmark.circle.fill"
        case .delegated: "arrow.turn.up.right"
        }
    }

    var color: Color {
        switch self {
        case .accepted: .deepTurquoise
        case .declined: .rose
        case .tentative: .violet
        default: .secondary
        }
    }
}

extension CalendarUpdate {
    var headline: String {
        switch kind {
        case .invitation: "Invitation from \(who.label)"
        case .changed: "\(who.label) changed this event"
        case .cancelled: "\(who.label) cancelled this event"
        case .reply(let status): "\(who.label): \(status.word.lowercased())"
        case .proposal: "\(who.label) suggests another time"
        }
    }

    var symbol: String {
        switch kind {
        case .invitation: "envelope.badge"
        case .changed: "arrow.triangle.2.circlepath"
        case .cancelled: "calendar.badge.minus"
        case .reply(let status): status.symbol
        case .proposal: "clock.arrow.2.circlepath"
        }
    }
}

enum EventWords {
    static func when(_ event: CalendarEvent) -> String {
        let day = Date.FormatStyle(date: .complete, time: .omitted)
        if event.start.allDay {
            let last = event.end.adding(-86400).date
            return last > event.start.date ? event.start.date.formatted(day) + " – " + last.formatted(day) : event.start.date.formatted(day)
        }
        let sameDay = Calendar.current.isDate(event.start.date, inSameDayAs: event.end.date)
        let end = sameDay ? event.end.date.formatted(date: .omitted, time: .shortened) : event.end.date.formatted(date: .abbreviated, time: .shortened)
        return event.start.date.formatted(day) + "\n" + event.start.date.formatted(date: .omitted, time: .shortened) + " – " + end
    }

    static func elsewhere(_ event: CalendarEvent) -> String? {
        guard let zone = event.start.zone, !event.start.allDay, zone != .gmt,
              zone.secondsFromGMT(for: event.start.date) != TimeZone.current.secondsFromGMT(for: event.start.date) else { return nil }
        return event.start.date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: zone)) + " in " + name(zone)
    }

    static func name(_ zone: TimeZone) -> String {
        zone.identifier.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? zone.identifier
    }

    static func reminder(_ minutes: Int) -> String {
        if minutes == 0 { return "At the start" }
        let (count, unit) = minutes % 10080 == 0 ? (minutes / 10080, "week") : minutes % 1440 == 0 ? (minutes / 1440, "day")
            : minutes % 60 == 0 ? (minutes / 60, "hour") : (minutes, "minute")
        return "\(count) \(unit)\(count == 1 ? "" : "s") before"
    }

    static func removal(_ about: Removal) -> String {
        "This date was \(about.declined ? "declined" : "removed") in the copy of this event saved last"
            + (about.saved.map { ", on " + $0.formatted(date: .abbreviated, time: .omitted) } ?? "") + ", so it doesn’t count as busy and has no reminder."
    }

    static func disagreement(_ about: Disagreement) -> String {
        var lines: [String] = []
        if about.without > 0 {
            let who = about.without > 1 ? "\(about.without) of this event’s \(about.copies) copies" + (about.inNewest ? "" : ", including the newest,") + " don’t"
                : about.inNewest ? "One of this event’s \(about.copies) copies doesn’t" : "The newest of this event’s \(about.copies) copies doesn’t"
            lines.append(who + " have it on this date. It may have been cancelled.")
        }
        if !about.times.isEmpty {
            let times = about.times.map { $0.start.formatted(date: .abbreviated, time: .shortened) + " – " + $0.end.formatted(date: .omitted, time: .shortened) }
            lines.append("Other copies say " + times.joined(separator: ", ") + ".")
        }
        return lines.joined(separator: " ")
    }

    static func linked(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        for match in detector?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? [] {
            guard let url = match.url, ["https", "http"].contains(url.scheme), let range = Range(match.range, in: text), let place = Range(range, in: result) else { continue }
            result[place].link = url
        }
        return result
    }
}

@MainActor
struct EventDetails: View {
    let event: CalendarEvent
    let one: Occurrence?
    @ObservedObject var calendar: CalendarStore

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let update = calendar.update { banner(update) }
                    if one?.queued == true {
                        HStack {
                            Label("Waiting to sync with \(CalendarAction.sync.key)", systemImage: "clock.badge.checkmark")
                            Spacer()
                            Button("Discard") { calendar.discard(event.uid) }.buttonStyle(.link)
                        }
                        .font(.callout).foregroundStyle(Color.ink)
                        .padding(9).background(Color.amber.opacity(0.4), in: .rect(cornerRadius: 9))
                    }
                    if let text = one?.removal.map(EventWords.removal) ?? one?.disagreement.map(EventWords.disagreement) {
                        VStack(alignment: .leading, spacing: 6) {
                            Label(text, systemImage: "exclamationmark.triangle.fill").fixedSize(horizontal: false, vertical: true)
                            Button("Ignore the other copies") { calendar.perform(.ignoreCopies) }.buttonStyle(.link)
                                .help("Shows only the newest copy of this event. Nothing on the server changes.")
                        }
                        .font(.callout).foregroundStyle(Color.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(9).background(Color.amber.opacity(0.4), in: .rect(cornerRadius: 9))
                    }
                    Text(event.title.isEmpty ? "(No title)" : event.title).font(.title2.bold()).strikethrough(event.cancelled || one?.removal != nil).textSelection(.enabled)
                    if event.cancelled { Label("Cancelled", systemImage: "xmark.circle.fill").foregroundStyle(Color.rose) }
                    row("clock") {
                        Text(EventWords.when(event))
                        if let other = EventWords.elsewhere(event) { Text(other).foregroundStyle(.secondary) }
                        if let rule = event.rule { Text(rule.summary(from: event.start)).foregroundStyle(.secondary) }
                    }
                    if !event.place.isEmpty { row("mappin.and.ellipse") { Text(EventWords.linked(event.place)).textSelection(.enabled) } }
                    if calendar.link(event) != nil {
                        Button { calendar.perform(.link) } label: { Label("Open link", systemImage: "video") }.help(CalendarAction.link.hint)
                    }
                    if !event.guests.isEmpty { people }
                    if !event.reminders.isEmpty { row("bell") { Text(event.reminders.map(EventWords.reminder).joined(separator: ", ")) } }
                    if let one, let info = calendar.calendars.first(where: { $0.url == one.calendar }) {
                        row("calendar") {
                            Text(info.name + (event.isPrivate ? " · Private" : "") + (event.busy ? "" : " · Shown as free"))
                            if !info.writable { Text("You can only read this calendar.").foregroundStyle(.secondary) }
                            if one.copies > 1 {
                                Text("\(one.copies) copies on the server. Sudora shows one.").foregroundStyle(.secondary)
                                    .help("“Clean up duplicate copies” in the commands removes the extra ones.")
                            }
                        }
                    }
                    if !event.notes.isEmpty {
                        Divider()
                        Text(EventWords.linked(event.notes)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            actions.padding(14)
        }
    }

    private func row(_ symbol: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(Color.deepTurquoise).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) { content() }
        }
    }

    private func banner(_ update: CalendarUpdate) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(update.headline, systemImage: update.symbol).fontWeight(.medium)
            if let warning = update.warning { Label(warning, systemImage: "exclamationmark.triangle.fill") }
        }
        .foregroundStyle(Color.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .background(update.warning == nil ? Color.paleTurquoise.opacity(0.7) : Color.amber.opacity(0.45), in: .rect(cornerRadius: 10))
    }

    private var people: some View {
        row("person.2") {
            if let organizer = event.organizer { Text("Organized by \(organizer.label)").foregroundStyle(.secondary) }
            ForEach(event.guests) { guest in
                HStack(spacing: 6) {
                    Image(systemName: guest.status.symbol).foregroundStyle(guest.status.color)
                    Text(guest.address.label).lineLimit(1)
                    Text(guest.status.word + (guest.optional ? " · Optional" : "")).font(.caption).foregroundStyle(.secondary)
                }
                .help(guest.address.full)
            }
        }
    }

    private func button(_ action: CalendarAction, _ name: String, _ symbol: String, on: Bool = false) -> some View {
        Button { calendar.perform(action) } label: { Label(name, systemImage: symbol).fontWeight(on ? .bold : .regular) }
            .disabled(!calendar.canPerform(action)).help(action.hint)
            .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var answers: some View {
        let mine = calendar.update == nil ? event.guest(calendar.me)?.status : nil
        return HStack {
            button(.accept, "Yes", mine == .accepted ? "checkmark.circle.fill" : "checkmark", on: mine == .accepted)
            button(.maybe, "Maybe", mine == .tentative ? "questionmark.circle.fill" : "questionmark", on: mine == .tentative)
            button(.decline, "No", mine == .declined ? "xmark.circle.fill" : "xmark", on: mine == .declined)
        }
    }

    @ViewBuilder private var actions: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let update = calendar.update {
                switch update.kind {
                case .invitation, .changed: answers
                case .cancelled: Button("Remove from calendar") { calendar.apply(update) }.disabled(Stage.current == .reading)
                case .reply: Button("Update the guest list") { calendar.apply(update) }.disabled(Stage.current == .reading)
                case .proposal: button(.write, "Write to everyone", "envelope")
                }
                Button("Dismiss") { calendar.perform(.delete) }.buttonStyle(.link)
            } else if let one {
                if calendar.canAnswer(one) { answers }
                HStack {
                    button(.edit, "Edit", "pencil")
                    button(.delete, "Delete", "trash")
                    if !calendar.others(event).isEmpty { button(.write, "Write", "envelope") }
                }
            }
        }
        .buttonStyle(.glass)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@MainActor
struct EventEditor: View {
    @State var edit: CalendarStore.Editing
    @ObservedObject var calendar: CalendarStore
    @State private var guest = ""
    @State private var suggestions: [Address] = []
    @State private var choice = 0
    @State private var people: [Availability] = []
    @State private var overlaps: [Occurrence] = []
    @State private var problem: String?
    @FocusState private var focus: Field?

    private enum Field { case title, place, guest, notes }
    private var hosted: Bool { edit.event.isOrganized(by: calendar.me) }
    private var event: CalendarEvent { edit.event }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if edit.original?.repeats == true {
                        Label(edit.scope == .one ? "Changing this event only" : edit.scope == .following ? "Changing this and following events" : "Changing all events", systemImage: "repeat")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if !hosted {
                        Text("\(event.organizer?.label ?? "Someone else") organizes this event, so only your own settings can change.").font(.callout).foregroundStyle(.secondary)
                    }
                    Group {
                        TextField("Title", text: $edit.event.title).font(.title3.weight(.semibold)).focused($focus, equals: .title)
                        TextField("Place or link", text: $edit.event.place).focused($focus, equals: .place)
                        times
                        if edit.scope != .one { repeats }
                    }
                    .disabled(!hosted)
                    if hosted { guests }
                    if !event.guests.isEmpty, !event.start.allDay, !people.isEmpty { freeTimes }
                    reminders
                    Picker("Calendar", selection: $edit.calendar) {
                        ForEach(calendar.writable) { Text($0.name).tag($0.url) }
                    }
                    .disabled(edit.original?.repeats == true && edit.scope != .all)
                    HStack(spacing: 18) {
                        Toggle("Show as busy", isOn: $edit.event.busy)
                        Toggle("Private", isOn: $edit.event.isPrivate)
                    }
                    TextField("Notes", text: $edit.event.notes, axis: .vertical).lineLimit(4...14).focused($focus, equals: .notes).disabled(!hosted)
                }
                .textFieldStyle(.roundedBorder)
                .padding(20)
            }
            if let problem { Label(problem, systemImage: "xmark.octagon.fill").foregroundStyle(Color.rose).padding(.horizontal, 16).padding(.vertical, 6) }
            Divider()
            HStack {
                Button("Cancel") { perform(.close) }.help(EventAction.close.hint)
                Spacer()
                Button("Queue to sync (\(EventAction.queue.key))") { perform(.queue) }
                    .buttonStyle(.borderedProminent)
                    .help("The event waits here until you press \(CalendarAction.sync.key) to sync it and send any invitations.")
            }
            .padding(14)
        }
        .onAppear { calendar.editor = (can: { $0 != .useFreeTime || freeTimes.canUseNext }, perform: perform) }
        .task {
            for delay in [0, 60, 200] {
                try? await Task.sleep(for: .milliseconds(delay))
                if Task.isCancelled || focus != nil { return }
                focus = .title
            }
        }
        .task(id: check) {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            overlaps = await calendar.overlapping(event)
        }
        .task(id: Day(day: Calendar.current.startOfDay(for: event.start.date), guests: event.guests.map(\.id))) {
            guard !event.guests.isEmpty else { people = []; return }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let day = Calendar.current.startOfDay(for: event.start.date)
            let found = await calendar.availability(of: calendar.others(event), in: day..<day.addingTimeInterval(15 * 86400), except: event.uid)
            if !Task.isCancelled { people = found }
        }
    }

    private var freeTimes: FreeTimes { FreeTimes(event: $edit.event, people: people) }

    private func perform(_ action: EventAction) {
        switch action {
        case .queue: finish()
        case .close: if suggestions.isEmpty { calendar.editing = nil } else { suggestions = [] }
        case .useFreeTime: freeTimes.useNext()
        case .commands: calendar.panel = .commands
        }
    }

    private struct Day: Equatable { let day: Date, guests: [String] }
    private struct Check: Equatable { let start: Date, end: Date, guests: [String] }
    private var check: Check { Check(start: event.start.date, end: event.end.date, guests: event.guests.map(\.id)) }

    private var starts: Binding<Date> {
        Binding { event.start.date } set: { new in
            let length = event.end.date.timeIntervalSince(event.start.date), old = event.start
            edit.event.start.date = new
            edit.event.end.date = event.start.allDay ? Calendar.current.date(byAdding: .day, value: Int((length / 86400).rounded()), to: new)! : new.addingTimeInterval(length)
            guard edit.original == nil, var rule = event.rule else { return }
            if rule.isOrdinal { let end = rule.end, every = rule.interval; rule = .monthly(onWeekdayOf: event.start); (rule.end, rule.interval) = (end, every) }
            else if rule.weekdays == [weekday(old)] { rule.weekdays = [weekday(event.start)] }
            edit.event.rule = rule
        }
    }

    private var ends: Binding<Date> {
        Binding { event.start.allDay ? event.end.adding(-86400).date : event.end.date } set: { new in
            edit.event.end.date = event.start.allDay ? Calendar.current.date(byAdding: .day, value: 1, to: new)! : new
        }
    }

    private func weekday(_ time: EventTime) -> Int { EventTime.calendar(time.zone).component(.weekday, from: time.date) }

    private var times: some View {
        let parts: DatePickerComponents = event.start.allDay ? [.date] : [.date, .hourAndMinute]
        return VStack(alignment: .leading, spacing: 9) {
            Toggle("All day", isOn: Binding { event.start.allDay } set: { on in
                let start = event.start.keepingClock(in: on ? nil : .current, allDay: on)
                edit.event.start = start
                edit.event.end = on ? start.adding(86400) : start.adding(3600)
            })
            DatePicker("Starts", selection: starts, displayedComponents: parts)
            DatePicker("Ends", selection: ends, in: event.start.date..., displayedComponents: parts)
            if !event.start.allDay {
                Picker("Time zone", selection: Binding { event.start.zone ?? .current } set: { zone in
                    edit.event.start = event.start.keepingClock(in: zone, allDay: false)
                    edit.event.end = event.end.keepingClock(in: zone, allDay: false)
                }) {
                    ForEach(zones, id: \.identifier) { Text($0.identifier.replacingOccurrences(of: "_", with: " ")).tag($0) }
                }
            }
            if !overlaps.isEmpty {
                Label("Overlaps with " + overlaps.prefix(3).map { $0.event.title.isEmpty ? "(No title)" : $0.event.title }.joined(separator: ", ")
                      + (overlaps.count > 3 ? " and \(overlaps.count - 3) more" : ""), systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .environment(\.timeZone, event.start.zone ?? .current)
    }

    private var zones: [TimeZone] {
        let here = [TimeZone.current, event.start.zone].compactMap(\.self)
        let all = TimeZone.knownTimeZoneIdentifiers.compactMap(TimeZone.init(identifier:))
        return here.reduce(into: []) { if !$0.contains($1) { $0.append($1) } } + all.filter { !here.contains($0) }
    }

    private enum Pattern: Hashable { case never, daily, weekdays, weekly, monthly, ordinal, yearly, other }

    private var pattern: Binding<Pattern> {
        Binding {
            guard let rule = event.rule else { return .never }
            guard rule.isSimple else { return .other }
            switch rule.frequency {
            case .daily: return .daily
            case .weekly: return rule.weekdays == Set(2...6) && rule.interval == 1 ? .weekdays : .weekly
            case .monthly: return rule.isOrdinal ? .ordinal : .monthly
            case .yearly: return .yearly
            case nil: return .other
            }
        } set: { choice in
            let end = event.rule?.end ?? .never
            var rule: Repeat?
            switch choice {
            case .never: break
            case .other: return
            case .daily: rule = Repeat(.daily)
            case .weekdays: rule = Repeat(.weekly); rule?.weekdays = Set(2...6)
            case .weekly: rule = Repeat(.weekly); rule?.weekdays = [weekday(event.start)]
            case .monthly: rule = Repeat(.monthly)
            case .ordinal: rule = .monthly(onWeekdayOf: event.start)
            case .yearly: rule = Repeat(.yearly)
            }
            rule?.end = end
            edit.event.rule = rule
        }
    }

    private enum Finish: Hashable { case never, on, after }

    private var repeats: some View {
        VStack(alignment: .leading, spacing: 9) {
            Picker("Repeats", selection: pattern) {
                Text("Never").tag(Pattern.never)
                Text("Every day").tag(Pattern.daily)
                Text("Every weekday").tag(Pattern.weekdays)
                Text("Weekly").tag(Pattern.weekly)
                Text("Monthly on this date").tag(Pattern.monthly)
                Text(Repeat.monthly(onWeekdayOf: event.start).summary(from: event.start).replacingOccurrences(of: "Every month", with: "Monthly")).tag(Pattern.ordinal)
                Text("Yearly").tag(Pattern.yearly)
                if pattern.wrappedValue == .other { Text(event.rule?.summary(from: event.start) ?? "Custom").tag(Pattern.other) }
            }
            if let rule = event.rule, pattern.wrappedValue != .other {
                if pattern.wrappedValue != .weekdays {
                    Stepper("Every \(rule.interval) \(unit(rule))\(rule.interval == 1 ? "" : "s")", value: Binding { rule.interval } set: { edit.event.rule?.interval = $0 }, in: 1...99)
                }
                if pattern.wrappedValue == .weekly {
                    HStack(spacing: 4) {
                        ForEach(1...7, id: \.self) { day in
                            let days = rule.weekdays.isEmpty ? [weekday(event.start)] : rule.weekdays
                            Toggle(Calendar.current.veryShortWeekdaySymbols[day - 1], isOn: Binding { days.contains(day) } set: { on in
                                let next = on ? days.union([day]) : days.subtracting([day])
                                if !next.isEmpty { edit.event.rule?.weekdays = next }
                            })
                            .toggleStyle(.button)
                            .accessibilityLabel(Calendar.current.weekdaySymbols[day - 1])
                        }
                    }
                }
                Picker("Ends", selection: Binding<Finish> {
                    switch rule.end { case .never: .never; case .on: .on; case .after: .after }
                } set: { choice in
                    edit.event.rule?.end = switch choice {
                    case .never: .never
                    case .on: .on(Calendar.current.date(byAdding: .month, value: 3, to: event.start.date)!)
                    case .after: .after(10)
                    }
                }) {
                    Text("Never").tag(Finish.never)
                    Text("On a date").tag(Finish.on)
                    Text("After a number of times").tag(Finish.after)
                }
                switch rule.end {
                case .never: EmptyView()
                case .on(let date):
                    DatePicker("Last date", selection: Binding { date } set: { day in
                        let last = EventTime.calendar(event.start.zone).date(bySettingHour: 23, minute: 59, second: 59, of: day) ?? day
                        edit.event.rule?.end = .on(last)
                    }, in: event.start.date..., displayedComponents: [.date])
                case .after(let count):
                    Stepper("\(count) times", value: Binding { count } set: { edit.event.rule?.end = .after($0) }, in: 1...999)
                }
            }
        }
    }

    private func unit(_ rule: Repeat) -> String {
        switch rule.frequency { case .daily: "day"; case .weekly: "week"; case .monthly: "month"; default: "year" }
    }

    private var reminders: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Reminders")
            VStack(alignment: .leading, spacing: 5) {
                ForEach(event.reminders, id: \.self) { minutes in
                    HStack(spacing: 6) {
                        Text(EventWords.reminder(minutes))
                        Button { edit.event.reminders.removeAll { $0 == minutes } } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Remove reminder")
                    }
                }
                Menu("Add reminder") {
                    ForEach([0, 5, 10, 15, 30, 60, 120, 1440, 2880, 10080].filter { !event.reminders.contains($0) }, id: \.self) { minutes in
                        Button(EventWords.reminder(minutes)) { edit.event.reminders = (event.reminders + [minutes]).sorted() }
                    }
                }
                .fixedSize()
            }
        }
    }

    private var guests: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Invite people", text: $guest).focused($focus, equals: .guest)
                .onSubmit { if suggestions.indices.contains(choice) { add([suggestions[choice]]) } else { addTyped() } }
                .onKeyPress(.upArrow) { choice = max(0, choice - 1); return suggestions.isEmpty ? .ignored : .handled }
                .onKeyPress(.downArrow) { choice = min(max(0, suggestions.count - 1), choice + 1); return suggestions.isEmpty ? .ignored : .handled }
                .onChange(of: guest) {
                    let text = guest.trimmingCharacters(in: .whitespaces)
                    if text.hasSuffix(",") { addTyped(); return }
                    guard !text.isEmpty else { suggestions = []; return }
                    Task {
                        let found = await calendar.mail.people(text)
                        guard text == guest.trimmingCharacters(in: .whitespaces) else { return }
                        (suggestions, choice) = (Array(found.prefix(5)), 0)
                    }
                }
            if focus == .guest {
                ForEach(Array(suggestions.enumerated()), id: \.element) { i, person in
                    Button { add([person]) } label: { Text(person.full).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading) }
                        .buttonStyle(.plain).padding(.horizontal, 6).padding(.vertical, 3)
                        .background(i == choice ? Color.paleTurquoise.opacity(0.6) : .clear, in: .rect(cornerRadius: 5))
                }
            }
            ForEach(event.guests.filter { !calendar.me.contains($0.id) }) { guest in
                HStack(spacing: 6) {
                    Image(systemName: guest.status.symbol).foregroundStyle(guest.status.color)
                    Text(guest.address.label).lineLimit(1).help(guest.address.full)
                    Spacer(minLength: 4)
                    Button { edit.event.guests.removeAll { $0.id == guest.id } } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Remove \(guest.address.label)")
                }
            }
        }
    }

    private func add(_ people: [Address]) {
        for person in people where person.isValid && !event.guests.contains(where: { $0.id == person.email.lowercased() }) && !calendar.me.contains(person.email.lowercased()) {
            edit.event.guests.append(Guest(person))
        }
        (guest, suggestions) = ("", [])
    }

    private func addTyped() {
        let people = Address.list(guest)
        guard !people.isEmpty, people.allSatisfy(\.isValid) else {
            problem = guest.trimmingCharacters(in: .whitespaces).isEmpty ? nil : "“\(guest)” isn’t an email address."
            return
        }
        problem = nil
        add(people)
    }

    private func finish() {
        if !guest.trimmingCharacters(in: .whitespaces).isEmpty {
            addTyped()
            if problem != nil { return }
        }
        if event.end.date < event.start.date { problem = "The event ends before it starts."; return }
        if !event.guests.isEmpty, calendar.own.email.isEmpty { problem = "Sign in to a mail account to invite people."; return }
        calendar.finish(edit)
    }
}
