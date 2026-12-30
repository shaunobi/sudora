import SudoraCore
import SwiftUI

extension CalendarStore {
    func color(_ calendar: URL) -> Color {
        guard let text = calendars.first(where: { $0.url == calendar })?.color?.dropFirst(), let value = UInt32(text.prefix(6), radix: 16) else { return .turquoise }
        return Color(red: Double(value >> 16 & 255) / 255, green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255)
    }
}

@MainActor
struct EventLabel: View {
    let one: Occurrence
    @ObservedObject var calendar: CalendarStore
    var tall = false

    private var event: CalendarEvent { one.event }
    private var mine: Guest.Status? { event.isOrganized(by: calendar.me) ? nil : event.guest(calendar.me)?.status }
    private var off: Bool { event.cancelled || mine == .declined || one.removal != nil }

    private var doubtful: Bool { one.disagreement?.inNewest == false }

    private var symbol: String? {
        if one.queued { return "clock.badge.checkmark" }
        if one.disagreement != nil { return "exclamationmark.triangle.fill" }
        if event.cancelled { return "xmark.circle" }
        switch mine {
        case .waiting: return "questionmark.circle"
        case .tentative: return "questionmark"
        default: return nil
        }
    }

    var body: some View {
        let color = calendar.color(one.calendar), selected = calendar.selection?.id == one.id
        HStack(alignment: tall ? .top : .center, spacing: 5) {
            RoundedRectangle(cornerRadius: 1.5).fill(color).frame(width: 3)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 3) {
                    if let symbol { Image(systemName: symbol).font(.caption2) }
                    Text(event.title.isEmpty ? "(No title)" : event.title).fontWeight(.medium).strikethrough(off).lineLimit(tall ? 2 : 1)
                }
                if tall {
                    Text(event.start.date.formatted(date: .omitted, time: .shortened) + (event.place.isEmpty ? "" : " · " + event.place)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .font(.caption)
        .foregroundStyle(Color.ink.opacity(off ? 0.5 : 1))
        .padding(.vertical, 2).padding(.leading, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: tall ? .topLeading : .leading)
        .background(mine == .waiting || off || doubtful ? Color.white : selected ? color.opacity(0.42) : color.opacity(0.17), in: .rect(cornerRadius: 5))
        .background(.white, in: .rect(cornerRadius: 5))
        .overlay {
            RoundedRectangle(cornerRadius: 5)
                .strokeBorder(selected ? Color.deepTurquoise : color.opacity(mine == .waiting || doubtful ? 0.8 : 0.25),
                              style: StrokeStyle(lineWidth: selected ? 2 : 1, dash: (mine == .waiting || doubtful) && !selected ? [4, 3] : []))
        }
        .clipShape(.rect(cornerRadius: 5))
        .contentShape(.rect)
        .help(tip)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tip)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { calendar.select(one) }
    }

    private var tip: String {
        let time = event.start.allDay ? "All day" : (one.start..<max(one.end, one.start)).formatted(date: .omitted, time: .shortened)
        let state = one.queued ? "Waiting to be saved" : event.cancelled ? "Cancelled" : one.removal != nil ? "Removed" : mine == .waiting ? "Not answered" : mine == .tentative ? "Maybe" : mine == .declined ? "Declined" : ""
        return [event.title.isEmpty ? "(No title)" : event.title, time, event.place, state, one.disagreement == nil ? "" : "Copies disagree"].filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

@MainActor
struct TimeGrid: View {
    let days: [Date]
    @ObservedObject var calendar: CalendarStore
    @State private var drag: (id: String, by: CGSize, resizing: Bool)?
    @State private var drawing: (day: Int, from: CGFloat, to: CGFloat)?

    private let hour: CGFloat = 50, gutter: CGFloat = 58
    private var dates: Calendar { .current }

    private func next(_ day: Date) -> Date { dates.date(byAdding: .day, value: 1, to: day)! }
    private func isLong(_ one: Occurrence) -> Bool { one.event.start.allDay || one.end.timeIntervalSince(one.start) >= 86400 }

    private func minutes(_ date: Date, in day: Date) -> Int {
        if date <= day { return 0 }
        if date >= next(day) { return 1440 }
        let p = dates.dateComponents([.hour, .minute], from: date)
        return p.hour! * 60 + p.minute!
    }

    private func time(_ day: Date, _ minutes: Int) -> Date {
        minutes >= 1440 ? next(day) : dates.date(bySettingHour: max(0, minutes) / 60, minute: max(0, minutes) % 60, second: 0, of: day) ?? day
    }

    private func snapped(_ y: CGFloat) -> Int { min(1440, max(0, Int((y / hour * 4).rounded()) * 15)) }

    var body: some View {
        GeometryReader { area in
            let width = max(40, (area.size.width - gutter) / CGFloat(days.count))
            VStack(spacing: 0) {
                heading(width)
                allDay(width)
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        ZStack(alignment: .topLeading) {
                            lines
                            ForEach(Array(days.enumerated()), id: \.element) { i, day in
                                column(day, i, width).frame(width: width, height: hour * 24, alignment: .topLeading).offset(x: gutter + CGFloat(i) * width)
                                    .zIndex(drag != nil && calendar.shown.contains { $0.id == drag?.id && dates.isDate($0.start, inSameDayAs: day) } ? 1 : 0)
                            }
                            now(width)
                        }
                        .frame(height: hour * 24, alignment: .topLeading)
                    }
                    .onAppear { proxy.scrollTo(7, anchor: UnitPoint(x: 0, y: 0.02)) }
                    .onChange(of: calendar.selection?.id) {
                        guard let one = calendar.selection, !isLong(one), days.contains(where: { dates.isDate(one.start, inSameDayAs: $0) }) else { return }
                        let first = dates.component(.hour, from: one.start)
                        if first < 7 || first > 16 { withAnimation { proxy.scrollTo(max(0, first - 1), anchor: .top) } }
                    }
                }
            }
        }
    }

    private func heading(_ width: CGFloat) -> some View {
        HStack(spacing: 0) {
            Text("W\(dates.component(.weekOfYear, from: days[0]))").font(.caption).foregroundStyle(.secondary).frame(width: gutter)
                .accessibilityLabel("Week \(dates.component(.weekOfYear, from: days[0]))")
            ForEach(days, id: \.self) { day in
                let today = dates.isDateInToday(day)
                HStack(spacing: 6) {
                    Text(day.formatted(.dateTime.weekday(.abbreviated))).foregroundStyle(.secondary)
                    Text(day.formatted(.dateTime.day())).fontWeight(.semibold).foregroundStyle(Color.ink)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(today ? Color.turquoise : .clear, in: .capsule)
                }
                .lineLimit(1).minimumScaleFactor(0.6)
                .frame(width: width, height: 34)
                .contentShape(.rect)
                .onTapGesture { calendar.go(to: day); calendar.show(.day) }
            }
        }
        .font(.callout)
    }

    @ViewBuilder private func allDay(_ width: CGFloat) -> some View {
        let long = calendar.shown.filter(isLong)
        let spans = long.map { one -> Range<Int> in
            let first = days.lastIndex { $0 <= one.start } ?? 0
            let last = days.lastIndex { $0 < one.end } ?? first
            return first..<max(first, last) + 1
        }
        let slots = CalendarLayout.columns(spans)
        let lanes = (slots.map(\.column).max() ?? -1) + 1
        HStack(alignment: .top, spacing: 0) {
            Text("All day").font(.caption).foregroundStyle(.secondary).frame(width: gutter, height: 24)
            ScrollView {
                ZStack(alignment: .topLeading) {
                    HStack(spacing: 0) {
                        ForEach(days, id: \.self) { day in
                            Color.clear.contentShape(.rect).onTapGesture(count: 2) { calendar.create(from: day, allDay: true) }
                        }
                    }
                    ForEach(Array(long.enumerated()), id: \.element.id) { i, one in
                        EventLabel(one: one, calendar: calendar)
                            .frame(width: max(10, width * CGFloat(spans[i].count) - 4), height: 20)
                            .offset(x: CGFloat(spans[i].lowerBound) * width + 2, y: CGFloat(slots[i].column) * 22 + 2)
                            .onTapGesture { calendar.select(one) }
                    }
                }
                .frame(height: CGFloat(max(1, lanes)) * 22 + 4, alignment: .topLeading)
            }
            .scrollDisabled(lanes <= 4)
            .frame(height: CGFloat(min(4, max(1, lanes))) * 22 + 4)
        }
    }

    private var lines: some View {
        VStack(spacing: 0) {
            ForEach(0..<24, id: \.self) { i in
                HStack(alignment: .top, spacing: 8) {
                    Text(i == 0 ? "" : time(days[0], i * 60).formatted(.dateTime.hour()))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: gutter - 8, alignment: .trailing).offset(y: -7)
                    VStack(spacing: 0) { Divider(); Spacer(minLength: 0) }
                }
                .frame(height: hour)
                .id(i)
            }
        }
        .accessibilityHidden(true)
    }

