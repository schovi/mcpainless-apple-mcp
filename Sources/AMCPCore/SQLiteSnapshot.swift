import Foundation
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
    public init(source: URL) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("amcp-\(UUID().uuidString)")
        try privateDirectory(directory)
        do {
            let destination = directory.appendingPathComponent(source.lastPathComponent)
            let files = ["", "-wal", "-shm"]
            let before = try Self.fingerprints(source, files)
            for suffix in files where before[suffix] != nil {
                let target = URL(fileURLWithPath: destination.path + suffix)
                try FileManager.default.copyItem(at: URL(fileURLWithPath: source.path + suffix), to: target)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            }
            guard before == (try Self.fingerprints(source, files)) else {
                throw AMCPError.unavailable("Database changed during copy; retry")
            }
            guard sqlite3_open_v2(destination.path, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
                throw AMCPError.unavailable("Cannot open database copy")
            }
            try execute("PRAGMA query_only = ON")
            guard try query("PRAGMA quick_check").first?["quick_check"]?.string == "ok" else {
                throw AMCPError.unavailable("Database copy failed integrity check")
            }
        } catch {
            sqlite3_close(database); database = nil
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }
    deinit { sqlite3_close(database); try? FileManager.default.removeItem(at: directory) }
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
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            throw AMCPError.unsupported("Unsupported database schema or query")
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
        var rows: [[String: SQLValue]] = []
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return rows }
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
            rows.append(row)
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
