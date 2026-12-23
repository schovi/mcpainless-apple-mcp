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
    #expect(try NoteDecoder.text(data) == "Shopping\nMilk\n😀\n\u{FFFC}" && NoteDecoder.markdown(data) == "Shopping\nMilk\n😀\n[attachment]")
    for count in 0..<data.count {
        #expect(throws: AMCPError.self) { try NoteDecoder.text(Data(data.prefix(count))) }
    }
    var corrupted = data
    corrupted[corrupted.count - 5] ^= 0xff
    #expect(throws: AMCPError.self) { try NoteDecoder.text(corrupted) }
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
    #expect(thread.contains("\"is_read\":false"))
    #expect(thread.contains("decode_error"))
    // An unknown chat is an error with the fix, not an empty conversation.
    #expect(throws: AMCPError.self) { try reader.call("messages_thread", arguments: ["chat_id": .string("' OR 1=1 --")]) }
}

@Test func notesToolsHideDeletedAndLockedBodies() throws {
    let reader = NotesReader(source: fixture("NoteStore.sqlite"))
    #expect(try reader.call("notes_folders", arguments: [:]).encoded().contains("Fixture folder"))
    let search = try reader.call("notes_search", arguments: [:]).encoded()
    #expect(search.contains("Shopping"))
    #expect(!search.contains("Deleted"))
    let note = try reader.call("notes_get", arguments: ["id": .string("2")]).encoded()
    #expect(note.contains("Milk"))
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
        _ = try? NoteDecoder.markdown(data)
    }
}

private func executeSQL(_ sql: String, at url: URL) {
    var database: OpaquePointer?
    #expect(sqlite3_open(url.path, &database) == SQLITE_OK)
    #expect(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK)
    sqlite3_close(database)
}

@Test func messageDatesAreISOAndRowsAreClassified() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = directory.appendingPathComponent("chat.db")
    try FileManager.default.copyItem(at: fixture("chat.db"), to: database)
    // Columns after the fixture's seven: associated_message_type, associated_message_guid, item_type, balloon_bundle_id, cache_has_attachments.
    executeSQL("""
        ALTER TABLE message ADD COLUMN associated_message_type INTEGER DEFAULT 0;
        ALTER TABLE message ADD COLUMN associated_message_guid TEXT;
        ALTER TABLE message ADD COLUMN item_type INTEGER DEFAULT 0;
        ALTER TABLE message ADD COLUMN balloon_bundle_id TEXT;
        ALTER TABLE message ADD COLUMN cache_has_attachments INTEGER DEFAULT 0;
        INSERT INTO message VALUES ('tap', 'Loved “Plain fixture”', NULL, 700000003000000000, 0, 1, 1, 2000, 'p:0/m1', 0, NULL, 0);
        INSERT INTO message VALUES ('sys', NULL, NULL, 700000004000000000, 0, 1, 1, 0, NULL, 2, NULL, 0);
        INSERT INTO message VALUES ('app', char(65533), NULL, 700000005000000000, 0, 1, 1, 0, NULL, 0, 'com.apple.messages.URLBalloonProvider', 0);
        INSERT INTO message VALUES ('pic', char(65532), NULL, 700000006000000000, 0, 1, 1, 0, NULL, 0, NULL, 1);
        INSERT INTO message VALUES ('old', 'Seconds era', NULL, 500000000, 0, 1, 1, 0, NULL, 0, NULL, 0);
        INSERT INTO chat_message_join VALUES (1, 4); INSERT INTO chat_message_join VALUES (1, 5); INSERT INTO chat_message_join VALUES (1, 6);
        INSERT INTO chat_message_join VALUES (1, 7); INSERT INTO chat_message_join VALUES (1, 8);
        """, at: database)
    guard case .object(let thread) = try MessagesReader(source: database).call("messages_thread", arguments: ["chat_id": .string("chat-1")]),
          case .array(let messages) = thread["messages"] else { Issue.record("Expected messages"); return }
    var byID: [String: [String: JSON]] = [:]
    for case .object(let message) in messages { byID[message["id"]?.string ?? ""] = message }
    // Newest first, in date order.
    #expect(messages.compactMap { if case .object(let m) = $0 { m["id"]?.string } else { nil } } == ["pic", "app", "sys", "tap", "m3", "m2", "m1", "old"])
    let formatter = ISO8601DateFormatter()
    #expect(byID["m1"]?["date"]?.string.flatMap(formatter.date)?.timeIntervalSinceReferenceDate == 700_000_000)
    #expect(byID["old"]?["date"]?.string.flatMap(formatter.date)?.timeIntervalSinceReferenceDate == 500_000_000)
    #expect(byID["m1"]?["kind"] == .string("message") && byID["m1"]?["date_unit"] == nil)
    #expect(byID["tap"]?["kind"] == .string("reaction") && byID["tap"]?["reaction"] == .string("loved") && byID["tap"]?["reaction_to"] == .string("m1"))
    #expect(byID["sys"]?["kind"] == .string("system") && byID["sys"]?["text"] == .null)
    // Placeholder characters are not text.
    #expect(byID["app"]?["kind"] == .string("app") && byID["app"]?["text"] == .null && byID["app"]?["app_bundle_id"] != nil)
    #expect(byID["pic"]?["kind"] == .string("attachment") && byID["pic"]?["text"] == .null && byID["pic"]?["has_attachments"] == .bool(true))
    let chats = try MessagesReader(source: database).call("messages_chats", arguments: [:]).encoded()
    #expect(chats.contains(#""last_message_date":"20"#))
}

