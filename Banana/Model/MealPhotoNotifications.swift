#if BANANA_MODULE_FOOD
import Foundation
#if os(iOS)
import Combine
import UIKit
import UniformTypeIdentifiers
import UserNotifications

@MainActor
enum MealPhotoNotifications {
    nonisolated static let category = NotificationRoute.mealPhotoCategory

    typealias Action = NotificationRoute.MealAction

    nonisolated static let itemKey = "mealInboxItemID"

    static var onAnswered: (() -> Void)?

    private static var inboxWatch: AnyCancellable?
    private static var moduleWatch: AnyCancellable?
    private static var seenWatch: NSObjectProtocol?

    static func register() {
        guard DeviceRole.current.isHub else { return }
        Task { @MainActor in watchBacklog() }
        seenWatch = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                markAsked(MealInboxStore.shared.items.filter { $0.state == .awaitingNote }.map(\.id))
            }
        }
    }

    private static let askedKey = "mealPhotos.asked"

    private static var asked: [String: Date] {
        get { (UserDefaults.standard.dictionary(forKey: askedKey) as? [String: Date]) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: askedKey) }
    }

    private static func markAsked(_ ids: [UUID], now: Date = Date()) {
        guard !ids.isEmpty else { return }
        var record = asked.filter { now.timeIntervalSince($0.value) < MealPhotoNotificationPolicy.rememberAsked }
        for id in ids { record[id.uuidString] = now }
        asked = record
    }

    static func askAboutNew(now: Date = Date()) async {
        guard DeviceRole.current.isHub else { return }
        let waiting = MealInboxStore.shared.items
        if UIApplication.shared.applicationState == .active {
            markAsked(waiting.filter { $0.state == .awaitingNote }.map(\.id), now: now)
            return
        }
        let already = Set(asked.keys.compactMap(UUID.init(uuidString:)))
        let asking = MealPhotoNotificationPolicy.toAsk(waiting, asked: already, now: now)
        guard !asking.isEmpty else { return }
        await post(asking, now: now)
        markAsked(asking.map(\.id), now: now)
    }

    static func post(_ items: [MealInboxItem], now: Date = Date()) async {
        let asking = MealPhotoNotificationPolicy.worthAsking(items, now: now)
        guard !asking.isEmpty, MealPhotoScanPrefs.current.ask, ModuleStore.shared.includes(.food) else { return }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard [.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus) else { return }
        for item in asking {
            let content = UNMutableNotificationContent()
            content.title = MealPhotoNotificationText.title(eatenAt: item.eatenAt, now: now)
            content.body = MealPhotoNotificationText.body(photoCount: item.photos.count)
            content.categoryIdentifier = category
            content.threadIdentifier = category
            content.userInfo = [itemKey: item.id.uuidString]
            if let attachment = thumbnail(for: item) { content.attachments = [attachment] }
            do {
                try await center.add(UNNotificationRequest(identifier: item.id.uuidString, content: content, trigger: nil))
            } catch {
                Log.sync.error("meal photos: notification failed — \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private static func thumbnail(for item: MealInboxItem) -> UNNotificationAttachment? {
        guard let photo = item.photos.first, let data = MealPhotoStore.shared.data(photo.id),
              let image = MealPhotoImage.downscaled(data, maxPixels: 600),
              let jpeg = MealPhotoImage.jpeg(image) else { return nil }
        let url = FileManager.default.temporaryDirectory.appending(path: "meal-\(item.id.uuidString).jpg")
        do {
            try jpeg.write(to: url, options: .atomic)
            return try UNNotificationAttachment(
                identifier: "photo", url: url,
                options: [UNNotificationAttachmentOptionsTypeHintKey: UTType.jpeg.identifier])
        } catch {
            return nil
        }
    }

    @discardableResult
    static func handle(_ response: UNNotificationResponse) -> Bool {
        let content = response.notification.request.content
        guard content.categoryIdentifier == category else { return false }
        guard ModuleStore.shared.includes(.food) else { return true }
        guard let raw = content.userInfo[itemKey] as? String, let id = UUID(uuidString: raw) else { return true }
        let inbox = MealInboxStore.shared
        switch response.actionIdentifier {
        case Action.answer:
            let words = (response as? UNTextInputNotificationResponse)?.userText ?? ""
            guard !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return true }
            inbox.answer(id, note: words)
            onAnswered?()
        case Action.photoOnly:
            inbox.usePhotoOnly(id)
            onAnswered?()
        case Action.notAMeal:
            inbox.dismiss(id)
        default:
            break
        }
        return true
    }

    private static func watchBacklog() {
        inboxWatch = MealInboxStore.shared.$items
            .map { Set($0.filter { $0.state == .awaitingNote }.map(\.id)) }
            .removeDuplicates()
            .debounce(for: .seconds(1), scheduler: RunLoop.main)
            .sink { waiting in
                Task { await removeAnswered(keeping: waiting) }
            }
        moduleWatch = ModuleStore.shared.$choice.combineLatest(ModuleStore.shared.$fitnessEligible)
            .map { $0.includes(.food) && $1 }
            .removeDuplicates()
            .filter { !$0 }
            .sink { _ in Task { await removeAnswered(keeping: []) } }
    }

    private static func removeAnswered(keeping waiting: Set<UUID>) async {
        let center = UNUserNotificationCenter.current()
        let delivered = await center.deliveredNotifications()
        let stale = delivered
            .filter { $0.request.content.categoryIdentifier == category }
            .map(\.request.identifier)
            .filter { UUID(uuidString: $0).map { !waiting.contains($0) } ?? true }
        guard !stale.isEmpty else { return }
        NotificationWrites.removeDelivered(stale)
    }

    static func requestPermissionIfUndecided() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        guard settings.authorizationStatus == .notDetermined else { return }
        _ = await NotificationService.requestAuthorization()
    }
}

#else
@MainActor
enum MealPhotoNotifications {
    static var onAnswered: (() -> Void)?
    static func register() {}
}
#endif
#endif
