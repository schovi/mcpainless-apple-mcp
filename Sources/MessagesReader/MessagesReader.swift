import Foundation
import AMCPCore

public struct MessagesReader: Sendable {
    public let source: URL
    public init(source: URL) { self.source = source }
    func open() throws -> SQLiteSnapshot {
        let database = try SQLiteSnapshot(source: source)
        try database.require("chat", ["guid", "display_name", "chat_identifier"])
        try database.require("message", ["guid", "text", "attributedBody", "date", "is_from_me", "is_read", "handle_id"])
        try database.require("handle", ["id"])
        try database.require("chat_message_join", ["chat_id", "message_id"])
        try database.require("chat_handle_join", ["chat_id", "handle_id"])
        return database
    }
    public func check() throws { _ = try open() }
    /// `contactKeys` are `ContactIndex` keys the daemon resolved from the `contact` argument.
    public func call(_ tool: String, arguments: Arguments, contactKeys: Set<String>? = nil) throws -> JSON {
        let database = try open()
        let limit = try arguments.limit()
        if tool == "messages_chats" {
            // Never answer a contact query with unfiltered chats.
            guard (arguments["contact"] == nil) == (contactKeys == nil) else { throw AMCPError.invalid("contact filter requires Contacts") }
            let unreadOnly = arguments["unread_only"]?.boolean == true
            // Messages indexes unread rows, so with the dates from the join table this never reads the messages of a large library.
            let date = try Self.joinDate(database)
            let rows = try database.query("""
                WITH unread AS (
                    SELECT j.chat_id AS chat, COUNT(*) AS number FROM message m JOIN chat_message_join j ON j.message_id = m.ROWID
                    WHERE m.is_read = 0 AND m.is_from_me = 0 GROUP BY j.chat_id)
                SELECT c.ROWID AS row_id, c.guid AS id, c.display_name AS name, c.chat_identifier AS identifier,
                       MAX(\(date)) AS last_message_date, COALESCE(u.number, 0) AS unread_count
                FROM chat c LEFT JOIN chat_message_join j ON j.chat_id = c.ROWID LEFT JOIN unread u ON u.chat = c.ROWID
                \(unreadOnly ? "WHERE u.number > 0" : "") GROUP BY c.ROWID ORDER BY last_message_date DESC, c.ROWID DESC \(contactKeys == nil ? "LIMIT ?" : "")
                """, contactKeys == nil ? [.integer(Int64(limit))] : [])
            var participants: [Int64: [String]] = [:]
            for row in try database.query("SELECT j.chat_id, h.id AS handle FROM chat_handle_join j JOIN handle h ON h.ROWID = j.handle_id ORDER BY h.ROWID") {
                if case .integer(let chat) = row["chat_id"], let handle = row["handle"]?.string { participants[chat, default: []].append(handle) }
            }
            var chats: [(group: Bool, json: JSON)] = []
            for row in rows {
                guard case .integer(let chat) = row["row_id"] else { continue }
                let handles = participants[chat] ?? []
                if let contactKeys, !(handles + [row["identifier"]?.string ?? ""]).contains(where: { ContactIndex.key($0).map(contactKeys.contains) == true }) { continue }
                var object = row.filter { $0.key != "row_id" }.mapValues(\.json)
                object["last_message_date"] = Self.isoDate(row["last_message_date"])
                object["participants"] = .array(handles.map { .object(["handle": .string($0)]) })
                // Group chat GUIDs carry ";+;". The count covers schemas that name them differently.
                let group = handles.count > 1 || row["id"]?.string?.contains(";+;") == true
                object["is_group"] = .bool(group)
                chats.append((group, .object(object)))
            }
            // A contact filter asks for a person: their own conversation comes before the groups they are in.
            let ordered = contactKeys == nil ? chats : chats.filter { !$0.group } + chats.filter(\.group)
            return .array(ordered.prefix(limit).map(\.json))
        }
        guard ["messages_thread", "messages_search"].contains(tool) else { throw AMCPError.invalid("Unknown Messages tool") }
        let search = tool == "messages_search" ? try arguments.requiredString("query") : nil
        let chat = search == nil ? try arguments.requiredString("chat_id") : arguments["chat_id"]?.string
        let date = try Self.joinDate(database)
        var parameters: [SQLValue] = []
        var predicates: [String] = []
        if let chat {
            guard case .integer(let row) = try database.query("SELECT ROWID AS row_id FROM chat WHERE guid = ?", [.text(chat)]).first?["row_id"] else {
                throw AMCPError.unavailable("Chat not found; list chats with messages_chats")
            }
            predicates.append("j.chat_id = ?")
            parameters.append(.integer(row))
        }
        var filters: [String] = []
        for (bound, comparison) in [(try arguments.date("since")?.date, ">="), (try arguments.date("until")?.rangeEnd, "<")] {
            guard let bound else { continue }
            // Rows from old systems store seconds, newer rows nanoseconds.
            filters.append("(CASE WHEN date >= 1000000000000 THEN date / 1000000000.0 ELSE date END) \(comparison) ?")
            parameters.append(.real(bound.timeIntervalSinceReferenceDate))
        }
        if let cursor = arguments["cursor"]?.string {
            let parts = cursor.split(separator: ":").map { Int64($0) }
            guard parts.count == 2, let date = parts[0], let row = parts[1] else { throw AMCPError.invalid("cursor must be the next_cursor of an earlier result") }
            filters.append("(date, id) < (?, ?)")
            parameters += [.integer(date), .integer(row)]
        }
        let available = try database.columns("message")
        let optional = ["associated_message_type", "associated_message_guid", "item_type", "balloon_bundle_id", "cache_has_attachments",
                        "date_edited", "thread_originator_guid"].filter(available.contains)
        let started = Date()
        var results: [(row: Int64, message: [String: JSON])] = []
        var position: (date: Int64, row: Int64) = (0, 0)
        var scanComplete = true
        var batch: [(row: Int64, chat: Int64, date: Int64)] = []
        /// Reads the bodies of one batch, in its order. Returns false when the scan must stop before the end.
        func readBatch() throws -> Bool {
            defer { batch = [] }
            guard !batch.isEmpty else { return true }
            var rows: [Int64: [String: SQLValue]] = [:]
            for row in try database.query("""
                SELECT m.ROWID AS row_id, m.guid AS id, h.id AS sender, m.text, m.attributedBody, m.date, m.is_from_me, m.is_read\(optional.map { ", m.\($0)" }.joined())
                FROM message m LEFT JOIN handle h ON h.ROWID = m.handle_id WHERE m.ROWID IN (\(batch.map { _ in "?" }.joined(separator: ",")))
                """, batch.map { .integer($0.row) }) {
                if case .integer(let identifier) = row["row_id"] { rows[identifier] = row }
            }
            for entry in batch {
                position = (entry.date, entry.row)
                guard let row = rows[entry.row], let message = try message(row, matching: search) else { continue }
                results.append((entry.row, message.merging(["chat_id": chats[entry.chat] ?? .null]) { $1 }))
                if results.count == limit { return false }
            }
            return Date().timeIntervalSince(started) < Self.scanBudget
        }
        var chats: [Int64: JSON] = [:]
        for row in try database.query("SELECT ROWID AS row_id, guid FROM chat") {
            if case .integer(let identifier) = row["row_id"] { chats[identifier] = row["guid"]?.json }
        }
        // Row ids follow the order in which this Mac received the messages, not their dates, so the order comes from the dates.
        // Only the small join rows are sorted. A search reads bodies batch by batch and decodes them here, because SQL cannot match attributedBody.
        try database.forEach("""
            SELECT id, chat, date FROM (
                SELECT j.message_id AS id, MIN(j.chat_id) AS chat, COALESCE(MAX(\(date)), 0) AS date FROM chat_message_join j
                \(predicates.isEmpty ? "" : "WHERE " + predicates.joined(separator: " AND ")) GROUP BY j.message_id)
            \(filters.isEmpty ? "" : "WHERE " + filters.joined(separator: " AND ")) ORDER BY date DESC, id DESC
            """, parameters) { row in
            guard case .integer(let identifier) = row["id"], case .integer(let chat) = row["chat"], case .integer(let date) = row["date"] else { return true }
            batch.append((identifier, chat, date))
            guard batch.count == (search == nil ? limit : 500) else { return true }
            scanComplete = try readBatch()
            return scanComplete
        }
        if scanComplete { scanComplete = try readBatch() }
        let attachments = try attachments(of: results.map(\.row), in: database)
        let messages = JSON.array(results.map { result in
            var message = result.message
            if let files = attachments[result.row] { message["attachments"] = .array(files) }
            return .object(message)
        })
        var response: [String: JSON] = ["messages": messages, "scan_complete": .bool(scanComplete)]
        // More rows remain: either the limit or the time budget stopped the scan.
        if !scanComplete { response["next_cursor"] = .string("\(position.date):\(position.row)") }
        return .object(response)
    }

