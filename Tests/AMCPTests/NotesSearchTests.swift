import Foundation
import Testing
import CSQLite
import AMCPCore
import NotesReader

private func searchObject(_ result: JSON) throws -> [String: JSON] {
    guard case .object(let object) = result else { throw AMCPError.invalid("Expected search object") }
    return object
}

private func searchIdentifiers(_ object: [String: JSON]) -> [String] {
    guard case .array(let notes) = object["notes"] else { return [] }
    return notes.compactMap { note in
        guard case .object(let metadata) = note else { return nil }
        return metadata["id"]?.string
    }
}

private func modifySyntheticNotes(_ directory: URL, statements: String) throws -> URL {
    let source = directory.appendingPathComponent("NoteStore.sqlite")
    try FileManager.default.copyItem(at: fixture("NoteStore.sqlite"), to: source)
    var database: OpaquePointer?
    guard sqlite3_open(source.path, &database) == SQLITE_OK else { throw AMCPError.unavailable("Cannot open synthetic fixture") }
    defer { sqlite3_close(database) }
    guard sqlite3_exec(database, statements, nil, nil, nil) == SQLITE_OK else {
        throw AMCPError.invalid("Cannot update synthetic fixture")
    }
    return source
}

@Test func notesSearchMatchesDecodedBodyAndUnicode() throws {
    let reader = NotesReader(source: fixture("NoteStore.sqlite"))
    for query in ["mILk", "😀", "Shopping"] {
        let result = try searchObject(reader.call("notes_search", arguments: ["query": .string(query)]))
        #expect(searchIdentifiers(result) == ["2"])
        #expect(result["scan_complete"] == .bool(true))
    }
}

@Test func notesSearchKeepsLockedBodiesPrivateAndFiltersFolders() throws {
    let reader = NotesReader(source: fixture("NoteStore.sqlite"))
    let lockedBody = try searchObject(reader.call("notes_search", arguments: ["query": .string("expose")]))
    #expect(searchIdentifiers(lockedBody).isEmpty)
    guard case .object(let unsearched) = lockedBody["unsearched_bodies"] else { Issue.record("Missing body status"); return }
    #expect(unsearched["locked"] == .number(1))
    let title = try searchObject(reader.call("notes_search", arguments: ["query": .string("Locked")]))
    #expect(searchIdentifiers(title) == ["3"])
    let otherFolder = try searchObject(reader.call("notes_search", arguments: ["query": .string("Milk"), "folder_id": .string("999")]))
    #expect(searchIdentifiers(otherFolder).isEmpty)
    #expect(otherFolder["unsearched_bodies"] == nil)
    let injection = try searchObject(reader.call("notes_search", arguments: ["query": .string("' OR 1=1 --")]))
    #expect(searchIdentifiers(injection).isEmpty)
}

@Test func notesSearchReportsMissingAndUndecodableBodies() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = try modifySyntheticNotes(directory, statements: """
        INSERT INTO ZICCLOUDSYNCINGOBJECT VALUES (5, 'Broken', NULL, 1, 0, 0);
        INSERT INTO ZICCLOUDSYNCINGOBJECT VALUES (6, 'Missing', NULL, 1, 0, 0);
        INSERT INTO ZICNOTEDATA VALUES (5, X'010203');
        """)
    let result = try searchObject(NotesReader(source: source).call("notes_search", arguments: ["query": .string("Broken")]))
    #expect(searchIdentifiers(result) == ["5"])
    guard case .object(let unsearched) = result["unsearched_bodies"] else { Issue.record("Missing body status"); return }
    #expect(unsearched["unsupported"] == .number(1))
    #expect(unsearched["missing"] == .number(1))
    #expect(result["scan_complete"] == .bool(true))
}

@Test func notesSearchPagesBeforeApplyingResultLimit() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = try modifySyntheticNotes(directory, statements: """
        WITH RECURSIVE numbers(value) AS (SELECT 10 UNION ALL SELECT value + 1 FROM numbers WHERE value < 214)
        INSERT INTO ZICCLOUDSYNCINGOBJECT SELECT value, 'Other', NULL, 1, 0, 0 FROM numbers;
        """)
    let reader = NotesReader(source: source)
    let matched = try searchObject(reader.call("notes_search", arguments: ["query": .string("Milk"), "limit": .number(1)]))
    #expect(searchIdentifiers(matched) == ["2"])
    #expect(matched["scan_complete"] == .bool(false))
    let listed = try searchObject(reader.call("notes_search", arguments: ["limit": .number(3)]))
    #expect(searchIdentifiers(listed) == ["214", "213", "212"])
    #expect(listed["scan_complete"] == .bool(false))
    let next = try searchObject(reader.call("notes_search", arguments: ["limit": .number(2), "cursor": try #require(listed["next_cursor"])]))
    #expect(searchIdentifiers(next) == ["211", "210"])
    #expect(throws: AMCPError.self) { try reader.call("notes_search", arguments: ["cursor": .string("nonsense")]) }
}
