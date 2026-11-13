import Foundation
import Testing
import CSQLite
import AMCPCore
@testable import AMCPServer
import MessagesReader

// Every test sends through a mock. No test controls the Messages app.

private func execute(_ sql: String, at url: URL) {
    var database: OpaquePointer?
    #expect(sqlite3_open(url.path, &database) == SQLITE_OK)
    #expect(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK)
    sqlite3_close(database)
}

/// A private copy of the synthetic chat database with the delivery columns of a real one.
private func sendFixture(_ directory: URL) throws -> URL {
    let database = directory.appendingPathComponent("chat.db")
    try FileManager.default.copyItem(at: fixture("chat.db"), to: database)
    execute("""
        ALTER TABLE message ADD COLUMN error INTEGER DEFAULT 0;
        ALTER TABLE message ADD COLUMN is_sent INTEGER DEFAULT 0;
        ALTER TABLE message ADD COLUMN is_delivered INTEGER DEFAULT 0;
        INSERT INTO chat VALUES ('group-1', 'Synthetic group', 'chat000');
        INSERT INTO handle VALUES ('+420777000111');
        INSERT INTO chat_handle_join VALUES (2, 1);
        INSERT INTO chat_handle_join VALUES (2, 2);
        """, at: database)
    return database
}

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    func add(_ value: String) { lock.withLock { values.append(value) } }
    var all: [String] { lock.withLock { values } }
}

private func application(_ directory: URL, database: URL, sender: MessageSender, confirmSend: Bool = true) async throws -> Application {
    let paths = DataPaths(root: directory, messages: database, notes: fixture("NoteStore.sqlite"), contacts: fixture("contacts.json"))
    var policy = Policy()
    try policy.set(.reminders, .off)
    try policy.set(.messages, .write)
    policy.confirmSend = confirmSend
    try policy.save(to: paths.policy)
    return await Application(paths: paths, messageSender: sender)
}

@Test func sendTargetResolvesChatsAndValidatesRecipients() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let reader = MessagesReader(source: try sendFixture(directory))
    let resolve = JSON.object(["stage": .string("resolve")])
    let direct = try reader.sendSupport(resolve, arguments: ["chat_id": .string("chat-1"), "text": .string("x")]).encoded()
    // A one-person chat is addressed by its handle, never by chat id.
    #expect(direct.contains(#""mode":"participant""#) && direct.contains(#""target":"fixture@example.invalid""#) && direct.contains(#""baseline":3"#))
    let group = try reader.sendSupport(resolve, arguments: ["chat_id": .string("group-1"), "text": .string("x")]).encoded()
    #expect(group.contains(#""mode":"chat""#) && group.contains(#""target":"group-1""#) && group.contains("Synthetic group"))
    let number = try reader.sendSupport(resolve, arguments: ["to": .string("+420 777 000-111"), "text": .string("x"), "service": .string("SMS")]).encoded()
    #expect(number.contains(#""target":"+420777000111""#) && number.contains(#""service":"SMS""#))
    for arguments: Arguments in [
        ["text": .string("x")],
        ["text": .string("x"), "chat_id": .string("chat-1"), "to": .string("+420777000111")],
        ["text": .string("x"), "to": .string("everyone")],
        ["text": .string("x"), "to": .string("a@b.invalid"), "service": .string("carrier pigeon")],
        ["text": .string("x"), "chat_id": .string("missing")],
    ] {
        #expect(throws: AMCPError.self) { try reader.sendSupport(resolve, arguments: arguments) }
    }
}

@Test func sendReceiptReportsOnlyWhatMessagesRecorded() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = try sendFixture(directory)
    let reader = MessagesReader(source: database)
    func receipt(_ text: String, mode: String = "participant", target: String = "fixture@example.invalid") throws -> String {
        try reader.sendSupport(.object(["stage": .string("receipt"), "baseline": .number(3), "mode": .string(mode), "target": .string(target)]), arguments: ["text": .string(text)]).encoded()
    }
    #expect(try receipt("hello") == #"{"found":false}"#)
    // Columns: guid, text, attributedBody, date, is_from_me, is_read, handle_id, error, is_sent, is_delivered.
    execute("INSERT INTO message VALUES ('s1', 'hello', NULL, 1, 1, 1, 1, 0, 0, 0); INSERT INTO chat_message_join VALUES (1, 4);", at: database)
    #expect(try receipt("hello").contains(#""status":"pending""#))
    execute("UPDATE message SET is_sent = 1 WHERE guid = 's1';", at: database)
    #expect(try receipt("hello").contains(#""status":"sent""#))
    execute("UPDATE message SET is_delivered = 1 WHERE guid = 's1';", at: database)
    #expect(try receipt("hello").contains(#""status":"delivered""#))
    execute("UPDATE message SET error = 22 WHERE guid = 's1';", at: database)
    #expect(try receipt("hello").contains(#""status":"failed""#))
    // Same text to another person, an incoming copy, and an older row are not receipts.
    #expect(try receipt("hello", target: "+420777000111") == #"{"found":false}"#)
    execute("INSERT INTO message VALUES ('in', 'echo', NULL, 2, 0, 1, 1, 0, 0, 0); INSERT INTO chat_message_join VALUES (1, 5);", at: database)
    #expect(try receipt("echo") == #"{"found":false}"#)
    #expect(try receipt("Plain fixture") == #"{"found":false}"#)
    // An outgoing row without a conversation is the macOS 26 false success: recorded, never delivered.
    execute("INSERT INTO message VALUES ('ghost', 'lost', NULL, 3, 1, 1, 0, 0, 1, 0);", at: database)
    let ghost = try receipt("lost")
    #expect(ghost.contains(#""status":"failed""#) && ghost.contains("without a conversation"))
    execute("INSERT INTO message VALUES ('g1', 'team', NULL, 4, 1, 1, 0, 0, 1, 0); INSERT INTO chat_message_join VALUES (2, 7);", at: database)
    #expect(try receipt("team", mode: "chat", target: "group-1").contains(#""status":"sent""#))
    #expect(try receipt("team", mode: "chat", target: "chat-1") == #"{"found":false}"#)
}

