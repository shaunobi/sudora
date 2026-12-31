import Foundation
import XCTest
@testable import SudoraCore

final class CalendarTests: XCTestCase {
    static let own = Address(name: "Robin Davis", email: "robin@studio.example")
    static let elena = Address(name: "Elena Park", email: "elena@atlas.example")
    static let bo = Address(name: "Bo", email: "bo@b.example")
    private let place = URL(string: "http://127.0.0.1/personal/")!
    private let west = TimeZone(identifier: "America/Los_Angeles")!
    private let early = Date(timeIntervalSince1970: 1_700_000_000)
    private var year: Range<Date> { time("20260101T000000").date..<time("20270101T000000").date }

    private func time(_ text: String) -> EventTime { EventTime(text, zone: west)! }

    private func event(_ start: String = "20260302T090000", _ end: String = "20260302T093000", rule: String? = nil, guests: [Address] = []) -> CalendarEvent {
        var event = CalendarEvent(start: time(start), end: time(end))
        (event.title, event.rule, event.guests) = ("Plan", rule.flatMap(Repeat.init), guests.map { Guest($0) })
        return event
    }

    private func all(_ meeting: Meeting) -> [Occurrence] { meeting.occurrences(in: year, calendar: place).sorted { $0.start < $1.start } }
    private func starts(_ meeting: Meeting) -> [String] { all(meeting).map { $0.event.start.value() } }

    func testRepeatsFollowTheClockAcrossTimeChanges() {
        let weekly = Meeting(event(rule: "FREQ=WEEKLY;COUNT=3"), own: Self.own)
        XCTAssertEqual(starts(weekly), ["20260302T090000", "20260309T090000", "20260316T090000"])
        XCTAssertEqual(all(weekly).map { $0.end.timeIntervalSince($0.start) }, [1800, 1800, 1800])
        for (rule, wanted) in [
            ("FREQ=MONTHLY;BYDAY=1MO;COUNT=3", ["20260302", "20260406", "20260504"]),
            ("FREQ=MONTHLY;BYDAY=-1FR;UNTIL=20260501T000000Z", ["20260302", "20260327", "20260424"]),
            ("FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,WE;COUNT=4", ["20260302", "20260304", "20260316", "20260318"]),
            ("FREQ=DAILY;UNTIL=20260304T170000Z", ["20260302", "20260303", "20260304"]),
            ("FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1;COUNT=2", ["20260302", "20260331"])
        ] { XCTAssertEqual(starts(Meeting(event(rule: rule), own: Self.own)).map { String($0.prefix(8)) }, wanted, rule) }
        let late = Meeting(event("20260131T090000", "20260131T100000", rule: "FREQ=MONTHLY;COUNT=3"), own: Self.own)
        XCTAssertEqual(starts(late).map { String($0.prefix(8)) }, ["20260131", "20260331", "20260531"])
    }

    func testOverlappingEventsShareTheWidth() {
        let slots = CalendarLayout.columns([540..<600, 570..<660, 600..<630, 700..<730])
        XCTAssertEqual(slots.map(\.column), [0, 1, 0, 0])
        XCTAssertEqual(slots.map(\.columns), [2, 2, 2, 1])
        XCTAssertTrue(CalendarLayout.columns([]).isEmpty)
        var calendar = Calendar(identifier: .gregorian)
        (calendar.timeZone, calendar.firstWeekday) = (west, 1)
        let days = CalendarLayout.grid(around: time("20260315T120000").date, calendar: calendar)
        XCTAssertEqual(days.count, 42)
        XCTAssertEqual([days[0], days[41]].map { EventTime($0, zone: west).value() }, ["20260301T000000", "20260411T000000"])
    }

    func testEditorRepeatsAndTimes() throws {
        XCTAssertEqual(starts(Meeting({ var e = event(); e.rule = .monthly(onWeekdayOf: e.start); return e }(), own: Self.own)).prefix(3).map { String($0.prefix(8)) }, ["20260302", "20260406", "20260504"])
        let last = event("20260330T090000", "20260330T093000")
        XCTAssertEqual(starts(Meeting({ var e = last; e.rule = .monthly(onWeekdayOf: e.start); return e }(), own: Self.own)).prefix(3).map { String($0.prefix(8)) }, ["20260330", "20260427", "20260525"])
        for (rule, simple) in [("FREQ=WEEKLY;BYDAY=MO,WE", true), ("FREQ=MONTHLY;BYDAY=1MO", true), ("FREQ=MONTHLY;BYDAY=MO,TU;BYSETPOS=-1", false), ("FREQ=YEARLY;BYMONTH=3", false)] {
            XCTAssertEqual(try XCTUnwrap(Repeat(rule)).isSimple, simple, rule)
        }
        let east = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let start = time("20260302T090000")
        XCTAssertEqual(start.keepingClock(in: east, allDay: false).value(), "20260302T090000")
        XCTAssertEqual(start.date.timeIntervalSince(start.keepingClock(in: east, allDay: false).date), 10800)
        let day = start.keepingClock(in: nil, allDay: true)
        XCTAssertTrue(day.allDay)
        XCTAssertEqual(day.keepingClock(in: west, allDay: false).value(), "20260302T090000")
    }

