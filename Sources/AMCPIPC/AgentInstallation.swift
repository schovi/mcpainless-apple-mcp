import Foundation
import Darwin
import AMCPCore

public enum AgentInstallation {
    public static let label = "cz.schovi.amcp"
    public static var plist: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }
    public static func properties(executable: URL, paths: DataPaths, environment: [String: String]) -> [String: Any] {
        var variables = ["AMCP_DATA_DIR": paths.root.path, "AMCP_SOCKET_PATH": paths.socket.path]
        for key in ["AMCP_MESSAGES_DB", "AMCP_NOTES_DB"] { if let value = environment[key] { variables[key] = value } }
        return [
            // Login Items shows the job under the app instead of an unnamed background item.
            "AssociatedBundleIdentifiers": [SetupBundle.identifier],
            "Label": label, "ProgramArguments": [executable.path, "--daemon"], "RunAtLoad": true, "KeepAlive": true,
            "ProcessType": "Background", "EnvironmentVariables": variables,
            "StandardErrorPath": paths.root.appendingPathComponent("amcpd.log").path,
            "StandardOutPath": paths.root.appendingPathComponent("amcpd.log").path,
            "Umask": 0o077,
        ]
    }
    public static func install(executable: URL, paths: DataPaths) throws {
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { throw AMCPError.unavailable("amcpd companion executable missing") }
        guard !FileManager.default.fileExists(atPath: plist.path) else { throw AMCPError.unavailable("Agent plist already exists; uninstall-agent before replacing it") }
        if let descriptor = try LocalSocket.connect(path: paths.socket.path) {
            close(descriptor)
            throw AMCPError.unavailable("Daemon socket already active")
        }
        try privateDirectory(paths.root)
        try FileManager.default.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: properties(executable: executable, paths: paths, environment: ProcessInfo.processInfo.environment), format: .xml, options: 0)
        try data.write(to: plist, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: plist.path)
        do {
            try launchctl(["bootstrap", "gui/\(geteuid())", plist.path])
            for _ in 0..<100 {
                if let descriptor = try LocalSocket.connect(path: paths.socket.path) { close(descriptor); return }
                Thread.sleep(forTimeInterval: 0.05)
            }
            throw AMCPError.unavailable("Agent registered but its socket did not become ready")
        } catch {
            try? launchctl(["bootout", "gui/\(geteuid())/\(label)"], allowMissing: true)
            try? FileManager.default.removeItem(at: plist)
            throw error
        }
    }
    public static func replace(executable: URL, paths: DataPaths) throws {
        let previous: Data?
        if FileManager.default.fileExists(atPath: plist.path) {
            let data = try Data(contentsOf: plist)
            let properties = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            guard properties?["Label"] as? String == label else { throw AMCPError.denied("Agent plist has unexpected identity") }
            previous = data
        } else { previous = nil }
        let backup = paths.root.appendingPathComponent("agent-previous.plist")
        if let previous {
            try privateDirectory(paths.root)
            try previous.write(to: backup, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
        }
        do {
            try replaceWithRollback(previous: previous, stop: uninstall, start: {
                try install(executable: executable, paths: paths)
            }, restore: { data in
                try data.write(to: plist, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: plist.path)
                try launchctl(["bootstrap", "gui/\(geteuid())", plist.path])
            })
            if previous != nil { try? FileManager.default.removeItem(at: backup) }
        } catch {
            if previous != nil {
                throw AMCPError.unavailable("\(error.localizedDescription). Previous configuration backup: \(backup.path)")
            }
            throw error
        }
    }
    static func replaceWithRollback(previous: Data?, stop: () throws -> Void, start: () throws -> Void, restore: (Data) throws -> Void) throws {
        if previous != nil { try stop() }
        do { try start() }
        catch {
            let startError = error
            if let previous {
                do { try restore(previous) }
                catch { throw AMCPError.unavailable("Agent replacement failed and the previous service could not restart") }
            }
            throw startError
        }
    }
    public static func uninstall() throws {
        guard FileManager.default.fileExists(atPath: plist.path) else { throw AMCPError.unavailable("No amcp agent plist installed") }
        let object = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any]
        guard object?["Label"] as? String == label else { throw AMCPError.denied("Agent plist has unexpected identity") }
        try launchctl(["bootout", "gui/\(geteuid())/\(label)"], allowMissing: true)
        try FileManager.default.removeItem(at: plist)
    }
    private static func launchctl(_ arguments: [String], allowMissing: Bool = false) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            if allowMissing && String(decoding: data, as: UTF8.self).contains("Could not find service") { return }
            throw AMCPError.unavailable("launchctl \(arguments[0]) failed (status \(process.terminationStatus)); check the GUI login session")
        }
    }
}
