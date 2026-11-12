import Foundation
import MCP

// The SDK dispatches requests in child tasks. Keep its input stream open until their replies reach stdout.
actor DrainingStdioTransport: Transport {
    nonisolated let logger = StdioTransport().logger
    private let base: any Transport
    private let stream: AsyncThrowingStream<Data, any Error>
    private let continuation: AsyncThrowingStream<Data, any Error>.Continuation
    private var pendingResponses = 0
    private var inputEnded = false
    private var reader: Task<Void, Never>?
    private var latestSend: Task<Void, any Error>?
    private var sendGeneration = 0

    init(input: Int32 = 0, output: Int32 = 1) {
        self.init(base: StdioTransport(input: .init(rawValue: input), output: .init(rawValue: output)))
    }
    init(base: any Transport) {
        self.base = base
        (stream, continuation) = AsyncThrowingStream.makeStream()
    }
    func connect() async throws {
        try await base.connect()
        reader = Task {
            do {
                for try await data in await base.receive() {
                    if let object = try? JSONSerialization.jsonObject(with: data), object is [Any] {
                        pendingResponses += 1
                        try await send(Data(#"{"jsonrpc":"2.0","id":null,"error":{"code":-32600,"message":"MCP stdio does not accept batches"}}"#.utf8))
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
        let previous = latestSend
        let base = self.base
        // Actor methods can overlap at await; queue whole frames to prevent partial-write interleaving.
        let task = Task {
            if let previous { try await previous.value }
            try await base.send(data)
        }
        latestSend = task
        sendGeneration += 1
        let generation = sendGeneration
        defer { if sendGeneration == generation { latestSend = nil } }
        try await task.value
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
