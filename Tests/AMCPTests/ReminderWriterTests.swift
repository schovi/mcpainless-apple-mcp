import Foundation
import Testing
import AMCPCore
import RemindersBackend

@MainActor
private final class MemoryReminderStore: ReminderWritingStore {
    var records: [String: ReminderDraft] = [:]
    var saves = 0
    func load(identifier: String) throws -> ReminderDraft {
        guard let draft = records[identifier] else { throw AMCPError.unavailable("Reminder not found") }
        return draft
    }
    func save(_ draft: ReminderDraft, identifier: String?) throws -> JSON {
        let identifier = identifier ?? "created"
        records[identifier] = draft
        saves += 1
        return .object(["id": .string(identifier)])
    }
}

@Test @MainActor func reminderWritesUseInMemoryStoreOnly() throws {
    let store = MemoryReminderStore()
    _ = try ReminderWriter.call("reminders_create", arguments: ["title": .string("Fixture"), "list_id": .string("list-1"), "notes": .string("Keep")], store: store)
    #expect(store.records["created"] == ReminderDraft(title: "Fixture", notes: "Keep", listID: "list-1"))
    _ = try ReminderWriter.call("reminders_update", arguments: ["id": .string("created"), "title": .string("Changed")], store: store)
    #expect(store.records["created"]?.notes == "Keep")
    _ = try ReminderWriter.call("reminders_complete", arguments: ["id": .string("created")], store: store)
    #expect(store.records["created"]?.completed == true)
    _ = try ReminderWriter.call("reminders_complete", arguments: ["id": .string("created"), "completed": .bool(false)], store: store)
    _ = try ReminderWriter.call("reminders_update", arguments: ["id": .string("created"), "notes": .string("")], store: store)
    #expect(store.records["created"]?.notes == nil)
    #expect(store.records["created"]?.completed == false)
    #expect(store.records["created"]?.listID == "list-1")
    #expect(store.saves == 5)
}

@Test @MainActor func reminderWriteFailuresNeverSave() throws {
    let store = MemoryReminderStore()
    #expect(throws: AMCPError.self) { try ReminderWriter.call("reminders_create", arguments: [:], store: store) }
    #expect(throws: AMCPError.self) { try ReminderWriter.call("reminders_update", arguments: ["id": .string("missing"), "title": .string("x")], store: store) }
    store.records["existing"] = ReminderDraft(title: "Untouched")
    #expect(throws: AMCPError.self) { try ReminderWriter.call("reminders_update", arguments: ["id": .string("existing")], store: store) }
    #expect(store.saves == 0)
}
