#if !BANANA_PUBLIC
import Foundation

enum MailRecipientField: Hashable, Sendable {
    case to, cc, bcc

    static let all: [MailRecipientField] = [.to, .cc, .bcc]

    var label: String {
        switch self {
        case .to: "To"
        case .cc: "Cc"
        case .bcc: "Bcc"
        }
    }

    var field: MailComposerModel.Field {
        switch self {
        case .to: .to
        case .cc: .cc
        case .bcc: .bcc
        }
    }
}

extension MailComposerModel {

    func people(in field: MailRecipientField) -> [MailPerson] {
        switch field {
        case .to: to
        case .cc: cc
        case .bcc: bcc
        }
    }

    func text(of field: MailRecipientField) -> String {
        switch field {
        case .to: toText
        case .cc: ccText
        case .bcc: bccText
        }
    }

    func setText(_ text: String, of field: MailRecipientField) {
        switch field {
        case .to: toText = text
        case .cc: ccText = text
        case .bcc: bccText = text
        }
    }

    func field(of person: MailPerson) -> MailRecipientField? {
        let key = person.address.lowercased()
        return MailRecipientField.all.first { field in
            people(in: field).contains { $0.address.lowercased() == key }
        }
    }

    func shows(_ field: MailRecipientField) -> Bool {
        field == .to || revealed.contains(field) || !people(in: field).isEmpty
            || !text(of: field).isEmpty
    }

    var hiddenRows: [MailRecipientField] {
        [MailRecipientField.cc, .bcc].filter { !shows($0) }
    }
}

#endif
