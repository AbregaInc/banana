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

    enum Action {
        static let answer = "MEAL_PHOTO_ANSWER"
        static let photoOnly = "MEAL_PHOTO_PHOTO_ONLY"
        static let notAMeal = "MEAL_PHOTO_NOT_A_MEAL"
    }

    nonisolated static let itemKey = "mealInboxItemID"

    static var onAnswered: (() -> Void)?

    private static var inboxWatch: AnyCancellable?
    private static var moduleWatch: AnyCancellable?
    private static var seenWatch: NSObjectProtocol?

    static func register() {
        UNUserNotificationCenter.current().delegate = MealPhotoNotificationDelegate.shared
        UNUserNotificationCenter.current().getNotificationCategories { existing in
            var categories = existing.filter { $0.identifier != category }
            categories.insert(makeCategory())
            UNUserNotificationCenter.current().setNotificationCategories(categories)
        }
        guard DeviceRole.current.isHub else { return }
        Task { @MainActor in watchBacklog() }
        seenWatch = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                markAsked(MealInboxStore.shared.items.filter { $0.state == .awaitingNote }.map(\.id))
            }
        }
    }

    private nonisolated static func makeCategory() -> UNNotificationCategory {
        UNNotificationCategory(
            identifier: category,
            actions: [
                UNTextInputNotificationAction(
                    identifier: Action.answer, title: "What was it?", options: [],
                    textInputButtonTitle: "Add", textInputPlaceholder: "Chicken caesar and a beer"),
                UNNotificationAction(identifier: Action.photoOnly, title: "Use photo only", options: []),
                UNNotificationAction(identifier: Action.notAMeal, title: "Not a meal", options: [.destructive]),
            ],
            intentIdentifiers: [], options: [])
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
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("meal-\(item.id.uuidString).jpg")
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
        moduleWatch = ModuleStore.shared.$choice
            .map { $0.includes(.food) }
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

final class MealPhotoNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = MealPhotoNotificationDelegate()

    private static func route(_ notification: UNNotification) -> NotificationRoute {
        let request = notification.request
        return NotificationRoute.of(identifier: request.identifier, category: request.content.categoryIdentifier,
                                    userInfo: request.content.userInfo)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let route = Self.route(notification)
        #if !BANANA_PUBLIC
        if route == .mail {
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
        switch Self.route(response.notification).action(response.actionIdentifier) {
        case .eventAlert:
            Task { @MainActor in
                await EventAlerts.handle(response)
                completionHandler()
            }
            return
        case .openBooking:
            Task { @MainActor in
                BookingPushes.opened(response.notification)
                completionHandler()
            }
            return
        case .markDoseTaken, .openTakenList:
            Task { @MainActor in
                await DoseReminders.handle(response)
                completionHandler()
            }
            return
        case .openMail, .markMailDone, .markMailRead, .dismissMail:
            #if !BANANA_PUBLIC
            Task { @MainActor in
                await MailPushes.handle(response)
                completionHandler()
            }
            return
            #else
            completionHandler()
            return
            #endif
        case .mealPhoto, .nothing:
            break
        }
        guard response.notification.request.content.categoryIdentifier == MealPhotoNotifications.category else {
            completionHandler()
            return
        }
        Task { @MainActor in
            MealPhotoNotifications.handle(response)
            completionHandler()
        }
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
