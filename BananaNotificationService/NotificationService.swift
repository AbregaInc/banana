import Foundation
import os
import UserNotifications

final class NotificationService: UNNotificationServiceExtension {
    private struct DeliveryState {
        var handler: ((UNNotificationContent) -> Void)?
        var content: UNMutableNotificationContent?
        var task: Task<Void, Never>?
    }

    private let state = OSAllocatedUnfairLock(initialState: DeliveryState())

    override func didReceive(_ request: UNNotificationRequest,
                             withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        let bestAttempt = (request.content.mutableCopy() as? UNMutableNotificationContent) ?? UNMutableNotificationContent()
        guard let target = MailNotificationBridge.parseMailAlert(userInfo: request.content.userInfo),
              target.messageID != nil,
              let credentials = MailNotificationBridge.KeychainAuthStore.fromBundle()?.load(),
              let dropBox = MailNotificationBridge.PrefetchDropBox.fromBundle() else {
            contentHandler(bestAttempt)
            return
        }

        state.withLock {
            $0.handler = contentHandler
            $0.content = bestAttempt
        }

        let worker = Task { [weak self] in
            _ = await MailNotificationBridge.MailPrefetchClient.prefetch(
                target: target,
                credentials: credentials,
                dropBox: dropBox
            )
            self?.deliver()
        }

        state.withLock {
            if $0.handler != nil {
                $0.task = worker
            } else {
                worker.cancel()
            }
        }
    }

    override func serviceExtensionTimeWillExpire() {
        deliver()
    }

    private func deliver() {
        let pending = state.withLock { current -> (((UNNotificationContent) -> Void)?, UNMutableNotificationContent?, Task<Void, Never>?) in
            let result = (current.handler, current.content, current.task)
            current.handler = nil
            current.content = nil
            current.task = nil
            return result
        }
        pending.2?.cancel()
        if let handler = pending.0, let content = pending.1 {
            handler(content)
        }
    }
}
