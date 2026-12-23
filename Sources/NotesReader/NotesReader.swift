import Foundation
import AMCPCore

public struct NotesReader: Sendable {
    public let source: URL
    public init(source: URL) { self.source = source }
    private func open() throws -> SQLiteSnapshot {
        let database = try SQLiteSnapshot(source: source)
        try database.require("ZICCLOUDSYNCINGOBJECT", ["Z_PK", "ZTITLE1", "ZTITLE2", "ZFOLDER", "ZISPASSWORDPROTECTED", "ZMARKEDFORDELETION"])
        try database.require("ZICNOTEDATA", ["ZNOTE", "ZDATA"])
        return database
    }
    public func check() throws { _ = try open() }

    /// SQL for the columns that differ between macOS versions.
    private struct Schema {
        let modified: String, created: String, pinned: String, parent: String, liveFolder: String
        let columns: Set<String>
        init(_ database: SQLiteSnapshot) throws {
            let available = try database.columns("ZICCLOUDSYNCINGOBJECT")
            columns = available
            func first(_ names: String..., alias: String = "n", fallback: String = "NULL") -> String {
                let present = names.filter(available.contains).map { "\(alias).\($0)" }
                return present.isEmpty ? fallback : "COALESCE(\((present + [fallback]).joined(separator: ", ")))"
            }
            modified = first("ZMODIFICATIONDATE1", fallback: "0")
            created = first("ZCREATIONDATE3", "ZCREATIONDATE1", "ZCREATIONDATE")
            pinned = first("ZISPINNED", fallback: "0")
            parent = first("ZPARENT", alias: "f")
            // Recently Deleted is a folder of its own. Its notes are not marked as deleted until Notes removes them.
            liveFolder = "COALESCE(f.ZMARKEDFORDELETION, 0) = 0"
                + (available.contains("ZFOLDERTYPE") ? " AND COALESCE(f.ZFOLDERTYPE, 0) <> 1" : "")
                + (available.contains("ZIDENTIFIER") ? " AND COALESCE(f.ZIDENTIFIER, '') NOT LIKE 'TrashFolder%'" : "")
        }
        var metadata: String {
            """
            n.Z_PK AS row_id, CAST(n.Z_PK AS TEXT) AS id, n.ZTITLE1 AS title, CAST(n.ZFOLDER AS TEXT) AS folder_id, f.ZTITLE2 AS folder,
            \(created) AS created, \(modified) AS modified, \(pinned) AS pinned, COALESCE(n.ZISPASSWORDPROTECTED, 0) AS locked
            """
        }
        var visibleNotes: String {
            """
            FROM ZICCLOUDSYNCINGOBJECT n LEFT JOIN ZICNOTEDATA d ON d.ZNOTE = n.Z_PK LEFT JOIN ZICCLOUDSYNCINGOBJECT f ON f.Z_PK = n.ZFOLDER
            WHERE n.ZTITLE1 IS NOT NULL AND COALESCE(n.ZMARKEDFORDELETION, 0) = 0 AND \(liveFolder)
            """
        }
    }

    public func call(_ tool: String, arguments: Arguments) throws -> JSON {
        let database = try open()
        let schema = try Schema(database)
        switch tool {
        case "notes_folders":
            return .array(try database.query("""
                SELECT CAST(f.Z_PK AS TEXT) AS id, f.ZTITLE2 AS name, CAST(\(schema.parent) AS TEXT) AS parent_id FROM ZICCLOUDSYNCINGOBJECT f
                WHERE f.ZTITLE2 IS NOT NULL AND \(schema.liveFolder) ORDER BY f.Z_PK
                """).map { row in .object(row.filter { $0.key != "parent_id" || $0.value != .null }.mapValues(\.json)) })
        case "notes_get": return try get(try arguments.requiredString("id"), database, schema)
        case "notes_search": return try search(arguments, database, schema)
        default: throw AMCPError.invalid("Unknown Notes tool")
        }
    }

    private static func isLocked(_ row: [String: SQLValue]) -> Bool { row["locked"] != .integer(0) }
    private static func metadata(_ row: [String: SQLValue]) -> [String: JSON] {
        var object = row.filter { ["id", "title", "folder_id", "folder"].contains($0.key) }.mapValues(\.json)
        for key in ["created", "modified"] { if let date = date(row[key]) { object[key] = .string(DateInput.text(date)) } }
        if case .integer(let pinned) = row["pinned"], pinned != 0 { object["pinned"] = .bool(true) }
        if isLocked(row) { object["locked"] = .bool(true) }
        return object
    }
    /// Notes stores seconds since 2001 as a real number, or as an integer when the value is whole.
    private static func seconds(_ value: SQLValue?) -> Double {
        switch value {
        case .real(let seconds): seconds
        case .integer(let seconds): Double(seconds)
        default: 0
        }
    }
    private static func date(_ value: SQLValue?) -> Date? {
        let seconds = seconds(value)
        return seconds > 0 ? Date(timeIntervalSinceReferenceDate: seconds) : nil
    }

