import Foundation
import Testing
import CSQLite
@testable import AMCPCore
import AMCPServer
import AMCPIPC
import RemindersBackend

private func execute(_ sql: String, at url: URL) {
    var database: OpaquePointer?
    #expect(sqlite3_open(url.path, &database) == SQLITE_OK)
    #expect(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK)
    sqlite3_close(database)
}

@Test func snapshotRetakesACopyThatOverlapsAWrite() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = directory.appendingPathComponent("fixture.sqlite")
    execute("CREATE TABLE fixture(value TEXT); INSERT INTO fixture VALUES('first');", at: source)
    var attempts = 0
    let snapshot = try SQLiteSnapshot(source: source) { attempt in
        attempts += 1
        if attempt == 0 { execute("INSERT INTO fixture VALUES('written during copy');", at: source) }
    }
    #expect(attempts == 2)
    #expect(try snapshot.query("SELECT value FROM fixture").count == 2)
}

@Test func snapshotStopsAfterBoundedAttempts() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = directory.appendingPathComponent("fixture.sqlite")
    execute("CREATE TABLE fixture(value TEXT);", at: source)
    var attempts = 0
    #expect(throws: AMCPError.self) {
        _ = try SQLiteSnapshot(source: source) { _ in
            attempts += 1
            execute("INSERT INTO fixture VALUES('busy');", at: source)
        }
    }
    #expect(attempts == SQLiteSnapshot.copyAttempts)
}

@Test func damagedCopyIsUnavailableAndKeepsDomainToolsListed() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let damaged = directory.appendingPathComponent("damaged.sqlite")
    try Data(repeating: 0x41, count: 8192).write(to: damaged)
    do {
        _ = try SQLiteSnapshot(source: damaged)
        Issue.record("A damaged database must not open")
    } catch AMCPError.unavailable {
    } catch { Issue.record("Expected unavailable, got \(error)") }
    // `unsupported` hides a domain from tools/list; a transient read failure must not.
    let application = await Application(paths: DataPaths(root: directory, messages: damaged, notes: damaged))
    let tools = try await MCPService.tools(for: application).map(\.name)
    #expect(tools.contains("messages_chats") && tools.contains("notes_folders"))
}

@Test func staleCopySweepRemovesOnlyOldSnapshotDirectories() throws {
    let parent = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: parent) }
    func make(_ name: String, age: TimeInterval) throws -> URL {
        let url = parent.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: url.path)
        return url
    }
    let stale = try make("amcp-\(UUID().uuidString)", age: 3600)
    let active = try make("amcp-\(UUID().uuidString)", age: 5)
    let unrelated = try make("amcp-install-\(UUID().uuidString)", age: 3600)
    // A process that ended cannot use its copy; a running one still can.
    let ended = Process()
    ended.executableURL = URL(fileURLWithPath: "/usr/bin/true")
    try ended.run()
    ended.waitForExit()
    let abandoned = try make("amcp-\(ended.processIdentifier)-\(UUID().uuidString)", age: 5)
    let own = try make("amcp-\(getpid())-\(UUID().uuidString)", age: 5)
    SQLiteSnapshot.removeStaleCopies(in: parent)
    #expect(!FileManager.default.fileExists(atPath: abandoned.path))
    #expect(FileManager.default.fileExists(atPath: own.path))
    #expect(!FileManager.default.fileExists(atPath: stale.path))
    #expect(FileManager.default.fileExists(atPath: active.path))
    #expect(FileManager.default.fileExists(atPath: unrelated.path))
}

@Test func stuckHelperIsKilledAtTheDeadline() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let helper = directory.appendingPathComponent("amcp-reader-helper")
    try Data("#!/bin/sh\nexec sleep 30\n".utf8).write(to: helper)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
    let application = await Application(paths: DataPaths(root: directory, messages: fixture("chat.db"), notes: fixture("NoteStore.sqlite")), helperDirectory: directory, helperDeadline: 0.3)
    let started = Date()
    do {
        _ = try await application.call("notes_folders", arguments: [:])
        Issue.record("A stuck helper must fail the call")
    } catch AMCPError.unavailable(let message) { #expect(message.contains("timed out")) }
    #expect(Date().timeIntervalSince(started) < 10)
}

