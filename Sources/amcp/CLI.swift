import Foundation
import AMCPServer
import AMCPCore

@main
struct CLI {
    static func main() async {
        do { try await run(Array(CommandLine.arguments.dropFirst())) }
        catch {
            FileHandle.standardError.write(Data("amcp: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
    static func run(_ arguments: [String]) async throws {
        let paths = DataPaths()
        switch arguments {
        case ["serve", "--stdio"]:
            try await MCPService.serve(application: Application(paths: paths))
        case ["doctor"]:
            let application = await Application(paths: paths)
            print(try await application.doctor().encoded())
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
                throw AMCPError.invalid("Usage: amcp config <reminders|notes|messages> <off|read|write>")
            }
            var policy = try Policy.load(from: paths.policy)
            try policy.set(domain, mode)
            try policy.save(to: paths.policy)
            print("\(domain.rawValue): \(mode.rawValue)")
        case [], ["help"], ["--help"]:
            print("""
                amcp serve --stdio
                amcp doctor [--mcp-config claude]
                amcp config [<reminders|notes|messages> <off|read|write>]
                Write mode enables Reminders create, update and complete. Notes and Messages remain read-only.
                """)
        default: throw AMCPError.invalid("Unknown command. Run amcp --help")
        }
    }
}