    func testAllDayEventsAndZonesSurviveBeingWritten() throws {
        var trip = CalendarEvent(start: EventTime("20260310", zone: nil)!, end: EventTime("20260313", zone: nil)!)
        (trip.title, trip.notes, trip.reminders) = ("Trip; north, \\ back", "One\nTwo", [15, 1440])
        let text = Meeting(trip, own: Self.own).text
        XCTAssertTrue(text.contains("DTSTART;VALUE=DATE:20260310"))
        let back = try XCTUnwrap(Meeting(text)?.main)
        XCTAssertEqual(back, trip)
        let zoned = Meeting(event(), own: Self.own).text
        XCTAssertTrue(zoned.contains("TZID:America/Los_Angeles\r\n"))
        XCTAssertTrue(zoned.contains("RRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=2SU"))
        let odd = zoned.replacingOccurrences(of: "America/Los_Angeles", with: "Customized Time Zone")
        XCTAssertEqual(Meeting(odd)?.main?.start.date, time("20260302T090000").date)
        XCTAssertEqual(Meeting(zoned.replacingOccurrences(of: "America/Los_Angeles", with: "Pacific Standard Time"))?.main?.start.date, time("20260302T090000").date)
    }

    func testChangingOneDateLeavesTheOthers() throws {
        var meeting = Meeting(event(rule: "FREQ=WEEKLY;COUNT=4"), own: Self.own)
        let second = all(meeting)[1]
        var edited = second.event
        (edited.title, edited.start, edited.end) = ("Moved", time("20260310T110000"), time("20260310T120000"))
        XCTAssertNil(meeting.save(edited, from: second, scope: .one, own: Self.own))
        XCTAssertEqual(starts(meeting), ["20260302T090000", "20260310T110000", "20260316T090000", "20260323T090000"])
        XCTAssertEqual(all(meeting).map(\.event.title), ["Plan", "Moved", "Plan", "Plan"])
        XCTAssertTrue(meeting.delete(all(meeting)[2], scope: .one, own: Self.own))
        XCTAssertEqual(starts(meeting).count, 3)
        XCTAssertTrue(meeting.delete(all(meeting)[1], scope: .one, own: Self.own))
        XCTAssertEqual(starts(meeting), ["20260302T090000", "20260323T090000"])
        XCTAssertFalse(meeting.delete(all(meeting)[0], scope: .all, own: Self.own))
    }

    func testChangingFollowingDatesSplitsTheSeries() throws {
        var meeting = Meeting(event(rule: "FREQ=WEEKLY;COUNT=5"), own: Self.own)
        let third = all(meeting)[2]
        var edited = third.event
        (edited.start, edited.end) = (time("20260317T140000"), time("20260317T150000"))
        let split = try XCTUnwrap(meeting.save(edited, from: third, scope: .following, own: Self.own))
        XCTAssertEqual(starts(meeting), ["20260302T090000", "20260309T090000"])
        XCTAssertEqual(starts(split), ["20260317T140000", "20260324T140000", "20260331T140000"])
        XCTAssertNotEqual(split.uid, meeting.uid)
    }

    func testMovingAWholeSeriesKeepsItsChangedDates() throws {
        var meeting = Meeting(event(rule: "FREQ=WEEKLY;BYDAY=MO;COUNT=4"), own: Self.own)
        var special = all(meeting)[1].event
        special.title = "Special"
        _ = meeting.save(special, from: all(meeting)[1], scope: .one, own: Self.own)
        XCTAssertTrue(meeting.delete(all(meeting)[3], scope: .one, own: Self.own))
        let third = all(meeting)[2]
        var edited = third.event
        (edited.start, edited.end) = (time("20260317T100000"), time("20260317T103000"))
        XCTAssertNil(meeting.save(edited, from: third, scope: .all, own: Self.own))
        XCTAssertEqual(starts(meeting).filter { $0.hasSuffix("100000") }, ["20260303T100000", "20260317T100000"])
        XCTAssertEqual(all(meeting).filter { $0.event.title == "Special" }.count, 1)
        XCTAssertEqual(all(meeting).count, 3)
    }

    private func mails(_ old: Meeting?, _ new: Meeting?, own: Address = own) -> [EventMail] { Scheduling.mails(from: old, to: new, own: own, now: early) }

    func testGuestsHearOnlyWhatConcernsThem() throws {
        let first = Meeting(event(rule: "FREQ=WEEKLY;COUNT=4", guests: [Self.elena]), own: Self.own)
        XCTAssertTrue(first.text.contains("SCHEDULE-AGENT=CLIENT"))
        let invitation = mails(nil, first)
        XCTAssertEqual(invitation.map(\.method), [.request])
        XCTAssertEqual(invitation[0].recipients.map(\.email), [Self.elena.email])
        XCTAssertFalse(invitation[0].calendar.contains("SCHEDULE-AGENT"))
        XCTAssertTrue(invitation[0].calendar.contains("METHOD:REQUEST"))

        var second = first
        var edited = all(first)[0].event
        edited.reminders = [10]
        _ = second.save(edited, from: all(first)[0], scope: .all, own: Self.own)
        XCTAssertEqual(mails(first, second), [], "A reminder is private.")
        edited.guests.append(Guest(Self.bo))
        _ = second.save(edited, from: all(first)[0], scope: .all, own: Self.own)
        XCTAssertEqual(mails(first, second).flatMap(\.recipients).map(\.email), [Self.bo.email])

        var third = second
        edited.guests.removeAll { $0.id == Self.elena.email }
        edited.title = "New plan"
        _ = third.save(edited, from: all(second)[0], scope: .all, own: Self.own)
        let told = mails(second, third)
        XCTAssertEqual(told.map(\.method), [.cancel, .request])
        XCTAssertEqual(told.map { $0.recipients.map(\.email) }, [[Self.elena.email], [Self.bo.email]])

        var fourth = third
        XCTAssertTrue(fourth.delete(all(third)[1], scope: .one, own: Self.own))
        let one = mails(third, fourth)
        XCTAssertEqual(one.map(\.method), [.cancel])
        XCTAssertTrue(one[0].calendar.contains("RECURRENCE-ID;TZID=America/Los_Angeles:20260309T090000"))
        XCTAssertEqual(mails(fourth, nil).map(\.method), [.cancel])
        XCTAssertEqual(Scheduling.mails(from: fourth, to: nil, own: Self.own, now: .distantFuture), [], "Nobody hears about old events.")
    }

