import Foundation
@preconcurrency import EventKit
import AMCPCore

/// Open reminders first, then the earliest due date, then the newest. The result limit cuts this order, so it must be meaningful.
public struct ReminderSortKey: Comparable, Sendable {
    public let completed: Bool, due: Date?, created: Date?, identifier: String
    public init(completed: Bool, due: Date?, created: Date?, identifier: String) {
        self.completed = completed; self.due = due; self.created = created; self.identifier = identifier
    }
    init(_ reminder: EKReminder) {
        self.init(completed: reminder.isCompleted, due: reminder.dueDateComponents.flatMap { Calendar.current.date(from: $0) },
                  created: reminder.creationDate, identifier: reminder.calendarItemIdentifier)
    }
    public static func < (a: Self, b: Self) -> Bool {
        if a.completed != b.completed { return !a.completed }
        if a.due != b.due { return (a.due ?? .distantFuture) < (b.due ?? .distantFuture) }
        if a.created != b.created { return (a.created ?? .distantPast) > (b.created ?? .distantPast) }
        return a.identifier < b.identifier
    }
}

@MainActor
public final class RemindersBackend {
    private var store: EKEventStore?
    public init() {}
    public nonisolated static func authorization() -> String {
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .fullAccess: "ok"
        case .denied: "denied"
        case .restricted: "restricted"
        case .notDetermined: "missing permission"
        case .writeOnly: "full access required"
        @unknown default: "unknown authorization"
        }
    }
    public func call(_ tool: String, arguments: Arguments) async throws -> JSON {
        guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess else {
            throw AMCPError.denied("Reminders full access required; this build never requests TCC permissions")
        }
        let store: EKEventStore
        if let existing = self.store { store = existing }
        else { store = EKEventStore(); self.store = store }
        if ["reminders_create", "reminders_update", "reminders_complete"].contains(tool) {
            return try ReminderWriter.call(tool, arguments: arguments, store: EventKitWritingStore(store: store))
        }
        if tool == "reminders_lists" {
            return .array(store.calendars(for: .reminder).map { calendar in
                .object(["id": .string(calendar.calendarIdentifier), "title": .string(calendar.title), "writable": .bool(calendar.allowsContentModifications)])
            })
        }
        if tool == "reminders_get" {
            let id = try arguments.requiredString("id")
            guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else {
                throw AMCPError.unavailable("Reminder not found")
            }
            return Self.json(reminder)
        }
        guard tool == "reminders_search" else { throw AMCPError.invalid("Unknown Reminders tool") }
        let calendars: [EKCalendar]?
        if let list = arguments["list_id"]?.string {
            guard let calendar = store.calendar(withIdentifier: list), calendar.allowedEntityTypes.contains(.reminder) else {
                throw AMCPError.unavailable("Reminders list not found")
            }
            calendars = [calendar]
        } else { calendars = nil }
        let predicate = store.predicateForReminders(in: calendars)
        let query = arguments["query"]?.string
        let completed = arguments["completed"]?.boolean
        let limit = try arguments.limit()
        return try await withCheckedThrowingContinuation { continuation in
            store.fetchReminders(matching: predicate) { reminders in
                guard let reminders else {
                    continuation.resume(throwing: AMCPError.unavailable("Cannot fetch reminders")); return
                }
                let result = reminders.filter { reminder in
                    (completed == nil || reminder.isCompleted == completed) &&
                    (query == nil || (reminder.title ?? "").localizedCaseInsensitiveContains(query!) ||
                     (reminder.notes ?? "").localizedCaseInsensitiveContains(query!))
                }.sorted { ReminderSortKey($0) < ReminderSortKey($1) }
                continuation.resume(returning: .array(result.prefix(limit).map(Self.json)))
            }
        }
    }
    nonisolated static func json(_ reminder: EKReminder) -> JSON {
        var object: [String: JSON] = [
            "id": .string(reminder.calendarItemIdentifier),
            "list_id": .string(reminder.calendar.calendarIdentifier),
            "title": .string(reminder.title ?? ""),
            "notes": reminder.notes.map(JSON.string) ?? .null,
            "completed": .bool(reminder.isCompleted),
            "priority": .number(Double(reminder.priority)),
        ]
        if let due = reminder.dueDateComponents {
            object["due"] = .object([
                "year": due.year.map { .number(Double($0)) } ?? .null,
                "month": due.month.map { .number(Double($0)) } ?? .null,
                "day": due.day.map { .number(Double($0)) } ?? .null,
                "hour": due.hour.map { .number(Double($0)) } ?? .null,
                "minute": due.minute.map { .number(Double($0)) } ?? .null,
                "time_zone": due.timeZone.map { .string($0.identifier) } ?? .null,
            ])
        }
        return .object(object)
    }
}

@MainActor
private struct EventKitWritingStore: ReminderWritingStore {
    let store: EKEventStore
    func load(identifier: String) throws -> ReminderDraft {
        guard let reminder = store.calendarItem(withIdentifier: identifier) as? EKReminder else {
            throw AMCPError.unavailable("Reminder not found")
        }
        return ReminderDraft(title: reminder.title ?? "", notes: reminder.notes, completed: reminder.isCompleted, listID: reminder.calendar.calendarIdentifier)
    }
    func save(_ draft: ReminderDraft, identifier: String?) throws -> JSON {
        let reminder: EKReminder
        if let identifier {
            guard let existing = store.calendarItem(withIdentifier: identifier) as? EKReminder else {
                throw AMCPError.unavailable("Reminder not found")
            }
            reminder = existing
        } else {
            reminder = EKReminder(eventStore: store)
            let calendar: EKCalendar?
            if let listID = draft.listID { calendar = store.calendar(withIdentifier: listID) }
            else { calendar = store.defaultCalendarForNewReminders() }
            guard let calendar, calendar.allowedEntityTypes.contains(.reminder) else {
                throw AMCPError.unavailable("Writable Reminders list not found")
            }
            reminder.calendar = calendar
        }
        guard reminder.calendar.allowsContentModifications else { throw AMCPError.denied("Reminders list is read-only") }
        reminder.title = draft.title
        reminder.notes = draft.notes
        reminder.isCompleted = draft.completed
        try store.save(reminder, commit: true)
        return RemindersBackend.json(reminder)
    }
}
