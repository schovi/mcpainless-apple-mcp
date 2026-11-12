import Foundation
import AMCPCore

struct BackendBridge: Sendable {
    let directory: URL
    let paths: DataPaths
    func call(_ request: BackendRequest, domain: Domain) throws -> JSON {
        let process = Process()
        let helper = switch domain {
        case .reminders: "amcp-reminders-helper"
        case .contacts: "amcp-contacts-helper"
        default: "amcp-reader-helper"
        }
        process.executableURL = directory.appendingPathComponent(helper)
        guard FileManager.default.isExecutableFile(atPath: process.executableURL!.path) else { throw AMCPError.unavailable("Backend helper executable missing") }
        var environment = ["AMCP_DATA_DIR": paths.root.path, "AMCP_NOTES_DB": paths.notes.path, "AMCP_MESSAGES_DB": paths.messages.path]
        environment["AMCP_CONTACTS_FILE"] = paths.contacts?.path
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, value in value }
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(request))
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw AMCPError.unavailable("Backend helper exited unsuccessfully") }
        return try JSONDecoder().decode(BackendResponse.self, from: data).get()
    }
}
