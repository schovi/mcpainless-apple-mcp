import Foundation
import AMCPCore
import RemindersBackend

@main
struct RemindersHelper {
    static func main() async {
        do {
            let request = try HelperProtocol.readRequest()
            let route = try Router.route(request.tool, policy: Policy.load(from: DataPaths().policy))
            guard route.domain == .reminders else { throw AMCPError.denied("Reminders domain denied") }
            try route.validate(request.arguments)
            let value: JSON
            if request.checkOnly { value = .string(RemindersBackend.authorization()) }
            else { value = try await RemindersBackend().call(request.tool, arguments: request.arguments) }
            HelperProtocol.respond(BackendResponse(value: request.countOnly ? try HelperProtocol.count(value, tool: request.tool) : value))
        } catch { HelperProtocol.respond(BackendResponse(error: error)) }
    }
}
