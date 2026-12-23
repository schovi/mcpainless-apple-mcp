import Foundation
import Testing
import CSQLite
import CZlib
import AMCPCore
import NotesReader

// A minimal protobuf writer for synthetic notes. Field numbers follow the format notes in docs/DESIGN.md.
private func varint(_ value: Int) -> Data {
    var value = UInt64(bitPattern: Int64(value)), data = Data()
    while value > 127 { data.append(UInt8(value & 127) | 128); value >>= 7 }
    data.append(UInt8(value))
    return data
}
private func number(_ field: Int, _ value: Int) -> Data { varint(field << 3) + varint(value) }
private func bytes(_ field: Int, _ value: Data) -> Data { varint(field << 3 | 2) + varint(value.count) + value }
private func style(_ type: Int, indent: Int = 0, done: Bool? = nil, quote: Bool = false) -> Data {
    var data = number(1, type) + number(4, indent)
    if let done { data += bytes(5, bytes(1, Data([1])) + number(2, done ? 1 : 0)) }
    if quote { data += number(8, 1) }
    return bytes(2, data)
}
private func gzip(_ data: Data) -> Data {
    var stream = z_stream(), output = [UInt8](repeating: 0, count: data.count + 1_000)
    deflateInit2_(&stream, 6, Z_DEFLATED, 31, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
    defer { deflateEnd(&stream) }
    var input = Array(data)
    let capacity = output.count
    return input.withUnsafeMutableBufferPointer { source in
        output.withUnsafeMutableBufferPointer { target in
            stream.next_in = source.baseAddress; stream.avail_in = UInt32(source.count)
            stream.next_out = target.baseAddress; stream.avail_out = UInt32(capacity)
            deflate(&stream, Z_FINISH)
            return Data(target.prefix(capacity - Int(stream.avail_out)))
        }
    }
}
private func note(_ parts: [(String, Data)]) -> Data {
    let runs = parts.map { bytes(5, number(1, $0.0.utf16.count) + $0.1) }.reduce(Data(), +)
    return gzip(bytes(2, number(2, 0) + bytes(3, bytes(2, Data(parts.map(\.0).joined().utf8)) + runs)))
}

@Test func noteFormattingBecomesMarkdown() throws {
    let data = note([
        ("Party 🎉\n", style(0) + number(5, 1)),
        ("Food\n", style(1)), ("Sweet\n", style(2)),
        ("Buy ", Data()), ("milk ", number(5, 1)), ("now", number(5, 2)), (" or ", number(5, 3)), ("later", number(7, 1)), ("\n", Data()),
        ("one\n", style(102)), ("nested\n", style(102, indent: 1)), ("two\n", style(102)),
        ("dot\n", style(100)), ("dash\n", style(101, indent: 1)),
        ("open\n", style(103, done: false)), ("done\n", style(103, done: true)),
        ("again\n", style(102)),
        ("let a = 1\n", style(4)), ("  b **\n", style(4)),
        ("said\n", style(-1, quote: true)),
        ("site", bytes(9, Data("https://example.invalid/a (b)".utf8))), (" https://x.invalid", bytes(9, Data("https://x.invalid".utf8))),
    ])
    #expect(try NoteDecoder.markdown(data) == """
        # Party 🎉
        ## Food
        ### Sweet
        Buy **milk** *now* ***or*** ~~later~~
        1. one
            1. nested
        2. two
        - dot
            - dash
        - [ ] open
        - [x] done
        1. again
        ```
        let a = 1
          b **
        ```
        > said
        [site](https://example.invalid/a%20(b%29) https://x.invalid
        """)
}

@Test func noteAttachmentsAreNamedOrTyped() throws {
    func object(_ identifier: String, _ type: String) -> (String, Data) { ("\u{FFFC}", bytes(12, bytes(1, Data(identifier.utf8)) + bytes(2, Data(type.utf8)))) }
    let data = note([("Tag ", Data()), object("tag", "com.apple.notes.inlinetextattachment.hashtag"), (" table ", Data()), object("t", "com.apple.notes.table"),
                     (" ", Data()), object("p", "public.jpeg"), (" ", Data()), object("d", "com.apple.drawing.2")])
    let text = try NoteDecoder.markdown(data) { identifier, _ in identifier == "tag" ? "#home" : nil }
    #expect(text == "Tag #home table [table] [attachment: public.jpeg] [drawing]")
}

@Test func damagedNoteRunsNeverTrapOrLoseText() throws {
    // Runs that claim more or less text than the note has.
    let text = "Héllo 😀 wörld"
    for lengths in [[0], [3], [7], [500], [Int(Int32.max), 5], [-1, 4]] {
        let runs = lengths.map { bytes(5, number(1, $0)) }.reduce(Data(), +)
        let data = gzip(bytes(2, number(2, 0) + bytes(3, bytes(2, Data(text.utf8)) + runs)))
        let result = try NoteDecoder.markdown(data)
        // A run border inside an emoji splits it; everything else must survive.
        #expect(result.hasPrefix("Héllo ") && result.hasSuffix(" wörld"), "\(lengths)")
    }
    let deep = note([("x\n", style(100, indent: 1_000_000))])
    #expect(try NoteDecoder.markdown(deep).count < 100)
}

@Test func splitRunsShareOnePairOfMarkers() throws {
    let link = bytes(9, Data("https://x.invalid".utf8))
    let data = note([("Hel", number(5, 1)), ("lo", number(5, 1)), (" ", Data()), ("my ", link), ("site", link), ("\n", Data()), ("a\n", number(5, 1)), ("b", number(5, 1))])
    #expect(try NoteDecoder.markdown(data) == "**Hello** [my site](https://x.invalid)\n**a**\n**b**")
}

@Test func shortNotesCannotGrowIntoHugeMarkdown() throws {
    let type = String(repeating: "t", count: 100_000)
    let marks = note([(String(repeating: "\u{FFFC}", count: 200_000), bytes(12, bytes(2, Data(type.utf8))))])
    #expect(throws: AMCPError.self) { try NoteDecoder.markdown(marks) }
    let links = note([(String(repeating: "x\n", count: 100_000), bytes(9, Data(String(repeating: "u", count: 4_000).utf8)))])
    #expect(throws: AMCPError.self) { try NoteDecoder.markdown(links) }
    #expect(throws: AMCPError.self) { try NoteDecoder.markdown(note([(String(repeating: "x\n", count: 100_000), style(100, indent: 16))])) }
}

@Test func mutatedNotesNeverTrap() throws {
    // Mutates the protobuf, not the gzip wrapper, whose checksum would reject every change first.
    let plain = bytes(2, number(2, 0) + bytes(3, bytes(2, Data("Title\nitem 😀".utf8)) + bytes(5, number(1, 6) + style(0)) + bytes(5, number(1, 7) + style(103, indent: 2, done: true))))
    var state: UInt64 = 7
    func random(_ bound: Int) -> Int { state = state &* 6364136223846793005 &+ 1442695040888963407; return Int(state >> 33) % bound }
    for _ in 0..<3_000 {
        var damaged = plain
        for _ in 0...random(3) { damaged[random(damaged.count)] = UInt8(random(256)) }
        _ = try? NoteDecoder.markdown(gzip(damaged))
    }
}

@Test func notesListNewestFirstWithDatesAndWithoutTrash() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = directory.appendingPathComponent("NoteStore.sqlite")
    var database: OpaquePointer?
    #expect(sqlite3_open(source.path, &database) == SQLITE_OK)
    let tag = note([("Notes about Žluťoučký kůň ", Data()), ("\u{FFFC}", bytes(12, bytes(1, Data("tag-1".utf8)) + bytes(2, Data("com.apple.notes.inlinetextattachment.hashtag".utf8))))])
    #expect(sqlite3_exec(database, """
        CREATE TABLE ZICCLOUDSYNCINGOBJECT (Z_PK INTEGER PRIMARY KEY, ZTITLE1 TEXT, ZTITLE2 TEXT, ZFOLDER INTEGER, ZISPASSWORDPROTECTED INTEGER, ZMARKEDFORDELETION INTEGER,
            ZMODIFICATIONDATE1 REAL, ZCREATIONDATE1 REAL, ZCREATIONDATE3 REAL, ZISPINNED INTEGER, ZFOLDERTYPE INTEGER, ZIDENTIFIER TEXT, ZPARENT INTEGER, ZALTTEXT TEXT);
        CREATE TABLE ZICNOTEDATA (ZNOTE INTEGER, ZDATA BLOB);
        INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, ZTITLE2, ZFOLDERTYPE, ZIDENTIFIER, ZPARENT) VALUES (1, 'Work', 0, 'F1', NULL), (2, 'Recently Deleted', 1, 'TrashFolder-CloudKit', NULL), (3, 'Inner', 0, 'F3', 1);
        INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, ZTITLE1, ZFOLDER, ZMODIFICATIONDATE1, ZCREATIONDATE3, ZISPINNED) VALUES
            (10, 'Old', 1, 700000000.5, 600000000, 0), (11, 'New', 1, 800000000.25, 600000000, 1), (12, 'Trashed', 2, 900000000, 600000000, 0), (13, 'Same moment', 3, 700000000.5, NULL, 0);
        INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, ZIDENTIFIER, ZALTTEXT) VALUES (20, 'tag-1', '#horse');
        INSERT INTO ZICNOTEDATA VALUES (11, X'\(tag.map { String(format: "%02x", $0) }.joined())');
        """, nil, nil, nil) == SQLITE_OK)
    sqlite3_close(database)
    let reader = NotesReader(source: source)
    func search(_ arguments: Arguments) throws -> (rows: [[String: JSON]], cursor: JSON?) {
        guard case .object(let result) = try reader.call("notes_search", arguments: arguments), case .array(let notes) = result["notes"] else { return ([], nil) }
        return (notes.compactMap { if case .object(let note) = $0 { note } else { nil } }, result["next_cursor"])
    }
    let all = try search([:])
    #expect(all.rows.compactMap { $0["title"]?.string } == ["New", "Same moment", "Old"] && all.cursor == nil)
    #expect(all.rows[0]["folder"] == .string("Work") && all.rows[0]["pinned"] == .bool(true) && all.rows[2]["pinned"] == nil)
    #expect(all.rows[0]["modified"]?.string.flatMap { try? DateInput($0).date.timeIntervalSinceReferenceDate } == 800_000_000)
    #expect(all.rows[0]["created"] != nil && all.rows[1]["created"] == nil)
    // Two notes changed at the same moment stay apart across pages.
    var titles: [String] = [], cursor: JSON?
    repeat {
        let page = try search(["limit": .number(1)].merging(cursor.map { ["cursor": $0] } ?? [:]) { $1 })
        titles += page.rows.compactMap { $0["title"]?.string }; cursor = page.cursor
    } while cursor != nil
    #expect(titles == ["New", "Same moment", "Old"])
    // Case and accents do not matter, and the excerpt shows why the note matched.
    let match = try search(["query": .string("zlutoucky KUN")])
    #expect(match.rows.count == 1 && match.rows[0]["excerpt"] == .string("Notes about Žluťoučký kůň"))
    guard case .object(let note) = try reader.call("notes_get", arguments: ["id": .string("11")]) else { Issue.record("Expected a note"); return }
    #expect(note["markdown"] == .string("Notes about Žluťoučký kůň #horse"))
    #expect(throws: AMCPError.self) { try reader.call("notes_get", arguments: ["id": .string("12")]) }
    #expect(try reader.call("notes_folders", arguments: [:]) == .array([
        .object(["id": .string("1"), "name": .string("Work")]), .object(["id": .string("3"), "name": .string("Inner"), "parent_id": .string("1")]),
    ]))
}
