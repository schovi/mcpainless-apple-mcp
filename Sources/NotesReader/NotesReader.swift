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
    public func call(_ tool: String, arguments: Arguments) throws -> JSON {
        let database = try open()
        if tool == "notes_folders" {
            let rows = try database.query("""
                SELECT CAST(Z_PK AS TEXT) AS id, ZTITLE2 AS name FROM ZICCLOUDSYNCINGOBJECT
                WHERE ZTITLE2 IS NOT NULL AND COALESCE(ZMARKEDFORDELETION, 0) = 0 ORDER BY Z_PK
                """)
            return .array(rows.map { .object($0.mapValues(\.json)) })
        }
        if tool == "notes_get" {
            let rows = try database.query("""
                SELECT CAST(n.Z_PK AS TEXT) AS id, n.ZTITLE1 AS title, CAST(n.ZFOLDER AS TEXT) AS folder_id,
                       n.ZISPASSWORDPROTECTED AS locked, d.ZDATA AS body
                FROM ZICCLOUDSYNCINGOBJECT n LEFT JOIN ZICNOTEDATA d ON d.ZNOTE = n.Z_PK
                WHERE n.Z_PK = ? AND n.ZTITLE1 IS NOT NULL AND COALESCE(n.ZMARKEDFORDELETION, 0) = 0
                """, [.text(try arguments.requiredString("id"))])
            guard let row = rows.first else { throw AMCPError.unavailable("Note not found") }
            switch row["locked"] {
            case .integer(0), .null: break
            default: throw AMCPError.denied("Locked notes cannot be read")
            }
            guard let data = row["body"]?.data else { throw AMCPError.unavailable("Note body unavailable locally") }
            var object = row.filter { $0.key != "body" && $0.key != "locked" }.mapValues(\.json)
            object["markdown"] = .string(try NoteDecoder.decode(data))
            object["lossy"] = .bool(true)
            object["format_limitations"] = .string("Plain text Markdown; formatting omitted, attachments replaced with placeholders")
            return .object(object)
        }
        guard tool == "notes_search" else { throw AMCPError.invalid("Unknown Notes tool") }
        var parameters: [SQLValue] = []
        var predicate = "n.ZTITLE1 IS NOT NULL AND COALESCE(n.ZMARKEDFORDELETION, 0) = 0"
        if let folder = arguments["folder_id"]?.string { predicate += " AND n.ZFOLDER = ?"; parameters.append(.text(folder)) }
        if let query = arguments["query"]?.string { predicate += " AND instr(lower(n.ZTITLE1), lower(?)) > 0"; parameters.append(.text(query)) }
        parameters.append(.integer(Int64(try arguments.limit())))
        let rows = try database.query("""
            SELECT CAST(n.Z_PK AS TEXT) AS id, n.ZTITLE1 AS title, CAST(n.ZFOLDER AS TEXT) AS folder_id
            FROM ZICCLOUDSYNCINGOBJECT n WHERE \(predicate) ORDER BY n.Z_PK DESC LIMIT ?
            """, parameters)
        return .object(["notes": .array(rows.map { .object($0.mapValues(\.json)) }), "search_scope": .string("title")])
    }
}
