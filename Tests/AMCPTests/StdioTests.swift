import Foundation
import Testing
import AMCPCore

@Test func stdioDrainsPipedRequestsAndUsesSyntheticDatabases() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let process = Process()
    process.executableURL = root.appendingPathComponent(".build/debug/amcp")
    process.arguments = ["serve", "--stdio", "--in-process"]
    process.environment = ProcessInfo.processInfo.environment.merging([
        "AMCP_DATA_DIR": directory.path,
        "AMCP_MESSAGES_DB": fixture("chat.db").path,
        "AMCP_NOTES_DB": fixture("NoteStore.sqlite").path,
        "AMCP_CONTACTS_FILE": fixture("contacts.json").path,
    ]) { _, new in new }
    let input = Pipe()
    let output = Pipe()
    process.standardInput = input
    process.standardOutput = output
    try process.run()
    let requests = #"""
        {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"fixture-test","version":"1"}}}
        {"jsonrpc":"2.0","method":"notifications/initialized"}
        {"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}
        {"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"notes_get","arguments":{"id":"2"}}}
        {"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"messages_search","arguments":{"query":"😀"}}}
        []
        """# + "\n"
    try input.fileHandleForWriting.write(contentsOf: Data(requests.utf8))
    try input.fileHandleForWriting.close()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitForExit()
    #expect(process.terminationStatus == 0)
    let responses = try String(decoding: data, as: UTF8.self).split(separator: "\n").map {
        try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
    }
    #expect(responses.count == 5)
    #expect(Set(responses.compactMap { $0["id"] as? Int }) == [1, 2, 3, 4])
    let initialized = try #require(responses.first { $0["id"] as? Int == 1 }?["result"] as? [String: Any])
    #expect(initialized["protocolVersion"] as? String == "2025-06-18")
    let listing = try #require(responses.first { $0["id"] as? Int == 2 }?["result"] as? [String: Any])
    #expect((listing["tools"] as? [Any])?.count == 12)
    for identifier in [3, 4] {
        let result = try #require(responses.first { $0["id"] as? Int == identifier }?["result"] as? [String: Any])
        #expect(result["isError"] as? Bool == false)
    }
    let text = String(decoding: data, as: UTF8.self)
    #expect(text.contains("Milk"))
    #expect(text.contains("m2"))
    #expect(text.contains("MCP stdio does not accept batches"))
}
