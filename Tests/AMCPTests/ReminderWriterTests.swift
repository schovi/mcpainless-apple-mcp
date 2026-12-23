import Foundation
import Testing
import AMCPCore
@testable import RemindersBackend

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

@Test @MainActor func reminderDuePriorityAndListChangeOnlyWhenPassed() throws {
    let store = MemoryReminderStore()
    _ = try ReminderWriter.call("reminders_create", arguments: ["title": .string("Call"), "due": .string("2026-12-24T15:30"), "priority": .string("high")], store: store)
    let due = try #require(store.records["created"]?.due)
    #expect(due.year == 2026 && due.month == 12 && due.day == 24 && due.hour == 15 && due.minute == 30)
    #expect(store.records["created"]?.priority == 1)
    _ = try ReminderWriter.call("reminders_update", arguments: ["id": .string("created"), "list_id": .string("home")], store: store)
    #expect(store.records["created"]?.listID == "home" && store.records["created"]?.due == due && store.records["created"]?.priority == 1)
    _ = try ReminderWriter.call("reminders_update", arguments: ["id": .string("created"), "due": .string("2026-12-31"), "priority": .string("none")], store: store)
    // A plain date has no hour, so Reminders shows no time and sets no notification.
    #expect(store.records["created"]?.due?.day == 31 && store.records["created"]?.due?.hour == nil && store.records["created"]?.priority == 0)
    _ = try ReminderWriter.call("reminders_update", arguments: ["id": .string("created"), "due": .string("")], store: store)
    #expect(store.records["created"]?.due == nil)
    #expect([0, 1, 4, 5, 6, 9].map(ReminderDraft.priorityName) == ["none", "high", "high", "medium", "low", "low"])
}

@Test func dueFilterSkipsRemindersWithoutADate() throws {
    let noon = try DateInput("2026-12-24T12:00").date, day = try DateInput("2026-12-24")
    #expect(isDue(nil, after: nil, before: nil) && !isDue(nil, after: day.date, before: nil) && !isDue(nil, after: nil, before: noon))
    #expect(isDue(noon, after: day.date, before: day.rangeEnd) && isDue(noon, after: noon, before: nil) && !isDue(noon, after: nil, before: noon))
}