@Test func messageSearchPagesByCursorAndListsEachMessageOnce() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = directory.appendingPathComponent("chat.db")
    try FileManager.default.copyItem(at: fixture("chat.db"), to: database)
    var statements = "INSERT INTO chat VALUES ('chat-2', 'Second', 'second@example.invalid');"
    for index in 4...1203 {
        statements += "INSERT INTO message VALUES ('n\(index)', '\(index % 400 == 0 ? "needle" : "hay") \(index)', NULL, \(700_000_010_000_000_000 + index), 0, 1, 1);"
        statements += "INSERT INTO chat_message_join VALUES (1, \(index));"
    }
    // One message that belongs to two chats.
    statements += "INSERT INTO chat_message_join VALUES (2, 1200);"
    executeSQL(statements, at: database)
    let reader = MessagesReader(source: database)
    func search(_ arguments: Arguments) throws -> (ids: [String], complete: Bool, cursor: String?) {
        guard case .object(let result) = try reader.call("messages_search", arguments: arguments), case .array(let messages) = result["messages"] else { return ([], false, nil) }
        return (messages.compactMap { if case .object(let m) = $0 { m["id"]?.string } else { nil } }, result["scan_complete"] == .bool(true), result["next_cursor"]?.string)
    }
    let all = try search(["query": .string("needle")])
    #expect(all.ids == ["n1200", "n800", "n400"] && all.complete && all.cursor == nil)
    let first = try search(["query": .string("needle"), "limit": .number(2)])
    #expect(first.ids == ["n1200", "n800"] && !first.complete)
    let rest = try search(["query": .string("needle"), "limit": .number(2), "cursor": .string(try #require(first.cursor))])
    #expect(rest.ids == ["n400"] && rest.complete)
    #expect(try search(["query": .string("absent")]).complete)
    #expect(throws: AMCPError.self) { try search(["query": .string("needle"), "cursor": .string("not a cursor")]) }
}

@Test func messageRowsReportEditsUnsentRepliesAndAttachments() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = directory.appendingPathComponent("chat.db")
    try FileManager.default.copyItem(at: fixture("chat.db"), to: database)
    // Columns after the fixture's seven: cache_has_attachments, date_edited, thread_originator_guid.
    executeSQL("""
        ALTER TABLE message ADD COLUMN cache_has_attachments INTEGER DEFAULT 0;
        ALTER TABLE message ADD COLUMN date_edited INTEGER DEFAULT 0;
        ALTER TABLE message ADD COLUMN thread_originator_guid TEXT;
        CREATE TABLE attachment (transfer_name TEXT, mime_type TEXT, uti TEXT, total_bytes INTEGER);
        CREATE TABLE message_attachment_join (message_id INTEGER, attachment_id INTEGER);
        INSERT INTO message VALUES ('edit', 'Fixed typo', NULL, 700000003000000000, 0, 1, 1, 0, 700000003500000000, NULL);
        INSERT INTO message VALUES ('gone', NULL, NULL, 700000004000000000, 0, 1, 1, 0, 700000004500000000, NULL);
        INSERT INTO message VALUES ('reply', 'Answer', NULL, 700000005000000000, 0, 1, 1, 0, 0, 'm1');
        INSERT INTO message VALUES ('pic', char(65532), NULL, 700000006000000000, 0, 1, 1, 1, 0, NULL);
        INSERT INTO chat_message_join VALUES (1, 4), (1, 5), (1, 6), (1, 7);
        INSERT INTO attachment VALUES ('IMG_1.heic', 'image/heic', 'public.heic', 1234);
        INSERT INTO attachment VALUES ('data.bin', NULL, 'public.data', 5);
        INSERT INTO message_attachment_join VALUES (7, 1), (7, 2);
        UPDATE message SET date_edited = 1 WHERE guid = 'm3';
        """, at: database)
    guard case .object(let thread) = try MessagesReader(source: database).call("messages_thread", arguments: ["chat_id": .string("chat-1")]),
          case .array(let messages) = thread["messages"] else { Issue.record("Expected messages"); return }
    var byID: [String: [String: JSON]] = [:]
    for case .object(let message) in messages { byID[message["id"]?.string ?? ""] = message }
    #expect(byID["edit"]?["kind"] == .string("message") && byID["edit"]?["edited"] == .bool(true))
    #expect(byID["gone"]?["kind"] == .string("unsent") && byID["gone"]?["edited"] == nil)
    // An edited body that cannot be decoded still has content, so it is not reported as unsent.
    #expect(byID["m3"]?["kind"] == .string("message") && byID["m3"]?["decode_error"] != nil)
    #expect(byID["reply"]?["reply_to"] == .string("m1") && byID["m1"]?["reply_to"] == nil && byID["m1"]?["edited"] == nil)
    #expect(byID["pic"]?["kind"] == .string("attachment"))
    #expect(byID["pic"]?["attachments"] == .array([
        .object(["name": .string("IMG_1.heic"), "type": .string("image/heic"), "bytes": .number(1234)]),
        .object(["name": .string("data.bin"), "type": .string("public.data"), "bytes": .number(5)]),
    ]))
    #expect(byID["m1"]?["attachments"] == nil)
}

