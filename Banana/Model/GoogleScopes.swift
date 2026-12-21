import Foundation

enum GoogleScopes {
    static let calendarEvents = "https://www.googleapis.com/auth/calendar.events"
    static let calendarList = "https://www.googleapis.com/auth/calendar.calendarlist.readonly"

    #if BANANA_PUBLIC
    static let all: [String] = [calendarEvents, calendarList].sorted()
    #else
    static let all: [String] = ([calendarEvents, calendarList, MailScopes.gmailModify] + MailScopes.senderPhotos).sorted()
    #endif
}

extension GoogleScopes {
    enum Permission: String, CaseIterable, Identifiable, Sendable {
        case calendar, gmail, contacts
        var id: String { rawValue }

        var title: String {
            switch self {
            case .calendar: "Calendar"
            case .gmail: "Gmail"
            case .contacts: "Contacts"
            }
        }

        var reason: String {
            switch self {
            case .calendar: "Shows and plans your day"
            case .gmail: "Reads, sorts and sends your mail"
            case .contacts: "Shows the photos you gave people"
            }
        }

        var symbol: String {
            switch self {
            case .calendar: "calendar"
            case .gmail: "envelope"
            case .contacts: "person.crop.circle"
            }
        }

        var scopes: [String] {
            switch self {
            case .calendar: [GoogleScopes.calendarEvents, GoogleScopes.calendarList]
            #if BANANA_PUBLIC
            case .gmail, .contacts: []
            #else
            case .gmail: [MailScopes.gmailModify]
            case .contacts: MailScopes.senderPhotos
            #endif
            }
        }
    }

    static var permissions: [Permission] { Permission.allCases.filter { !$0.scopes.isEmpty } }

    static var serviceNames: [String] {
        permissions.map { $0 == .gmail ? "Email" : $0.title }
    }

    enum SignInRequest {
        case standard
        case calendarAndEmail
        case calendarOnly

        var scopes: [String] {
            switch self {
            case .standard, .calendarAndEmail: GoogleScopes.all
            case .calendarOnly: Permission.calendar.scopes.sorted()
            }
        }
    }

    static var connectTitle: String { permissions == [.calendar] ? "Connect Google Calendar" : "Connect Google" }

    static func missing(granted: Set<String>) -> [Permission] {
        permissions.filter { !Set($0.scopes).isSubset(of: granted) }
    }
}

extension GoogleScopes {
    static func revokeFoundGrantGone(_ error: Error) -> Bool {
        let ns = error as NSError
        return ns.domain == "com.google.HTTPStatus" && ns.code == 400
    }
}