    func testAnswersGoToTheOrganizerOnce() throws {
        let text = Meeting(event(guests: [Self.own, Self.bo]), own: Self.elena).text
        let invitation = try XCTUnwrap(Meeting(text))
        var answered = invitation
        answered.answer(.accepted, own: Self.own)
        let reply = mails(invitation, answered)
        XCTAssertEqual(reply.map(\.method), [.reply])
        XCTAssertEqual(reply[0].recipients.map(\.email), [Self.elena.email])
        XCTAssertTrue(reply[0].calendar.contains("PARTSTAT=ACCEPTED"))
        XCTAssertFalse(reply[0].calendar.contains(Self.bo.email))
        XCTAssertEqual(mails(answered, answered), [])
        XCTAssertEqual(mails(answered, nil).map(\.subject), ["Declined: Plan"])
    }

    func testChangesFromTwoPlacesCombine() throws {
        let base = Meeting(event(guests: [Self.elena]), own: Self.own)
        let one = all(base)[0]
        var mine = base, theirs = base
        var edited = one.event
        edited.place = "Room 4"
        _ = mine.save(edited, from: one, scope: .all, own: Self.own)
        theirs.record(.accepted, of: Self.elena, at: nil)
        let merged = Meeting.merge(base: base, mine: mine, theirs: theirs)
        XCTAssertFalse(merged.clash)
        XCTAssertEqual(merged.meeting.main?.place, "Room 4")
        XCTAssertEqual(merged.meeting.main?.guest([Self.elena.email])?.status, .accepted)
        var other = one.event
        other.place = "Room 9"
        _ = theirs.save(other, from: one, scope: .all, own: Self.own)
        XCTAssertTrue(Meeting.merge(base: base, mine: mine, theirs: theirs).clash)
    }

    func testCopiesAreComparedByDate() {
        let weekly = Meeting(event(rule: "FREQ=WEEKLY;COUNT=3"), own: Self.own)
        func compared(_ newest: Meeting, _ others: Meeting...) -> [Occurrence] {
            newest.occurrences(in: year, calendar: place, comparedWith: others.map { OtherCopy(meeting: $0, settled: []) }).sorted { $0.start < $1.start }
        }
        XCTAssertEqual(compared(weekly, weekly), all(weekly))
        var renamed = weekly
        var edited = all(weekly)[1].event
        edited.place = "Room 4"
        _ = renamed.save(edited, from: all(weekly)[1], scope: .one, own: Self.own)
        XCTAssertEqual(renamed.dates, weekly.dates, "Only dates and times count.")

        var moved = weekly
        edited = all(weekly)[1].event
        edited.start.date += 3600
        edited.end.date += 3600
        _ = moved.save(edited, from: all(weekly)[1], scope: .one, own: Self.own)
        let times = compared(moved, weekly)
        XCTAssertEqual(times.count, 3)
        XCTAssertEqual(times.map { $0.disagreement?.times.map(\.start) }, [nil, [all(weekly)[1].start], nil])

        var shorter = weekly
        _ = shorter.delete(all(weekly)[2], scope: .following, own: Self.own)
        XCTAssertEqual(compared(shorter, weekly).map { $0.disagreement?.inNewest }, [nil, nil, false])
        XCTAssertEqual(compared(weekly, shorter).map { $0.disagreement?.inNewest }, [nil, nil, true])

        var part = moved
        part.events = moved.events.filter { moved.key($0) != nil }
        XCTAssertEqual(compared(moved, part).map(\.disagreement), [nil, nil, nil], "A copy holding one date says nothing about the others.")
    }

    func testNextFreeTimeSkipsNightsWeekendsAndClashes() {
        let days = EventTime.calendar(west), friday = days.date(from: DateComponents(year: 2027, month: 1, day: 8, hour: 15, minute: 10))!
        func person(_ busy: [(Double, Double)]) -> Availability {
            Availability(address: Self.elena, source: .server, times: busy.map { .init(start: friday.addingTimeInterval($0 * 60), end: friday.addingTimeInterval($1 * 60), title: "") }, days: [])
        }
        func next(_ people: [Availability]) -> DateComponents? {
            Availability.nextTime(from: friday, length: 3600, for: people, calendar: days).map { days.dateComponents([.day, .hour, .minute], from: $0) }
        }
        XCTAssertEqual(next([]), DateComponents(day: 8, hour: 15, minute: 30))
        XCTAssertEqual(next([person([(0, 50)])]), DateComponents(day: 8, hour: 16, minute: 0))
        XCTAssertEqual(next([person([(0, 50)]), person([(60, 90)])]), DateComponents(day: 11, hour: 9, minute: 0))
        XCTAssertNil(next([person([(0, 60 * 24 * 15)])]))
    }

    func testTheCopySavedLastDecidesEachDate() {
        let weekly = Meeting(event(rule: "FREQ=WEEKLY;COUNT=4", guests: [Self.own, Self.bo]), own: Self.elena), dates = all(weekly)
        func saved(_ day: Double) -> Date { Date(timeIntervalSince1970: 1.79e9 + day * 86400) }
        func shown(_ newest: Meeting, _ day: Double, _ others: (Meeting, Double)...) -> [Removal?] {
            newest.occurrences(in: year, calendar: place, comparedWith: others.map { OtherCopy(meeting: $0.0, settled: [], saved: saved($0.1)) },
                               saved: saved(day), me: [Self.own.email]).sorted { $0.start < $1.start }.map(\.removal)
        }
        var skipped = weekly, declined = weekly, accepted = weekly
        skipped.events = skipped.events.map { var one = $0; one.lines.append("EXDATE;TZID=America/Los_Angeles:" + dates[1].event.start.value()); return one }
        declined.answer(.declined, own: Self.own, at: dates[1].key)
        accepted.answer(.accepted, own: Self.own, at: dates[1].key)
        XCTAssertEqual(shown(weekly, 9, (skipped, 1)), [nil, Removal(declined: false, saved: saved(1)), nil, nil], "A copy that doesn’t mention a date has no say.")
        XCTAssertEqual(shown(weekly, 9, (skipped, 1), (declined, 2)), [nil, Removal(declined: true, saved: saved(2)), nil, nil])
        XCTAssertEqual(shown(skipped, 1, (weekly, 9)), [nil, Removal(declined: false, saved: saved(1)), nil, nil])
        XCTAssertEqual(shown(weekly, 9, (declined, 2), (accepted, 3)), [nil, nil, nil, nil])
    }