    private func now(_ width: CGFloat) -> some View {
        TimelineView(.everyMinute) { moment in
            if let i = days.firstIndex(where: { dates.isDate(moment.date, inSameDayAs: $0) }) {
                HStack(spacing: 0) {
                    Circle().fill(Color.rose).frame(width: 7, height: 7)
                    Rectangle().fill(Color.rose).frame(height: 1.5)
                }
                .frame(width: width + 3)
                .offset(x: gutter + CGFloat(i) * width - 3, y: CGFloat(minutes(moment.date, in: days[i])) / 60 * hour - 3.5)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func column(_ day: Date, _ index: Int, _ width: CGFloat) -> some View {
        let events = calendar.shown.filter { !isLong($0) && $0.start < next(day) && max($0.end, $0.start.addingTimeInterval(60)) > day }
        let spans = events.map { one -> Range<Int> in
            let first = minutes(one.start, in: day)
            return first..<max(first + 26, minutes(one.end, in: day))
        }
        let slots = CalendarLayout.columns(spans)
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(dates.isDateInToday(day) ? Color.paleTurquoise.opacity(0.18) : dates.isDateInWeekend(day) ? Color.ink.opacity(0.025) : .clear)
                .overlay(alignment: .leading) { Rectangle().fill(Color.secondary.opacity(0.15)).frame(width: 1) }
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 5)
                    .onChanged { drawing = (index, $0.startLocation.y, $0.location.y) }
                    .onEnded { value in
                        drawing = nil
                        let a = snapped(min(value.startLocation.y, value.location.y)), b = snapped(max(value.startLocation.y, value.location.y))
                        calendar.create(from: time(day, a), to: time(day, max(a + 15, b)))
                    })
                .onTapGesture(count: 2, coordinateSpace: .local) { point in
                    let start = Int(point.y / hour * 2) * 30
                    calendar.create(from: time(day, start), to: time(day, start + 60))
                }
                .onTapGesture { calendar.select(nil) }
            if let drawing, drawing.day == index {
                let a = snapped(min(drawing.from, drawing.to)), b = snapped(max(drawing.from, drawing.to))
                RoundedRectangle(cornerRadius: 5).fill(Color.turquoise.opacity(0.35)).frame(height: CGFloat(max(15, b - a)) / 60 * hour)
                    .offset(y: CGFloat(a) / 60 * hour).padding(.horizontal, 2).allowsHitTesting(false)
            }
            ForEach(Array(events.enumerated()), id: \.element.id) { i, one in
                block(one, spans[i], slots[i], day, index, width)
            }
        }
    }

