import Foundation
#if canImport(UserNotifications)
import UserNotifications
#endif

enum NotificationWrites {
    private static let line = DispatchQueue(label: "banana.notification-writes", qos: .utility)

    static func perform(_ work: @escaping () -> Void) {
        line.async(execute: work)
    }

    #if canImport(UserNotifications)
    static func removePending(_ identifiers: [String]) {
        guard !identifiers.isEmpty else { return }
        perform { UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers) }
    }

    static func removeDelivered(_ identifiers: [String]) {
        guard !identifiers.isEmpty else { return }
        perform { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers) }
    }

    static func add(_ request: UNNotificationRequest) {
        perform { UNUserNotificationCenter.current().add(request) }
    }
    #endif
}
