import Foundation
import AMCPCore

public struct ReminderDraft: Sendable, Equatable {
    public var title: String
    public var notes: String?
    public var completed: Bool
    public var listID: String?
    public init(title: String, notes: String? = nil, completed: Bool = false, listID: String? = nil) {
        self.title = title; self.notes = notes; self.completed = completed; self.listID = listID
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
            let draft = ReminderDraft(title: try arguments.requiredString("title"), notes: arguments["notes"]?.string, listID: arguments["list_id"]?.string)
            return try store.save(draft, identifier: nil)
        case "reminders_update", "reminders_complete":
            let identifier = try arguments.requiredString("id")
            var draft = try store.load(identifier: identifier)
            if tool == "reminders_complete" { draft.completed = arguments["completed"]?.boolean ?? true }
            else {
                guard arguments["title"] != nil || arguments["notes"] != nil else { throw AMCPError.invalid("Provide title or notes to update") }
                if let title = arguments["title"]?.string { draft.title = title }
                if let notes = arguments["notes"]?.string { draft.notes = notes.isEmpty ? nil : notes }
            }
            return try store.save(draft, identifier: identifier)
        default: throw AMCPError.invalid("Unknown Reminders write tool")
        }
    }
}
