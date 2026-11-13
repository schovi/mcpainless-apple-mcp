import Foundation

public enum Domain: String, Codable, CaseIterable, Sendable { case reminders, notes, messages, contacts, system }
public enum Mode: String, Codable, Sendable { case off, read, write }

public struct Policy: Codable, Sendable {
    public var reminders: Mode = .read
    public var notes: Mode = .read
    public var messages: Mode = .read
    public var contacts: Mode = .read
    /// Off: `messages_send` sends at once and no person sees the message first. For a Mac with nobody at the screen.
    public var confirmSend = true
    public init() {}
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        reminders = try container.decode(Mode.self, forKey: .reminders)
        notes = try container.decode(Mode.self, forKey: .notes)
        messages = try container.decode(Mode.self, forKey: .messages)
        // Policies saved before Contacts existed keep working with the default.
        contacts = try container.decodeIfPresent(Mode.self, forKey: .contacts) ?? .read
        confirmSend = try container.decodeIfPresent(Bool.self, forKey: .confirmSend) ?? true
    }
    public func mode(for domain: Domain) -> Mode {
        switch domain {
        case .reminders: reminders
        case .notes: notes
        case .messages: messages
        case .contacts: contacts
        case .system: .read
        }
    }
    public mutating func set(_ domain: Domain, _ mode: Mode) throws {
        switch domain {
        case .reminders: reminders = mode
        case .notes: notes = mode
        case .messages: messages = mode
        case .contacts:
            guard mode != .write else { throw AMCPError.invalid("Contacts is read only") }
            contacts = mode
        case .system: throw AMCPError.invalid("System tools cannot be disabled")
        }
    }
    public func allows(_ route: Route) -> Bool {
        let mode = mode(for: route.domain)
        return mode != .off && (!route.writes || mode == .write)
    }
    public static func load(from url: URL) throws -> Policy {
        guard FileManager.default.fileExists(atPath: url.path) else { return Policy() }
        return try JSONDecoder().decode(Policy.self, from: Data(contentsOf: url))
    }
    public func save(to url: URL) throws {
        try privateDirectory(url.deletingLastPathComponent())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

public func privateDirectory(_ url: URL) throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
}

public struct Route: Sendable, Equatable {
    public let tool: String
    public let domain: Domain
    public let backend: String
    public let writes: Bool
    public let required: [String]
    public let optional: [String]
    public init(_ tool: String, _ domain: Domain, _ backend: String, writes: Bool = false, required: [String] = [], optional: [String] = []) {
        self.tool = tool; self.domain = domain; self.backend = backend; self.writes = writes
        self.required = required; self.optional = optional
    }
    public func validate(_ arguments: Arguments) throws {
        guard Set(arguments.keys).isSubset(of: Set(required + optional)) else {
            throw AMCPError.invalid("Unknown argument")
        }
        for key in required { _ = try arguments.requiredString(key) }
        for key in optional where arguments[key] != nil {
            if key == "limit" { _ = try arguments.limit() }
            else if key == "completed" {
                guard arguments[key]?.boolean != nil else { throw AMCPError.invalid("completed must be boolean") }
            } else if key == "notes" {
                guard let text = arguments[key]?.string, text.utf8.count <= 16_384 else { throw AMCPError.invalid("notes must be a string up to 16384 bytes") }
            } else { _ = try arguments.requiredString(key) }
        }
    }
}

public enum Router {
    public static let routes: [Route] = [
        Route("amcp_status", .system, "system"),
        Route("amcp_capabilities", .system, "system"),
        Route("reminders_lists", .reminders, "eventkit"),
        Route("reminders_search", .reminders, "eventkit", optional: ["query", "list_id", "completed", "limit"]),
        Route("reminders_get", .reminders, "eventkit", required: ["id"]),
        Route("reminders_create", .reminders, "eventkit", writes: true, required: ["title"], optional: ["list_id", "notes"]),
        Route("reminders_update", .reminders, "eventkit", writes: true, required: ["id"], optional: ["title", "notes"]),
        Route("reminders_complete", .reminders, "eventkit", writes: true, required: ["id"], optional: ["completed"]),
        Route("notes_folders", .notes, "sqlite"),
        Route("notes_search", .notes, "sqlite", optional: ["query", "folder_id", "limit"]),
        Route("notes_get", .notes, "sqlite", required: ["id"]),
        Route("messages_chats", .messages, "sqlite", optional: ["contact", "limit"]),
        Route("messages_thread", .messages, "sqlite", required: ["chat_id"], optional: ["limit"]),
        Route("messages_search", .messages, "sqlite", required: ["query"], optional: ["limit", "cursor"]),
        Route("messages_send", .messages, "applescript", writes: true, required: ["text"], optional: ["chat_id", "to", "service"]),
        Route("contacts_search", .contacts, "contacts", required: ["query"], optional: ["limit"]),
    ]
    public static func route(_ tool: String, policy: Policy) throws -> Route {
        guard let route = routes.first(where: { $0.tool == tool }) else { throw AMCPError.invalid("Unknown tool") }
        guard policy.allows(route) else { throw AMCPError.denied("Tool disabled by policy") }
        return route
    }
}
