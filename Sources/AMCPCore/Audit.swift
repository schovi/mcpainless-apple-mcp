import Foundation
import Darwin

public struct AuditEvent: Codable, Sendable {
    public let timestamp: Date
    public let tool: String
    public let arguments: String
    public let backend: String
    public let result: String
    public init(tool: String, backend: String, result: String) {
        timestamp = Date(); self.tool = tool; arguments = "[redacted]"
        self.backend = backend; self.result = result
    }
}

public actor AuditLog {
    private let url: URL
    public init(url: URL) { self.url = url }
    public func append(_ event: AuditEvent) throws {
        try privateDirectory(url.deletingLastPathComponent())
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var data = try encoder.encode(event)
        data.append(10)
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw AMCPError.unavailable("Cannot open audit log") }
        defer { close(descriptor) }
        guard fchmod(descriptor, 0o600) == 0, flock(descriptor, LOCK_EX) == 0 else {
            throw AMCPError.unavailable("Cannot secure audit log")
        }
        defer { flock(descriptor, LOCK_UN) }
        try data.withUnsafeBytes { bytes in
            var written = 0
            while written < bytes.count {
                let count = Darwin.write(descriptor, bytes.baseAddress!.advanced(by: written), bytes.count - written)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw AMCPError.unavailable("Cannot append audit log") }
                written += count
            }
        }
    }
}
