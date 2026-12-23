import Foundation
import Testing
import AMCPCore
@testable import AMCPServer

@Test func applicationFiltersAndRechecksPolicy() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let paths = DataPaths(root: directory, messages: fixture("chat.db"), notes: fixture("NoteStore.sqlite"))
    let application = await Application(paths: paths)
    #expect(try await MCPService.tools(for: application).count == 13)
    var policy = Policy()
    try policy.set(.messages, .off)
    try policy.save(to: paths.policy)
    let tools = try await MCPService.tools(for: application)
    #expect(!tools.contains { $0.name.hasPrefix("messages_") })
    await #expect(throws: AMCPError.self) { try await application.call("messages_chats", arguments: [:]) }
    let log = try String(contentsOf: paths.audit, encoding: .utf8)
    #expect(log.contains("error"))
    #expect(!log.contains("fixture@example.invalid"))
    let schema = try JSONEncoder().encode(tools.first { $0.name == "notes_get" }!.inputSchema)
    let object = try JSONDecoder().decode([String: JSON].self, from: schema)
    #expect(object["additionalProperties"] == .bool(false))
    #expect(object["required"] == .array([.string("id")]))
}

@Test func applicationFailsClosedWhenAuditUnavailable() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let paths = DataPaths(root: directory, messages: fixture("chat.db"), notes: fixture("NoteStore.sqlite"))
    try FileManager.default.createDirectory(at: paths.audit, withIntermediateDirectories: false)
    let application = await Application(paths: paths)
    await #expect(throws: (any Error).self) { try await application.call("notes_get", arguments: ["id": .string("2")]) }
}

@Test func unsupportedSchemasHideDomainTools() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let application = await Application(paths: DataPaths(root: directory, messages: fixture("unknown.sqlite"), notes: fixture("unknown.sqlite")))
    let tools = try await MCPService.tools(for: application)
    #expect(!tools.contains { $0.name.hasPrefix("messages_") || $0.name.hasPrefix("notes_") })
    #expect(try await application.doctor().encoded().contains("Unsupported schema"))
}

@Test func writeToolsRequireExplicitDomainPolicy() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let paths = DataPaths(root: directory, messages: fixture("chat.db"), notes: fixture("NoteStore.sqlite"))
    let application = await Application(paths: paths)
    await #expect(throws: AMCPError.self) { try await application.call("reminders_create", arguments: ["title": .string("Never persisted")]) }
    var policy = Policy()
    try policy.set(.reminders, .write)
    try policy.save(to: paths.policy)
    let tools = try await MCPService.tools(for: application)
    #expect(tools.contains { $0.name == "reminders_create" && $0.annotations.readOnlyHint == false })
    try Router.route("reminders_update", policy: policy).validate(["id": .string("existing"), "notes": .string("")])
    #expect(!tools.contains { $0.name == "messages_send" || $0.name == "reminders_delete" })
}

@Test func everyToolAndParameterIsDescribed() {
    for tool in MCPService.tools(routes: Router.routes) {
        #expect(ToolDescriptions.title(tool.name) != tool.name && tool.description != tool.name, "\(tool.name)")
        #expect(tool.annotations.title != nil && tool.annotations.readOnlyHint != nil)
    }
    for route in Router.routes {
        for name in route.required + route.optional { #expect(ToolDescriptions.parameter(name, of: route.tool) != name, "\(route.tool).\(name)") }
        #expect(!(route.writes && MCPService.tools(routes: [route])[0].annotations.destructiveHint == nil))
    }
}
