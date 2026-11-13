import Foundation
import AMCPCore

public struct MessagesReader: Sendable {
    public let source: URL
    public init(source: URL) { self.source = source }
    func open(verify: Bool = true) throws -> SQLiteSnapshot {
        let database = try SQLiteSnapshot(source: source, verify: verify)
        try database.require("chat", ["guid", "display_name", "chat_identifier"])
        try database.require("message", ["guid", "text", "attributedBody", "date", "is_from_me", "is_read", "handle_id"])
        try database.require("handle", ["id"])
        try database.require("chat_message_join", ["chat_id", "message_id"])
        try database.require("chat_handle_join", ["chat_id", "handle_id"])
        return database
    }
    /// Answers only whether the schema is readable, so it skips the integrity check that a content read needs.
    public func check() throws { _ = try open(verify: false) }
    /// `contactKeys` are `ContactIndex` keys the daemon resolved from the `contact` argument.
    public func call(_ tool: String, arguments: Arguments, contactKeys: Set<String>? = nil) throws -> JSON {
        let database = try open()
        let limit = try arguments.limit()
        if tool == "messages_chats" {
            // Never answer a contact query with unfiltered chats.
            guard (arguments["contact"] == nil) == (contactKeys == nil) else { throw AMCPError.invalid("contact filter requires Contacts") }
            let rows = try database.query("""
                SELECT c.ROWID AS row_id, c.guid AS id, c.display_name AS name, c.chat_identifier AS identifier,
                       MAX(m.date) AS last_message_date,
                       SUM(CASE WHEN m.is_from_me = 0 AND m.is_read = 0 THEN 1 ELSE 0 END) AS unread_count
                FROM chat c LEFT JOIN chat_message_join j ON j.chat_id = c.ROWID
                LEFT JOIN message m ON m.ROWID = j.message_id
                GROUP BY c.ROWID ORDER BY last_message_date DESC, c.ROWID DESC \(contactKeys == nil ? "LIMIT ?" : "")
                """, contactKeys == nil ? [.integer(Int64(limit))] : [])
            var participants: [Int64: [String]] = [:]
            for row in try database.query("SELECT j.chat_id, h.id AS handle FROM chat_handle_join j JOIN handle h ON h.ROWID = j.handle_id ORDER BY h.ROWID") {
                if case .integer(let chat) = row["chat_id"], let handle = row["handle"]?.string { participants[chat, default: []].append(handle) }
            }
            var chats: [JSON] = []
            for row in rows {
                guard case .integer(let chat) = row["row_id"] else { continue }
                let handles = participants[chat] ?? []
                if let contactKeys, !(handles + [row["identifier"]?.string ?? ""]).contains(where: { ContactIndex.key($0).map(contactKeys.contains) == true }) { continue }
                var object = row.filter { $0.key != "row_id" }.mapValues(\.json)
                object["last_message_date"] = Self.isoDate(row["last_message_date"])
                object["participants"] = .array(handles.map { .object(["handle": .string($0)]) })
                chats.append(.object(object))
                if chats.count == limit { break }
            }
            return .array(chats)
        }
        var parameters: [SQLValue] = []
        var predicate = "1 = 1"
        if tool == "messages_thread" {
            predicate = "c.guid = ?"
            parameters.append(.text(try arguments.requiredString("chat_id")))
        } else if tool != "messages_search" { throw AMCPError.invalid("Unknown Messages tool") }
        let search = tool == "messages_search" ? try arguments.requiredString("query") : nil
        let available = try database.columns("message")
        let optional = ["associated_message_type", "associated_message_guid", "item_type", "balloon_bundle_id", "cache_has_attachments"].filter(available.contains)
        // A thread is read in date order. A search walks the whole table, so it pages on the primary key, which needs no index and no sort.
        // CROSS JOIN fixes the join order in SQLite: left to its own plan, the search sorted the whole table for every page.
        let byDate = search == nil
        var position: (date: Int64, row: Int64) = (.max, .max)
        if let cursor = arguments["cursor"]?.string {
            guard let row = Int64(cursor), row > 0 else { throw AMCPError.invalid("cursor must be the next_cursor of an earlier result") }
            position.row = row
        }
        let started = Date()
        var results: [JSON] = []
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
                for key in ["id", "chat_id", "sender", "is_from_me", "is_read"] { object[key] = row[key]?.json ?? .null }
                var text: String?
                if let plain = row["text"]?.string, !plain.isEmpty { text = plain }
                else if let blob = row["attributedBody"]?.data {
                    do { text = try AttributedBodyDecoder.decode(blob) }
                    catch { object["decode_error"] = .string("Unsupported attributedBody") }
                }
                // U+FFFC stands for an attachment and U+FFFD for app content. Neither is text.
                text = text?.replacingOccurrences(of: "\u{FFFC}", with: "").replacingOccurrences(of: "\u{FFFD}", with: "")
                if text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true { text = nil }
                if let search, !(text?.localizedCaseInsensitiveContains(search) ?? false) { continue }
                object["text"] = text.map(JSON.string) ?? .null
                object["date"] = Self.isoDate(row["date"])
                for (key, value) in Self.classification(row, hasText: text != nil) { object[key] = value }
                results.append(.object(object))
                if results.count == limit { break scan }
            }
        }
        guard search != nil else { return .object(["messages": .array(results)]) }
        var response: [String: JSON] = [
            "messages": .array(results), "scan_complete": .bool(scanComplete),
            "search_scope": .string("Decodable text, newest first. Unsupported bodies cannot match."),
        ]
        // More rows remain: either the limit or the time budget stopped the scan.
        if !scanComplete { response["next_cursor"] = .string(String(position.row)) }
        return .object(response)
    }

    /// Stops a search before the helper deadline. The caller continues with `next_cursor`.
    static let scanBudget: TimeInterval = 20

    /// Apple stores nanoseconds since 2001, and seconds in rows written by old systems. Returns ISO 8601 in the local time zone.
    static func isoDate(_ value: SQLValue?) -> JSON {
        guard case .integer(let raw) = value, raw > 0 else { return .null }
        let seconds = raw >= 1_000_000_000_000 ? Double(raw) / 1_000_000_000 : Double(raw)
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        return .string(formatter.string(from: Date(timeIntervalSinceReferenceDate: seconds)))
    }

    /// What kind of row this is. Without it, tapbacks, group events and app content look like empty or odd messages.
    static func classification(_ row: [String: SQLValue], hasText: Bool) -> [String: JSON] {
        func integer(_ key: String) -> Int64? { if case .integer(let value) = row[key] { value } else { nil } }
        var result: [String: JSON] = ["kind": .string("message")]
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
        }
        if integer("cache_has_attachments") == 1 { result["has_attachments"] = .bool(true) }
        return result
    }
}
