import Foundation
import AMCPCore

public struct ReminderDraft: Sendable, Equatable {
    public var title: String
    public var notes: String?
    public var completed: Bool
    public var listID: String?
    public var due: DateComponents?
    /// The EventKit scale: 0 none, 1 to 4 high, 5 medium, 6 to 9 low.
    public var priority: Int
    public init(title: String, notes: String? = nil, completed: Bool = false, listID: String? = nil, due: DateComponents? = nil, priority: Int = 0) {
        self.title = title; self.notes = notes; self.completed = completed; self.listID = listID; self.due = due; self.priority = priority
    }

    static let priorities = ["none": 0, "high": 1, "medium": 5, "low": 9]
    static func priorityName(_ value: Int) -> String {
        switch value {
        case 1...4: "high"
        case 5: "medium"
        case 6...9: "low"
        default: "none"
        }
    }
    /// A due date without a time stays a date; Reminders shows a time only when the components have an hour.
    static func components(_ due: DateInput) -> DateComponents {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        var components = calendar.dateComponents(due.dayOnly ? [.year, .month, .day] : [.year, .month, .day, .hour, .minute, .second, .timeZone], from: due.date)
        components.calendar = calendar
        return components
    }
    /// Applies the arguments that are present and leaves every other field alone.
    mutating func apply(_ arguments: Arguments) throws {
        if let title = arguments["title"]?.string { self.title = title }
        if let list = arguments["list_id"]?.string { listID = list }
        if let notes = arguments["notes"]?.string { self.notes = notes.isEmpty ? nil : notes }
        if arguments["due"]?.string == "" { due = nil }
        else if let due = try arguments.date("due") { self.due = Self.components(due) }
        if let name = arguments["priority"]?.string {
            guard let value = Self.priorities[name] else { throw AMCPError.invalid("priority must be none, low, medium or high") }
            priority = value
        }
    }
}

@MainActor
public protocol ReminderWritingStore {
    func load(identifier: String) throws -> ReminderDraft
    func save(_ draft: ReminderDraft, identifier: String?) throws -> JSON
}

@MainActor
public enum ReminderWriter {
    public static func call(_ tool: String, arguments: Arguments, store: any ReminderWritingStore) throws -> JSON {
        switch tool {
        case "reminders_create":
            var draft = ReminderDraft(title: try arguments.requiredString("title"))
            try draft.apply(arguments)
            return try store.save(draft, identifier: nil)
        case "reminders_update", "reminders_complete":
            let identifier = try arguments.requiredString("id")
            var draft = try store.load(identifier: identifier)
            if tool == "reminders_complete" { draft.completed = arguments["completed"]?.boolean ?? true }
            else {
                guard arguments.count > 1 else { throw AMCPError.invalid("Provide at least one field to update") }
                try draft.apply(arguments)
            }
            return try store.save(draft, identifier: identifier)
        default: throw AMCPError.invalid("Unknown Reminders write tool")
        }
    }
}
