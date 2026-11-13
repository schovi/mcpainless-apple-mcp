import Foundation
import Testing
import AMCPCore

func temporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("amcp-test-\(UUID().uuidString)")
    try privateDirectory(directory)
    return directory
}

func fixture(_ name: String) -> URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/synthetic/\(name)")
}

@Test func policyDefaultsAndRouting() throws {
    var policy = Policy()
    #expect(Router.routes.filter { !($0.writes) }.allSatisfy { policy.allows($0) })
    #expect(Router.routes.filter(\.writes).allSatisfy { !policy.allows($0) })
    try policy.set(.messages, .off)
    #expect(throws: AMCPError.self) { try Router.route("messages_search", policy: policy) }
    #expect(throws: AMCPError.self) { try Router.route("messages_send", policy: policy) }
    let write = Route("test", .reminders, "mock", writes: true)
    #expect(!policy.allows(write))
    try policy.set(.reminders, .write)
    #expect(policy.allows(write))
    #expect(try Router.route("notes_get", policy: policy).backend == "sqlite")
    #expect(try Router.route("reminders_get", policy: policy).backend == "eventkit")
}

@Test func policyPersistsAndRejectsMalformedConfig() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("policy.json")
    #expect(try Policy.load(from: file).notes == .read)
    var policy = Policy()
    try policy.set(.notes, .off)
    try policy.save(to: file)
    #expect(try Policy.load(from: file).notes == .off)
    // A policy saved before the switch existed keeps the confirmation dialog.
    try Data(#"{"reminders":"read","notes":"read","messages":"write"}"#.utf8).write(to: file)
    #expect(try Policy.load(from: file).confirmSend)
    #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
    try Data("{\"notes\":\"typo\"}".utf8).write(to: file)
    #expect(throws: (any Error).self) { try Policy.load(from: file) }
}

@Test func argumentsRejectWrongTypesAndUnknownKeys() throws {
    let route = try Router.route("messages_thread", policy: Policy())
    #expect(throws: AMCPError.self) { try route.validate([:]) }
    #expect(throws: AMCPError.self) { try route.validate(["chat_id": .number(1)]) }
    #expect(throws: AMCPError.self) { try route.validate(["chat_id": .string("c"), "limit": .number(1.5)]) }
    #expect(throws: AMCPError.self) { try route.validate(["chat_id": .string("c"), "limit": .number(201)]) }
    #expect(throws: AMCPError.self) { try route.validate(["chat_id": .string("c"), "extra": .bool(true)]) }
    try route.validate(["chat_id": .string("c"), "limit": .number(200)])
}

@Test func auditRedactsAndAppends() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("audit.jsonl")
    let audit = AuditLog(url: file)
    for result in ["requested", "ok"] { try await audit.append(AuditEvent(tool: "notes_get", backend: "sqlite", result: result)) }
    let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
    #expect(lines.count == 2)
    let event = try JSONDecoder().decode([String: JSON].self, from: Data(lines[0].utf8))
    #expect(event["arguments"] == .string("[redacted]"))
    #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
}