    /// The join table repeats the message date, except in rows from before it had that column.
    private static func joinDate(_ database: SQLiteSnapshot) throws -> String {
        let stored = "(SELECT m.date FROM message m WHERE m.ROWID = j.message_id)"
        return try database.columns("chat_message_join").contains("message_date") ? "CASE WHEN j.message_date > 0 THEN j.message_date ELSE \(stored) END" : stored
    }

    /// Nil when the text does not match `search`.
    private func message(_ row: [String: SQLValue], matching search: String?) throws -> [String: JSON]? {
        var object: [String: JSON] = ["id": row["id"]?.json ?? .null, "sender": row["sender"]?.json ?? .null]
        for key in ["is_from_me", "is_read"] { object[key] = .bool(row[key] == .integer(1)) }
        var text: String?
        if let plain = row["text"]?.string, !plain.isEmpty { text = plain }
        else if let blob = row["attributedBody"]?.data {
            do { text = try AttributedBodyDecoder.decode(blob) }
            catch { object["decode_error"] = .string("Unsupported attributedBody") }
        }
        // U+FFFC stands for an attachment and U+FFFD for app content. Neither is text.
        text = text?.replacingOccurrences(of: "\u{FFFC}", with: "").replacingOccurrences(of: "\u{FFFD}", with: "")
        if text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true { text = nil }
        if let search, !(text?.localizedStandardContains(search) ?? false) { return nil }
        object["text"] = text.map(JSON.string) ?? .null
        object["date"] = Self.isoDate(row["date"])
        return object.merging(Self.classification(row, hasText: text != nil, decoded: object["decode_error"] == nil)) { $1 }
    }

