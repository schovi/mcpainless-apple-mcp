import Foundation
import AMCPCore
import NotesReader
import MessagesReader

@main
struct ReaderHelper {
    static func main() {
        do {
            let request = try HelperProtocol.readRequest()
            let policy = try Policy.load(from: DataPaths().policy)
            let route = try Router.route(request.tool, policy: policy)
            // The only write route the reader serves is the read-only part of messages_send.
            guard [.notes, .messages].contains(route.domain), route.writes == (request.send != nil) else { throw AMCPError.denied("Reader domain denied") }
            try route.validate(request.arguments)
            let paths = DataPaths()
            let value: JSON
            if let send = request.send {
                value = try MessagesReader(source: paths.messages).sendSupport(send, arguments: request.arguments)
            } else if request.checkOnly {
                if route.domain == .notes { try NotesReader(source: paths.notes).check() }
                else { try MessagesReader(source: paths.messages).check() }
                value = .string("ok")
            } else if route.domain == .notes { value = try NotesReader(source: paths.notes).call(request.tool, arguments: request.arguments) }
            else { value = try MessagesReader(source: paths.messages).call(request.tool, arguments: request.arguments, contactKeys: request.contactKeys.map(Set.init)) }
            HelperProtocol.respond(BackendResponse(value: request.countOnly ? try HelperProtocol.count(value, tool: request.tool) : value))
        } catch { HelperProtocol.respond(BackendResponse(error: error)) }
    }
}
