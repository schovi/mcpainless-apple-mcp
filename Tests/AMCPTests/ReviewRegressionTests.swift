import Foundation
import Testing
import MCP
import AMCPCore
@testable import AMCPServer
@testable import AMCPIPC

private actor SlowOutputTransport: Transport {
    nonisolated let logger = StdioTransport().logger
    private var active = 0
    private(set) var maximumActive = 0
    func connect() {}
    func disconnect() {}
    func receive() -> AsyncThrowingStream<Data, any Error> { AsyncThrowingStream { $0.finish() } }
    func send(_ data: Data) async throws {
        active += 1
        maximumActive = max(maximumActive, active)
        defer { active -= 1 }
        try await Task.sleep(for: .milliseconds(20))
    }
}

@Test func concurrentRepliesNeverOverlapTransportWrites() async throws {
    let output = SlowOutputTransport()
    let transport = DrainingStdioTransport(base: output)
    try await withThrowingTaskGroup(of: Void.self) { group in
        for identifier in 1...12 {
            group.addTask {
                try await transport.send(Data("{\"jsonrpc\":\"2.0\",\"id\":\(identifier),\"result\":{}}".utf8))
            }
        }
        try await group.waitForAll()
    }
    #expect(await output.maximumActive == 1)
}

@Test func socketPathUsesTheSuppliedEnvironment() {
    let paths = DataPaths(environment: ["AMCP_DATA_DIR": "/tmp/amcp-custom", "AMCP_SOCKET_PATH": "/tmp/amcp-custom.sock"])
    #expect(paths.socket.path == "/tmp/amcp-custom.sock")
    #expect(DataPaths(environment: ["AMCP_DATA_DIR": "/tmp/amcp-custom"]).socket.path == "/tmp/amcp-custom/amcpd.sock")
}

@Test func failedAgentReplacementRestoresPreviousConfiguration() throws {
    let previous = Data("previous configuration".utf8)
    var actions: [String] = []
    #expect(throws: AMCPError.self) {
        try AgentInstallation.replaceWithRollback(previous: previous, stop: { actions.append("stop") }, start: {
            actions.append("start")
            throw AMCPError.unavailable("New agent failed")
        }, restore: { restored in
            #expect(restored == previous)
            actions.append("restore")
        })
    }
    #expect(actions == ["stop", "start", "restore"])
    actions = []
    try AgentInstallation.replaceWithRollback(previous: previous, stop: { actions.append("stop") }, start: { actions.append("start") }, restore: { _ in actions.append("restore") })
    #expect(actions == ["stop", "start"])
}

@Test func failedAgentStopDoesNotAttemptReplacement() {
    var started = false
    var restored = false
    #expect(throws: AMCPError.self) {
        try AgentInstallation.replaceWithRollback(previous: Data(), stop: { throw AMCPError.denied("Cannot stop") }, start: { started = true }, restore: { _ in restored = true })
    }
    #expect(!started && !restored)
}

@Test func failedRollbackIsReportedInsteadOfHidden() {
    #expect(throws: AMCPError.self) {
        try AgentInstallation.replaceWithRollback(previous: Data(), stop: {}, start: {
            throw AMCPError.unavailable("New agent failed")
        }, restore: { _ in throw AMCPError.unavailable("Previous agent failed") })
    }
    var stopped = false
    var restored = false
    #expect(throws: AMCPError.self) {
        try AgentInstallation.replaceWithRollback(previous: nil, stop: { stopped = true }, start: {
            throw AMCPError.unavailable("New agent failed")
        }, restore: { _ in restored = true })
    }
    #expect(!stopped && !restored)
}
