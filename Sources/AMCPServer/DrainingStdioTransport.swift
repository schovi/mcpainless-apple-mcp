import Foundation
import MCP

// The SDK dispatches requests in child tasks. Keep its input stream open until their replies reach stdout.
actor DrainingStdioTransport: Transport {
    nonisolated let logger = StdioTransport().logger
    private let base: StdioTransport
    private let stream: AsyncThrowingStream<Data, any Error>
    private let continuation: AsyncThrowingStream<Data, any Error>.Continuation
    private var pendingResponses = 0
    private var inputEnded = false
    private var reader: Task<Void, Never>?

    init(input: Int32 = 0, output: Int32 = 1) {
        base = StdioTransport(input: .init(rawValue: input), output: .init(rawValue: output))
        (stream, continuation) = AsyncThrowingStream.makeStream()
    }
    func connect() async throws {
        try await base.connect()
        reader = Task {
            do {
                for try await data in await base.receive() {
                    if let object = try? JSONSerialization.jsonObject(with: data), object is [Any] {
                        try await base.send(Data(#"{"jsonrpc":"2.0","id":null,"error":{"code":-32600,"message":"MCP stdio does not accept batches"}}"#.utf8))
                        continue
                    }
                    pendingResponses += Self.responseCount(data)
                    continuation.yield(data)
                }
                inputEnded = true
                finishIfDrained()
            } catch { continuation.finish(throwing: error) }
        }
    }
    func send(_ data: Data) async throws {
        try await base.send(data)
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           object["method"] == nil, object["id"] != nil {
            pendingResponses = max(0, pendingResponses - 1)
        }
        finishIfDrained()
    }
    func receive() -> AsyncThrowingStream<Data, any Error> { stream }
    func disconnect() async {
        reader?.cancel()
        continuation.finish()
        await base.disconnect()
    }
    private func finishIfDrained() {
        if inputEnded && pendingResponses == 0 { continuation.finish() }
    }
    private static func responseCount(_ data: Data) -> Int {
        guard let object = try? JSONSerialization.jsonObject(with: data) else { return 1 }
        if let request = object as? [String: Any] {
            if request["method"] != nil && request["id"] == nil { return 0 }
            if request["method"] == nil && (request["result"] != nil || request["error"] != nil) { return 0 }
            return 1
        }
        // MCP stdio accepts individual messages, not JSON-RPC batches.
        return 1
    }
}
