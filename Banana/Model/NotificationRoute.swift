import Foundation
import UserNotifications

enum NotificationRoute: Equatable, Sendable {
    case eventAlert
    case dose
    case booking
    case mealPhoto
    case mail
    case mailSummary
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
    static let mailSummaryCategory = "MAIL_SUMMARY"
    static let acceptInvite = "EVENT_ACCEPT"
    static let declineInvite = "EVENT_DECLINE"

    #if BANANA_MODULE_FOOD && os(iOS)
    enum MealAction {
        static let answer = "MEAL_PHOTO_ANSWER"
        static let photoOnly = "MEAL_PHOTO_PHOTO_ONLY"
        static let notAMeal = "MEAL_PHOTO_NOT_A_MEAL"
    }
    #endif

    static func categories(food: Bool = true, mail: Bool = true) -> Set<UNNotificationCategory> {
        var result: Set<UNNotificationCategory> = [
            UNNotificationCategory(identifier: eventAlertCategory, actions: [], intentIdentifiers: [], options: [.customDismissAction]),
            UNNotificationCategory(identifier: eventInviteCategory, actions: [
                UNNotificationAction(identifier: acceptInvite, title: "Accept", options: []),
                UNNotificationAction(identifier: declineInvite, title: "Decline", options: [.destructive])
            ], intentIdentifiers: [], options: [.customDismissAction])
        ]
        #if BANANA_MODULE_FOOD
        if food {
            result.insert(UNNotificationCategory(identifier: doseCategory, actions: [
                UNNotificationAction(identifier: doseTakenAction, title: "Taken", options: [])
            ], intentIdentifiers: [], options: []))
            #if os(iOS)
            result.insert(UNNotificationCategory(identifier: mealPhotoCategory, actions: [
                UNTextInputNotificationAction(identifier: MealAction.answer, title: "What was it?", options: [],
                                              textInputButtonTitle: "Add", textInputPlaceholder: "Chicken caesar and a beer"),
                UNNotificationAction(identifier: MealAction.photoOnly, title: "Use photo only", options: []),
                UNNotificationAction(identifier: MealAction.notAMeal, title: "Not a meal", options: [.destructive])
            ], intentIdentifiers: [], options: []))
            #endif
        }
        #endif
        #if !BANANA_PUBLIC
        if mail {
            result.insert(UNNotificationCategory(identifier: mailCategory, actions: [
                UNNotificationAction(identifier: mailDoneAction, title: "Archive", options: []),
                UNNotificationAction(identifier: mailReadAction, title: "Mark as Read", options: [])
            ], intentIdentifiers: [], options: [.customDismissAction]))
            result.insert(UNNotificationCategory(identifier: mailSummaryCategory, actions: [], intentIdentifiers: [], options: []))
        }
        #endif
        return result
    }

    static let tap = UNNotificationDefaultActionIdentifier

    static func of(identifier: String, category: String, userInfo: [AnyHashable: Any]) -> NotificationRoute {
        if category == eventAlertCategory || category == eventInviteCategory || identifier.hasPrefix(eventLocalPrefix) {
            return .eventAlert
        }
        #if BANANA_MODULE_FOOD
        if SupplementSchedule.isReminder(notificationID: identifier) { return .dose }
        #endif
        if BananaService.isBookingPush(userInfo) { return .booking }
        if category == mailSummaryCategory { return .mailSummary }
        if category == mailCategory || BananaService.isMailAlertPush(userInfo) { return .mail }
        if category == mealPhotoCategory { return .mealPhoto }
        return .other
    }

    var showsInFront: Bool { [.eventAlert, .dose, .booking, .mail, .mailSummary].contains(self) }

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
        case .mailSummary: identifier == Self.tap ? .openMail : .nothing
        case .mail:
            identifier == Self.mailDoneAction ? .markMailDone
                : identifier == Self.mailReadAction ? .markMailRead
                : identifier == Self.tap ? .openMail
                : .dismissMail
        case .other: .nothing
        }
    }
}
