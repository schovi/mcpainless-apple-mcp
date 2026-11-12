import Foundation
import Testing
import AMCPCore
import AMCPServer
import MessagesReader

private let people = ContactIndex([
    ContactRecord(id: "1", name: "Jana Nováková", phones: ["777 123 456"], emails: ["Jana@Example.invalid"]),
    ContactRecord(id: "2", name: "Shared A", phones: ["+1 (555) 010-0999"], emails: []),
    ContactRecord(id: "3", name: "Shared B", phones: ["5550100999"], emails: []),
    ContactRecord(id: "4", name: "Jana Nováková", phones: ["+420777123456"], emails: []),
    ContactRecord(id: "5", name: "Bank", phones: ["1234"], emails: []),
])

@Test func contactIndexMatchesHandlesAcrossFormats() throws {
    #expect(people.name(for: "+420777123456") == "Jana Nováková")
    #expect(people.name(for: "jana@example.invalid") == "Jana Nováková")
    #expect(people.name(for: "1234") == "Bank")
    #expect(people.name(for: "91234") == nil)
    // Different people on one number get no name instead of a guess.
    #expect(people.name(for: "+15550100999") == nil)
    #expect(people.name(for: "") == nil)
    #expect(people.keys(matchingName: "jana") == ["777123456", "jana@example.invalid"])
    #expect(people.search("+420 777 123 456", limit: 10).map(\.id) == ["1", "4"])
    #expect(people.search("shared", limit: 1).map(\.id) == ["2"])
    #expect(try ContactIndex(json: people.json).records == people.records)
}

@Test func policyWithoutContactsDecodesAndContactsStaysReadOnly() throws {
    let legacy = Data(#"{"messages":"read","notes":"off","reminders":"write"}"#.utf8)
    var policy = try JSONDecoder().decode(Policy.self, from: legacy)
    #expect(policy.contacts == .read)
    #expect(policy.notes == .off)
    #expect(throws: AMCPError.self) { try policy.set(.contacts, .write) }
}

@Test func messageChatsFilterOnlyByResolvedContactKeys() throws {
    let reader = MessagesReader(source: fixture("chat.db"))
    let all = try reader.call("messages_chats", arguments: [:]).encoded()
    #expect(all.contains(#""participants":[{"handle":"fixture@example.invalid"}]"#))
    #expect(try reader.call("messages_chats", arguments: ["contact": .string("x")], contactKeys: ["fixture@example.invalid"]).encoded().contains("chat-1"))
    #expect(try reader.call("messages_chats", arguments: ["contact": .string("x")], contactKeys: []).encoded() == "[]")
    #expect(throws: AMCPError.self) { try reader.call("messages_chats", arguments: ["contact": .string("x")]) }
}

@Test func applicationJoinsContactNamesIntoMessages() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let paths = DataPaths(root: directory, messages: fixture("chat.db"), notes: fixture("NoteStore.sqlite"), contacts: fixture("contacts.json"))
    let application = await Application(paths: paths)
    let chats = try await application.call("messages_chats", arguments: ["contact": .string("fixture")]).encoded()
    #expect(chats.contains(#""name":"Fixture Person""#))
    #expect(try await application.call("messages_chats", arguments: ["contact": .string("Nobody")]).encoded().contains(#""data":[]"#))
    let thread = try await application.call("messages_thread", arguments: ["chat_id": .string("chat-1")])
    guard case .object(let root) = thread, case .object(let data) = root["data"], case .array(let messages) = data["messages"] else {
        Issue.record("Unexpected thread shape"); return
    }
    let names = messages.compactMap { message -> String? in
        guard case .object(let object) = message else { return nil }
        return "\(object["id"]?.string ?? ""):\(object["sender_name"]?.string ?? "-")"
    }
    // Outgoing messages carry the recipient's handle and must not be named as sender.
    #expect(names.sorted() == ["m1:Fixture Person", "m2:-", "m3:-"])
    #expect(try await application.call("contacts_search", arguments: ["query": .string("+420 777 000 111")]).encoded().contains("contact-1"))
    var policy = Policy()
    try policy.set(.contacts, .off)
    try policy.save(to: paths.policy)
    await #expect(throws: AMCPError.self) { try await application.call("messages_chats", arguments: ["contact": .string("fixture")]) }
    #expect(try await application.call("messages_thread", arguments: ["chat_id": .string("chat-1")]).encoded().contains("sender_name") == false)
    let tools = try await MCPService.tools(for: application)
    #expect(!tools.contains { $0.name == "contacts_search" })
}
