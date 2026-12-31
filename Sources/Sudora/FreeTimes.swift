import SudoraCore
import SwiftUI

@MainActor
struct FreeTimes: View {
    @Binding var event: CalendarEvent
    let people: [Availability]

    private var start: Date { event.start.date }
    private var end: Date { max(event.end.date, start.addingTimeInterval(900)) }
    private var known: [Availability] { people.filter { $0.source != .unknown } }
    private var next: Date? { Availability.nextTime(from: max(start, .now), length: end.timeIntervalSince(start), for: known) }

    private var clashes: Bool { people.contains { !$0.clashes(start, end).isEmpty } }
    var canUseNext: Bool { !event.guests.isEmpty && !event.start.allDay && clashes && next != nil }

    func useNext() {
        guard let next else { return }
        let length = event.end.date.timeIntervalSince(start)
        event.start.date = next
        event.end.date = next.addingTimeInterval(length)
    }

    private var span: Range<Date> {
        let dates = Calendar.current, day = dates.startOfDay(for: start)
        let opens = dates.date(bySettingHour: min(8, dates.component(.hour, from: start)), minute: 0, second: 0, of: day)!
        let closes = max(dates.date(bySettingHour: 18, minute: 0, second: 0, of: day)!, end)
        return opens..<max(closes, opens.addingTimeInterval(3600))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Who’s free " + start.formatted(.dateTime.weekday(.wide).month().day())).font(.headline)
            hours
            ForEach(people) { person in lane(person) }
            if clashes {
                if let next {
                    Button("Use \(next.formatted(.dateTime.weekday(.abbreviated).month().day().hour().minute())) (\(EventAction.useFreeTime.key))", action: useNext)
                        .help(known.count == people.count ? "The next weekday time between 9 and 5 when everyone is free"
                              : "The next weekday time between 9 and 5 when everyone whose schedule you can see is free")
                } else { Text("No shared free time between 9 and 5 in the next two weeks.").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    private func place(_ date: Date, _ width: CGFloat) -> CGFloat {
        let all = span.upperBound.timeIntervalSince(span.lowerBound)
        return width * min(1, max(0, date.timeIntervalSince(span.lowerBound) / all))
    }

    private var hours: some View {
        GeometryReader { area in
            ForEach(Array(stride(from: span.lowerBound, to: span.upperBound, by: 7200)), id: \.self) { hour in
                Text(hour.formatted(.dateTime.hour())).font(.caption2).foregroundStyle(.secondary).fixedSize().offset(x: place(hour, area.size.width))
            }
        }
        .frame(height: 13).accessibilityHidden(true)
    }

    private func hours(_ time: Availability.Time) -> String {
        time.start.formatted(date: .omitted, time: .shortened) + " – " + time.end.formatted(date: .omitted, time: .shortened)
    }

    private func block(_ time: Availability.Time, _ width: CGFloat) -> some View {
        let x = place(time.start, width), length = max(2, place(time.end, width) - x - 1)
        let color: Color = time.overlaps(start, end) ? .rose : .gray.opacity(0.55)
        return RoundedRectangle(cornerRadius: 2).fill(color).frame(width: length).offset(x: x)
            .help(time.title.isEmpty ? hours(time) : time.title + ", " + hours(time))
    }

    private func lane(_ person: Availability) -> some View {
        let clashes = person.clashes(start, end), name = person.source == .own ? "You" : person.address.label
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Text(name).font(.callout).lineLimit(1)
                Spacer(minLength: 4)
                Label(state(person, clashes), systemImage: clashes.isEmpty ? person.source == .unknown ? "questionmark.circle" : "checkmark.circle" : "exclamationmark.circle.fill")
                    .font(.caption).lineLimit(1).foregroundStyle(clashes.isEmpty ? person.source == .unknown ? Color.secondary : .deepTurquoise : .rose)
            }
            GeometryReader { area in
                RoundedRectangle(cornerRadius: 3).fill(Color.gray.opacity(0.1))
                ForEach(person.times.filter { $0.overlaps(span.lowerBound, span.upperBound) }, id: \.self) { block($0, area.size.width) }
                let x = place(start, area.size.width)
                RoundedRectangle(cornerRadius: 3).strokeBorder(Color.deepTurquoise, lineWidth: 2).frame(width: max(4, place(end, area.size.width) - x)).offset(x: x)
            }
            .frame(height: 16)
            let days = person.days.filter { $0.overlaps(start, end) }
            if !days.isEmpty { Text("All day: " + days.map(\.title).joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(name): \(state(person, clashes))")
    }

    private func state(_ person: Availability, _ clashes: [Availability.Time]) -> String {
        if let first = clashes.first {
            return "Busy " + hours(first)
        }
        return switch person.source {
        case .own, .server: "Free"
        case .shared: "Nothing on their shared calendar"
        case .unknown: "Schedule not shared"
        }
    }
}
