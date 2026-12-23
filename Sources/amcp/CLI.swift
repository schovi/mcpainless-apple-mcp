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
            // No in-process fallback: this process runs with the MCP client's permissions, not AMCP's.
            let wait = ProcessInfo.processInfo.environment["AMCP_DAEMON_WAIT_SECONDS"].flatMap(TimeInterval.init) ?? 10
            try await MCPService.serve(paths: paths) { method, params in
                var name: String?
                if case .object(let object) = params { name = object["name"]?.string }
                let writes = method == "tools/call" && Router.routes.first { $0.tool == name }?.writes != false
                do { return try DaemonClient.request(method, params: params, socket: paths.socket, wait: wait) }
                catch is DaemonClient.ConnectionLost {
                    // The daemon restarted during the call. A read is safe to send again; a write is not.
                    guard !writes else { throw AMCPError.unavailable("The AMCP service restarted during this call. Its outcome is unknown. Check the result before you repeat it.") }
                    do { return try DaemonClient.request(method, params: params, socket: paths.socket, wait: wait) }
                    catch is DaemonClient.ConnectionLost { throw AMCPError.unavailable("The AMCP service stopped during this call; try again.") }
                }
            }
        case ["serve", "--stdio", "--in-process"]:
            try await MCPService.serve(application: Application(paths: paths))
        case ["install-agent"]:
            // Replaces a leftover registration, and follows the "start at login" setting.
            let settings = (try? AppSettings.load(from: paths.settings)) ?? AppSettings()
            try AgentInstallation.replace(executable: directory.appendingPathComponent("amcpd"), paths: paths, startAtLogin: settings.startAtLogin)
            print("Installed \(AgentInstallation.label)")
        case ["uninstall-agent"]:
            try AgentInstallation.uninstall(paths: paths)
            print("Uninstalled \(AgentInstallation.label)")
        case ["doctor"]:
            if let result = try DaemonClient.call(tool: "amcp_status", socket: paths.socket) { print(try result.encoded()) }
            else {
                FileHandle.standardError.write(Data("amcp: the background service is not running; this shows this terminal's own access, not the service's. Open AMCP.app to start it.\n".utf8))
                print(try await Application(paths: paths).doctor().encoded())
            }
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
                "command": .string(directory.appendingPathComponent("amcp").path),
                "args": .array([.string("serve"), .string("--stdio")]),
            ])])]).encoded())
        case ["config"]:
            let data = try JSONEncoder().encode(Policy.load(from: paths.policy))
            print(String(decoding: data, as: UTF8.self))
        case ["config", "send-confirmation", "on"], ["config", "send-confirmation", "off"]:
            var policy = try Policy.load(from: paths.policy)
            policy.confirmSend = arguments[2] == "on"
            try policy.save(to: paths.policy)
            print("send-confirmation: \(arguments[2])")
        case let values where values.count == 3 && values[0] == "config":
            guard let domain = Domain(rawValue: values[1]), let mode = Mode(rawValue: values[2]) else {
                throw AMCPError.invalid("Usage: amcp config <reminders|calendar|notes|messages|contacts> <off|read|write>")
            }
            var policy = try Policy.load(from: paths.policy)
            try policy.set(domain, mode)
            try policy.save(to: paths.policy)
            print("\(domain.rawValue): \(mode.rawValue)")
        case ["version"], ["--version"]: print("amcp \(AMCPVersion.current)")
        case ["help"], ["--help"]:
            print("""
                amcp setup [--prepare]
                amcp serve --stdio [--in-process]
                amcp install-agent
                amcp uninstall-agent
                amcp live-smoke [--in-process|--helpers]
                amcp doctor [--in-process|--helpers|--mcp-config claude]
                amcp config [<reminders|calendar|notes|messages|contacts> <off|read|write>]
                amcp config send-confirmation <on|off>
                amcp version
                Write mode enables Reminders create, update and complete, Calendar create, and Messages send.
                send-confirmation off sends each message at once, with no dialog. Use it only on a Mac with no person at the screen.
                Notes and Contacts remain read-only.
                """)
        default: throw AMCPError.invalid("Unknown command. Run amcp --help")
        }
    }
}
