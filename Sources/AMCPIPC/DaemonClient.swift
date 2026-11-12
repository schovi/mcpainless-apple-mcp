import Foundation
import Darwin
import AMCPCore

public enum DaemonClient {
    public static func call(tool: String, socket: URL) throws -> JSON? {
        guard let descriptor = try LocalSocket.connect(path: socket.path, refusedRetries: 10) else { return nil }
        defer { close(descriptor) }
        var timeout = timeval(tv_sec: 30, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        func send(_ json: JSON) throws { try LocalSocket.write(Data((try json.encoded() + "\n").utf8), to: descriptor) }
        func receive() throws -> JSON {
            var data = Data()
            var byte: UInt8 = 0
            while data.count < 4 * 1024 * 1024 {
                let count = Darwin.read(descriptor, &byte, 1)
                if count < 0 && errno == EINTR { continue }
                guard count == 1 else { throw AMCPError.unavailable("Daemon response unavailable") }
                if byte == 10 { return try JSONDecoder().decode(JSON.self, from: data) }
                data.append(byte)
            }
            throw AMCPError.unavailable("Daemon response exceeds limit")
        }
        try send(.object(["jsonrpc": .string("2.0"), "id": .number(1), "method": .string("initialize"), "params": .object([
            "protocolVersion": .string("2025-06-18"), "capabilities": .object([:]), "clientInfo": .object(["name": .string("amcp-cli"), "version": .string("0.1.0")]),
        ])]))
        _ = try receive()
        try send(.object(["jsonrpc": .string("2.0"), "method": .string("notifications/initialized")]))
        try send(.object(["jsonrpc": .string("2.0"), "id": .number(2), "method": .string("tools/call"), "params": .object(["name": .string(tool), "arguments": .object([:])])]))
        guard case .object(let response) = try receive(), case .object(let result) = response["result"],
              result["isError"] != .bool(true), case .array(let content) = result["content"],
              case .object(let first) = content.first, let text = first["text"]?.string,
              case .object(let envelope) = try JSONDecoder().decode(JSON.self, from: Data(text.utf8)), let data = envelope["data"] else {
            throw AMCPError.unavailable("Daemon tool failed")
        }
        return data
    }
}
