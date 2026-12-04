#if BANANA_MODULE_FOOD
import Foundation
#if canImport(UserNotifications)
import UserNotifications

enum DoseReminders {
    static let category = NotificationRoute.doseCategory
    static let takenAction = NotificationRoute.doseTakenAction

    static func register() {
        let center = UNUserNotificationCenter.current()
        center.getNotificationCategories { existing in
            var categories = existing.filter { $0.identifier != category }
            categories.insert(UNNotificationCategory(
                identifier: category,
                actions: [UNNotificationAction(identifier: takenAction, title: "Taken", options: [])],
                intentIdentifiers: [], options: []))
            center.setNotificationCategories(categories)
        }
        #if os(macOS)
        center.delegate = MacNotificationDelegate.shared
        #endif
    }

    static func isDose(_ response: UNNotificationResponse) -> Bool {
        SupplementSchedule.isReminder(notificationID: response.notification.request.identifier)
    }

    @MainActor
    static func handle(_ response: UNNotificationResponse) async {
        let id = response.notification.request.identifier
        if response.actionIdentifier == takenAction {
            guard let supplement = DoseReminderPlan.supplementID(notificationID: id,
                                                                 prefix: SupplementSchedule.notificationPrefix) else { return }
            await WellnessStore.shared.whenLoaded()
            WellnessStore.shared.logSupplement(supplement, status: .taken, at: response.notification.date)
        } else if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            ShellNavigation.shared.state.tab = .nutrition
            ShellNavigation.shared.state.nutritionSection = "Taken"
            #if os(macOS)
            MacNavigator.shared.openBody(.taken)
            #endif
        }
    }
}

#endif
#endif
