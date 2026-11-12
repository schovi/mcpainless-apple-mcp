import Foundation
import Testing
import CSQLite
import AMCPCore
import MessagesReader
import NotesReader

@Test func typedstreamDecodesSyntheticArchive() throws {
    let data = try Data(contentsOf: fixture("attributedBody.bin"))
    #expect(try AttributedBodyDecoder.decode(data) == "Hello 😀\nWorld")
    for count in 0..<90 {
        #expect(throws: AMCPError.self) { try AttributedBodyDecoder.decode(Data(data.prefix(count))) }
    }
    var corrupted = data
    corrupted[0] = 5
    #expect(throws: AMCPError.self) { try AttributedBodyDecoder.decode(corrupted) }
    #expect(throws: AMCPError.self) { try AttributedBodyDecoder.decode(Data(repeating: 0, count: AttributedBodyDecoder.maximumBytes + 1)) }
}

@Test func typedstreamHandlesLongUnicodeAndMutableArchives() throws {
    for text in ["", "短い 😀", String(repeating: "Long 😀", count: 1000)] {
        // NSArchiver creates synthetic fixtures only. The production decoder never invokes NSUnarchiver.
        let archive = NSArchiver.archivedData(withRootObject: NSAttributedString(string: text))
        #expect(try AttributedBodyDecoder.decode(archive) == text)
        let mutable = NSArchiver.archivedData(withRootObject: NSMutableAttributedString(string: text))
        #expect(try AttributedBodyDecoder.decode(mutable) == text)
    }
}

@Test func notesDecodeGzipProtobufAndRejectDamage() throws {
    let data = try Data(contentsOf: fixture("note.gz"))
    #expect(try NoteDecoder.decode(data) == "Shopping\nMilk\n😀\n[attachment]")
    for count in 0..<data.count {
        #expect(throws: AMCPError.self) { try NoteDecoder.decode(Data(data.prefix(count))) }
    }
    var corrupted = data
    corrupted[corrupted.count - 5] ^= 0xff
    #expect(throws: AMCPError.self) { try NoteDecoder.decode(corrupted) }
}

@Test func messageToolsReadPlainAndAttributedText() throws {
    let reader = MessagesReader(source: fixture("chat.db"))
    try reader.check()
    let chats = try reader.call("messages_chats", arguments: [:]).encoded()
    #expect(chats.contains("chat-1"))
    // m2 is unread but outgoing, so only incoming m1 counts.
    #expect(chats.contains("\"unread_count\":1"))
    let search = try reader.call("messages_search", arguments: ["query": .string("😀")]).encoded()
    #expect(search.contains("m2"))
    #expect(!search.contains("m1"))
    let thread = try reader.call("messages_thread", arguments: ["chat_id": .string("chat-1")]).encoded()
    #expect(thread.contains("Plain fixture"))
    #expect(thread.contains("\"is_read\":0"))
    #expect(thread.contains("decode_error"))
    let injection = try reader.call("messages_thread", arguments: ["chat_id": .string("' OR 1=1 --")]).encoded()
    #expect(!injection.contains("m1"))
}

@Test func notesToolsHideDeletedAndLockedBodies() throws {
    let reader = NotesReader(source: fixture("NoteStore.sqlite"))
    #expect(try reader.call("notes_folders", arguments: [:]).encoded().contains("Fixture folder"))
    let search = try reader.call("notes_search", arguments: [:]).encoded()
    #expect(search.contains("Shopping"))
    #expect(!search.contains("Deleted"))
    let note = try reader.call("notes_get", arguments: ["id": .string("2")]).encoded()
    #expect(note.contains("Milk"))
    #expect(note.contains("\"lossy\":true"))
    #expect(throws: AMCPError.self) { try reader.call("notes_get", arguments: ["id": .string("3")]) }
    #expect(throws: AMCPError.self) { try reader.call("notes_get", arguments: ["id": .string("4")]) }
    #expect(try reader.call("notes_search", arguments: ["query": .string("Milk")]).encoded().contains("Shopping"))
}

@Test func unknownSchemasFailClosed() {
    #expect(throws: AMCPError.self) { try MessagesReader(source: fixture("unknown.sqlite")).check() }
    #expect(throws: AMCPError.self) { try NotesReader(source: fixture("unknown.sqlite")).check() }
}

@Test func snapshotIncludesUncheckpointedWALWithoutChangingSource() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = directory.appendingPathComponent("fixture.sqlite")
    var database: OpaquePointer?
    #expect(sqlite3_open(source.path, &database) == SQLITE_OK)
    defer { sqlite3_close(database) }
    #expect(sqlite3_exec(database, "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0; CREATE TABLE fixture(value TEXT); INSERT INTO fixture VALUES('from WAL');", nil, nil, nil) == SQLITE_OK)
    let files = ["", "-wal", "-shm"].map { URL(fileURLWithPath: source.path + $0) }
    let before = try files.map { try Data(contentsOf: $0) }
    let snapshot = try SQLiteSnapshot(source: source)
    #expect(try snapshot.query("SELECT value FROM fixture").first?["value"] == .text("from WAL"))
    #expect(throws: AMCPError.self) { try snapshot.query("INSERT INTO fixture VALUES ('forbidden')") }
    let after = try files.map { try Data(contentsOf: $0) }
    #expect(before == after)
}

@Test func malformedDecoderInputsDoNotTrap() {
    var state: UInt64 = 42
    for size in 0..<300 {
        var data = Data()
        for _ in 0..<size {
            state = state &* 6364136223846793005 &+ 1
            data.append(UInt8(truncatingIfNeeded: state >> 32))
        }
        _ = try? AttributedBodyDecoder.decode(data)
        _ = try? NoteDecoder.decode(data)
    }
}