    private func block(_ one: Occurrence, _ span: Range<Int>, _ slot: CalendarLayout.Slot, _ day: Date, _ index: Int, _ width: CGFloat) -> some View {
        let room = (width - 6) / CGFloat(slot.columns)
        let moving = drag?.id == one.id ? drag : nil
        let height = CGFloat(span.count) / 60 * hour - 2 + (moving?.resizing == true ? moving!.by.height : 0)
        let movable = calendar.canChange(one) && one.event.isOrganized(by: calendar.me)
        return EventLabel(one: one, calendar: calendar, tall: height > 34)
            .frame(width: max(8, room - 2), height: max(18, height))
            .overlay(alignment: .bottom) {
                if movable {
                    Color.clear.frame(height: 6).contentShape(.rect).pointerStyle(.rowResize)
                        .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
                            .onChanged { drag = (one.id, $0.translation, true) }
                            .onEnded { value in
                                drag = nil
                                calendar.move(one, to: one.start, end: time(day, max(span.lowerBound + 15, snapped(CGFloat(minutes(one.end, in: day)) / 60 * hour + value.translation.height))))
                            })
                }
            }
            .opacity(moving == nil ? 1 : 0.8)
            .offset(x: 3 + CGFloat(slot.column) * room + (moving?.resizing == false ? moving!.by.width : 0),
                    y: CGFloat(span.lowerBound) / 60 * hour + 1 + (moving?.resizing == false ? moving!.by.height : 0))
            .onTapGesture(count: 2) { calendar.select(one); calendar.perform(.edit) }
            .simultaneousGesture(TapGesture().onEnded { calendar.select(one) })
            .gesture(DragGesture(minimumDistance: 5, coordinateSpace: .global)
                .onChanged { if movable { drag = (one.id, $0.translation, false) } }
                .onEnded { value in
                    guard movable else { return }
                    drag = nil
                    let target = days[min(days.count - 1, max(0, index + Int((value.translation.width / width).rounded())))]
                    let start = time(target, min(1425, snapped(CGFloat(span.lowerBound) / 60 * hour + value.translation.height)))
                    calendar.move(one, to: start, end: start.addingTimeInterval(one.end.timeIntervalSince(one.start)))
                })
    }
}

@MainActor
struct MonthGrid: View {
    @ObservedObject var calendar: CalendarStore

