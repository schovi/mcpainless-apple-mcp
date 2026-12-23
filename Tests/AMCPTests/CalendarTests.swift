import Foundation
import Testing
import AMCPCore
import CalendarBackend

@Test func eventDraftAcceptsTimedAndAllDayEvents() throws {
    let timed = try EventDraft(["title": .string("Dentist"), "start": .string("2026-12-28T09:00"), "location": .string("Main St 1"), "notes": .string("")])
    #expect(!timed.allDay && timed.end.timeIntervalSince(timed.start) == 3600)
    #expect(timed.location == "Main St 1" && timed.notes == nil && timed.calendarID == nil)
    let trip = try EventDraft(["title": .string("Trip"), "start": .string("2026-12-28"), "end": .string("2026-12-30"), "calendar_id": .string("c")])
    #expect(try trip.allDay && trip.end == DateInput("2026-12-30").date && trip.calendarID == "c")
    let day = try EventDraft(["title": .string("Holiday"), "start": .string("2026-12-28")])
    #expect(day.allDay && day.end == day.start)
}

@Test func eventDraftRejectsRangesThatMakeNoSense() {
    for (start, end) in [("2026-12-28T09:00", "2026-12-28T09:00"), ("2026-12-28T09:00", "2026-12-28T08:00"), ("2026-12-28", "2026-12-27"), ("2026-12-28", "2026-12-28T10:00")] {
        #expect(throws: AMCPError.self) { try EventDraft(["title": .string("x"), "start": .string(start), "end": .string(end)]) }
    }
    #expect(throws: AMCPError.self) { try EventDraft(["title": .string("x")]) }
}

@Test func eventRangeDefaultsToSevenDaysAndIncludesTheLastDay() throws {
    let now = try DateInput("2026-12-23T18:30").date
    let week = try EventRange([:], now: now)
    #expect(try week.start == DateInput("2026-12-23").date && week.end == DateInput("2026-12-30").date)
    let day = try EventRange(["start": .string("2026-12-24"), "end": .string("2026-12-24")])
    #expect(try day.end == DateInput("2026-12-25").date)
    #expect(throws: AMCPError.self) { try EventRange(["start": .string("2026-12-24"), "end": .string("2026-12-20")]) }
    #expect(throws: AMCPError.self) { try EventRange(["start": .string("2020-01-01"), "end": .string("2026-01-01")]) }
}

@Test func calendarFollowsPolicyAndOldPoliciesKeepLoading() throws {
    let old = try JSONDecoder().decode(Policy.self, from: Data(#"{"reminders":"read","notes":"off","messages":"read"}"#.utf8))
    #expect(old.calendar == .read)
    #expect(throws: AMCPError.self) { try Router.route("calendar_create", policy: old) }
    var policy = old
    try policy.set(.calendar, .off)
    #expect(throws: AMCPError.self) { try Router.route("calendar_events", policy: policy) }
    #expect(throws: AMCPError.self) { try policy.set(.notes, .write) }
}
