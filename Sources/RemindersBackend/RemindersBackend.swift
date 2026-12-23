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
        self.init(completed: reminder.isCompleted, due: DueDate(reminder.dueDateComponents)?.date,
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
            throw AMCPError.denied("AMCP has no access to Reminders. Open AMCP.app and click Request Access in the Reminders card.")
        }
        let store: EKEventStore
        if let existing = self.store { store = existing }
        else { store = EKEventStore(); self.store = store }
        if ["reminders_create", "reminders_update", "reminders_complete"].contains(tool) {
            return try ReminderWriter.call(tool, arguments: arguments, store: EventKitWritingStore(store: store))
        }
        if tool == "reminders_lists" {
            let preferred = store.defaultCalendarForNewReminders()?.calendarIdentifier
            return .array(store.calendars(for: .reminder).map { calendar in
                .object(["id": .string(calendar.calendarIdentifier), "title": .string(calendar.title), "writable": .bool(calendar.allowsContentModifications),
                         "default": .bool(calendar.calendarIdentifier == preferred)])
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
                throw AMCPError.unavailable("Reminders list not found; list them with reminders_lists")
            }
            calendars = [calendar]
        } else { calendars = nil }
        let predicate = store.predicateForReminders(in: calendars)
        let query = arguments["query"]?.string
        let completed = arguments["completed"]?.boolean
        let dueAfter = try arguments.date("due_after")?.date, dueBefore = try arguments.date("due_before")?.rangeEnd
        let limit = try arguments.limit()
        return try await withCheckedThrowingContinuation { continuation in
            store.fetchReminders(matching: predicate) { reminders in
                guard let reminders else {
                    continuation.resume(throwing: AMCPError.unavailable("Cannot fetch reminders")); return
                }
                let result = reminders.filter { reminder in
                    (completed == nil || reminder.isCompleted == completed) &&
                    DueDate.matches(reminder.dueDateComponents, after: dueAfter, before: dueBefore) &&
                    (query == nil || (reminder.title ?? "").localizedStandardContains(query!) ||
                     (reminder.notes ?? "").localizedStandardContains(query!))
                }.sorted { ReminderSortKey($0) < ReminderSortKey($1) }
                continuation.resume(returning: .object(["reminders": .array(result.prefix(limit).map(Self.json)), "total": .number(Double(result.count))]))
            }
        }
    }
    nonisolated static func json(_ reminder: EKReminder) -> JSON {
        var object: [String: JSON] = [
            "id": .string(reminder.calendarItemIdentifier),
            "list_id": .string(reminder.calendar.calendarIdentifier), "list": .string(reminder.calendar.title),
            "title": .string(reminder.title ?? ""),
            "notes": reminder.notes.map(JSON.string) ?? .null,
            "completed": .bool(reminder.isCompleted),
            "priority": .string(ReminderDraft.priorityName(reminder.priority)),
            "due": .null,
        ]
        if let due = DueDate(reminder.dueDateComponents) { object["due"] = .string(DateInput.text(due.date, dayOnly: due.dayOnly)) }
        if let date = reminder.completionDate { object["completed_at"] = .string(DateInput.text(date)) }
        if let url = reminder.url { object["url"] = .string(url.absoluteString) }
        if reminder.hasRecurrenceRules { object["recurring"] = .bool(true) }
        return .object(object)
    }
}

/// When a reminder is due. Without a time it is due all day, so it is not overdue before that day ends.
struct DueDate {
    let date: Date, dayOnly: Bool
    init?(_ components: DateComponents?) {
        guard var components, components.year != nil else { return nil }
        components.calendar = nil
        dayOnly = components.hour == nil
        // The stored time zone belongs to a time. A plain date is the same date everywhere.
        if dayOnly { components.timeZone = nil }
        guard let date = DateInput.calendar.date(from: components) else { return nil }
        self.date = date
    }
    /// `before` is exclusive. A reminder without a due date never matches a due filter.
    static func matches(_ components: DateComponents?, after: Date?, before: Date?) -> Bool {
        guard after != nil || before != nil else { return true }
        guard let due = DueDate(components) else { return false }
        guard due.dayOnly else { return due.date >= after ?? .distantPast && due.date < before ?? .distantFuture }
        let end = DateInput.calendar.date(byAdding: .day, value: 1, to: due.date) ?? due.date
        return end > after ?? .distantPast && end <= before ?? .distantFuture
    }
}

@MainActor
private struct EventKitWritingStore: ReminderWritingStore {
    let store: EKEventStore
    func load(identifier: String) throws -> ReminderDraft {
        guard let reminder = store.calendarItem(withIdentifier: identifier) as? EKReminder else {
            throw AMCPError.unavailable("Reminder not found")
        }
        return ReminderDraft(title: reminder.title ?? "", notes: reminder.notes, completed: reminder.isCompleted, listID: reminder.calendar.calendarIdentifier,
                             due: reminder.dueDateComponents, priority: reminder.priority)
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
        }
        if identifier == nil || draft.listID != reminder.calendar.calendarIdentifier {
            guard identifier == nil || reminder.calendar.allowsContentModifications else { throw AMCPError.denied("Reminders list is read-only") }
            // A wrong list id must fail, not fall back to the default list.
            let calendar = if let listID = draft.listID { store.calendar(withIdentifier: listID) } else { store.defaultCalendarForNewReminders() }
            guard let calendar, calendar.allowedEntityTypes.contains(.reminder) else {
                throw AMCPError.unavailable("Reminders list not found; list them with reminders_lists")
            }
            reminder.calendar = calendar
        }
        guard reminder.calendar.allowsContentModifications else { throw AMCPError.denied("Reminders list is read-only") }
        reminder.title = draft.title
        reminder.notes = draft.notes
        reminder.isCompleted = draft.completed
        reminder.priority = draft.priority
        if reminder.dueDateComponents != draft.due {
            reminder.dueDateComponents = draft.due
            // Reminders notifies through an alarm, not through the due date. Location alarms stay.
            for alarm in reminder.alarms ?? [] where alarm.absoluteDate != nil { reminder.removeAlarm(alarm) }
            if let due = DueDate(draft.due), !due.dayOnly { reminder.addAlarm(EKAlarm(absoluteDate: due.date)) }
        }
        do { try store.save(reminder, commit: true) }
        catch { throw AMCPError.unavailable("Reminders did not save the change: \(error.localizedDescription)") }
        return RemindersBackend.json(reminder)
    }
}
