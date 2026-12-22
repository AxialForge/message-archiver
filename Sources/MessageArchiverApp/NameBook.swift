import ArchiveCore
import Contacts
import Foundation

/// Contact names by phone number or email. A copy, so any thread can use it.
struct NameBook: Equatable, Sendable {
    private struct Entry: Equatable { let name: String, card: String, isCompany: Bool }
    private var entries: [String: Entry] = [:]

    func name(for handle: String) -> String? { entries[Archive.senderKey(handle)]?.name }
    /// Identifies the contact card, so two people with one name are not mixed up.
    func card(for handle: String) -> String? { entries[Archive.senderKey(handle)]?.card }
    /// A card for a business, not a person.
    func isCompany(_ handle: String) -> Bool { entries[Archive.senderKey(handle)]?.isCompany ?? false }
    func label(for handle: String) -> String { name(for: handle) ?? Format.phone(handle) }

    func title(_ title: String?, addresses: [String], participants: [String]) -> String {
        if let title, !title.isEmpty { return title }
        var seen = Set<String>()
        return (participants.isEmpty ? addresses : participants).map(label(for:)).filter { seen.insert($0).inserted }.joined(separator: ", ")
    }

    private mutating func add(_ handle: String, _ name: String, _ card: String, isCompany: Bool) {
        entries[Archive.senderKey(handle)] = Entry(name: name, card: card, isCompany: isCompany)
    }

    /// Asks for permission the first time. Without it, numbers are shown instead.
    static func load() async -> NameBook {
        let store = CNContactStore()
        guard (try? await store.requestAccess(for: .contacts)) == true else { return NameBook() }
        return await Task.detached {
            var book = NameBook()
            let keys: [CNKeyDescriptor] = [CNContactFormatter.descriptorForRequiredKeys(for: .fullName), CNContactOrganizationNameKey as NSString, CNContactTypeKey as NSString,
                                           CNContactPhoneNumbersKey as NSString, CNContactEmailAddressesKey as NSString]
            try? store.enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { c, _ in
                let name = CNContactFormatter.string(from: c, style: .fullName) ?? c.organizationName
                guard !name.isEmpty else { return }
                for p in c.phoneNumbers { book.add(p.value.stringValue, name, c.identifier, isCompany: c.contactType == .organization) }
                for e in c.emailAddresses { book.add(e.value as String, name, c.identifier, isCompany: c.contactType == .organization) }
            }
            return book
        }.value
    }

    /// Made-up contacts for made-up data: {"handle": "Name"}.
    static func demo(home: String) -> NameBook {
        var book = NameBook()
        let data = try? Data(contentsOf: URL(fileURLWithPath: home).appendingPathComponent("contacts.json"))
        let people: [String: String] = data.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        for (handle, name) in people { book.add(handle, name, name, isCompany: name.hasSuffix("Inc.")) }
        return book
    }
}
