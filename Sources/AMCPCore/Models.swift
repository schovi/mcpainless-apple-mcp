import Foundation

public enum AMCPError: Error, LocalizedError, Sendable {
    case invalid(String), unavailable(String), denied(String), unsupported(String)
    public var errorDescription: String? {
        switch self {
        case .invalid(let message), .unavailable(let message), .denied(let message), .unsupported(let message): message
        }
    }
}

public enum JSON: Codable, Equatable, Sendable {
    case string(String), number(Double), bool(Bool), object([String: JSON]), array([JSON]), null
    public init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let result = try? value.decode(Bool.self) { self = .bool(result) }
        else if let result = try? value.decode(Double.self) { self = .number(result) }
        else if let result = try? value.decode(String.self) { self = .string(result) }
        else if let result = try? value.decode([String: JSON].self) { self = .object(result) }
        else { self = .array(try value.decode([JSON].self)) }
    }
    public func encode(to encoder: any Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .string(let result): try value.encode(result)
        case .number(let result): try value.encode(result)
        case .bool(let result): try value.encode(result)
        case .object(let result): try value.encode(result)
        case .array(let result): try value.encode(result)
        case .null: try value.encodeNil()
        }
    }
    public var string: String? { if case .string(let value) = self { value } else { nil } }
    public var integer: Int? {
        guard case .number(let value) = self, value.isFinite, value.rounded() == value,
              value >= Double(Int.min), value < Double(Int.max) else { return nil }
        return Int(value)
    }
    public var boolean: Bool? { if case .bool(let value) = self { value } else { nil } }
    public func encoded() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }
}

public typealias Arguments = [String: JSON]
public extension Dictionary where Key == String, Value == JSON {
    func requiredString(_ key: String) throws -> String {
        guard let result = self[key]?.string, !result.isEmpty, result.utf8.count <= 16_384 else {
            throw AMCPError.invalid("Expected nonempty string: \(key)")
        }
        return result
    }
    func limit() throws -> Int {
        guard let value = self["limit"] else { return 50 }
        guard let number = value.integer, (1...200).contains(number) else {
            throw AMCPError.invalid("limit must be an integer from 1 to 200")
        }
        return number
    }
}

public struct DataPaths: Sendable {
    public let root: URL
    public let messages: URL
    public let notes: URL
    public let socket: URL
    /// Synthetic contacts JSON for tests; nil reads Contacts.framework.
    public let contacts: URL?
    public init(root: URL? = nil, messages: URL? = nil, notes: URL? = nil, contacts: URL? = nil, environment: [String: String] = ProcessInfo.processInfo.environment) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.root = root ?? environment["AMCP_DATA_DIR"].map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent("Library/Application Support/amcp")
        self.messages = messages ?? environment["AMCP_MESSAGES_DB"].map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent("Library/Messages/chat.db")
        self.notes = notes ?? environment["AMCP_NOTES_DB"].map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent("Library/Group Containers/group.com.apple.notes/NoteStore.sqlite")
        self.contacts = contacts ?? environment["AMCP_CONTACTS_FILE"].map { URL(fileURLWithPath: $0) }
        self.socket = environment["AMCP_SOCKET_PATH"].map { URL(fileURLWithPath: $0) } ?? self.root.appendingPathComponent("amcpd.sock")
    }
    public var policy: URL { root.appendingPathComponent("policy.json") }
    public var audit: URL { root.appendingPathComponent("audit.jsonl") }
    public var settings: URL { root.appendingPathComponent("settings.json") }
}

public extension Process {
    /// `waitUntilExit` waits on a run loop and was seen to block forever after the child had already exited.
    /// This wait is bounded. Returns false when the child still runs at the deadline.
    @discardableResult func waitForExit(timeout: TimeInterval = 10) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while isRunning {
            guard Date() < deadline else { return false }
            usleep(2_000)
        }
        return true
    }
}