@Test func oversizedHelperOutputIsRefused() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let helper = directory.appendingPathComponent("amcp-reader-helper")
    try Data("#!/bin/sh\nexec /usr/bin/yes\n".utf8).write(to: helper)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
    let application = await Application(paths: DataPaths(root: directory, messages: fixture("chat.db"), notes: fixture("NoteStore.sqlite")), helperDirectory: directory, helperDeadline: 20)
    let started = Date()
    await #expect(throws: AMCPError.self) { try await application.call("notes_folders", arguments: [:]) }
    // Stopped by the size limit, long before the deadline.
    #expect(Date().timeIntervalSince(started) < 10)
}

@Test func refusedConnectionIsRetriedBeforeTheDaemonCountsAsAbsent() throws {
    // /tmp keeps the path under the 103-byte socket limit.
    let path = "/tmp/amcp-refused-\(UUID().uuidString.prefix(8)).sock"
    defer { unlink(path) }
    let listener = try LocalSocket.listen(path: path)
    close(listener) // The socket file stays; connections are now refused, as with a full accept queue.
    // A child that another test spawns at this moment holds a copy of the listener until it execs, so refusal can lag by milliseconds.
    for _ in 0..<200 {
        guard let lingering = try LocalSocket.connect(path: path) else { break }
        close(lingering)
        usleep(10_000)
    }
    let started = Date()
    #expect(try LocalSocket.connect(path: path, refusedRetries: 4) == nil)
    #expect(Date().timeIntervalSince(started) >= 0.2)
    #expect(try LocalSocket.connect(path: path) == nil)
}

@Test func reminderSearchOrderIsOpenThenDueThenNewest() {
    let day = { (offset: Double) in Date(timeIntervalSince1970: 1_800_000_000 + offset * 86_400) }
    let keys = [
        ReminderSortKey(completed: true, due: day(0), created: day(0), identifier: "done"),
        ReminderSortKey(completed: false, due: nil, created: day(1), identifier: "undated-old"),
        ReminderSortKey(completed: false, due: nil, created: day(2), identifier: "undated-new"),
        ReminderSortKey(completed: false, due: day(5), created: day(0), identifier: "due-later"),
        ReminderSortKey(completed: false, due: day(3), created: day(0), identifier: "due-soon"),
    ]
    #expect(keys.sorted().map(\.identifier) == ["due-soon", "due-later", "undated-new", "undated-old", "done"])
}

@Test func executableIdentityChangesWhenTheFileIsReplaced() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("binary"), next = directory.appendingPathComponent("next")
    try Data("old".utf8).write(to: file)
    let original = try #require(ExecutableIdentity(path: file.path))
    #expect(ExecutableIdentity(path: file.path) == original)
    try Data("new".utf8).write(to: next)
    #expect(rename(next.path, file.path) == 0)
    #expect(ExecutableIdentity(path: file.path) != original)
    try FileManager.default.removeItem(at: file)
    #expect(ExecutableIdentity(path: file.path) == nil)
}

@Test func daemonExitsWhenAnUpdateReplacesItsExecutable() async throws {
    let directory = URL(fileURLWithPath: "/tmp/amcp-watch-\(UUID().uuidString.prefix(8))")
    try privateDirectory(directory)
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let built = root.appendingPathComponent(".build/debug/amcpd"), installed = directory.appendingPathComponent("amcpd")
    try FileManager.default.copyItem(at: built, to: installed)
    let socket = directory.appendingPathComponent("amcpd.sock")
    let daemon = Process()
    daemon.executableURL = installed
    daemon.arguments = ["--daemon"]
    daemon.environment = ProcessInfo.processInfo.environment.merging(["AMCP_DATA_DIR": directory.path, "AMCP_SOCKET_PATH": socket.path]) { _, value in value }
    daemon.standardOutput = FileHandle.nullDevice
    daemon.standardError = FileHandle.nullDevice
    try daemon.run()
    defer { if daemon.isRunning { daemon.terminate() } }
    var ready = false
    for _ in 0..<200 where !ready {
        if let descriptor = try LocalSocket.connect(path: socket.path) { close(descriptor); ready = true }
        else { try await Task.sleep(for: .milliseconds(20)) }
    }
    #expect(ready)
    // What an install does: a new file takes the old path.
    let update = directory.appendingPathComponent("amcpd.new")
    try FileManager.default.copyItem(at: built, to: update)
    #expect(rename(update.path, installed.path) == 0)
    for _ in 0..<80 where daemon.isRunning { try await Task.sleep(for: .milliseconds(100)) }
    #expect(!daemon.isRunning)
    if !daemon.isRunning { #expect(daemon.terminationStatus == 0) }
}
