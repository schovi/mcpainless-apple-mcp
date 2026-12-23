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
            HelperProtocol.respond(BackendResponse(value: request.checkOnly ? .string(CalendarBackend.authorization())
                : try CalendarBackend().call(request.tool, arguments: request.arguments)))
        } catch { HelperProtocol.respond(BackendResponse(error: error)) }
    }
}
