import Foundation
import AMCPCore
import CalendarBackend

@main
struct CalendarHelper {
    static func main() {
        do {
            let request = try HelperProtocol.readRequest()
            let route = try Router.route(request.tool, policy: Policy.load(from: DataPaths().policy))
            guard route.domain == .calendar else { throw AMCPError.denied("Calendar domain denied") }
            try route.validate(request.arguments)
            let value: JSON
            if request.checkOnly { value = .string(CalendarBackend.authorization()) }
            else { value = try CalendarBackend().call(request.tool, arguments: request.arguments) }
            HelperProtocol.respond(BackendResponse(value: request.countOnly ? try HelperProtocol.count(value, tool: request.tool) : value))
        } catch { HelperProtocol.respond(BackendResponse(error: error)) }
    }
}
