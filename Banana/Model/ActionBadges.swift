import Combine
import Foundation
import UserNotifications
#if os(macOS)
import AppKit
#endif

@MainActor
final class ActionBadges: ObservableObject {
    static let shared = ActionBadges()

    @Published private(set) var counts = ActionItems.Counts()
    @Published private(set) var mailInbox = 0

    func setMailInbox(_ count: Int) {
        mailPublication &+= 1
        let next = max(0, count)
        if mailInbox != next { mailInbox = next }
        updateIcon()
    }
    private var mailPublication: UInt64 = 0
    private var icon = ActionItems.Icon()
    private var watches: Set<AnyCancellable> = []
    private var minute: Timer?
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        OccurrenceStore.shared.$occurrences.dropFirst().sink { [weak self] _ in self?.recountSoon() }.store(in: &watches)
        #if BANANA_MODULE_FOOD
        MealInboxStore.shared.$items.dropFirst().sink { [weak self] _ in self?.recountSoon() }.store(in: &watches)
        WellnessStore.shared.$supplements.dropFirst().sink { [weak self] _ in self?.recountSoon() }.store(in: &watches)
        WellnessStore.shared.$supplementLogs.dropFirst().sink { [weak self] _ in self?.recountSoon() }.store(in: &watches)
        #endif
        AnchoredTimingHub.shared.$version.dropFirst().sink { [weak self] _ in self?.recountSoon() }.store(in: &watches)
        ModuleStore.shared.$fitnessEligible.dropFirst().sink { [weak self] _ in self?.recountSoon() }.store(in: &watches)
        ModuleStore.shared.$choice.dropFirst().sink { [weak self] _ in self?.recountSoon() }.store(in: &watches)
        FeatureAccessStore.shared.$emailOffered.removeDuplicates().dropFirst()
            .sink { [weak self] _ in self?.recountSoon() }.store(in: &watches)
        #if !BANANA_PUBLIC
        if let cached = MailBadgeLaunchRead.mirrored() { mailInbox = max(0, cached) }
        BananaAccount.shared.$account
            .map { $0?.google.map { $0.email.lowercased() }.sorted() }.removeDuplicates().dropFirst()
            .sink { [weak self] _ in self?.refreshMailInbox() }.store(in: &watches)
        refreshMailInbox()
        #endif
        minute = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            MainActor.assumeIsolated { ActionBadges.shared.recount() }
        }
        minute?.tolerance = 6
        recount()
    }

    private func recountSoon() {
        DispatchQueue.main.async { [weak self] in self?.recount() }
    }

    func recount(now: Date = Date()) {
        #if BANANA_MODULE_FOOD
        let wellness = WellnessStore.shared
        let food = ModuleStore.shared.includes(.food)
        #endif
        let store = OccurrenceStore.shared
        let occurrences = store.occurrences
        let index = store.planAttentionIndex
        var plan = index.overdueReminders
        index.forEachDueRoutine(in: occurrences, routines: RoutineStore.shared.routines, now: now) { _, _ in
            plan += 1
        }
        #if DEBUG
        if let index = ProcessInfo.processInfo.arguments.firstIndex(of: "--badge-count"),
           ProcessInfo.processInfo.arguments.indices.contains(index + 1),
           let forced = Int(ProcessInfo.processInfo.arguments[index + 1]) { plan = forced }
        #endif
        #if BANANA_MODULE_FOOD
        let next = ActionItems.Counts(
            plan: plan,
            food: food ? ActionItems.food(MealInboxStore.shared.items) : 0,
            taken: food ? ActionItems.dosesDue(wellness.supplements,
                                               marked: { wellness.supplementStatus($0, on: now) != nil },
                                               due: { AnchoredTimingHub.shared.dueDate($0, now: now) }, now: now) : 0)
        #else
        let next = ActionItems.Counts(plan: plan)
        #endif
        if next != counts { counts = next }
        updateIcon()
    }

    private func updateIcon() {
        if let total = icon.update(counts, mail: mailInbox, mailEnabled: ModuleStore.shared.includes(.email)) {
            showOnIcon(total)
        }
    }

    #if !BANANA_PUBLIC
    private func refreshMailInbox() {
        let publication = mailPublication
        Task { [weak self] in
            guard let self, self.mailPublication == publication else { return }
            guard BananaAccount.shared.isSignedIn else { self.setMailInbox(0); return }
            guard let unread = await MailBadgeLaunchRead.read(), self.mailPublication == publication else { return }
            self.setMailInbox(unread)
        }
    }
    #endif

    #if os(iOS)
    private static let iconQueue = DispatchQueue(label: "ActionBadges.icon", qos: .utility)
    #endif

    private func showOnIcon(_ total: Int) {
        #if os(iOS)
        Self.iconQueue.async { UNUserNotificationCenter.current().setBadgeCount(total) { _ in } }
        #else
        NSApp?.dockTile.badgeLabel = total > 0 ? "\(total)" : nil
        #endif
    }
}