    var body: some View {
        let dates = Calendar.current, days = CalendarLayout.grid(around: calendar.date)
        GeometryReader { area in
            let gutter: CGFloat = 34, width = (area.size.width - gutter) / 7, height = (area.size.height - 26) / 6
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Color.clear.frame(width: gutter)
                    ForEach(days.prefix(7), id: \.self) { Text($0.formatted(.dateTime.weekday(.abbreviated))).frame(width: width) }
                }
                .font(.callout).foregroundStyle(.secondary).frame(height: 26)
                ForEach(0..<6, id: \.self) { row in
                    HStack(spacing: 0) {
                        Text("W\(dates.component(.weekOfYear, from: days[row * 7]))").font(.caption2).foregroundStyle(.secondary)
                            .frame(width: gutter, height: height, alignment: .top).padding(.top, 6)
                        ForEach(days[row * 7..<row * 7 + 7], id: \.self) { cell($0, height).frame(width: width, height: height) }
                    }
                    .frame(height: height)
                }
            }
        }
    }

    private func cell(_ day: Date, _ height: CGFloat) -> some View {
        let dates = Calendar.current, end = dates.date(byAdding: .day, value: 1, to: day)!
        let events = calendar.shown.filter { $0.start < end && max($0.end, $0.start.addingTimeInterval(1)) > day }
            .sorted { ($0.event.start.allDay ? 0 : 1, $0.start) < ($1.event.start.allDay ? 0 : 1, $1.start) }
        let room = max(1, Int((height - 30) / 20)), fits = events.count <= room ? events.count : max(0, room - 1)
        let inside = dates.isDate(day, equalTo: calendar.date, toGranularity: .month)
        return VStack(alignment: .leading, spacing: 2) {
            Text(day.formatted(.dateTime.day())).font(.callout.weight(dates.isDate(day, inSameDayAs: calendar.date) ? .bold : .regular))
                .foregroundStyle(inside ? Color.ink : .secondary)
                .padding(.horizontal, 6).padding(.vertical, 1)
                .background(dates.isDateInToday(day) ? Color.turquoise : .clear, in: .capsule)
            ForEach(events.prefix(fits)) { one in
                EventLabel(one: one, calendar: calendar).frame(height: 18)
                    .onTapGesture(count: 2) { calendar.select(one); calendar.perform(.edit) }
                    .simultaneousGesture(TapGesture().onEnded { calendar.select(one) })
                    .draggable(one.id)
            }
            if events.count > fits {
                Button("\(events.count - fits) more") { calendar.go(to: day); calendar.show(.day) }.buttonStyle(.link).font(.caption)
            }
            Spacer(minLength: 0)
        }
        .padding(3)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(inside ? Color.white : Color.ink.opacity(0.025))
        .overlay { Rectangle().strokeBorder(Color.secondary.opacity(0.12), lineWidth: 0.5) }
        .contentShape(.rect)
        .onTapGesture(count: 2) { calendar.go(to: day); calendar.create(from: dates.date(bySettingHour: 9, minute: 0, second: 0, of: day)) }
        .dropDestination(for: String.self) { ids, _ in
            guard let one = calendar.loaded.first(where: { $0.id == ids.first }) else { return false }
            let shift = dates.dateComponents([.day], from: dates.startOfDay(for: one.start), to: day).day ?? 0
            guard shift != 0, let start = dates.date(byAdding: .day, value: shift, to: one.start), let end = dates.date(byAdding: .day, value: shift, to: one.end) else { return false }
            calendar.move(one, to: start, end: end)
            return true
        }
    }
}

@MainActor
struct AgendaList: View {
    @ObservedObject var calendar: CalendarStore

    var body: some View {
        let dates = Calendar.current
        let first = calendar.results == nil ? calendar.range.lowerBound : .distantPast
        let days = Dictionary(grouping: calendar.shown) { dates.startOfDay(for: max($0.start, first)) }.sorted { $0.key < $1.key }
        if days.isEmpty {
            Text(calendar.searching ? calendar.query.isEmpty ? "Type to search titles, places, notes and people." : "No events" : "Nothing in the next 60 days")
                .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(days, id: \.key) { day, events in
                            Text(day.formatted(.dateTime.weekday(.wide).day().month(.wide).year()))
                                .font(.headline).foregroundStyle(dates.isDateInToday(day) ? Color.deepTurquoise : .ink).padding(.top, 12)
                            ForEach(events) { one in
                                HStack(spacing: 12) {
                                    Text(one.event.start.allDay ? "All day" : (one.start..<max(one.start, one.end)).formatted(date: .omitted, time: .shortened))
                                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary).frame(width: 150, alignment: .leading)
                                    EventLabel(one: one, calendar: calendar).font(.body).frame(height: 24)
                                }
                                .contentShape(.rect)
                                .onTapGesture { calendar.select(one) }
                                .id(one.id)
                            }
                        }
                    }
                    .padding(.horizontal, 22).padding(.bottom, 20)
                }
                .onChange(of: calendar.selection?.id) { if let id = calendar.selection?.id { proxy.scrollTo(id) } }
            }
        }
    }
}
