import Foundation
import Darwin
import CSQLite

public enum SQLValue: Sendable, Equatable {
    case text(String), integer(Int64), real(Double), blob(Data), null
    public var string: String? {
        switch self { case .text(let value): value; case .integer(let value): String(value); default: nil }
    }
    public var data: Data? { if case .blob(let value) = self { value } else { nil } }
    public var json: JSON {
        switch self {
        case .text(let value): .string(value)
        case .integer(let value): .number(Double(value))
        case .real(let value): .number(value)
        default: .null
        }
    }
}

public final class SQLiteSnapshot {
    private var database: OpaquePointer?
    private let directory: URL
    public static let copyAttempts = 5
    public convenience init(source: URL) throws { try self.init(source: source, afterCopy: { _ in }) }
    /// `afterCopy` runs after each copy attempt, before the source is compared again. Tests use it to change the source.
    init(source: URL, afterCopy: (Int) throws -> Void) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("amcp-\(getpid())-\(UUID().uuidString)")
        try privateDirectory(directory)
        do {
            let destination = directory.appendingPathComponent(source.lastPathComponent)
            let files = ["", "-wal", "-shm"]
            // The owning app writes at any time. A copy that overlaps a write is discarded and taken again.
            var attempt = 0
            while true {
                let before = try Self.fingerprints(source, files)
                for suffix in files {
                    let target = URL(fileURLWithPath: destination.path + suffix)
                    try? FileManager.default.removeItem(at: target)
                    guard before[suffix] != nil else { continue }
                    try FileManager.default.copyItem(at: URL(fileURLWithPath: source.path + suffix), to: target)
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
                }
                try afterCopy(attempt)
                if before == (try Self.fingerprints(source, files)) { break }
                attempt += 1
                guard attempt < Self.copyAttempts else { throw AMCPError.unavailable("Database changed during every copy attempt; retry") }
                Thread.sleep(forTimeInterval: 0.05 * Double(1 << (attempt - 1)))
            }
            guard sqlite3_open_v2(destination.path, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
                throw AMCPError.unavailable("Cannot open database copy")
            }
            try execute("PRAGMA query_only = ON")
            // SQLite reports damage in every page it reads. A full integrity check would read the whole library on each call.
            try execute("PRAGMA cell_size_check = ON")
            // Opening is lazy. This first read fails when the copy is not a database.
            try execute("SELECT COUNT(*) FROM sqlite_master")
        } catch {
            sqlite3_close(database); database = nil
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }
    deinit { sqlite3_close(database); try? FileManager.default.removeItem(at: directory) }
    /// A killed process cannot run `deinit`. Removes the private copies whose process is gone, and any copy older than `age`,
    /// because a process id can be in use again. `age` must exceed every call deadline.
    public static func removeStaleCopies(olderThan age: TimeInterval = 600, in parent: URL = FileManager.default.temporaryDirectory) {
        let manager = FileManager.default
        for entry in (try? manager.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let name = entry.lastPathComponent
            guard name.hasPrefix("amcp-"), UUID(uuidString: String(name.suffix(36))) != nil else { continue }
            let owner = name.dropFirst(5).dropLast(37)
            guard owner.isEmpty || Int32(owner) != nil else { continue }
            let abandoned = Int32(owner).map { $0 > 0 && kill($0, 0) != 0 && errno == ESRCH } ?? false
            let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            guard abandoned || modified.map({ $0.timeIntervalSinceNow < -age }) == true else { continue }
            try? manager.removeItem(at: entry)
        }
    }
    private static func fingerprints(_ source: URL, _ suffixes: [String]) throws -> [String: String] {
        var result: [String: String] = [:]
        for suffix in suffixes {
            let path = source.path + suffix
            do {
                let values = try FileManager.default.attributesOfItem(atPath: path)
                result[suffix] = "\(values[.size]!)|\((values[.modificationDate] as! Date).timeIntervalSince1970)|\(values[.systemFileNumber]!)"
            } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
                if suffix.isEmpty { throw AMCPError.unavailable("Database missing or inaccessible") }
            }
        }
        return result
    }
    private func execute(_ sql: String) throws { _ = try query(sql) }
    public func query(_ sql: String, _ parameters: [SQLValue] = []) throws -> [[String: SQLValue]] {
        var rows: [[String: SQLValue]] = []
        try forEach(sql, parameters) { rows.append($0); return true }
        return rows
    }
    /// Passes one row at a time to `body`, until it returns false.
    public func forEach(_ sql: String, _ parameters: [SQLValue] = [], _ body: ([String: SQLValue]) throws -> Bool) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            // Only a missing table or column means an unknown schema. Callers hide a domain on `unsupported`, so a damaged copy must not look like one.
            let missing = sqlite3_errcode(database) == SQLITE_ERROR && String(cString: sqlite3_errmsg(database)).hasPrefix("no such")
            throw missing ? AMCPError.unsupported("Unsupported database schema or query") : AMCPError.unavailable("Cannot read database copy")
        }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, parameter) in parameters.enumerated() {
            let position = Int32(index + 1)
            let status: Int32
            switch parameter {
            case .text(let value): status = sqlite3_bind_text(statement, position, value, -1, transient)
            case .integer(let value): status = sqlite3_bind_int64(statement, position, value)
            case .real(let value): status = sqlite3_bind_double(statement, position, value)
            case .blob(let value): status = value.withUnsafeBytes { sqlite3_bind_blob(statement, position, $0.baseAddress, Int32($0.count), transient) }
            case .null: status = sqlite3_bind_null(statement, position)
            }
            guard status == SQLITE_OK else { throw AMCPError.invalid("Invalid database parameter") }
        }
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return }
            guard status == SQLITE_ROW else { throw AMCPError.unavailable("Cannot read database copy") }
            var row: [String: SQLValue] = [:]
            for index in 0..<sqlite3_column_count(statement) {
                let name = String(cString: sqlite3_column_name(statement, index))
                switch sqlite3_column_type(statement, index) {
                case SQLITE_INTEGER: row[name] = .integer(sqlite3_column_int64(statement, index))
                case SQLITE_FLOAT: row[name] = .real(sqlite3_column_double(statement, index))
                case SQLITE_TEXT: row[name] = .text(String(cString: sqlite3_column_text(statement, index)))
                case SQLITE_BLOB:
                    let size = Int(sqlite3_column_bytes(statement, index))
                    row[name] = .blob(size == 0 ? Data() : Data(bytes: sqlite3_column_blob(statement, index)!, count: size))
                default: row[name] = .null
                }
            }
            guard try body(row) else { return }
        }
    }
    public func columns(_ table: String) throws -> Set<String> {
        guard table.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { throw AMCPError.invalid("Invalid table") }
        return Set(try query("PRAGMA table_info(\(table))").compactMap { $0["name"]?.string })
    }
    public func require(_ table: String, _ names: Set<String>) throws {
        guard try names.isSubset(of: columns(table)) else { throw AMCPError.unsupported("Unsupported schema: \(table)") }
    }
}
