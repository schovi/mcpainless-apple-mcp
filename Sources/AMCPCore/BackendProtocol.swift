import Foundation

public struct BackendRequest: Codable, Sendable {
    public let tool: String
    public let arguments: Arguments
    public let checkOnly: Bool
    public let countOnly: Bool
    /// Contacts helper: return every record so the daemon can join names without the reader seeing Contacts.
    public let exportContacts: Bool
    /// Reader: normalized handle keys resolved from the `contact` argument by the daemon.
    public let contactKeys: [String]?
    /// Reader: a read-only stage of `messages_send` (`resolve` or `receipt`). The reader never sends.
    public let send: JSON?
    public init(tool: String, arguments: Arguments = [:], checkOnly: Bool = false, countOnly: Bool = false, exportContacts: Bool = false, contactKeys: [String]? = nil, send: JSON? = nil) {
        self.tool = tool; self.arguments = arguments; self.checkOnly = checkOnly; self.countOnly = countOnly
        self.exportContacts = exportContacts; self.contactKeys = contactKeys; self.send = send
    }
}

/// What the confirmation dialog shows before a message leaves the Mac.
public struct SendPreview: Codable, Equatable, Sendable {
    public let title: String
    public let detail: String
    public let text: String
    public init(title: String, detail: String, text: String) { self.title = title; self.detail = detail; self.text = text }
}

public struct BackendResponse: Codable, Sendable {
    public let value: JSON?
    public let error: String?
    public let category: String?
    public init(value: JSON) { self.value = value; error = nil; category = nil }
    public init(error: any Error) {
        value = nil
        switch error {
        case AMCPError.denied(let message): category = "denied"; self.error = message
        case AMCPError.unsupported(let message): category = "unsupported"; self.error = message
        case AMCPError.invalid(let message): category = "invalid"; self.error = message
        case AMCPError.unavailable(let message): category = "unavailable"; self.error = message
        default: category = "unavailable"; self.error = "Database missing or inaccessible; check Full Disk Access and file location"
        }
    }
    public func get() throws -> JSON {
        if let value { return value }
        let message = error ?? "Helper failed"
        switch category {
        case "denied": throw AMCPError.denied(message)
        case "unsupported": throw AMCPError.unsupported(message)
        case "invalid": throw AMCPError.invalid(message)
        default: throw AMCPError.unavailable(message)
        }
    }
}

public enum HelperProtocol {
    public static func readRequest() throws -> BackendRequest {
        var data = Data()
        while let chunk = try FileHandle.standardInput.read(upToCount: 4096), !chunk.isEmpty {
            data.append(chunk)
            guard data.count <= 65_536 else { throw AMCPError.invalid("Helper request exceeds limit") }
        }
        return try JSONDecoder().decode(BackendRequest.self, from: data)
    }
    public static func respond(_ response: BackendResponse) {
        if let data = try? JSONEncoder().encode(response) { FileHandle.standardOutput.write(data) }
    }
    /// One list tool per domain. `live-smoke` calls them and prints only row counts.
    public static let probes = ["reminders_lists", "calendar_list", "notes_folders", "messages_chats"]
    public static func count(_ value: JSON, tool: String) throws -> JSON {
        guard probes.contains(tool), case .array(let rows) = value else {
            throw AMCPError.invalid("Count probe supports list tools only")
        }
        return .object(["count": .number(Double(rows.count)), "status": .string("ok")])
    }
}
