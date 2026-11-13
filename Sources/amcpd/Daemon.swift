import Foundation
import Darwin
import AMCPCore
import AMCPIPC
import AMCPServer
import AMCPOnboarding

@main
struct Daemon {
    @MainActor
    static func main() {
        _ = ExecutableWatch.launchIdentity
        signal(SIGPIPE, SIG_IGN)
        let arguments = Array(CommandLine.arguments.dropFirst()).filter { !$0.hasPrefix("-psn_") }
        if arguments == ["--confirm-send"] { SendConfirmation.run() }
        if arguments == ["--menubar"] {
            SetupApplication.run(paths: DataPaths(), applicationURL: Bundle.main.bundleURL, showWindow: false)
            return
        }
        if arguments.contains("--setup") || (arguments.isEmpty && Bundle.main.bundleURL.pathExtension == "app") {
            SetupApplication.run(paths: DataPaths(), applicationURL: Bundle.main.bundleURL)
            return
        }
        Task { await runDaemon(); exit(0) }
        dispatchMain()
    }
    private static func runDaemon() async {
        do {
            let paths = DataPaths()
            try privateDirectory(paths.root)
            let lock = open(paths.root.appendingPathComponent("amcpd.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard lock >= 0 else { throw AMCPError.unavailable("Cannot open daemon lock") }
            defer { close(lock) }
            guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw AMCPError.unavailable("Daemon already running") }
            let directory = Bundle.main.executableURL!.deletingLastPathComponent()
            if CommandLine.arguments.dropFirst() == ["--probe"] {
                let application = await Application(paths: paths, helperDirectory: directory)
                print(try await application.doctor().encoded())
                print(try await application.liveSmoke().encoded())
                return
            }
            guard CommandLine.arguments.count == 1 || Array(CommandLine.arguments.dropFirst()) == ["--daemon"] else { throw AMCPError.invalid("Usage: amcpd [--daemon|--probe|--setup|--menubar]") }
            let listener = try LocalSocket.listen(path: paths.socket.path)
            defer { close(listener); unlink(paths.socket.path) }
            SQLiteSnapshot.removeStaleCopies()
            // The service runs at login without any window. It opens the app in the background so the menu bar item is there.
            let settings = (try? AppSettings.load(from: paths.settings)) ?? AppSettings()
            if Bundle.main.bundleURL.pathExtension == "app", settings.showInMenuBar, !AppLauncher.interfaceIsRunning() {
                AppLauncher.open(Bundle.main.bundleURL, arguments: ["--menubar"], background: true)
            }
            // launchd restarts the service from the updated executable; clients keep their sessions and retry.
            ExecutableWatch.start {
                FileHandle.standardError.write(Data("amcpd: executable replaced by an update; restarting\n".utf8))
                exit(0)
            }
            Task.detached { await Application(paths: paths, helperDirectory: directory).warmContacts() }
            var failures = 0
            while true {
                let connection: Int32
                do { connection = try await Task.detached { try LocalSocket.accept(listener) }.value; failures = 0 }
                catch {
                    // One rejected client or a transient accept error must not drop every other session.
                    failures += 1
                    guard failures < 50 else { throw error }
                    try? await Task.sleep(for: .milliseconds(100))
                    continue
                }
                Task.detached {
                    defer { close(connection) }
                    let application = await Application(paths: paths, helperDirectory: directory)
                    try? await MCPService.serve(application: application, input: connection, output: connection)
                }
            }
        } catch {
            FileHandle.standardError.write(Data("amcpd: local service unavailable (\(error.localizedDescription))\n".utf8))
            exit(1)
        }
    }
}
