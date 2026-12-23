import Foundation
import Darwin
import Testing
import AMCPCore
import AMCPIPC

@Test func socketChecksOwnershipTypePermissionsAndPeer() throws {
    let directory = URL(fileURLWithPath: "/tmp/amcp-ipc-\(UUID().uuidString)")
    try privateDirectory(directory)
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appendingPathComponent("service.sock").path
    try Data("keep".utf8).write(to: URL(fileURLWithPath: path))
    #expect(throws: AMCPError.self) { try LocalSocket.listen(path: path) }
    #expect(try String(contentsOfFile: path, encoding: .utf8) == "keep")
    try FileManager.default.removeItem(atPath: path)
    let listener = try LocalSocket.listen(path: path)
    defer { close(listener) }
    #expect(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int == 0o600)
    let client = try #require(try LocalSocket.connect(path: path))
    defer { close(client) }
    let accepted = try LocalSocket.accept(listener)
    defer { close(accepted) }
    try LocalSocket.verifyPeer(accepted)
    #expect(throws: AMCPError.self) { try LocalSocket.listen(path: path) }
}

@Test func socketRejectsLongPathsAndReportsMissingDaemon() throws {
    #expect(throws: AMCPError.self) { try LocalSocket.connect(path: "/tmp/" + String(repeating: "x", count: 104)) }
    #expect(try LocalSocket.connect(path: "/tmp/amcp-missing-\(UUID().uuidString)") == nil)
}

@Test func agentPlistUsesExplicitPathsAndPrivateUmask() {
    let root = URL(fileURLWithPath: "/tmp/amcp-plist")
    let properties = AgentInstallation.properties(executable: root.appendingPathComponent("amcpd"), paths: DataPaths(root: root), environment: [:])
    #expect(properties["Label"] as? String == "cz.schovi.amcp")
    #expect(properties["ProgramArguments"] as? [String] == ["/tmp/amcp-plist/amcpd", "--daemon"])
    #expect(properties["Umask"] as? Int == 0o077)
    #expect(properties["KeepAlive"] as? Bool == true)
    #expect(properties["AssociatedBundleIdentifiers"] as? [String] == ["cz.schovi.amcp"])
}

@Test func daemonServesIsolatedClientsAndHelperCounts() async throws {
    let directory = URL(fileURLWithPath: "/tmp/amcp-daemon-\(UUID().uuidString)")
    try privateDirectory(directory)
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    var policy = Policy()
    try policy.set(.reminders, .off)
    try policy.set(.calendar, .off)
    try policy.save(to: directory.appendingPathComponent("policy.json"))
    let socket = directory.appendingPathComponent("amcpd.sock")
    let process = Process()
    process.executableURL = root.appendingPathComponent(".build/debug/amcpd")
    process.environment = ProcessInfo.processInfo.environment.merging([
        "AMCP_DATA_DIR": directory.path, "AMCP_SOCKET_PATH": socket.path,
        "AMCP_MESSAGES_DB": fixture("chat.db").path, "AMCP_NOTES_DB": fixture("NoteStore.sqlite").path,
        "AMCP_CONTACTS_FILE": fixture("contacts.json").path,
    ]) { _, value in value }
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    defer { process.terminate(); process.waitForExit() }
    var ready = false
    for _ in 0..<200 {
        if let descriptor = try LocalSocket.connect(path: socket.path) { close(descriptor); ready = true; break }
        guard process.isRunning else { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(ready)
    guard ready else { return }
    // A burst of clients that connect and vanish must not stop the accept loop or make the daemon look absent.
    for _ in 0..<40 { if let descriptor = try LocalSocket.connect(path: socket.path, refusedRetries: 10) { close(descriptor) } }
    try await withThrowingTaskGroup(of: Void.self) { group in
        for _ in 0..<3 {
            group.addTask {
                let status = try #require(try DaemonClient.call(tool: "amcp_status", socket: socket))
                #expect(try status.encoded().contains("subprocess helpers"))
            }
        }
        try await group.waitForAll()
    }
    let folders = try #require(try DaemonClient.call(tool: "notes_folders", socket: socket))
    #expect(try HelperProtocol.count(folders, tool: "notes_folders").encoded().contains("\"count\":1"))
    let chats = try #require(try DaemonClient.call(tool: "messages_chats", socket: socket))
    #expect(try HelperProtocol.count(chats, tool: "messages_chats").encoded().contains("\"count\":1"))
    // The daemon joins names from the contacts helper; the reader never sees Contacts.
    #expect(try chats.encoded().contains("Fixture Person"))
    let shim = Process()
    shim.executableURL = root.appendingPathComponent(".build/debug/amcp")
    shim.arguments = ["serve", "--stdio"]
    shim.environment = process.environment
    let input = Pipe()
    let output = Pipe()
    shim.standardInput = input
    shim.standardOutput = output
    try shim.run()
    let initialize = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"socket-test","version":"1"}}}"# + "\n"
    try input.fileHandleForWriting.write(contentsOf: Data(initialize.utf8))
    try input.fileHandleForWriting.close()
    let response = output.fileHandleForReading.readDataToEndOfFile()
    shim.waitForExit()
    #expect(shim.terminationStatus == 0)
    #expect(String(decoding: response, as: UTF8.self).contains("serverInfo"))
    #expect(try String(contentsOf: directory.appendingPathComponent("audit.jsonl"), encoding: .utf8).contains("[redacted]"))
}

