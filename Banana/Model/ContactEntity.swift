#if BANANA_UNRELEASED && (os(macOS) || (os(iOS) && BANANA_FEATURE_WHATSAPP))
import Contacts
import CryptoKit
import Foundation

enum EntityEndpoint: Hashable, Sendable {
    case email(String), phone(String), whatsApp(String)

    var value: String {
        switch self { case let .email(v), let .phone(v), let .whatsApp(v): v }
    }

    static func normalizedPhone(_ value: String) -> String? {
        let digits = value.filter { ("0"..."9").contains(String($0)) }
        guard value.hasPrefix("+"), (1...15).contains(digits.count),
              digits.first != "0", value.dropFirst().allSatisfy({ "0123456789 ()-.".contains($0) }) else { return nil }
        return "+" + digits
    }

    var key: String {
        switch self {
        case let .email(v): "email:" + v.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        case let .phone(v): "phone:" + (Self.normalizedPhone(v) ?? v)
        case let .whatsApp(v): "whatsapp:" + v
        }
    }
}

struct EntityReference: Hashable, Sendable, Identifiable {
    var id: Self { self }
    let endpoint: EntityEndpoint
    let name: String
    let context: String
    var phone: String? = nil
    var allowsMatching = true

    var lookup: EntityEndpoint { phone.map(EntityEndpoint.phone) ?? endpoint }

    static func whatsAppParticipant(_ jid: String, name: String) -> Self? {
        let parts = jid.components(separatedBy: "@")
        guard parts.count == 2, ["s.whatsapp.net", "lid"].contains(parts[1]),
              !parts[0].isEmpty, parts[0].utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return Self(endpoint: .whatsApp(jid), name: name, context: "WhatsApp",
                    phone: parts[1] == "s.whatsapp.net" ? "+" + parts[0] : nil)
    }

    static func whatsAppChat(_ jid: String, name: String) -> Self? {
        if jid.hasSuffix("@g.us") { return Self(endpoint: .whatsApp(jid),name: name,context: "WhatsApp group",allowsMatching: false) }
        return whatsAppParticipant(jid,name: name)
    }

    static func guest(email: String, name: String?, organizer: Bool, response: String?) -> Self {
        let role = organizer ? "Organizer" : "Guest"
        let statuses = ["accepted":"Accepted", "declined":"Declined", "tentative":"Tentative", "needsAction":"Awaiting response"]
        return Self(endpoint: .email(email), name: name ?? email,
                    context: response.flatMap { statuses[$0] }.map { role + " · " + $0 } ?? role)
    }
}

struct ContactEntity: Identifiable, Equatable, Sendable {
    enum Kind { case person, organization, group }
    struct Method: Equatable, Hashable, Sendable {
        let endpoint: EntityEndpoint
        let label: String
    }
    let id: String
    let kind: Kind
    let name: String
    let organization: String
    let methods: [Method]
    let thumbnail: Data?

    func matches(_ endpoint: EntityEndpoint) -> Bool {
        methods.contains { $0.endpoint.key == endpoint.key }
    }

    static func unique(_ candidates: [Self], matching endpoint: EntityEndpoint) -> Self? {
        let matches = candidates.filter { $0.matches(endpoint) }
        guard let first = matches.first, matches.allSatisfy({ $0.id == first.id }) else { return nil }
        return first
    }
}

struct EntityProfile: Identifiable {
    let reference: EntityReference
    let contact: ContactEntity?

    var id: String { contact.map { "contacts:" + $0.id } ?? reference.endpoint.key }
    var kind: ContactEntity.Kind {
        if case let .whatsApp(jid) = reference.endpoint, jid.hasSuffix("@g.us") { return .group }
        return contact?.kind ?? .person
    }
    var name: String {
        if let contact, !contact.name.isEmpty { return contact.name }
        return reference.name.isEmpty ? reference.endpoint.value : reference.name
    }

    var portraitJID: String? {
        if case let .whatsApp(jid) = reference.endpoint { return jid }
        guard reference.allowsMatching, kind == .person else { return nil }
        let numbers = Set(methods.compactMap { method -> String? in
            guard case let .phone(value) = method.endpoint else { return nil }
            return EntityEndpoint.normalizedPhone(value)
        })
        guard numbers.count == 1, let number = numbers.first else { return nil }
        return String(number.dropFirst()) + "@s.whatsapp.net"
    }

    var methods: [ContactEntity.Method] {
        var fields = [ContactEntity.Method]()
        switch reference.endpoint {
        case .email: fields.append(.init(endpoint: reference.endpoint, label: "Email"))
        case .phone: fields.append(.init(endpoint: reference.endpoint, label: "Phone"))
        case .whatsApp:
            if let phone = reference.phone { fields.append(.init(endpoint: .phone(phone), label: "WhatsApp")) }
        }
        var seen = Set(fields.map { $0.endpoint.key })
        for field in contact?.methods ?? [] where seen.insert(field.endpoint.key).inserted { fields.append(field) }
        return fields
    }
}

enum EntityContacts {
    static let keys: [CNKeyDescriptor] = [
        CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
        CNContactIdentifierKey as CNKeyDescriptor, CNContactTypeKey as CNKeyDescriptor,
        CNContactOrganizationNameKey as CNKeyDescriptor, CNContactEmailAddressesKey as CNKeyDescriptor,
        CNContactPhoneNumbersKey as CNKeyDescriptor, CNContactThumbnailImageDataKey as CNKeyDescriptor
    ]

    static func model(_ contact: CNContact) -> ContactEntity {
        let company = contact.organizationName
        let isCompany = contact.contactType == .organization
        let name = CNContactFormatter.string(from: contact, style: .fullName) ?? ""
        let emails = contact.emailAddresses.map { ContactEntity.Method(endpoint: .email($0.value as String),
            label: $0.label.map(CNLabeledValue<NSString>.localizedString(forLabel:)) ?? "Email") }
        let phones = contact.phoneNumbers.map { ContactEntity.Method(endpoint: .phone($0.value.stringValue),
            label: $0.label.map(CNLabeledValue<CNPhoneNumber>.localizedString(forLabel:)) ?? "Phone") }
        return ContactEntity(id: contact.identifier, kind: isCompany ? .organization : .person,
                             name: isCompany && !company.isEmpty ? company : name, organization: company,
                             methods: emails + phones, thumbnail: contact.thumbnailImageData)
    }

    static func preference(_ endpoint: EntityEndpoint) -> String {
        "entity.contact." + SHA256.hash(data: Data(endpoint.key.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func resolve(_ reference: EntityReference, override: String?) async -> ContactEntity? {
        let permission = CNContactStore.authorizationStatus(for: .contacts)
        #if os(iOS)
        let canRead = permission == .authorized || permission == .limited
        #else
        let canRead = permission == .authorized
        #endif
        guard reference.allowsMatching, override != "", canRead else { return nil }
        return await Task.detached(priority: .userInitiated) {
            let store = CNContactStore()
            if let override {
                return (try? store.unifiedContact(withIdentifier: override, keysToFetch: keys)).map(model)
            }
            let predicate: NSPredicate
            switch reference.lookup {
            case let .email(value):
                guard !value.isEmpty else { return nil }
                predicate = CNContact.predicateForContacts(matchingEmailAddress: value)
            case let .phone(value):
                guard let value = EntityEndpoint.normalizedPhone(value) else { return nil }
                predicate = CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: value))
            case .whatsApp: return nil
            }
            let contacts = (try? store.unifiedContacts(matching: predicate, keysToFetch: keys)) ?? []
            return ContactEntity.unique(contacts.map(model), matching: reference.lookup)
        }.value
    }
}
#endif
