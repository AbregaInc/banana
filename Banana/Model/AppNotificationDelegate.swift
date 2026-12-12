import Foundation
import UserNotifications

final class AppNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = AppNotificationDelegate()

    @MainActor static func register() {
        let center = UNUserNotificationCenter.current()
        center.delegate = shared
        center.setNotificationCategories(NotificationRoute.categories())
    }

    static func route(_ notification: UNNotification) -> NotificationRoute {
        let request = notification.request
        return NotificationRoute.of(identifier: request.identifier, category: request.content.categoryIdentifier,
                                    userInfo: request.content.userInfo)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let route = Self.route(notification)
        #if !BANANA_PUBLIC
        if route == .mail || route == .mailSummary {
            Task { @MainActor in
                completionHandler(MailPushes.shouldPresentInFront(notification) ? [.banner, .list, .sound] : [])
            }
            return
        }
        #endif
        completionHandler(route.showsInFront ? [.banner, .list, .sound] : [])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let action = Self.route(response.notification).action(response.actionIdentifier)
        Task { @MainActor in
            switch action {
            case .eventAlert: await EventAlerts.handle(response)
            case .markDoseTaken, .openTakenList:
                #if BANANA_MODULE_FOOD
                await DoseReminders.handle(response)
                #else
                break
                #endif
            case .openBooking: BookingPushes.opened(response.notification)
            case .openMail, .markMailDone, .markMailRead, .dismissMail:
                #if !BANANA_PUBLIC
                await MailPushes.handle(action, for: response.notification)
                #else
                break
                #endif
            case .mealPhoto:
                #if os(iOS) && BANANA_MODULE_FOOD
                MealPhotoNotifications.handle(response)
                #else
                break
                #endif
            case .nothing: break
            }
            completionHandler()
        }
    }
}