    #if CHANGES
    private func account(_ server: PracticeServer) async throws -> (CalendarAccount, CalendarServer, CalendarAccount.MailSender, URL) {
        let connection = CalendarServer(user: "robin", password: server.password)
        let calendar = try await connection.calendars(at: server.web.absoluteString)[0]
        let account = try CalendarAccount(directory: nil)
        try await account.connect(CalendarSettings(user: "robin", calendar: calendar.url, name: calendar.name), password: server.password, own: Self.own)
        return (account, connection, .init(settings: server.settings, password: server.password, folders: []), calendar.url)
    }

    private func soon(_ guests: [Address] = [], rule: String? = nil) -> CalendarEvent {
        let start = EventTime.calendar(west).date(bySettingHour: 9, minute: 0, second: 0, of: .now.addingTimeInterval(3 * 86400))!
        var event = CalendarEvent(start: EventTime(start, zone: west), end: EventTime(start.addingTimeInterval(1800), zone: west))
        (event.title, event.guests, event.rule) = ("Plan", guests.map { Guest($0) }, rule.flatMap(Repeat.init))
        return event
    }

    private var ahead: Range<Date> { Date.now..<Date.now.addingTimeInterval(40 * 86400) }

    func testNothingLeavesUntilSavedAndNothingIsSentTwice() async throws {
        let server = try PracticeServer("--work")
        let (account, _, sender, home) = try await account(server)
        _ = try await account.refresh()
        try await account.create(soon([Self.elena]), in: home)
        var shown = try await account.occurrences(in: ahead)
        XCTAssertEqual(shown.map(\.queued), [true])
        var state = try await server.state()
        XCTAssertTrue(state.events.isEmpty && state.sent.isEmpty)

        try await account.undo()
        shown = try await account.occurrences(in: ahead)
        XCTAssertTrue(shown.isEmpty)
        try await account.create(soon([Self.elena]), in: home)
        let review = try await account.review()
        XCTAssertEqual(review.flatMap(\.posts).flatMap(\.mail.recipients).map(\.email), [Self.elena.email])
        let outcome = try await account.apply(review, sender: sender)
        XCTAssertEqual(outcome.sent, 1)
        XCTAssertEqual(outcome.problems, [])
        state = try await server.state()
        XCTAssertEqual(state.events.count, 1)
        XCTAssertEqual(state.sent.map(\.to), [[Self.elena.email]])
        XCTAssertTrue(state.sent[0].data.contains("method=REQUEST"))
        XCTAssertTrue(state.log.contains("PUT F"))
        var changes = try await account.changes()
        XCTAssertTrue(changes.isEmpty)

        let work = try await account.calendars().first { $0.name == "Work" }!.url
        shown = try await account.occurrences(in: ahead)
        XCTAssertEqual(shown.map(\.queued), [false])
        try await account.save(shown[0].event, from: shown[0], scope: .all, in: work)
        _ = try await account.apply(account.review(), sender: sender)
        state = try await server.state()
        XCTAssertEqual(state.events.keys.filter { $0.contains("/work/") }.count, 1)
        XCTAssertEqual(state.events.count, 1)
        XCTAssertEqual(state.sent.count, 1, "Moving between calendars concerns nobody else.")

        _ = try await account.refresh()
        shown = try await account.occurrences(in: ahead)
        XCTAssertEqual(shown.count, 1)
        try await account.delete(shown[0], scope: .all)
        _ = try await account.apply(account.review(), sender: sender)
        state = try await server.state()
        XCTAssertTrue(state.events.isEmpty)
        XCTAssertTrue(state.sent.last!.data.contains("method=CANCEL"))
        changes = try await account.changes()
        XCTAssertTrue(changes.isEmpty)
    }

    private func google(_ server: PracticeServer) async throws -> (CalendarServer, Google, URL) {
        let base = server.web.absoluteString + "google/"
        let google = Google(client: "1.apps.example", api: URL(string: base + "api/")!, dav: URL(string: base + "dav/")!, token: URL(string: base + "token")!)
        let request = google.request(), state = URLComponents(url: request.page, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "state" }!.value!
        XCTAssertEqual(request.scheme, "example.apps.1")
        do {
            _ = try await google.finish(request, with: URL(string: "example.apps.1:/signin?code=code&state=other")!)
            XCTFail("An answer to another sign-in was accepted.")
        } catch {}
        let session = try await google.finish(request, with: URL(string: "example.apps.1:/signin?code=code&state=\(state)")!)
        return (CalendarServer(session), google, URL(string: base + "expire")!)
    }

