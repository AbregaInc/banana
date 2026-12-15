#if !BANANA_PUBLIC
import Foundation
import UserNotifications
#if os(macOS)
import AppKit
#endif

@MainActor
enum MailPushes {
    static func target(of notification: UNNotification) -> BananaService.MailPushTarget? {
        BananaService.mailAlertTarget(notification.request.content.userInfo)
    }

    static func shouldPresentInFront(_ notification: UNNotification) -> Bool {
        guard AppSettings.currentMailNotificationsEnabled,
              ModuleStore.shared.includes(.email),
              let target = target(of: notification) else { return false }
        if let thread = target.thread,
           let open = MailApplication.shared.session?.navigation.open,
           open.account.lowercased() == target.account.lowercased(),
           open.thread == thread {
            return false
        }
        return true
    }

    static func handle(_ action: NotificationRoute.Action, for notification: UNNotification) async {
        guard let target = target(of: notification) else { return }
        switch action {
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
        let destination: MailTarget
        if let message = target.message {
            destination = .message(MailMessageID(account: target.account, message: message))
        } else if let thread = target.thread {
            destination = .conversations([MailConversationID(account: target.account, thread: thread)])
        } else { return }
        guard let source = await MailApplication.shared.readySession()?.source.liveMailSource else { return }
        var applied = await source.applyFromNotification(change, to: destination)
        if !applied, await MailPushWake.catchUp(budget: .seconds(12), target: target) {
            applied = await source.applyFromNotification(change, to: destination)
        }
        guard applied else { return }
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
                guard let alert = BananaService.mailAlertTarget(note.request.content.userInfo),
                      target.clears(alert) else { return nil }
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
