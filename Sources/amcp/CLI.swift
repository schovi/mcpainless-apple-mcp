import Foundation
import AMCPServer
import AMCPCore
import AMCPIPC
import Darwin
import AMCPOnboarding

@main
struct CLI {
    static func main() async {
        signal(SIGPIPE, SIG_IGN)
        do { try await run(Array(CommandLine.arguments.dropFirst())) }
        catch {
            FileHandle.standardError.write(Data("amcp: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
    static func run(_ arguments: [String]) async throws {
        let paths = DataPaths()
        let directory = Bundle.main.executableURL!.deletingLastPathComponent()
        switch arguments {
        case [], ["setup"]:
            try await SetupLauncher.open(sourceDirectory: directory, paths: paths)
        case ["setup", "--prepare"]:
            print(try SetupBundle.prepare(sourceDirectory: directory, paths: paths).path)
        case ["serve", "--stdio"]:
            if let descriptor = try LocalSocket.connect(path: paths.socket.path, refusedRetries: 10) {
                defer { close(descriptor) }
                try await Task.detached { try LocalSocket.relay(descriptor) }.value
            } else {
                FileHandle.standardError.write(Data("amcp: daemon unavailable; using in-process permissions. Run amcp setup for onboarding.\n".utf8))
                try await MCPService.serve(application: Application(paths: paths))
            }
        case ["serve", "--stdio", "--in-process"]:
            try await MCPService.serve(application: Application(paths: paths))
        case ["install-agent"]:
            try AgentInstallation.install(executable: directory.appendingPathComponent("amcpd"), paths: paths)
            print("Installed \(AgentInstallation.label)")
        case ["uninstall-agent"]:
            try AgentInstallation.uninstall()
            print("Uninstalled \(AgentInstallation.label)")
        case ["doctor"]:
            if let result = try DaemonClient.call(tool: "amcp_status", socket: paths.socket) { print(try result.encoded()) }
            else { print(try await Application(paths: paths).doctor().encoded()) }
        case ["doctor", "--in-process"]:
            print(try await Application(paths: paths).doctor().encoded())
        case ["doctor", "--helpers"]:
            print(try await Application(paths: paths, helperDirectory: directory).doctor().encoded())
        case ["live-smoke"]:
            var results: [String: JSON] = [:]
            if let descriptor = try LocalSocket.connect(path: paths.socket.path) {
                close(descriptor)
                for tool in ["reminders_lists", "notes_folders", "messages_chats"] {
                    do {
                        guard let result = try DaemonClient.call(tool: tool, socket: paths.socket) else { throw AMCPError.unavailable("Daemon disappeared during probe") }
                        results[tool] = try HelperProtocol.count(result, tool: tool)
                    } catch { results[tool] = .object(["status": .string("Access unavailable; check doctor")]) }
                }
                print(try JSON.object(results).encoded())
            } else { print(try await Application(paths: paths).liveSmoke().encoded()) }
        case ["live-smoke", "--helpers"]:
            print(try await Application(paths: paths, helperDirectory: directory).liveSmoke().encoded())
        case ["live-smoke", "--in-process"]:
            print(try await Application(paths: paths).liveSmoke().encoded())
        case ["doctor", "--mcp-config", "claude"]:
            print(try JSON.object(["mcpServers": .object(["amcp": .object([
                "command": .string(URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path),
                "args": .array([.string("serve"), .string("--stdio")]),
            ])])]).encoded())
        case ["config"]:
            let data = try JSONEncoder().encode(Policy.load(from: paths.policy))
            print(String(decoding: data, as: UTF8.self))
        case let values where values.count == 3 && values[0] == "config":
            guard let domain = Domain(rawValue: values[1]), let mode = Mode(rawValue: values[2]) else {
                throw AMCPError.invalid("Usage: amcp config <reminders|notes|messages|contacts> <off|read|write>")
            }
            var policy = try Policy.load(from: paths.policy)
            try policy.set(domain, mode)
            try policy.save(to: paths.policy)
            print("\(domain.rawValue): \(mode.rawValue)")
        case ["help"], ["--help"]:
            print("""
                amcp setup [--prepare]
                amcp serve --stdio [--in-process]
                amcp install-agent
                amcp uninstall-agent
                amcp live-smoke [--in-process|--helpers]
                amcp doctor [--in-process|--helpers|--mcp-config claude]
                amcp config [<reminders|notes|messages|contacts> <off|read|write>]
                Write mode enables Reminders create, update and complete, and Messages send with a confirmation dialog.
                Notes and Contacts remain read-only.
                """)
        default: throw AMCPError.invalid("Unknown command. Run amcp --help")
        }
    }
}
