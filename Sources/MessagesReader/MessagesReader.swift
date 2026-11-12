import Foundation
import AMCPCore

public struct MessagesReader: Sendable {
    public let source: URL
    public init(source: URL) { self.source = source }
    private func open() throws -> SQLiteSnapshot {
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
        // Search decodes attributed bodies too; page through the snapshot instead of filtering text in SQL.
        var results: [JSON] = []
        var offset = 0
        while results.count < limit {
            let rows = try database.query("""
                SELECT m.ROWID AS row_id, m.guid AS id, c.guid AS chat_id, h.id AS sender,
                       m.text, m.attributedBody, m.date, m.is_from_me, m.is_read
                FROM message m JOIN chat_message_join j ON j.message_id = m.ROWID
                JOIN chat c ON c.ROWID = j.chat_id LEFT JOIN handle h ON h.ROWID = m.handle_id
                WHERE \(predicate) ORDER BY m.date DESC, m.ROWID DESC, c.ROWID DESC LIMIT 200 OFFSET ?
                """, parameters + [.integer(Int64(offset))])
            if rows.isEmpty { break }
            for row in rows {
                var object = row.filter { $0.key != "attributedBody" && $0.key != "row_id" }.mapValues(\.json)
                let text: String?
                if let plain = row["text"]?.string, !plain.isEmpty { text = plain }
                else if let blob = row["attributedBody"]?.data {
                    do { text = try AttributedBodyDecoder.decode(blob) }
                    catch { text = nil; object["decode_error"] = .string("Unsupported attributedBody") }
                } else { text = nil }
                if let search, !(text?.localizedCaseInsensitiveContains(search) ?? false) { continue }
                object["text"] = text.map(JSON.string) ?? .null
                object["date_unit"] = .string("nanoseconds since 2001-01-01T00:00:00Z")
                results.append(.object(object))
                if results.count == limit { break }
            }
            offset += rows.count
        }
        return .object(["messages": .array(results), "search_scope": .string("Decodable text only; unsupported bodies cannot match")])
    }
}
