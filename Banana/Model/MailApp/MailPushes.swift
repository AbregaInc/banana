#if !BANANA_PUBLIC
import Foundation
import UserNotifications
#if os(macOS)
import AppKit
#endif

/// Incoming email push alerts (`Service/src/mail-alerts.js`) and cross-device clearing.
@MainActor
enum MailPushes {
    static let category = NotificationRoute.mailCategory
    static let doneAction = NotificationRoute.mailDoneAction
    static let readAction = NotificationRoute.mailReadAction

    static func register() {
        let center = UNUserNotificationCenter.current()
        center.getNotificationCategories { existing in
            var categories = existing.filter { $0.identifier != category }
            categories.insert(UNNotificationCategory(
                identifier: category,
                actions: [
                    UNNotificationAction(identifier: doneAction, title: "Done", options: []),
                    UNNotificationAction(identifier: readAction, title: "Mark as Read", options: []),
                ],
                intentIdentifiers: [],
                options: [.customDismissAction]
            ))
            center.setNotificationCategories(categories)
        }
    }

    static func target(of notification: UNNotification) -> BananaService.MailPushTarget? {
        BananaService.mailAlertTarget(notification.request.content.userInfo)
    }

    static func shouldPresentInFront(_ notification: UNNotification) -> Bool {
        guard AppSettings.currentMailNotificationsEnabled,
              ModuleStore.shared.choice.includes(.email),
              let target = target(of: notification) else { return false }
        if let thread = target.thread,
           let open = MailApplication.shared.session?.navigation.open,
           open.account.lowercased() == target.account.lowercased(),
           open.thread == thread {
            return false
        }
        return true
    }

    static func handle(_ response: UNNotificationResponse) async {
        guard let target = target(of: response.notification) else { return }
        switch NotificationRoute.of(
            identifier: response.notification.request.identifier,
            category: response.notification.request.content.categoryIdentifier,
            userInfo: response.notification.request.content.userInfo
        ).action(response.actionIdentifier) {
        case .openMail:
            openInApp(target)
        case .markMailDone:
            await apply(.done, to: target)
        case .markMailRead:
            await apply(.read(true), to: target)
        case .dismissMail:
            cleared(target, tellService: true)
        default:
            break
        }
    }

    private static func openInApp(_ target: BananaService.MailPushTarget) {
        if let thread = target.thread {
            let id = MailConversationID(account: target.account, thread: thread)
            MailApplication.shared.pendingPushOpen = .init(conversation: id, messageID: target.message)
        }
        #if os(macOS)
        MacNavigator.shared.section = .mail
        NSApp.activate(ignoringOtherApps: true)
        #else
        ShellNavigation.shared.state.tab = .mail
        #endif
        Task {
            if let session = await MailApplication.shared.readySession() {
                if let pending = MailApplication.shared.pendingPushOpen {
                    MailApplication.shared.pendingPushOpen = nil
                    session.openFromPush(pending.conversation, hintMessageID: pending.messageID)
                } else if target.thread == nil {
                    _ = await MailPushWake.catchUp(target: target)
                }
            }
            cleared(target, tellService: true)
        }
    }

    private static func apply(_ change: MailChange, to target: BananaService.MailPushTarget) async {
        if let session = await MailApplication.shared.readySession() {
            if let message = target.message {
                _ = session.source.apply(change, to: .message(MailMessageID(account: target.account, message: message)))
            } else if let thread = target.thread {
                _ = session.source.apply(change, to: .conversations([MailConversationID(account: target.account, thread: thread)]))
            }
        }
        cleared(target, tellService: true)
    }

    static func cleared(conversation: MailConversationID, tellService: Bool) {
        let target = BananaService.MailPushTarget(account: conversation.account.lowercased(),
                                                  thread: conversation.thread,
                                                  message: nil)
        cleared(target, tellService: tellService)
    }

    static func cleared(_ target: BananaService.MailPushTarget, tellService: Bool) {
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { delivered in
            let gone = delivered.compactMap { note -> String? in
                guard note.request.content.categoryIdentifier == category
                        || BananaService.isMailAlertPush(note.request.content.userInfo),
                      let noteTarget = BananaService.mailAlertTarget(note.request.content.userInfo),
                      noteTarget.account == target.account else { return nil }
                if let msg = target.message {
                    return noteTarget.message == msg ? note.request.identifier : nil
                }
                if let thread = target.thread {
                    return noteTarget.thread == thread ? note.request.identifier : nil
                }
                return note.request.identifier
            }
            if !gone.isEmpty { NotificationWrites.removeDelivered(gone) }
        }
        if tellService {
            Task {
                await BananaAccount.shared.clearMailAlert(
                    account: target.account,
                    thread: target.thread,
                    message: target.message
                )
            }
        }
    }

    static func requestPermissionIfUndecided() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        guard settings.authorizationStatus == .notDetermined else { return }
        _ = await NotificationService.requestAuthorization()
    }
}
#endif
