import Foundation
import AMCPCore
import ContactsBackend

@main
struct ContactsHelper {
    static func main() {
        do {
            let request = try HelperProtocol.readRequest()
            let paths = DataPaths()
            let route = try Router.route(request.tool, policy: Policy.load(from: paths.policy))
            guard route.domain == .contacts else { throw AMCPError.denied("Contacts domain denied") }
            let value: JSON
            if request.checkOnly { value = .string(ContactsBackend.authorization(file: paths.contacts)) }
            else if request.exportContacts { value = ContactIndex(try ContactsBackend.records(file: paths.contacts)).json }
            else {
                try route.validate(request.arguments)
                let index = ContactIndex(try ContactsBackend.records(file: paths.contacts))
                value = .array(index.search(try request.arguments.requiredString("query"), limit: try request.arguments.limit()).map(\.json))
            }
            HelperProtocol.respond(BackendResponse(value: value))
        } catch { HelperProtocol.respond(BackendResponse(error: error)) }
    }
}