    func testGoogleSitsBesideAnotherAccount() async throws {
        let server = try PracticeServer("--work")
        let (account, _, sender, home) = try await account(server)
        let (connection, google, expire) = try await google(server)
        let settings = try await connection.googleAccount()
        XCTAssertEqual(settings.user, "robin@mail.example")
        try await account.add(settings, server: connection)
        _ = try await account.refresh()
        var calendars = try await account.calendars()
        XCTAssertEqual(calendars.map(\.name), ["Personal", "Work", "Robin", "Club"])
        let mine = google.events("robin@mail.example"), club = google.events("club@group.calendar.google.com")

        var end = URLRequest(url: expire)
        end.httpMethod = "POST"
        end.httpBody = Data()
        _ = try await URLSession.shared.data(for: end)
        try await account.create(soon([Self.elena]), in: mine)
        var review = try await account.review()
        XCTAssertTrue(review.flatMap(\.posts).isEmpty, "Google invites the guests itself.")
        XCTAssertEqual(review.first?.googleTells, [Self.elena])
        XCTAssertEqual(review.first?.after?.organizer?.email, "robin@mail.example")
        var outcome = try await account.apply(review, sender: sender)
        XCTAssertEqual(outcome.problems, [])
        var state = try await server.state()
        XCTAssertEqual(state.events.keys.filter { $0.hasPrefix("/google/dav/robin%40mail.example/events/") }.count, 1)
        XCTAssertFalse(state.events.values.contains { $0.contains("SCHEDULE-AGENT") })
        XCTAssertTrue(state.sent.isEmpty)
        _ = try await account.refresh()
        var shown = try await account.occurrences(in: ahead)
        XCTAssertEqual(shown.map(\.calendar), [mine])
        do {
            try await account.save(shown[0].event, from: shown[0], scope: .all, in: home)
            XCTFail("Moving an event with guests between accounts would invite them twice.")
        } catch {}
        try await account.delete(shown[0], scope: .all)
        _ = try await account.apply(account.review(), sender: sender)

        try await account.create(soon(), in: home)
        _ = try await account.apply(account.review(), sender: sender)
        for target in [mine, club, home] {
            _ = try await account.refresh()
            shown = try await account.occurrences(in: ahead)
            XCTAssertEqual(shown.count, 1)
            try await account.save(shown[0].event, from: shown[0], scope: .all, in: target)
            outcome = try await account.apply(account.review(), sender: sender)
            XCTAssertEqual(outcome.problems, [])
            state = try await server.state()
            XCTAssertEqual(state.events.count, 1)
            XCTAssertTrue(state.events.keys.first!.hasPrefix(target.path(percentEncoded: true)))
        }

        try await account.create(soon(), in: mine)
        do {
            try await account.remove(settings)
            XCTFail("Unsaved changes were dropped.")
        } catch {}
        try await account.undo()
        try await account.remove(settings)
        calendars = try await account.calendars()
        XCTAssertEqual(calendars.map(\.name), ["Personal", "Work"])
        review = try await account.review()
        XCTAssertTrue(review.isEmpty)
    }

    func testEventsAroundTodayArriveFirst() async throws {
        for (flag, fails) in [("--no-list", true), ("--no-dates", false)] {
            let server = try PracticeServer(flag)
            let (connection, google, _) = try await google(server)
            let settings = try await connection.googleAccount(), calendar = google.events("robin@mail.example")
            try await connection.put(Meeting(soon(), own: Address(email: "robin@mail.example")).text, at: calendar.appendingPathComponent("one.ics"), tag: nil)
            let account = try CalendarAccount(directory: nil)
            try await account.add(settings, server: connection)
            do {
                _ = try await account.refresh(only: settings.id)
                XCTAssertFalse(fails, "The failure was never mentioned.")
            } catch { XCTAssertTrue(fails, error.localizedDescription) }
            let shown = try await account.occurrences(in: ahead)
            XCTAssertEqual(shown.map(\.calendar), [calendar], flag)
        }
    }