@Test func contactFilterListsTheDirectChatBeforeGroups() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = directory.appendingPathComponent("chat.db")
    try FileManager.default.copyItem(at: fixture("chat.db"), to: database)
    // A group with the fixture person in it, and a newer message than the direct chat.
    executeSQL("""
        INSERT INTO chat VALUES ('any;+;chat-group', 'Group', 'chat-group');
        INSERT INTO handle VALUES ('other@example.invalid');
        INSERT INTO chat_handle_join VALUES (2, 1), (2, 2);
        INSERT INTO message VALUES ('g1', 'Group message', NULL, 700000009000000000, 0, 1, 2);
        INSERT INTO chat_message_join VALUES (2, 4);
        """, at: database)
    let reader = MessagesReader(source: database)
    func chats(_ arguments: Arguments, keys: Set<String>? = nil) throws -> [String] {
        guard case .array(let rows) = try reader.call("messages_chats", arguments: arguments, contactKeys: keys) else { return [] }
        return rows.compactMap { if case .object(let chat) = $0 { "\(chat["id"]?.string ?? "") \(chat["is_group"] == .bool(true))" } else { nil } }
    }
    #expect(try chats([:]) == ["any;+;chat-group true", "chat-1 false"])
    let keys: Set<String> = ["fixture@example.invalid"]
    #expect(try chats(["contact": .string("Fixture")], keys: keys) == ["chat-1 false", "any;+;chat-group true"])
    #expect(try chats(["contact": .string("Fixture"), "limit": .number(1)], keys: keys) == ["chat-1 false"])
}

