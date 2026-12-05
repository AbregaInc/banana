import Foundation
import UserNotifications

enum NotificationRoute: Equatable, Sendable {
    case eventAlert
    case dose
    case booking
    case mealPhoto
    case mail
    case other

    static let eventAlertCategory = "EVENT_ALERT"
    static let eventInviteCategory = "EVENT_INVITE"
    static let eventLocalPrefix = "banana.event."
    static let doseCategory = "TAKEN_DOSE"
    static let doseTakenAction = "TAKEN_DOSE_TAKEN"
    static let mealPhotoCategory = "MEAL_PHOTO"
    static let mailCategory = "MAIL_INCOMING"
    static let mailDoneAction = "MAIL_DONE"
    static let mailReadAction = "MAIL_MARK_READ"
    static let tap = UNNotificationDefaultActionIdentifier

    static func of(identifier: String, category: String, userInfo: [AnyHashable: Any]) -> NotificationRoute {
        if category == eventAlertCategory || category == eventInviteCategory || identifier.hasPrefix(eventLocalPrefix) {
            return .eventAlert
        }
        #if BANANA_MODULE_FOOD
        if SupplementSchedule.isReminder(notificationID: identifier) { return .dose }
        #endif
        if BananaService.isBookingPush(userInfo) { return .booking }
        if category == mailCategory || BananaService.isMailAlertPush(userInfo) { return .mail }
        if category == mealPhotoCategory { return .mealPhoto }
        return .other
    }

    var showsInFront: Bool { [.eventAlert, .dose, .booking, .mail].contains(self) }

    enum Action: Equatable, Sendable {
        case eventAlert
        case markDoseTaken
        case openTakenList
        case openBooking
        case mealPhoto
        case openMail
        case markMailDone
        case markMailRead
        case dismissMail
        case nothing
    }

    func action(_ identifier: String) -> Action {
        switch self {
        case .eventAlert: .eventAlert
        case .dose: identifier == Self.doseTakenAction ? .markDoseTaken : identifier == Self.tap ? .openTakenList : .nothing
        case .booking: identifier == Self.tap ? .openBooking : .nothing
        case .mealPhoto: .mealPhoto
        case .mail:
            identifier == Self.mailDoneAction ? .markMailDone
                : identifier == Self.mailReadAction ? .markMailRead
                : identifier == Self.tap ? .openMail
                : .dismissMail
        case .other: .nothing
        }
    }
}