    func testOneBrokenAccountDoesNotStopTheOther() async throws {
        let server = try PracticeServer("--work")
        let (account, _, _, _) = try await account(server)
        let google = Google(client: "1.apps.example", api: server.web, dav: server.web, token: server.web.appendingPathComponent("google/token"))
        let broken = CalendarSettings(user: "robin@mail.example", calendar: google.events("robin@mail.example"), name: "Robin", google: true)
        try await account.add(broken, server: CalendarServer(GoogleSession(google, refresh: "revoked")))
        _ = try await account.refresh()
        let calendars = try await account.calendars()
        XCTAssertEqual(calendars.map(\.name), ["Personal", "Work"])
        do {
            _ = try await account.refresh()
            XCTFail("The sign-in problem was never mentioned.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("robin@mail.example")) }
    }

    func testBusyTimesComeFromSharedCalendarsAndGoogle() async throws {
        let server = try PracticeServer("--work", "--shared")
        let (account, connection, _, home) = try await account(server)
        let (other, _, _) = try await google(server)
        try await account.add(other.googleAccount(), server: other)
        let shared = home.deletingLastPathComponent().appendingPathComponent("meetings_shared_by_casey/")
        var meeting = soon(), free = soon(), day = soon()
        meeting.title = "Client call"
        (free.busy, free.title) = (false, "Reminder")
        let start = EventTime.calendar(west).startOfDay(for: meeting.start.date)
        day.title = "Out of office"
        day.start = EventTime(start, zone: west).keepingClock(in: nil, allDay: true)
        day.end = day.start.adding(86400)
        for (name, event) in [("a.ics", meeting), ("b.ics", free), ("c.ics", day)] {
            try await connection.put(Meeting(event, own: Address(email: "casey@studio.example")).text, at: shared.appendingPathComponent(name), tag: nil)
        }
        _ = try await account.refresh()
        let casey = Address(name: "Casey Moss", email: "Casey@studio.example"), stranger = Address(email: "casey@elsewhere.example"), drew = Address(email: "drew@mail.example")
        let range = start..<start.addingTimeInterval(86400)
        let people = try await account.availability(of: [casey, stranger, drew], in: range, except: "none")
        XCTAssertEqual(people.map(\.source), [.own, .shared("Meetings_Shared_By_Casey"), .unknown, .server])
        XCTAssertEqual(people[1].times.map(\.title), ["Client call"])
        XCTAssertEqual(people[1].days.map(\.title), ["Out of office"])
        XCTAssertEqual(people[3].times.count, 1)
        XCTAssertEqual(people[1].clashes(meeting.start.date, meeting.end.date).count, 1)
        XCTAssertTrue(people[1].clashes(meeting.end.date, meeting.end.date.addingTimeInterval(1800)).isEmpty)
        let without = try await account.availability(of: [casey], in: range, except: meeting.uid)
        XCTAssertTrue(without[1].times.isEmpty)
    }

    func testCopiesShowOnceAndCanBeCleanedUp() async throws {
        let server = try PracticeServer("--work")
        let (account, connection, sender, home) = try await account(server)
        let meeting = Meeting(soon(rule: "FREQ=WEEKLY;COUNT=2"), own: Self.own)
        for name in ["a.ics", "b.ics", "c%40x.ics"] { try await connection.put(meeting.text, at: URL(string: home.absoluteString + name)!, tag: nil) }
        _ = try await account.refresh()
        let shown = try await account.occurrences(in: ahead)
        XCTAssertEqual(shown.map(\.copies), [3, 3])
        let count = try await account.cleanUp()
        XCTAssertEqual(count.extra, 2)
        XCTAssertEqual(count.unclear, 0)
        var state = try await server.state()
        XCTAssertEqual(state.events.count, 3, "Cleaning up waits to be saved.")
        let review = try await account.review()
        XCTAssertTrue(review.flatMap(\.posts).isEmpty)
        _ = try await account.apply(review, sender: sender)
        state = try await server.state()
        XCTAssertEqual(state.events.count, 1)
        XCTAssertTrue(state.sent.isEmpty)
    }

    func testCleaningUpNeverLosesAnAnswer() async throws {
        let server = try PracticeServer("--work")
        let (account, connection, _, home) = try await account(server)
        let invited = Meeting(soon([Self.own], rule: "FREQ=WEEKLY;COUNT=3"), own: Self.elena)
        var declined = invited
        declined.answer(.declined, own: Self.own, at: invited.occurrences(in: ahead, calendar: home).sorted { $0.start < $1.start }[1].key)
        for (name, meeting) in [("a.ics", declined), ("b.ics", invited)] { try await connection.put(meeting.text, at: home.appendingPathComponent(name), tag: nil) }
        _ = try await account.refresh()
        let shown = try await account.occurrences(in: ahead)
        XCTAssertEqual(shown.map { $0.removal?.declined }, [nil, true, nil])
        let found = try await account.cleanUp()
        XCTAssertEqual([found.extra, found.unclear], [0, 1])
        let changes = try await account.changes()
        XCTAssertTrue(changes.isEmpty)
    }

    func testCopiesThatDisagreeAreShownAndKept() async throws {
        let server = try PracticeServer("--work")
        let (account, connection, sender, home) = try await account(server)
        let whole = Meeting(soon(rule: "FREQ=WEEKLY;COUNT=4"), own: Self.own)
        let dates = whole.occurrences(in: ahead, calendar: home).sorted { $0.start < $1.start }, third = dates[2]
        var newest = whole
        XCTAssertTrue(newest.delete(third, scope: .one, own: Self.own, now: .now.addingTimeInterval(60)))
        let files = ["a.ics", "b.ics", "c.ics"].map { home.appendingPathComponent($0) }
        for (file, meeting) in zip(files, [whole, newest, whole]) { try await connection.put(meeting.text, at: file, tag: nil) }
        _ = try await account.refresh()

        var shown = try await account.occurrences(in: ahead)
        XCTAssertEqual(shown.map(\.start), dates.map(\.start), "A date is never hidden because one copy lacks it.")
        XCTAssertEqual(shown.map(\.disagreement), [nil, nil, nil, nil])
        XCTAssertEqual(shown.map { $0.removal != nil }, [false, false, true, false])
        var found = try await account.cleanUp()
        XCTAssertEqual([found.extra, found.unclear], [0, 1])
        var changes = try await account.changes()
        XCTAssertTrue(changes.isEmpty)

        try await account.ignoreOtherCopies(of: shown[2])
        shown = try await account.occurrences(in: ahead)
        XCTAssertEqual(shown.count, 3)
        found = try await account.cleanUp()
        XCTAssertEqual([found.extra, found.unclear], [2, 0])
        try await account.undo()
        try await account.undo()
        shown = try await account.occurrences(in: ahead)
        XCTAssertEqual(shown.count, 4)

        try await account.delete(shown[2], scope: .one)
        shown = try await account.occurrences(in: ahead)
        XCTAssertEqual(shown.count, 3)
        changes = try await account.changes()
        try await account.discard(changes[0].uid)
        shown = try await account.occurrences(in: ahead)
        XCTAssertEqual(shown.count, 4, "Discarding a change brings the question back.")

        try await account.delete(shown[1], scope: .one)
        let outcome = try await account.apply(account.review(), sender: sender)
        XCTAssertEqual(outcome.problems, [])
        _ = try await account.refresh()
        shown = try await account.occurrences(in: ahead)
        XCTAssertEqual(shown.map(\.start), [dates[0], third, dates[3]].map(\.start).sorted(), "A date deleted here doesn’t come back from an older copy.")
        let state = try await server.state()
        XCTAssertEqual(state.events.count, 3)
    }

    func testAddressCaseAndCalendarNeverMakeAnotherCopy() async throws {
        let server = try PracticeServer("--work")
        let (account, connection, sender, home) = try await account(server)
        _ = try await account.refresh()
        let work = try await account.calendars().first { $0.name == "Work" }!.url
        let invited = Meeting(soon([Address(name: "Robin Davis", email: "Robin@Studio.Example")]), own: Self.elena)
        try await connection.put(invited.text, at: work.appendingPathComponent("x.ics"), tag: nil)
        _ = try await account.refresh()
        let updates = try await account.updates()
        XCTAssertEqual(updates.map(\.kind), [.invitation])
        try await account.apply(updates[0], answer: .accepted)
        _ = try await account.apply(account.review(), sender: sender)
        let invitation = try XCTUnwrap(Invitation(invited.text))
        try await connection.save(invitation, answer: .accept, own: Self.own.email, in: home)
        let state = try await server.state()
        XCTAssertEqual(state.events.count, 1)
        XCTAssertTrue(try XCTUnwrap(state.events.keys.first).contains("/work/"))
        _ = try await account.refresh()
        let shown = try await account.occurrences(in: ahead)
        XCTAssertEqual(shown.map { $0.event.guests.filter { $0.id == Self.own.email }.map(\.status) }, [[.accepted]])
    }

    func testChangesMadeElsewhereAreKept() async throws {
        let server = try PracticeServer()
        let (account, connection, sender, home) = try await account(server)
        let meeting = Meeting(soon([Self.elena]), own: Self.own)
        let file = home.appendingPathComponent("x.ics")
        try await connection.put(meeting.text, at: file, tag: nil)
        _ = try await account.refresh()
        let one = try await account.occurrences(in: ahead)[0]
        var edited = one.event
        edited.place = "Room 4"
        try await account.save(edited, from: one, scope: .all, in: home)
        var theirs = meeting
        theirs.record(.accepted, of: Self.elena, at: nil)
        var copy = try await connection.files([file], in: home)[0]
        try await connection.put(theirs.text, at: file, tag: copy.tag)
        var outcome = try await account.apply(account.review(), sender: sender)
        XCTAssertEqual(outcome.saved, 1)
        copy = try await connection.files([file], in: home)[0]
        XCTAssertEqual(Meeting(copy.text)?.main?.place, "Room 4")
        XCTAssertEqual(Meeting(copy.text)?.main?.guest([Self.elena.email])?.status, .accepted)

        let now = try await account.occurrences(in: ahead)[0]
        edited = now.event
        edited.title = "Mine"
        try await account.save(edited, from: now, scope: .all, in: home)
        try await connection.put(copy.text.replacingOccurrences(of: "SUMMARY:Plan", with: "SUMMARY:Theirs"), at: file, tag: copy.tag)
        outcome = try await account.apply(account.review(), sender: sender)
        XCTAssertEqual(outcome.saved, 0)
        let changes = try await account.changes()
        XCTAssertNotNil(changes.first?.warning)
        outcome = try await account.apply(account.review(), sender: sender)
        XCTAssertEqual(outcome.saved, 1)
        copy = try await connection.files([file], in: home)[0]
        XCTAssertEqual(Meeting(copy.text)?.main?.title, "Mine")
    }

    func testMailedInvitationsUpdatesAndRepliesAreOffered() async throws {
        let server = try PracticeServer()
        let (account, connection, sender, home) = try await account(server)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try MailDatabase(directory: directory)
        let mail = MailAccount(settings: server.settings, password: server.password, database: database) { _ in }
        let file = directory.appendingPathComponent("mail.sqlite")
        var ids = 0
        func arrive(_ item: EventMail, from: Address = Self.elena) async throws {
            ids += 1
            try await server.mail("cal\(ids)@x", item.subject, from: from.full, minutes: Double(ids),
                                  extra: "Content-Type: text/calendar; method=\(item.method.rawValue); charset=utf-8\n",
                                  body: item.calendar.replacingOccurrences(of: "\r", with: ""))
            await mail.refresh()
            _ = try await account.readMail(at: file)
        }
        _ = try await account.refresh()
        let invited = Meeting(soon([Self.own]), own: Self.elena)
        try await arrive(Scheduling.mails(from: nil, to: invited, own: Self.elena)[0])
        var updates = try await account.updates()
        XCTAssertEqual(updates.map(\.kind), [.invitation])
        XCTAssertNil(updates[0].warning)
        try await account.apply(updates[0], answer: .accepted)
        updates = try await account.updates()
        XCTAssertTrue(updates.isEmpty)
        _ = try await account.apply(account.review(), sender: sender)
        var state = try await server.state()
        XCTAssertEqual(state.sent.map(\.to), [[Self.elena.email]])
        XCTAssertEqual(state.events.count, 1)

        var moved = invited
        let old = invited.occurrences(in: ahead, calendar: home)[0]
        var edited = old.event
        edited.start.date += 3600
        edited.end.date += 3600
        _ = moved.save(edited, from: old, scope: .all, own: Self.elena, now: .now.addingTimeInterval(5))
        let change = Scheduling.mails(from: invited, to: moved, own: Self.elena)[0]
        try await arrive(change, from: Self.bo)
        updates = try await account.updates()
        XCTAssertNotNil(updates.first?.warning, "Someone else sent this.")
        try await arrive(change)
        updates = try await account.updates()
        XCTAssertEqual(updates.count, 1)
        XCTAssertNil(updates[0].warning)
        try await account.apply(updates[0], answer: .accepted)
        _ = try await account.apply(account.review(), sender: sender)
        var shown = try await account.occurrences(in: ahead)
        XCTAssertEqual(shown.map(\.start), [edited.start.date])

        try await arrive(Scheduling.mails(from: moved, to: nil, own: Self.elena, now: .now.addingTimeInterval(10))[0])
        updates = try await account.updates()
        XCTAssertEqual(updates.map(\.kind), [.cancelled])
        try await account.apply(updates[0])
        let sent = try await server.state().sent.count
        _ = try await account.apply(account.review(), sender: sender)
        state = try await server.state()
        XCTAssertTrue(state.events.isEmpty)
        XCTAssertEqual(state.sent.count, sent, "The organizer already knows.")

        let hosted = Meeting(soon([Self.elena]), own: Self.own)
        try await connection.put(hosted.text, at: home.appendingPathComponent("h.ics"), tag: nil)
        _ = try await account.refresh()
        var answered = hosted
        answered.answer(.declined, own: Self.elena)
        try await arrive(Scheduling.mails(from: hosted, to: answered, own: Self.elena)[0])
        updates = try await account.updates()
        XCTAssertEqual(updates.map(\.kind), [.reply(.declined)])
        try await account.applyReplies()
        let review = try await account.review()
        XCTAssertTrue(review.flatMap(\.posts).isEmpty)
        _ = try await account.apply(review, sender: sender)
        shown = try await account.occurrences(in: ahead)
        XCTAssertEqual(shown.first?.event.guest([Self.elena.email])?.status, .declined)
        updates = try await account.updates()
        XCTAssertTrue(updates.isEmpty)
    }

    func testAnswersAreRecordedFromTheirEmail() async throws {
        let server = try PracticeServer()
        let (account, connection, sender, home) = try await account(server)
        let hosted = Meeting(soon([Self.elena, Self.bo]), own: Self.own), file = home.appendingPathComponent("h.ics")
        try await connection.put(hosted.text, at: file, tag: nil)
        _ = try await account.refresh()
        func reply(_ status: Guest.Status, _ guest: Address, minutes: Double = 0, from: Address? = nil, at key: EventTime? = nil, of meeting: Meeting? = nil) -> (text: String, message: MailMessage) {
            var answered = meeting ?? hosted
            answered.answer(status, own: guest, at: key)
            let mail = Scheduling.mails(from: meeting ?? hosted, to: answered, own: guest)[0], who = from ?? guest
            return (mail.calendar, MailMessage(id: UUID().uuidString, folder: 1, name: who.name, address: who.email, date: Date(timeIntervalSinceNow: minutes * 60), preview: "", sent: false,
                                               movable: true, hasAttachments: false, guess: nil, unreadOnServer: true, flags: .init(isNew: true, unread: true)))
        }
        func read(_ item: (text: String, message: MailMessage)) async throws -> GuestAnswer {
            let found = try await account.answer(in: item.text, of: item.message)
            return try XCTUnwrap(found)
        }
        let yes = reply(.accepted, Self.elena), no = reply(.declined, Self.bo)
        var first = try await read(yes), second = try await read(no)
        XCTAssertEqual([first.state, second.state], [.open, .open])
        XCTAssertEqual([first.guest.status, second.guest.status], [.accepted, .declined])
        try await account.apply(XCTUnwrap(first.update))
        try await account.apply(XCTUnwrap(second.update))
        first = try await read(yes)
        XCTAssertEqual(first.state, .queued)
        try await account.takeBack(XCTUnwrap(first.update))
        (first, second) = (try await read(yes), try await read(no))
        XCTAssertEqual([first.state, second.state], [.open, .queued], "Taking one back leaves the other.")
        try await account.takeBack(XCTUnwrap(second.update))
        var changes = try await account.changes()
        XCTAssertTrue(changes.isEmpty)

        try await account.apply(XCTUnwrap(first.update))
        let review = try await account.review()
        XCTAssertTrue(review.flatMap(\.posts).isEmpty)
        _ = try await account.apply(review, sender: sender)
        first = try await read(yes)
        XCTAssertEqual(first.state, .recorded)
        let copy = try await connection.files([file], in: home)[0]
        XCTAssertEqual(Meeting(copy.text)?.main?.guests.first { $0.id == Self.elena.email }?.status, .accepted)
        let state = try await server.state()
        XCTAssertTrue(state.sent.isEmpty)

        let forged = try await read(reply(.accepted, Self.bo, from: Self.elena))
        XCTAssertNotNil(forged.update?.warning)
        let stranger = try await read(reply(.accepted, Self.elena, of: Meeting(soon([Self.elena]), own: Self.own)))
        XCTAssertEqual(stranger.state, .missing)
        let theirs = Meeting(soon([Self.own, Self.bo]), own: Self.elena)
        try await connection.put(theirs.text, at: home.appendingPathComponent("t.ics"), tag: nil)

        var weekly = soon([Self.elena])
        weekly.rule = Repeat("FREQ=DAILY;COUNT=3")
        let series = Meeting(weekly, own: Self.own)
        try await connection.put(series.text, at: home.appendingPathComponent("s.ics"), tag: nil)
        _ = try await account.refresh()
        let other = try await read(reply(.accepted, Self.bo, of: theirs))
        XCTAssertEqual(other.state, .notMine)
        let key = try XCTUnwrap(series.occurrences(in: ahead, calendar: home).sorted { $0.start < $1.start }[1].key)
        var single = reply(.declined, Self.elena, at: key, of: series)
        single.text = single.text.replacing(/(RECURRENCE-ID[^:]*:\d{8}T)\d{6}Z?/) { $0.1 + "000000" }
        var one = try await read(single)
        XCTAssertEqual(one.state, .open)
        XCTAssertEqual(one.update?.key?.date, key.date, "Some servers name only the day.")
        try await account.apply(XCTUnwrap(one.update))
        let shown = try await account.occurrences(in: ahead).filter { $0.event.uid == series.uid }.sorted { $0.start < $1.start }
        XCTAssertEqual(shown.map { $0.event.guest([Self.elena.email])?.status }, [.waiting, .declined, .waiting])
        one = try await read(single)
        XCTAssertEqual(one.state, .queued)
        try await account.takeBack(XCTUnwrap(one.update))
        changes = try await account.changes()
        XCTAssertTrue(changes.isEmpty)
    }
    #endif
}
