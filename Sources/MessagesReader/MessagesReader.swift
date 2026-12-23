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
            // The join table repeats the date and Messages indexes unread rows, so this never reads the messages of a large library.
            let date = try database.columns("chat_message_join").contains("message_date")
                ? "CASE WHEN j.message_date > 0 THEN j.message_date ELSE (SELECT m.date FROM message m WHERE m.ROWID = j.message_id) END"
                : "(SELECT m.date FROM message m WHERE m.ROWID = j.message_id)"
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
        var parameters: [SQLValue] = []
        var predicate = "1 = 1"
        if let chat {
            guard try !database.query("SELECT 1 AS found FROM chat WHERE guid = ?", [.text(chat)]).isEmpty else { throw AMCPError.unavailable("Chat not found; list chats with messages_chats") }
            predicate = "c.guid = ?"
            parameters.append(.text(chat))
        }
        for (bound, comparison) in [(try arguments.date("since")?.date, ">="), (try arguments.date("until")?.rangeEnd, "<")] {
            guard let bound else { continue }
            // Rows from old systems store seconds, newer rows nanoseconds.
            predicate += " AND (CASE WHEN m.date >= 1000000000000 THEN m.date / 1000000000.0 ELSE m.date END) \(comparison) ?"
            parameters.append(.real(bound.timeIntervalSinceReferenceDate))
        }
        let available = try database.columns("message")
        let optional = ["associated_message_type", "associated_message_guid", "item_type", "balloon_bundle_id", "cache_has_attachments",
                        "date_edited", "thread_originator_guid"].filter(available.contains)
        // One chat is read in date order. A search of every chat walks the whole table, so it pages on the primary key, which needs no index and no sort.
        // CROSS JOIN fixes the join order in SQLite: left to its own plan, the search sorted the whole table for every page.
        let byDate = chat != nil
        var position: (date: Int64, row: Int64) = (.max, .max)
        if let cursor = arguments["cursor"]?.string {
            let parts = cursor.split(separator: ":").map { Int64($0) }
            guard parts.count == (byDate ? 2 : 1), let row = parts.last ?? nil, row > 0, let date = parts[0] else { throw AMCPError.invalid("cursor must be the next_cursor of an earlier result of the same tool") }
            position = (byDate ? date : .max, row)
        }
        let started = Date()
        var results: [(row: Int64, message: [String: JSON])] = []
        var seen: Set<Int64> = []
        var scanComplete = false
        // Search decodes attributed bodies too, so it cannot filter text in SQL without losing matches.
        scan: while results.count < limit {
            guard Date().timeIntervalSince(started) < Self.scanBudget else { break }
            let rows = try database.query("""
                SELECT m.ROWID AS row_id, m.guid AS id, c.guid AS chat_id, h.id AS sender,
                       m.text, m.attributedBody, m.date, m.is_from_me, m.is_read\(optional.map { ", m.\($0)" }.joined())
                FROM \(byDate ? "chat c CROSS JOIN chat_message_join j ON j.chat_id = c.ROWID CROSS JOIN message m ON m.ROWID = j.message_id"
                               : "message m CROSS JOIN chat_message_join j ON j.message_id = m.ROWID CROSS JOIN chat c ON c.ROWID = j.chat_id")
                LEFT JOIN handle h ON h.ROWID = m.handle_id
                WHERE \(predicate) AND \(byDate ? "(m.date, m.ROWID) < (?, ?) ORDER BY m.date DESC, m.ROWID DESC" : "m.ROWID < ? ORDER BY m.ROWID DESC") LIMIT 500
                """, parameters + (byDate ? [.integer(position.date), .integer(position.row)] : [.integer(position.row)]))
            if rows.isEmpty { scanComplete = true; break }
            for row in rows {
                guard case .integer(let identifier) = row["row_id"] else { continue }
                position.row = identifier
                if case .integer(let date) = row["date"] { position.date = date }
                // One message joined to several chats appears once.
                guard seen.insert(identifier).inserted else { continue }
                var object: [String: JSON] = [:]
                for key in ["id", "chat_id", "sender"] { object[key] = row[key]?.json ?? .null }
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
                if let search, !(text?.localizedStandardContains(search) ?? false) { continue }
                object["text"] = text.map(JSON.string) ?? .null
                object["date"] = Self.isoDate(row["date"])
                for (key, value) in Self.classification(row, hasText: text != nil, decoded: object["decode_error"] == nil) { object[key] = value }
                results.append((identifier, object))
                if results.count == limit { break scan }
            }
        }
        let attachments = try attachments(of: results.map(\.row), in: database)
        let messages = JSON.array(results.map { result in
            var message = result.message
            if let files = attachments[result.row] { message["attachments"] = .array(files) }
            return .object(message)
        })
        var response: [String: JSON] = ["messages": messages, "scan_complete": .bool(scanComplete)]
        // More rows remain: either the limit or the time budget stopped the scan.
        if !scanComplete { response["next_cursor"] = .string(byDate ? "\(position.date):\(position.row)" : "\(position.row)") }
        return .object(response)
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
