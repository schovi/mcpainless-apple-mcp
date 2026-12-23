import Foundation

/// A date argument from an MCP client: `2026-12-24`, `2026-12-24T15:00` or `2026-12-24T15:00:00+01:00`.
/// Without an offset the time is local, because that is what a person means by "at 3 pm".
public struct DateInput: Equatable, Sendable {
    public let date: Date
    /// A plain date without a time of day.
    public let dayOnly: Bool

    public init(_ text: String, name: String = "date", timeZone: TimeZone = .current) throws {
        let failure = AMCPError.invalid("\(name) must be a date like 2026-12-24 or a time like 2026-12-24T15:00 (local) or 2026-12-24T15:00:00Z")
        guard text.utf8.count <= 40, let match = text.wholeMatch(of: /(\d{4})-(\d{2})-(\d{2})(?:[T ](\d{2}):(\d{2})(?::(\d{2})(?:\.\d+)?)?(?:(Z)|([+-])(\d{2}):?(\d{2}))?)?/.asciiOnlyDigits()) else { throw failure }
        let fields = match.output
        func number(_ value: Substring?) -> Int { value.flatMap { Int($0) } ?? 0 }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        if fields.7 != nil { calendar.timeZone = .gmt }
        else if let sign = fields.8 {
            guard number(fields.9) <= 14, number(fields.10) < 60,
                  let zone = TimeZone(secondsFromGMT: (sign == "-" ? -60 : 60) * (number(fields.9) * 60 + number(fields.10))) else { throw failure }
            calendar.timeZone = zone
        }
        var components = DateComponents(year: number(fields.1), month: number(fields.2), day: number(fields.3))
        // Checked first: Calendar rolls 30 February over to March instead of failing.
        guard components.isValidDate(in: calendar), number(fields.4) < 24, number(fields.5) < 60, number(fields.6) < 60 else { throw failure }
        dayOnly = fields.4 == nil
        if !dayOnly { components.hour = number(fields.4); components.minute = number(fields.5); components.second = number(fields.6) }
        guard let date = calendar.date(from: components) else { throw failure }
        self.date = date
    }

    /// ISO dates and EventKit due dates are Gregorian. `Calendar.current` can be Buddhist or Islamic, where the year 2026 is another time.
    public static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    /// The exclusive end of a range that names this date: a plain date includes its whole day.
    public var rangeEnd: Date { dayOnly ? Self.calendar.date(byAdding: .day, value: 1, to: date) ?? date : date }

    /// ISO 8601 in the local time zone, the only date format in tool results.
    public static func text(_ date: Date, dayOnly: Bool = false) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        if dayOnly { formatter.formatOptions = [.withFullDate] }
        return formatter.string(from: date)
    }
}

public extension Dictionary where Key == String, Value == JSON {
    /// Nil when the argument is absent.
    func date(_ key: String) throws -> DateInput? {
        guard let value = self[key] else { return nil }
        guard let text = value.string else { throw AMCPError.invalid("\(key) must be a string") }
        return try DateInput(text, name: key)
    }
}