@Test func helpersRejectOtherDomainsBeforeAccess() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    var policy = Policy()
    try policy.set(.reminders, .write)
    try policy.set(.messages, .write)
    try policy.save(to: directory.appendingPathComponent("policy.json"))
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    for (helper, request) in [
        // The reader serves messages_send only as a read-only stage, and no read tool accepts a stage.
        ("amcp-reader-helper", BackendRequest(tool: "messages_send", arguments: ["to": .string("+420777000111"), "text": .string("Never sent")])),
        ("amcp-reader-helper", BackendRequest(tool: "messages_chats", send: .object(["stage": .string("resolve")]))),
        ("amcp-reader-helper", BackendRequest(tool: "reminders_create", arguments: ["title": .string("Never saved")])),
        ("amcp-reminders-helper", BackendRequest(tool: "notes_folders")),
        // Both use EventKit, but each helper serves only its own domain.
        ("amcp-reminders-helper", BackendRequest(tool: "calendar_events")),
        ("amcp-calendar-helper", BackendRequest(tool: "reminders_lists")),
        ("amcp-contacts-helper", BackendRequest(tool: "notes_folders", exportContacts: true)),
    ] {
        let process = Process()
        process.executableURL = root.appendingPathComponent(".build/debug/\(helper)")
        process.environment = ProcessInfo.processInfo.environment.merging(["AMCP_DATA_DIR": directory.path]) { _, value in value }
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(request))
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitForExit()
        let response = try JSONDecoder().decode(BackendResponse.self, from: data)
        #expect(process.terminationStatus == 0)
        #expect(response.category == "denied")
        #expect(response.error?.contains("domain denied") == true)
    }
}

private func startDaemon(_ environment: [String: String], socket: URL) async throws -> Process {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let process = Process()
    process.executableURL = root.appendingPathComponent(".build/debug/amcpd")
    process.arguments = ["--daemon"]
    process.environment = environment
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    for _ in 0..<200 {
        if let descriptor = try LocalSocket.connect(path: socket.path) { close(descriptor); return process }
        try await Task.sleep(for: .milliseconds(20))
    }
    process.terminate()
    throw AMCPError.unavailable("Test daemon did not start")
}

@Test func shimSessionSurvivesAStoppedAndRestartedDaemon() async throws {
    let directory = URL(fileURLWithPath: "/tmp/amcp-shim-\(UUID().uuidString.prefix(8))")
    try privateDirectory(directory)
    defer { try? FileManager.default.removeItem(at: directory) }
    var policy = Policy()
    try policy.set(.reminders, .off)
    try policy.set(.calendar, .off)
    try policy.save(to: directory.appendingPathComponent("policy.json"))
    let socket = directory.appendingPathComponent("amcpd.sock")
    let environment = ProcessInfo.processInfo.environment.merging([
        "AMCP_DATA_DIR": directory.path, "AMCP_SOCKET_PATH": socket.path, "AMCP_DAEMON_WAIT_SECONDS": "0.3",
        "AMCP_MESSAGES_DB": fixture("chat.db").path, "AMCP_NOTES_DB": fixture("NoteStore.sqlite").path,
        "AMCP_CONTACTS_FILE": fixture("contacts.json").path,
    ]) { _, value in value }
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let shim = Process()
    shim.executableURL = root.appendingPathComponent(".build/debug/amcp")
    shim.arguments = ["serve", "--stdio"]
    shim.environment = environment
    let input = Pipe(), output = Pipe()
    shim.standardInput = input
    shim.standardOutput = output
    shim.standardError = FileHandle.nullDevice
    try shim.run()
    defer { try? input.fileHandleForWriting.close(); shim.terminate(); shim.waitForExit() }
    var identifier = 0
    func rpc(_ method: String, _ params: String) throws -> String {
        identifier += 1
        try input.fileHandleForWriting.write(contentsOf: Data(#"{"jsonrpc":"2.0","id":\#(identifier),"method":"\#(method)","params":\#(params)}"#.utf8 + [10]))
        var line = Data()
        while let byte = try output.fileHandleForReading.read(upToCount: 1), !byte.isEmpty, byte[0] != 10 { line.append(byte) }
        return String(decoding: line, as: UTF8.self)
    }
    let folders = #"{"name":"notes_folders","arguments":{}}"#
    // The shim answers the handshake itself, with no daemon at all.
    #expect(try rpc("initialize", #"{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"1"}}"#).contains("serverInfo"))
    try input.fileHandleForWriting.write(contentsOf: Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8 + [10]))
    // Daemon down: tools are listed from policy, and a call fails with the fix, never with another process's permissions.
    let listed = try rpc("tools/list", "{}")
    #expect(listed.contains("notes_folders") && !listed.contains("reminders_lists"))
    let down = try rpc("tools/call", folders)
    #expect(down.contains(#""isError":true"#) && down.contains("background service is not running"))
    var daemon = try await startDaemon(environment, socket: socket)
    #expect(try rpc("tools/call", folders).contains("Fixture folder"))
    daemon.terminate(); daemon.waitForExit()
    #expect(try rpc("tools/call", folders).contains("background service is not running"))
    daemon = try await startDaemon(environment, socket: socket)
    defer { daemon.terminate(); daemon.waitForExit() }
    // Same shim, same MCP session, new daemon.
    #expect(try rpc("tools/call", folders).contains("Fixture folder"))
    #expect(shim.isRunning)
}
