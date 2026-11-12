import Foundation
import AMCPCore
import RemindersBackend
import MessagesReader
import NotesReader

public actor Application {
    public let paths: DataPaths
    private let audit: AuditLog
    private let bridge: BackendBridge?
    private let reminders: RemindersBackend
    public init(paths: DataPaths = DataPaths(), helperDirectory: URL? = nil) async {
        bridge = helperDirectory.map { BackendBridge(directory: $0, paths: paths) }
        self.paths = paths
        audit = AuditLog(url: paths.audit)
        reminders = await RemindersBackend()
    }
    public func routes() throws -> [Route] {
        let policy = try Policy.load(from: paths.policy)
        var available = Router.routes.filter { policy.allows($0) }
        for domain in [Domain.notes, .messages] where policy.mode(for: domain) != .off {
            do {
                switch domain {
                case .notes: try check(.notes)
                case .messages: try check(.messages)
                default: break
                }
            } catch AMCPError.unsupported {
                available.removeAll { $0.domain == domain }
            } catch {
                // Missing permission must remain discoverable; calls still fail before reading content.
            }
        }
        return available
    }
    public func call(_ tool: String, arguments: Arguments) async throws -> JSON {
        // Audit admission before reading private data; a broken audit log fails closed.
        let knownTool = Router.routes.contains { $0.tool == tool } ? tool : "unknown"
        try await audit.append(AuditEvent(tool: knownTool, backend: "policy", result: "requested"))
        var backend = "policy"
        do {
            let route = try Router.route(tool, policy: Policy.load(from: paths.policy))
            backend = route.backend
            try route.validate(arguments)
            let result: JSON
            if let bridge, route.domain != .system {
                result = try bridge.call(BackendRequest(tool: tool, arguments: arguments), domain: route.domain)
            } else { switch route.domain {
            case .system: result = try tool == "amcp_status" ? doctor() : capabilities()
            case .reminders: result = try await reminders.call(tool, arguments: arguments)
            case .notes: result = try NotesReader(source: paths.notes).call(tool, arguments: arguments)
            case .messages: result = try MessagesReader(source: paths.messages).call(tool, arguments: arguments)
            }
            }
            try await audit.append(AuditEvent(tool: knownTool, backend: backend, result: "ok"))
            return .object(["backend": .string(backend), "untrusted_content": .bool(route.domain != .system), "data": result])
        } catch {
            try await audit.append(AuditEvent(tool: knownTool, backend: backend, result: "error"))
            throw error
        }
    }
    public func capabilities() throws -> JSON {
        .object([
            "tools": .array(try routes().map { .object(["name": .string($0.tool), "backend": .string($0.backend), "write": .bool($0.writes)]) }),
            "transport": .string(bridge == nil ? "stdio, in-process" : "Unix socket, subprocess helpers"),
            "write_support": .array([.string("reminders_create"), .string("reminders_update"), .string("reminders_complete")]),
            "notes_format": .string("lossy plain text Markdown; title and decoded body search"),
            "messages_decoder": .string("leading NSString in little-endian typedstream v4"),
            "schema_status": try doctor(),
        ])
    }
    public func doctor() throws -> JSON {
        let policy = try Policy.load(from: paths.policy)
        var domains: [String: JSON] = [:]
        for domain in [Domain.reminders, .notes, .messages] {
            var status = "off"
            if policy.mode(for: domain) != .off {
                do {
                    switch domain {
                    case .reminders: status = try bridge?.call(BackendRequest(tool: "reminders_lists", checkOnly: true), domain: .reminders).string ?? RemindersBackend.authorization()
                    case .notes: try check(.notes); status = "ok"
                    case .messages: try check(.messages); status = "ok"
                    case .system: break
                    }
                } catch let error as AMCPError { status = error.localizedDescription }
                catch { status = "Database missing or inaccessible; check Full Disk Access and file location" }
            }
            domains[domain.rawValue] = .object(["mode": .string(policy.mode(for: domain).rawValue), "status": .string(status)])
        }
        return .object(["executor": .string(ProcessInfo.processInfo.processName), "domains": .object(domains), "permission_prompts": .bool(false), "architecture": .string(bridge == nil ? "in-process; TCC attribution unverified" : "subprocess helpers; responsible TCC identity depends on launcher")])
    }

    private func check(_ domain: Domain) throws {
        if let bridge {
            _ = try bridge.call(BackendRequest(tool: domain == .notes ? "notes_folders" : "messages_chats", checkOnly: true), domain: domain)
        } else if domain == .notes { try NotesReader(source: paths.notes).check() }
        else { try MessagesReader(source: paths.messages).check() }
    }
    public func liveSmoke() async throws -> JSON {
        var output: [String: JSON] = [:]
        for tool in ["reminders_lists", "notes_folders", "messages_chats"] {
            do {
                let route = try Router.route(tool, policy: Policy.load(from: paths.policy))
                let count: JSON
                if let bridge {
                    try await audit.append(AuditEvent(tool: tool, backend: route.backend, result: "requested"))
                    do {
                        count = try bridge.call(BackendRequest(tool: tool, countOnly: true), domain: route.domain)
                        try await audit.append(AuditEvent(tool: tool, backend: route.backend, result: "ok"))
                    } catch {
                        try await audit.append(AuditEvent(tool: tool, backend: route.backend, result: "error"))
                        throw error
                    }
                } else {
                    let response = try await call(tool, arguments: [:])
                    guard case .object(let object) = response, let data = object["data"] else { throw AMCPError.unavailable("Invalid probe result") }
                    count = try HelperProtocol.count(data, tool: tool)
                }
                output[tool] = count
            } catch let error as AMCPError { output[tool] = .object(["status": .string(error.localizedDescription)]) }
            catch { output[tool] = .object(["status": .string("Access unavailable; check doctor")]) }
        }
        return .object(output)
    }
}
