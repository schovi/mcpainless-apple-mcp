import Foundation
import Darwin
import AMCPCore

public enum DaemonClient {
    /// The daemon closed the connection before it answered. A read can be sent again; the outcome of a write is unknown.
    public struct ConnectionLost: Error {}
    public static let notRunning = "The AMCP background service is not running. Open AMCP.app to start it, then try again."

    /// Runs one request on its own connection and returns the JSON-RPC `result`.
    private static func exchange(_ descriptor: Int32, method: String, params: JSON, timeout: Int) throws -> JSON {
        var limit = timeval(tv_sec: timeout, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        func send(_ json: JSON) throws {
            do { try LocalSocket.write(Data((try json.encoded() + "\n").utf8), to: descriptor) } catch { throw ConnectionLost() }
        }
        func receive() throws -> JSON {
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while data.count < 16 * 1024 * 1024 {
                let count = Darwin.read(descriptor, &buffer, buffer.count)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw ConnectionLost() }
                data.append(contentsOf: buffer.prefix(count))
                // Each connection carries one response at a time, so the first newline ends it.
                if let end = data.firstIndex(of: 10) { return try JSONDecoder().decode(JSON.self, from: data.prefix(upTo: end)) }
            }
            throw AMCPError.unavailable("Daemon response exceeds limit")
        }
        try send(.object(["jsonrpc": .string("2.0"), "id": .number(1), "method": .string("initialize"), "params": .object([
            "protocolVersion": .string("2025-06-18"), "capabilities": .object([:]), "clientInfo": .object(["name": .string("amcp-cli"), "version": .string(AMCPVersion.current)]),
        ])]))
        _ = try receive()
        try send(.object(["jsonrpc": .string("2.0"), "method": .string("notifications/initialized")]))
        try send(.object(["jsonrpc": .string("2.0"), "id": .number(2), "method": .string(method), "params": params]))
        guard case .object(let response) = try receive(), let result = response["result"] else { throw AMCPError.unavailable("Daemon request failed") }
        return result
    }

    /// One short connection per request, so a daemon restart or upgrade never ends the client's MCP session.
    /// Waits up to `wait` seconds for a daemon that is starting.
    public static func request(_ method: String, params: JSON, socket: URL, wait: TimeInterval = 10, timeout: Int = 120) throws -> JSON {
        let deadline = Date().addingTimeInterval(wait)
        while true {
            if let descriptor = try LocalSocket.connect(path: socket.path, refusedRetries: 4) {
                defer { close(descriptor) }
                return try exchange(descriptor, method: method, params: params, timeout: timeout)
            }
            guard Date() < deadline else { throw AMCPError.unavailable(notRunning) }
            Thread.sleep(forTimeInterval: 0.25)
        }
    }

    /// Calls a tool without arguments. Returns nil when no daemon listens.
    public static func call(tool: String, socket: URL) throws -> JSON? {
        guard let descriptor = try LocalSocket.connect(path: socket.path, refusedRetries: 10) else { return nil }
        defer { close(descriptor) }
        let result: JSON
        do { result = try exchange(descriptor, method: "tools/call", params: .object(["name": .string(tool), "arguments": .object([:])]), timeout: 30) }
        catch is ConnectionLost { throw AMCPError.unavailable("Daemon response unavailable") }
        guard case .object(let object) = result, object["isError"] != .bool(true), case .array(let content) = object["content"],
              case .object(let first) = content.first, let text = first["text"]?.string,
              case .object(let envelope) = try JSONDecoder().decode(JSON.self, from: Data(text.utf8)), let data = envelope["data"] else {
            throw AMCPError.unavailable("Daemon tool failed")
        }
        return data
    }
}