@Test func sendNeedsWritePolicyAndASender() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let paths = DataPaths(root: directory, messages: try sendFixture(directory), notes: fixture("NoteStore.sqlite"))
    let sender = MessageSender(confirm: { _ in true }, send: { _, _, _, _ in })
    let readOnly = await Application(paths: paths, messageSender: sender)
    #expect(try await !MCPService.tools(for: readOnly).contains { $0.name == "messages_send" })
    await #expect(throws: AMCPError.self) { try await readOnly.call("messages_send", arguments: ["to": .string("+420777000111"), "text": .string("x")]) }
    var policy = Policy()
    try policy.set(.messages, .write)
    try policy.save(to: paths.policy)
    #expect(try await MCPService.tools(for: readOnly).contains { $0.name == "messages_send" })
    // In-process mode has no confirmation dialog, so it offers no send tool.
    #expect(try await !MCPService.tools(for: await Application(paths: paths)).contains { $0.name == "messages_send" })
}

@Test func declinedConfirmationSendsNothing() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let sent = Recorder(), previews = Recorder()
    let sender = MessageSender(confirm: { previews.add("\($0.title)|\($0.detail)|\($0.text)"); return false }, send: { _, _, _, _ in sent.add("sent") })
    let app = try await application(directory, database: try sendFixture(directory), sender: sender)
    do {
        _ = try await app.call("messages_send", arguments: ["chat_id": .string("chat-1"), "text": .string("Synthetic hello")])
        Issue.record("A declined send must fail")
    } catch AMCPError.denied(let message) { #expect(message.contains("Nothing was sent")) }
    #expect(sent.all.isEmpty)
    // The dialog shows the chat name, the person from Contacts, the handle, the service and the exact text.
    #expect(previews.all == ["Synthetic chat|Fixture Person (fixture@example.invalid) · iMessage|Synthetic hello"])
    let audit = try String(contentsOf: directory.appendingPathComponent("audit.jsonl"), encoding: .utf8)
    #expect(audit.contains(#""result":"declined""#) && !audit.contains("Synthetic hello") && !audit.contains("fixture@example.invalid"))
}

@Test func confirmedSendReportsTheRecordedMessage() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = try sendFixture(directory)
    let calls = Recorder()
    // The mock plays Messages: it records the outgoing row that the receipt check must find.
    let sender = MessageSender(receiptDeadline: 3, confirm: { _ in true }, send: { mode, target, service, text in
        calls.add("\(mode)|\(target)|\(service)|\(text)")
        execute("INSERT INTO message VALUES ('out', 'Synthetic hello', NULL, 9, 1, 1, 1, 0, 1, 0); INSERT INTO chat_message_join VALUES (1, 4);", at: database)
    })
    let app = try await application(directory, database: database, sender: sender)
    let result = try await app.call("messages_send", arguments: ["chat_id": .string("chat-1"), "text": .string("Synthetic hello")]).encoded()
    #expect(calls.all == ["participant|fixture@example.invalid|iMessage|Synthetic hello"])
    #expect(result.contains(#""status":"sent""#) && result.contains(#""message_id":"out""#) && result.contains(#""backend":"applescript""#))
    #expect(try String(contentsOf: directory.appendingPathComponent("audit.jsonl"), encoding: .utf8).contains(#""result":"confirmed""#))
}

