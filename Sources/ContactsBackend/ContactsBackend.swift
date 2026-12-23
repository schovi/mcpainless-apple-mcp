import Foundation
@preconcurrency import Contacts
import AMCPCore

public enum ContactsBackend {
    public static func authorization(file: URL?) -> String {
        if file != nil { return "ok" }
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .authorized: return "ok"
        case .denied: return "denied"
        case .restricted: return "restricted"
        case .notDetermined: return "missing permission"
        @unknown default: return "full access required"
        }
    }

    /// Reads every contact. `file` replaces Contacts.framework with synthetic JSON records.
    public static func records(file: URL?) throws -> [ContactRecord] {
        if let file { return try ContactIndex(json: JSONDecoder().decode(JSON.self, from: Data(contentsOf: file))).records }
        guard CNContactStore.authorizationStatus(for: .contacts) == .authorized else {
            throw AMCPError.denied("AMCP has no access to Contacts. Open AMCP.app and click Request Access in the Contacts card.")
        }
        let keys: [CNKeyDescriptor] = [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactOrganizationNameKey as CNKeyDescriptor,
            CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor,
        ]
        var records: [ContactRecord] = []
        try CNContactStore().enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { contact, _ in
            let name = CNContactFormatter.string(from: contact, style: .fullName) ?? contact.organizationName
            records.append(ContactRecord(
                id: contact.identifier, name: name,
                phones: contact.phoneNumbers.map(\.value.stringValue),
                emails: contact.emailAddresses.map { $0.value as String }
            ))
        }
        return records
    }
}