    private func get(_ id: String, _ database: SQLiteSnapshot, _ schema: Schema) throws -> JSON {
        guard let row = try database.query("SELECT \(schema.metadata), d.ZDATA AS body \(schema.visibleNotes) AND n.Z_PK = ?", [.text(id)]).first else {
            throw AMCPError.unavailable("Note not found; find notes with notes_search")
        }
        guard !Self.isLocked(row) else { throw AMCPError.denied("Locked notes cannot be read") }
        guard let data = row["body"]?.data else { throw AMCPError.unavailable("Note body unavailable locally") }
        var object = Self.metadata(row)
        object["markdown"] = .string(try NoteDecoder.markdown(data) { identifier, type in
            identifier.flatMap { try? Self.attachmentText($0, type, database, schema) }
        })
        return .object(object)
    }
    /// Hashtags, mentions and link previews are embedded objects. Their text is in columns that not every version has.
    private static func attachmentText(_ identifier: String, _ type: String, _ database: SQLiteSnapshot, _ schema: Schema) throws -> String? {
        let names = ["ZALTTEXT", "ZTITLE", "ZURLSTRING"].filter(schema.columns.contains)
        guard !names.isEmpty, schema.columns.contains("ZIDENTIFIER"),
              let row = try database.query("SELECT \(names.joined(separator: ", ")) FROM ZICCLOUDSYNCINGOBJECT WHERE ZIDENTIFIER = ? LIMIT 1", [.text(identifier)]).first else { return nil }
        func value(_ name: String) -> String? { row[name]?.string.flatMap { $0.isEmpty ? nil : $0 } }
        if type.hasPrefix("com.apple.notes.inlinetextattachment") { return value("ZALTTEXT") }
        if let url = value("ZURLSTRING") { return value("ZTITLE").map { "[\($0)](\(url))" } ?? url }
        return value("ZTITLE").map { "[attachment: \($0)]" }
    }

    private func search(_ arguments: Arguments, _ database: SQLiteSnapshot, _ schema: Schema) throws -> JSON {
        var parameters: [SQLValue] = []
        var predicate = ""
        if let folder = arguments["folder_id"]?.string { predicate += " AND n.ZFOLDER = ?"; parameters.append(.text(folder)) }
        let query = arguments["query"]?.string
        let limit = try arguments.limit()
        // Newest change first. The key breaks ties, so every note has one place in the order.
        var position = try arguments["cursor"]?.string.map(Self.position)
        var notes: [JSON] = []
        var locked = 0, missing = 0, unsupported = 0
        var complete = false
        scan: while true {
            let page = position.map { [SQLValue.real($0.modified), .integer($0.row)] }
            let rows = try database.query("""
                SELECT \(schema.metadata), \(query == nil ? "NULL" : "CASE WHEN COALESCE(n.ZISPASSWORDPROTECTED, 0) = 0 THEN d.ZDATA END") AS body
                \(schema.visibleNotes)\(predicate)\(page == nil ? "" : " AND (\(schema.modified), n.Z_PK) < (?, ?)")
                ORDER BY modified DESC, n.Z_PK DESC LIMIT 200
                """, parameters + (page ?? []))
            if rows.isEmpty { complete = true; break }
            for row in rows {
                guard case .integer(let identifier) = row["row_id"] else { continue }
                position = (Self.seconds(row["modified"]), identifier)
                var object = Self.metadata(row)
                if let query {
                    var matches = row["title"]?.string?.localizedStandardContains(query) ?? false
                    if Self.isLocked(row) { locked += 1 }
                    else if let body = row["body"]?.data {
                        do {
                            if let excerpt = Self.excerpt(try NoteDecoder.text(body), around: query) { matches = true; object["excerpt"] = .string(excerpt) }
                        } catch { unsupported += 1 }
                    } else { missing += 1 }
                    guard matches else { continue }
                }
                notes.append(.object(object))
                if notes.count == limit { break scan }
            }
            if rows.count < 200 { complete = true; break }
        }
        var result: [String: JSON] = ["notes": .array(notes), "scan_complete": .bool(complete)]
        if !complete, let position { result["next_cursor"] = .string("\(position.modified):\(position.row)") }
        // Only a gap in the search is worth a line in the answer.
        let gaps = ["locked": locked, "missing": missing, "unsupported": unsupported].filter { $0.value > 0 }
        if !gaps.isEmpty { result["unsearched_bodies"] = .object(gaps.mapValues { .number(Double($0)) }) }
        return .object(result)
    }
    private static func position(_ cursor: String) throws -> (modified: Double, row: Int64) {
        let parts = cursor.split(separator: ":")
        guard parts.count == 2, let modified = Double(parts[0]), modified.isFinite, let row = Int64(parts[1]) else {
            throw AMCPError.invalid("cursor must be the next_cursor of an earlier result")
        }
        return (modified, row)
    }
    /// The text around the first match, on one line, so a client can pick a note without reading each one.
    static func excerpt(_ text: String, around query: String) -> String? {
        guard let match = text.localizedStandardRange(of: query) else { return nil }
        let start = text.index(match.lowerBound, offsetBy: -60, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(match.upperBound, offsetBy: 100, limitedBy: text.endIndex) ?? text.endIndex
        let line = text[start..<end].replacingOccurrences(of: "\u{FFFC}", with: "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return (start > text.startIndex ? "…" : "") + line + (end < text.endIndex ? "…" : "")
    }
}