@Test func sendWithoutConfirmationNeverOpensTheDialog() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = try sendFixture(directory)
    let calls = Recorder()
    // A dialog that would decline: the send goes through only if nothing asks it.
    let sender = MessageSender(receiptDeadline: 3, confirm: { _ in calls.add("asked"); return false }, send: { _, _, _, text in
        calls.add(text)
        execute("INSERT INTO message VALUES ('out', 'Synthetic hello', NULL, 9, 1, 1, 1, 0, 1, 0); INSERT INTO chat_message_join VALUES (1, 4);", at: database)
    })
    let app = try await application(directory, database: database, sender: sender, confirmSend: false)
    let result = try await app.call("messages_send", arguments: ["chat_id": .string("chat-1"), "text": .string("Synthetic hello")]).encoded()
    #expect(calls.all == ["Synthetic hello"] && result.contains(#""status":"sent""#))
    #expect(try String(contentsOf: directory.appendingPathComponent("audit.jsonl"), encoding: .utf8).contains(#""result":"unconfirmed""#))
    // The model and the person both see that nobody checks the message.
    #expect(try await MCPService.tools(for: app).first { $0.name == "messages_send" }?.description?.contains("Nobody confirms it") == true)
    #expect(try await app.doctor().encoded().contains(#""send_confirmation":false"#))
}

@Test func unrecordedSendIsUnknownAndRejectedSendIsAnError() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = try sendFixture(directory)
    let silent = MessageSender(receiptDeadline: 0.5, confirm: { _ in true }, send: { _, _, _, _ in })
    let unknown = try await application(directory, database: database, sender: silent).call("messages_send", arguments: ["to": .string("+420777000111"), "text": .string("x")]).encoded()
    #expect(unknown.contains(#""status":"outcome_unknown""#) && unknown.contains("Do not send again"))
    let rejecting = MessageSender(receiptDeadline: 0.5, confirm: { _ in true }, send: { _, _, _, _ in throw AMCPError.unavailable("Messages rejected the send request (-1728).") })
    do {
        _ = try await application(directory, database: database, sender: rejecting).call("messages_send", arguments: ["to": .string("+420777000111"), "text": .string("x")])
        Issue.record("A rejected send must fail")
    } catch AMCPError.unavailable(let message) { #expect(message.contains("(-1728)") && message.contains("nothing was sent")) }
    // Rejected by the script but recorded by Messages: report the message, never "nothing was sent".
    let racing = MessageSender(receiptDeadline: 0.5, confirm: { _ in true }, send: { _, _, _, _ in
        execute("INSERT INTO message VALUES ('late', 'y', NULL, 9, 1, 1, 2, 0, 1, 0); INSERT INTO chat_message_join VALUES (2, 4);", at: database)
        throw AMCPError.unavailable("Messages rejected the send request (-1712).")
    })
    let recorded = try await application(directory, database: database, sender: racing).call("messages_send", arguments: ["to": .string("+420777000111"), "text": .string("y")]).encoded()
    #expect(recorded.contains(#""status":"sent""#))
}

@Test func bundledConfirmationCountsOnlyAnExplicitSend() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    // Shell stand-ins for `amcpd --confirm-send`: the real dialog needs a person.
    func confirm(_ body: String) throws -> Bool {
        let script = directory.appendingPathComponent(UUID().uuidString)
        try Data("#!/bin/sh\ncat > /dev/null\n\(body)\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return try MessageSender.system(confirmExecutable: script, confirmSeconds: 0.5).confirm(SendPreview(title: "t", detail: "d", text: "x"))
    }
    #expect(try confirm("echo send"))
    #expect(try !confirm("echo decline"))
    #expect(try !confirm("echo send; exit 1"))
    #expect(try !confirm("exec sleep 30")) // Nobody answered: killed at the deadline.
}

@Test func scriptRejectionsMapToFixableErrors() {
    if case .denied(let message) = MessageSender.rejection("execution error: Not authorized to send Apple events to Messages. (-1743)") {
        #expect(message.contains("Automation"))
    } else { Issue.record("-1743 must be a permission error") }
    if case .unavailable(let message) = MessageSender.rejection("42:80: execution error: Messages got an error: Can’t get chat id \"secret\". (-1728)") {
        #expect(message.contains("(-1728)") && !message.contains("secret"))
    } else { Issue.record("-1728 must be unavailable") }
}

@Test func contactIndexLoadsOncePerSourceWithinItsLifetime() async throws {
    final class Loads: @unchecked Sendable { var count = 0 }
    let loads = Loads()
    let cache = ContactCache()
    let load: @Sendable () throws -> ContactIndex = { loads.count += 1; return ContactIndex([]) }
    _ = try await cache.index(key: "a", load: load)
    _ = try await cache.index(key: "a", load: load)
    #expect(loads.count == 1)
    _ = try await cache.index(key: "b", load: load)
    #expect(loads.count == 2)
    // A failed load is not cached.
    await #expect(throws: AMCPError.self) { try await cache.index(key: "c") { throw AMCPError.denied("no access") } }
    _ = try await cache.index(key: "c", load: load)
    #expect(loads.count == 3)
}