    /// File name, type and size of each attachment. The file content is never read.
    private func attachments(of rows: [Int64], in database: SQLiteSnapshot) throws -> [Int64: [JSON]] {
        guard !rows.isEmpty, try database.columns("message_attachment_join").isSuperset(of: ["message_id", "attachment_id"]),
              try database.columns("attachment").isSuperset(of: ["transfer_name", "mime_type", "uti", "total_bytes"]) else { return [:] }
        var result: [Int64: [JSON]] = [:]
        for row in try database.query("""
            SELECT j.message_id, a.transfer_name, COALESCE(a.mime_type, a.uti) AS type, a.total_bytes
            FROM message_attachment_join j JOIN attachment a ON a.ROWID = j.attachment_id
            WHERE j.message_id IN (\(rows.map { _ in "?" }.joined(separator: ","))) ORDER BY a.ROWID
            """, rows.map(SQLValue.integer)) {
            guard case .integer(let message) = row["message_id"] else { continue }
            result[message, default: []].append(.object(["name": row["transfer_name"]?.json ?? .null, "type": row["type"]?.json ?? .null, "bytes": row["total_bytes"]?.json ?? .null]))
        }
        return result
    }

    /// Stops a search before the helper deadline. The caller continues with `next_cursor`.
    static let scanBudget: TimeInterval = 20

    /// Apple stores nanoseconds since 2001, and seconds in rows written by old systems. Returns ISO 8601 in the local time zone.
    static func isoDate(_ value: SQLValue?) -> JSON {
        guard case .integer(let raw) = value, raw > 0 else { return .null }
        let seconds = raw >= 1_000_000_000_000 ? Double(raw) / 1_000_000_000 : Double(raw)
        return .string(DateInput.text(Date(timeIntervalSinceReferenceDate: seconds)))
    }

    /// What kind of row this is. Without it, tapbacks, group events and app content look like empty or odd messages.
    static func classification(_ row: [String: SQLValue], hasText: Bool, decoded: Bool = true) -> [String: JSON] {
        func integer(_ key: String) -> Int64? { if case .integer(let value) = row[key] { value } else { nil } }
        var result: [String: JSON] = ["kind": .string("message")]
        let edited = (integer("date_edited") ?? 0) != 0
        if let type = integer("associated_message_type"), (2000...3007).contains(type) {
            let names = ["loved", "liked", "disliked", "laughed", "emphasized", "questioned", "emoji", "sticker"]
            let index = Int(type % 1000)
            result["kind"] = .string(type < 3000 ? "reaction" : "reaction_removed")
            if index < names.count { result["reaction"] = .string(names[index]) }
            // The target looks like "p:0/<guid>" or "bp:<guid>".
            if let target = row["associated_message_guid"]?.string {
                result["reaction_to"] = .string(String(target.split(separator: "/").last.map(String.init)?.replacingOccurrences(of: "bp:", with: "") ?? target))
            }
        } else if let item = integer("item_type"), item != 0 {
            result["kind"] = .string("system")
        } else if let bundle = row["balloon_bundle_id"]?.string, !bundle.isEmpty {
            result["app_bundle_id"] = .string(bundle)
            if !hasText { result["kind"] = .string("app") }
        } else if !hasText, integer("cache_has_attachments") == 1 {
            result["kind"] = .string("attachment")
        } else if !hasText, decoded, edited {
            // shortcut: unsent is inferred from an edit date with no text left; read message_summary_info if a partly unsent message must be exact.
            result["kind"] = .string("unsent")
        }
        if hasText, edited { result["edited"] = .bool(true) }
        if let original = row["thread_originator_guid"]?.string, !original.isEmpty { result["reply_to"] = .string(original) }
        if integer("cache_has_attachments") == 1 { result["has_attachments"] = .bool(true) }
        return result
    }
}
