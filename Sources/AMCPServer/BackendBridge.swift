import Foundation
import AMCPCore

struct ProcessResult {
    let status: Int32
    let output: Data
    let errors: String
    let timedOut: Bool
}

/// Above every bounded result, and the limit that `DaemonClient` puts on an answer.
let maximumProcessOutput = 16 * 1024 * 1024

/// Runs one child to completion. A child that exceeds `deadline` is killed, so a stuck backend cannot hang a tool call.
func runProcess(_ executable: URL, _ arguments: [String] = [], input: Data, environment: [String: String]? = nil, deadline: TimeInterval) throws -> ProcessResult {
    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    if let environment { process.environment = environment }
    let input_ = Pipe(), output = Pipe(), errors = Pipe()
    process.standardInput = input_
    process.standardOutput = output
    process.standardError = errors
    try process.run()
    let identifier = process.processIdentifier
    let kill = DispatchWorkItem { Darwin.kill(identifier, SIGKILL) }
    DispatchQueue.global().asyncAfter(deadline: .now() + deadline, execute: kill)
    defer { kill.cancel() }
    // A child that exits early closes the pipe; the exit status reports that failure.
    try? input_.fileHandleForWriting.write(contentsOf: input)
    try? input_.fileHandleForWriting.close()
    var data = Data()
    while let chunk = try output.fileHandleForReading.read(upToCount: 1 << 16), !chunk.isEmpty {
        data.append(chunk)
        guard data.count <= maximumProcessOutput else {
            Darwin.kill(identifier, SIGKILL)
            process.waitForExit(timeout: 5)
            throw AMCPError.unavailable("The result is too large; ask for less at once")
        }
    }
    let diagnostics = errors.fileHandleForReading.readDataToEndOfFile()
    // Both pipes are at end of file, so the child is exiting. A child that still runs after this is treated as stuck.
    guard process.waitForExit(timeout: 5) else {
        Darwin.kill(identifier, SIGKILL)
        throw AMCPError.unavailable("Backend process did not exit; retry, then check amcp doctor")
    }
    return ProcessResult(status: process.terminationStatus, output: data, errors: String(decoding: diagnostics.prefix(4096), as: UTF8.self),
                         timedOut: process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGKILL)
}

struct BackendBridge: Sendable {
    let directory: URL
    let paths: DataPaths
    var deadline: TimeInterval = 30
    func call(_ request: BackendRequest, domain: Domain) throws -> JSON {
        let helper = switch domain {
        case .reminders: "amcp-reminders-helper"
        case .calendar: "amcp-calendar-helper"
        case .contacts: "amcp-contacts-helper"
        default: "amcp-reader-helper"
        }
        let executable = directory.appendingPathComponent(helper)
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { throw AMCPError.unavailable("Backend helper executable missing") }
        var environment = ["AMCP_DATA_DIR": paths.root.path, "AMCP_NOTES_DB": paths.notes.path, "AMCP_MESSAGES_DB": paths.messages.path]
        environment["AMCP_CONTACTS_FILE"] = paths.contacts?.path
        let result = try runProcess(executable, input: JSONEncoder().encode(request),
                                    environment: ProcessInfo.processInfo.environment.merging(environment) { _, value in value }, deadline: deadline)
        // A killed helper cannot delete its private database copy.
        if result.timedOut { SQLiteSnapshot.removeStaleCopies() }
        if result.timedOut { throw AMCPError.unavailable("Backend helper timed out after \(Int(deadline)) seconds; retry, then check amcp doctor") }
        guard result.status == 0 else { throw AMCPError.unavailable("Backend helper exited unsuccessfully") }
        return try JSONDecoder().decode(BackendResponse.self, from: result.output).get()
    }
}
