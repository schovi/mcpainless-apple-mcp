import Foundation
import Darwin
import AMCPCore
import AMCPIPC
import AMCPServer

@main
struct Daemon {
    static func main() async {
        signal(SIGPIPE, SIG_IGN)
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
            guard CommandLine.arguments.count == 1 else { throw AMCPError.invalid("Usage: amcpd [--probe]") }
            let listener = try LocalSocket.listen(path: paths.socket.path)
            defer { close(listener); unlink(paths.socket.path) }
            while true {
                let connection = try await Task.detached { try LocalSocket.accept(listener) }.value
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
