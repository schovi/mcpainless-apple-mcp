import AppKit
import AMCPCore
import AMCPIPC

@MainActor
public enum SetupLauncher {
    public static func open(sourceDirectory: URL, paths: DataPaths) async throws {
        let destination = paths.root.appendingPathComponent("AMCP.app")
        let existing = NSRunningApplication.runningApplications(withBundleIdentifier: SetupBundle.identifier).first(where: {
            $0.activationPolicy != .prohibited && $0.isFinishedLaunching && $0.bundleURL?.standardizedFileURL.path == destination.standardizedFileURL.path
        })
        let application: URL
        if existing != nil { application = destination }
        else { application = try await Task.detached { try SetupBundle.prepare(sourceDirectory: sourceDirectory, paths: paths) }.value }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = existing == nil
        configuration.arguments = ["--setup"]
        // LaunchServices does not inherit shell configuration. Pass only AMCP's selected paths.
        configuration.environment = [
            "AMCP_DATA_DIR": paths.root.path, "AMCP_SOCKET_PATH": paths.socket.path,
            "AMCP_MESSAGES_DB": paths.messages.path, "AMCP_NOTES_DB": paths.notes.path,
        ]
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            NSWorkspace.shared.openApplication(at: application, configuration: configuration) { _, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
    }
}
