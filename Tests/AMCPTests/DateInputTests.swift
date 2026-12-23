import Foundation
import Testing
import AMCPCore

@Test func dateInputReadsDatesLocalTimesAndOffsets() throws {
    let prague = try #require(TimeZone(identifier: "Europe/Prague"))
    func seconds(_ text: String) throws -> Double { try DateInput(text, timeZone: prague).date.timeIntervalSince1970 }
    // 2026-12-24 is winter time, one hour ahead of UTC.
    #expect(try seconds("2026-12-24") == 1_798_066_800)
    #expect(try seconds("2026-12-24T15:00") == 1_798_066_800 + 15 * 3600)
    #expect(try seconds("2026-12-24 15:00:30") == 1_798_066_800 + 15 * 3600 + 30)
    #expect(try seconds("2026-12-24T14:00:00Z") == seconds("2026-12-24T15:00"))
    #expect(try seconds("2026-12-24T14:00:00.123Z") == seconds("2026-12-24T15:00"))
    #expect(try seconds("2026-12-24T09:00:00-05:00") == seconds("2026-12-24T15:00"))
    #expect(try seconds("2026-12-24T19:30+0530") == seconds("2026-12-24T15:00"))
    #expect(try DateInput("2026-12-24").dayOnly && !DateInput("2026-12-24T00:00").dayOnly)
}

@Test func dateInputRejectsDatesThatDoNotExist() {
    for text in ["", "tomorrow", "2026-02-30", "2026-13-01", "2026-12-24T24:00", "2026-12-24T10:60", "2026-12-24T10", "2026-12-24Z",
                 "2026-12-24T10:00+25:00", "24.12.2026", "2026-12-24T10:00:00Zjunk", "２０２６-12-24", String(repeating: "9", count: 100)] {
        #expect(throws: AMCPError.self, "\(text)") { try DateInput(text) }
    }
}

@Test func dateRangeEndIncludesAWholeDay() throws {
    let day = try DateInput("2026-12-24"), time = try DateInput("2026-12-24T15:00")
    #expect(try day.rangeEnd == DateInput("2026-12-25").date)
    #expect(time.rangeEnd == time.date)
}

@Test func dateTextReadsBackAsTheSameMoment() throws {
    for seconds in stride(from: 0.0, to: 1_600_000_000, by: 86_413_337) {
        let date = Date(timeIntervalSinceReferenceDate: seconds)
        #expect(try DateInput(DateInput.text(date)).date == date)
    }
}

@Test func argumentsAreCheckedByParameterType() throws {
    var policy = Policy()
    try policy.set(.reminders, .write)
    let route = try Router.route("reminders_update", policy: policy)
    try route.validate(["id": .string("r"), "due": .string(""), "notes": .string(""), "priority": .string("high")])
    #expect(throws: AMCPError.self) { try route.validate(["id": .string("r"), "due": .string("soon")]) }
    #expect(throws: AMCPError.self) { try route.validate(["id": .string("r"), "due": .number(1)]) }
    #expect(throws: AMCPError.self) { try route.validate(["id": .string("r"), "priority": .string("urgent")]) }
    #expect(throws: AMCPError.self) { try route.validate(["id": .string("r"), "title": .string("")]) }
}
