import Foundation
@preconcurrency import EventKit
import AMCPCore

/// A checked `calendar_create` request. It has no attendee field, so a created event never invites anyone.
public struct EventDraft: Equatable, Sendable {
    public let title: String, start: Date, end: Date, allDay: Bool
    public let calendarID: String?, location: String?, notes: String?
    public init(_ arguments: Arguments) throws {
        title = try arguments.requiredString("title")
        guard let first = try arguments.date("start") else { throw AMCPError.invalid("Missing required argument: start") }
        let last = try arguments.date("end")
        guard last == nil || last?.dayOnly == first.dayOnly else { throw AMCPError.invalid("start and end must both be dates, or both be times") }
        allDay = first.dayOnly
        start = first.date
        // An all-day event ends on its last day; a timed event without an end lasts one hour.
        end = last?.date ?? (allDay ? start : start.addingTimeInterval(3600))
        guard allDay ? end >= start : end > start else { throw AMCPError.invalid("end must be after start") }
        calendarID = arguments["calendar_id"]?.string
        location = arguments["location"]?.string
        notes = arguments["notes"]?.string.flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// The time range of a `calendar_events` request. Default: seven days from the start of today, or from `start`.
public struct EventRange: Equatable, Sendable {
    public let start: Date, end: Date
    public init(_ arguments: Arguments, now: Date = Date()) throws {
        let calendar = DateInput.calendar
        start = try arguments.date("start")?.date ?? calendar.startOfDay(for: now)
        end = try arguments.date("end")?.rangeEnd ?? calendar.date(byAdding: .day, value: 7, to: start)!
        guard end > start else { throw AMCPError.invalid("end must be after start") }
        // EventKit silently shortens a longer range to its first four years.
        guard end <= calendar.date(byAdding: .year, value: 4, to: start)! else { throw AMCPError.invalid("The range between start and end must be at most 4 years") }
    }
}

public final class CalendarBackend {
    /// Invitations carry long boilerplate. This keeps a list of events readable for the client.
    static let notesLimit = 1_000
    private let store = EKEventStore()
    public init() {}

    public static func authorization() -> String {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: "ok"
        case .denied: "denied"
        case .restricted: "restricted"
        case .notDetermined: "missing permission"
        case .writeOnly: "full access required"
        @unknown default: "unknown authorization"
        }
    }

    public func call(_ tool: String, arguments: Arguments) throws -> JSON {
        // Checked before the permission, so a wrong argument is reported as what it is.
        let draft = tool == "calendar_create" ? try EventDraft(arguments) : nil
        let range = tool == "calendar_events" ? try EventRange(arguments) : nil
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
            throw AMCPError.denied("AMCP has no access to Calendar. Open AMCP.app and click Request Access in the Calendar card.")
        }
        if let draft { return try create(draft) }
        if let range { return try events(in: range, arguments) }
        guard tool == "calendar_list" else { throw AMCPError.invalid("Unknown Calendar tool") }
        let preferred = store.defaultCalendarForNewEvents?.calendarIdentifier
        return .array(store.calendars(for: .event).map { calendar in
            .object(["id": .string(calendar.calendarIdentifier), "title": .string(calendar.title), "account": .string(calendar.source?.title ?? ""),
                     "writable": .bool(calendar.allowsContentModifications), "default": .bool(calendar.calendarIdentifier == preferred)])
        })
    }

    private func calendar(_ identifier: String) throws -> EKCalendar {
        guard let calendar = store.calendar(withIdentifier: identifier), calendar.allowedEntityTypes.contains(.event) else {
            throw AMCPError.unavailable("Calendar not found; list calendars with calendar_list")
        }
        return calendar
    }

    private func events(in range: EventRange, _ arguments: Arguments) throws -> JSON {
        let calendars = try arguments["calendar_id"]?.string.map { [try calendar($0)] }
        let query = arguments["query"]?.string, limit = try arguments.limit()
        let found = store.events(matching: store.predicateForEvents(withStart: range.start, end: range.end, calendars: calendars))
            .filter { event in
                guard let query else { return true }
                return [event.title, event.location, event.notes].contains { $0?.localizedStandardContains(query) == true }
                    || (event.attendees ?? []).contains { $0.name?.localizedStandardContains(query) == true }
            }
            .sorted { ($0.startDate, $0.title ?? "") < ($1.startDate, $1.title ?? "") }
        return .object([
            "start": .string(DateInput.text(range.start)), "end": .string(DateInput.text(range.end)),
            "events": .array(found.prefix(limit).map(Self.json)),
            "total": .number(Double(found.count)),
        ])
    }

    private func create(_ draft: EventDraft) throws -> JSON {
        guard let calendar = try draft.calendarID.map(calendar) ?? store.defaultCalendarForNewEvents else {
            throw AMCPError.unavailable("No default calendar; pass calendar_id from calendar_list")
        }
        guard calendar.allowsContentModifications else { throw AMCPError.denied("This calendar is read-only; pick a writable one from calendar_list") }
        let event = EKEvent(eventStore: store)
        event.calendar = calendar
        event.title = draft.title
        event.isAllDay = draft.allDay
        event.startDate = draft.start
        event.endDate = draft.end
        event.location = draft.location
        event.notes = draft.notes
        do { try store.save(event, span: .thisEvent, commit: true) }
        catch { throw AMCPError.unavailable("Calendar did not save the event: \(error.localizedDescription)") }
        return Self.json(event)
    }

    static func json(_ event: EKEvent) -> JSON {
        var object: [String: JSON] = [
            "id": event.eventIdentifier.map(JSON.string) ?? .null,
            "calendar_id": .string(event.calendar.calendarIdentifier), "calendar": .string(event.calendar.title),
            "title": .string(event.title ?? ""), "all_day": .bool(event.isAllDay),
            "start": .string(DateInput.text(event.startDate, dayOnly: event.isAllDay)),
            "end": .string(DateInput.text(event.endDate, dayOnly: event.isAllDay)),
        ]
        if let location = event.location, !location.isEmpty { object["location"] = .string(location) }
        if let url = event.url { object["url"] = .string(url.absoluteString) }
        if let notes = event.notes, !notes.isEmpty {
            object["notes"] = .string(String(notes.prefix(notesLimit)))
            if notes.count > notesLimit { object["notes_truncated"] = .bool(true) }
        }
        if event.hasRecurrenceRules { object["recurring"] = .bool(true) }
        if event.status == .canceled { object["canceled"] = .bool(true) }
        if event.status == .tentative { object["tentative"] = .bool(true) }
        if let organizer = event.organizer?.name { object["organizer"] = .string(organizer) }
        if let attendees = event.attendees, !attendees.isEmpty { object["attendees"] = .array(attendees.map(json)) }
        return .object(object)
    }
    private static func json(_ attendee: EKParticipant) -> JSON {
        let status = switch attendee.participantStatus {
        case .accepted: "accepted"
        case .declined: "declined"
        case .tentative: "tentative"
        case .pending: "pending"
        default: "unknown"
        }
        var object: [String: JSON] = ["name": attendee.name.map(JSON.string) ?? .null, "status": .string(status)]
        // The address arrives as a mailto URL.
        if attendee.url.scheme?.lowercased() == "mailto" { object["email"] = .string(String(attendee.url.absoluteString.dropFirst("mailto:".count))) }
        if attendee.isCurrentUser { object["is_me"] = .bool(true) }
        return .object(object)
    }
}
