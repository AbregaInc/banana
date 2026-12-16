import Foundation
import UserNotifications

@MainActor
enum EventAlerts {
    static let alertCategory = NotificationRoute.eventAlertCategory
    static let inviteCategory = NotificationRoute.eventInviteCategory
    static let acceptAction = NotificationRoute.acceptInvite
    static let declineAction = NotificationRoute.declineInvite
    static let localPrefix = NotificationRoute.eventLocalPrefix

    static func sharedID(infoID: String, lead: String) -> String? {
        let id = BananaService.alertID(planItemID: "\(infoID)#\(lead)")
        return id.contains("|") ? id : nil
    }

    static func route(of id: String) -> (calendarID: String, eventID: String)? { BananaService.alertRoute(of: id) }

    static func isAlert(_ notification: UNNotification) -> Bool {
        let content = notification.request.content
        return content.categoryIdentifier == alertCategory || content.categoryIdentifier == inviteCategory
            || notification.request.identifier.hasPrefix(localPrefix)
    }

    static func id(of notification: UNNotification) -> String? {
        if let id = (notification.request.content.userInfo["b"] as? [AnyHashable: Any])?["id"] as? String { return id }
        let identifier = notification.request.identifier
        return identifier.hasPrefix(localPrefix) ? String(identifier.dropFirst(localPrefix.count)) : nil
    }

    static func handle(_ response: UNNotificationResponse) async {
        guard let id = id(of: response.notification) else { return }
        let userInfo = response.notification.request.content.userInfo["b"] as? [AnyHashable: Any]
        switch response.actionIdentifier {
        case acceptAction, declineAction:
            let reply: GoogleCalendarRSVP = response.actionIdentifier == acceptAction ? .accepted : .declined
            if let route = route(of: id) {
                let eventID = GoogleCalendarIDs.eventInfoID(calendarID: route.calendarID, eventID: route.eventID)
                do {
                    try CalendarChanges.shared.reply(reply, eventID: eventID,
                                                     title: response.notification.request.content.title, account: nil)
                    PlaybackDiagnostics.shared.log("🔔 alert", "kept reply \(reply.rawValue) from the notification")
                    await CalendarChanges.shared.sendDue()
                } catch {
                    PlaybackDiagnostics.shared.log("🔔 alert", "reply not kept: \(error.localizedDescription)")
                }
            }
        case UNNotificationDefaultActionIdentifier:
            PlaybackDiagnostics.shared.log("🔔 alert", "opened (\(userInfo == nil ? "this device's" : "the service's"))")
        default:
            PlaybackDiagnostics.shared.log("🔔 alert", "dismissed (\(userInfo == nil ? "this device's" : "the service's"))")
        }
        cleared(id, tellService: true)
    }

    static func cleared(_ id: String, tellService: Bool) {
        let center = UNUserNotificationCenter.current()
        NotificationWrites.removePending([localPrefix + id])
        center.getDeliveredNotifications { delivered in
            let gone = delivered.filter { note in
                note.request.identifier == localPrefix + id
                    || ((note.request.content.userInfo["b"] as? [AnyHashable: Any])?["id"] as? String) == id
            }.map(\.request.identifier)
            if !gone.isEmpty { NotificationWrites.removeDelivered(gone) }
        }
        if tellService { Task { await BananaAccount.shared.clearAlert(id) } }
        else { PlaybackDiagnostics.shared.log("🔔 alert", "cleared from another device") }
    }

    static func deliveredIDs() async -> Set<String> {
        let delivered = await UNUserNotificationCenter.current().deliveredNotifications()
        return Set(delivered.compactMap { id(of: $0) })
    }

    static func heldIDs() async -> [String] {
        let pending = await UNUserNotificationCenter.current().pendingNotificationRequests()
        return pending.map(\.identifier).filter { $0.hasPrefix(localPrefix) }.map { String($0.dropFirst(localPrefix.count)) }
    }
}