@Test func oneChatPagesByDateAndFiltersByRange() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = directory.appendingPathComponent("chat.db")
    try FileManager.default.copyItem(at: fixture("chat.db"), to: database)
    let start = try DateInput("2026-12-20").date.timeIntervalSinceReferenceDate
    // Chat 2 has one message per day, two of them at the same moment. Row order differs from date order. One row stores seconds.
    var statements = "INSERT INTO chat VALUES ('chat-2', NULL, 'second@example.invalid'); INSERT INTO chat_handle_join VALUES (2, 1);"
    for (index, day) in [3, 0, 1, 1, 2].enumerated() {
        let seconds = Int(start) + day * 86_400 + 3_600
        statements += "INSERT INTO message VALUES ('d\(index)', 'Večeře \(day)', NULL, \(index == 1 ? "\(seconds)" : "\(seconds)000000000"), 0, \(index == 0 ? 0 : 1), 1); INSERT INTO chat_message_join VALUES (2, \(index + 4));"
    }
    executeSQL(statements, at: database)
    let reader = MessagesReader(source: database)
    func page(_ tool: String, _ arguments: Arguments) throws -> (ids: [String], cursor: JSON?) {
        guard case .object(let result) = try reader.call(tool, arguments: arguments.merging(["chat_id": .string("chat-2")]) { $1 }), case .array(let messages) = result["messages"] else { return ([], nil) }
        return (messages.compactMap { if case .object(let m) = $0 { m["id"]?.string } else { nil } }, result["next_cursor"])
    }
    var ids: [String] = [], cursor: JSON?
    repeat {
        let next = try page("messages_thread", ["limit": .number(2)].merging(cursor.map { ["cursor": $0] } ?? [:]) { $1 })
        ids += next.ids; cursor = next.cursor
    } while cursor != nil
    #expect(ids == ["d0", "d4", "d3", "d2", "d1"])
    #expect(try page("messages_thread", ["since": .string("2026-12-20"), "until": .string("2026-12-21")]).ids == ["d3", "d2", "d1"])
    #expect(try page("messages_thread", ["since": .string("2026-12-22")]).ids == ["d0", "d4"])
    // Search in one chat ignores case and accents and never leaves the chat.
    #expect(try page("messages_search", ["query": .string("vecere"), "until": .string("2026-12-20")]).ids == ["d1"])
    #expect(try page("messages_search", ["query": .string("fixture")]).ids.isEmpty)
    // Without a chat the order is by date too, although the newest message has the lowest row id here.
    guard case .object(let latest) = try reader.call("messages_search", arguments: ["query": .string("večeře"), "limit": .number(1)]) else { Issue.record("Expected messages"); return }
    #expect(try latest["messages"]?.encoded().contains(#""id":"d0""#) == true)
    #expect(throws: AMCPError.self) { try page("messages_thread", ["cursor": .string("5")]) }
    guard case .array(let unread) = try reader.call("messages_chats", arguments: ["unread_only": .bool(true)]) else { Issue.record("Expected chats"); return }
    #expect(unread.count == 2)
    executeSQL("UPDATE message SET is_read = 1 WHERE guid = 'd0'", at: database)
    guard case .array(let left) = try reader.call("messages_chats", arguments: ["unread_only": .bool(true)]) else { Issue.record("Expected chats"); return }
    #expect(left.count == 1)
}

@Test func chatDatesComeFromTheJoinTableWhenItHasThem() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = directory.appendingPathComponent("chat.db")
    try FileManager.default.copyItem(at: fixture("chat.db"), to: database)
    func lastDate() throws -> TimeInterval? {
        guard case .array(let chats) = try MessagesReader(source: database).call("messages_chats", arguments: [:]), case .object(let chat) = chats.first else { return nil }
        return try chat["last_message_date"]?.string.map { try DateInput($0).date.timeIntervalSinceReferenceDate }
    }
    #expect(try lastDate() == 700_000_002)
    // Rows from before the column existed hold no date there and fall back to the message.
    executeSQL("ALTER TABLE chat_message_join ADD COLUMN message_date INTEGER DEFAULT 0", at: database)
    #expect(try lastDate() == 700_000_002)
    executeSQL("UPDATE chat_message_join SET message_date = 700000005000000000 WHERE message_id = 1", at: database)
    #expect(try lastDate() == 700_000_005)
}
