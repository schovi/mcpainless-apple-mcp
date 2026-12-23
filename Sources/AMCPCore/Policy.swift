import Foundation

public enum Domain: String, Codable, CaseIterable, Sendable { 
    case reminders, calendar, notes, messages, contacts, system
    /// The domains a person can switch on and off, in the order the settings window shows them.
    public static let apps: [Domain] = [.reminders, .calendar, .notes, .messages, .contacts]
}
public enum Mode: String, Codable, Sendable { case off, read, write }

public struct Policy: Codable, Sendable {
    public var reminders: Mode = .read
    public var calendar: Mode = .read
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
        // Policies saved before these domains existed keep working with the default. macOS still asks before any access.
        calendar = try container.decodeIfPresent(Mode.self, forKey: .calendar) ?? .read
        contacts = try container.decodeIfPresent(Mode.self, forKey: .contacts) ?? .read
        confirmSend = try container.decodeIfPresent(Bool.self, forKey: .confirmSend) ?? true
    }
    public func mode(for domain: Domain) -> Mode {
        switch domain {
        case .reminders: reminders
        case .calendar: calendar
        case .notes: notes
        case .messages: messages
        case .contacts: contacts
        case .system: .read
        }
    }
    public mutating func set(_ domain: Domain, _ mode: Mode) throws {
        switch domain {
        case .reminders: reminders = mode
        case .calendar: calendar = mode
        case .notes:
            guard mode != .write else { throw AMCPError.invalid("Notes is read only") }
            notes = mode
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
            throw AMCPError.invalid("Unknown argument. \(tool) accepts: \((required + optional).joined(separator: ", "))")
        }
        for key in required {
            guard arguments[key] != nil else { throw AMCPError.invalid("Missing required argument: \(key)") }
            try ParameterKind(key).validate(arguments, key)
        }
        for key in optional where arguments[key] != nil { try ParameterKind(key).validate(arguments, key) }
    }
}

/// The type of each tool parameter. A name means the same thing in every tool, so the schema and the check share this table.
public enum ParameterKind: Equatable, Sendable {
    case text, clearableText, limit, boolean, date, clearableDate, choice([String])
    public init(_ name: String) {
        self = switch name {
        case "limit": .limit
        case "completed", "unread_only": .boolean
        case "notes": .clearableText
        case "due": .clearableDate
        case "due_after", "due_before", "since", "until", "start", "end": .date
        case "priority": .choice(["none", "low", "medium", "high"])
        case "service": .choice(["iMessage", "SMS"])
        default: .text
        }
    }
    func validate(_ arguments: Arguments, _ key: String) throws {
        switch self {
        case .text: _ = try arguments.requiredString(key)
        case .clearableText:
            guard let text = arguments[key]?.string, text.utf8.count <= 16_384 else { throw AMCPError.invalid("\(key) must be a string up to 16384 bytes") }
        case .limit: _ = try arguments.limit()
        case .boolean: guard arguments[key]?.boolean != nil else { throw AMCPError.invalid("\(key) must be boolean") }
        case .date: _ = try arguments.date(key)
        case .clearableDate: if arguments[key]?.string != "" { _ = try arguments.date(key) }
        case .choice(let values):
            guard let value = arguments[key]?.string, values.contains(value) else { throw AMCPError.invalid("\(key) must be one of: \(values.joined(separator: ", "))") }
        }
    }
}

public enum Router {
    public static let routes: [Route] = [
        Route("amcp_status", .system, "system"),
        Route("reminders_lists", .reminders, "eventkit"),
        Route("reminders_search", .reminders, "eventkit", optional: ["query", "list_id", "completed", "due_after", "due_before", "limit"]),
        Route("reminders_get", .reminders, "eventkit", required: ["id"]),
        Route("reminders_create", .reminders, "eventkit", writes: true, required: ["title"], optional: ["list_id", "notes", "due", "priority"]),
        Route("reminders_update", .reminders, "eventkit", writes: true, required: ["id"], optional: ["title", "list_id", "notes", "due", "priority"]),
        Route("reminders_complete", .reminders, "eventkit", writes: true, required: ["id"], optional: ["completed"]),
        Route("calendar_list", .calendar, "eventkit"),
        Route("calendar_events", .calendar, "eventkit", optional: ["start", "end", "query", "calendar_id", "limit"]),
        Route("calendar_create", .calendar, "eventkit", writes: true, required: ["title", "start"], optional: ["end", "calendar_id", "location", "notes"]),
        Route("notes_folders", .notes, "sqlite"),
        Route("notes_search", .notes, "sqlite", optional: ["query", "folder_id", "limit", "cursor"]),
        Route("notes_get", .notes, "sqlite", required: ["id"]),
        Route("messages_chats", .messages, "sqlite", optional: ["contact", "unread_only", "limit"]),
        Route("messages_thread", .messages, "sqlite", required: ["chat_id"], optional: ["since", "until", "limit", "cursor"]),
        Route("messages_search", .messages, "sqlite", required: ["query"], optional: ["chat_id", "since", "until", "limit", "cursor"]),
        Route("messages_send", .messages, "applescript", writes: true, required: ["text"], optional: ["chat_id", "to", "service"]),
        Route("contacts_search", .contacts, "contacts", required: ["query"], optional: ["limit"]),
    ]
    public static func route(_ tool: String, policy: Policy) throws -> Route {
        guard let route = routes.first(where: { $0.tool == tool }) else { throw AMCPError.invalid("Unknown tool") }
        guard policy.allows(route) else { throw AMCPError.denied("Tool disabled by policy") }
        return route
    }
}
