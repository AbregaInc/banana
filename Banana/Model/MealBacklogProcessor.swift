#if BANANA_MODULE_FOOD
import Combine
import CoreGraphics
import Foundation
#if os(iOS)
import UIKit
#endif

@MainActor
final class MealBacklogProcessor: ObservableObject {
    static let shared = MealBacklogProcessor()

    @Published private(set) var working: Set<UUID> = []

    static let maxPhotos = 4
    private static let concurrent = 2

    private let inbox: MealInboxStore
    private let photos: MealPhotoStore
    private weak var wellness: WellnessStore?
    private var photoWatch: AnyCancellable?
    private var accessObservation: AnyCancellable?
    private var recheck: Timer?

    init(inbox: MealInboxStore = .shared, photos: MealPhotoStore = .shared) {
        self.inbox = inbox
        self.photos = photos
    }

    private let inFlightURL = AppSupport.directory.appending(path: "meal-estimate-in-flight")
    private var statusTimer: Timer?
    private var backgroundObserver: NSObjectProtocol?
    private var leftToMac: Set<UUID> = []

    func start(wellness: WellnessStore) {
        if accessObservation == nil {
            accessObservation = ModuleStore.shared.$fitnessEligible.dropFirst().filter { $0 }
                .sink { [weak self, weak wellness] _ in
                    guard let self, let wellness else { return }
                    self.startIfNeeded(wellness: wellness)
                }
        }
        guard FeatureAccessStore.fitnessAllowed else { return }
        guard self.wellness == nil else { return kick() }
        self.wellness = wellness
        let raw = (try? String(contentsOf: inFlightURL, encoding: .utf8)) ?? ""
        for id in raw.split(whereSeparator: \.isNewline).compactMap({ UUID(uuidString: String($0)) }) {
            guard let item = inbox.item(id) else { continue }
            inbox.fail(id, "Estimating this one made Banana quit. Try again, or enter it by hand.", forNote: item.note)
            PlaybackDiagnostics.shared.log("🍽 estimate", "the last one took the app down; marked it failed")
        }
        try? FileManager.default.removeItem(at: inFlightURL)
        redoOutdatedEstimates()
        publishStatus()
        if MealBacklogRouting.repeatsStatus(on: DeviceRole.current) {
            statusTimer = Timer.scheduledTimer(withTimeInterval: MealEstimators.refresh, repeats: true) { _ in
                Task { @MainActor in MealBacklogProcessor.shared.publishStatus() }
            }
        }
        #if os(iOS)
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MealEstimateCatchUp.scheduleIfNeeded() }
        }
        #endif
        inbox.onChange = { [weak self] in self?.kick() }
        photoWatch = photos.$version.dropFirst().debounce(for: .seconds(1), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.kick() }
        kick()
    }

    private func redoOutdatedEstimates() {
        let key = "mealEstimates.redone.v\(GroundedFoodEstimate.version)"
        guard DeviceRole.current.isHub, !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        let outdated = MealBacklogRouting.outdatedProposals(inbox.items, version: GroundedFoodEstimate.version)
        for id in outdated { inbox.retry(id) }
        if !outdated.isEmpty {
            PlaybackDiagnostics.shared.log("🍽 estimate", "estimating \(outdated.count) waiting meals again with estimator \(GroundedFoodEstimate.version)")
        }
    }

    func startIfNeeded(wellness: WellnessStore) {
        if self.wellness == nil { start(wellness: wellness) } else { kick() }
    }

    var here: MealBacklogRouting.Here {
        let availability = Intelligence.current
        var canReadPhotos = false
        if #available(iOS 27, macOS 27, visionOS 27, watchOS 27, *) {
            canReadPhotos = Intelligence.route(.vision, given: availability) != .none
        }
        return .init(installID: MealInboxStore.installID, isHub: DeviceRole.current.isHub,
                     canReadPhotos: canReadPhotos,
                     canReadText: Intelligence.route(.knowledge, given: availability) != .none,
                     isMac: DeviceRole.current == .mac, onPower: MealPhotoScanner.power == .mains)
    }

    func publishStatus() {
        guard FeatureAccessStore.fitnessAllowed else { return }
        let here = here
        let device: String
        switch DeviceRole.current {
        case .phone: device = "iPhone"
        case .pad: device = "iPad"
        case .mac: device = "Mac"
        }
        MealEstimators.shared.publish(MealEstimatorStatus(device: device, canReadPhotos: here.canReadPhotos,
                                                          canReadText: here.canReadText, onPower: here.onPower,
                                                          at: Date()))
    }

    var pendingHere: Set<UUID> {
        guard FeatureAccessStore.fitnessAllowed else { return [] }
        let here = here
        let estimators = MealEstimators.shared.all
        let next = inbox.items.filter {
            MealBacklogRouting.shouldEstimate($0, here: here, macTakes: MealBacklogRouting.macTakes(
                $0, estimators: estimators, except: here.installID))
        }.map(\.id)
        return working.union(next)
    }

    var hasWorkHere: Bool {
        let here = here
        return inbox.items.contains { $0.state == .ready && MealBacklogRouting.canEstimate($0, here: here) }
    }

    func suspending() {
        try? FileManager.default.removeItem(at: inFlightURL)
    }

    private func noteInFlight() {
        if working.isEmpty {
            try? FileManager.default.removeItem(at: inFlightURL)
        } else {
            try? HealthFileProtection.write(Data(working.map(\.uuidString).joined(separator: "\n").utf8), to: inFlightURL)
        }
    }

    func kick() {
        guard FeatureAccessStore.fitnessAllowed else { return }
        guard wellness != nil else { return }
        let here = here
        let estimators = MealEstimators.shared.all
        var waiting = false
        var startedForSomeoneHere = false
        for item in inbox.items.sorted(by: { $0.createdAt < $1.createdAt }) where item.state == .ready {
            guard !working.contains(item.id) else { continue }
            let macTakes = MealBacklogRouting.macTakes(item, estimators: estimators, except: here.installID)
            guard MealBacklogRouting.shouldEstimate(item, here: here, macTakes: macTakes) else {
                if macTakes, !leftToMac.contains(item.id) {
                    leftToMac.insert(item.id)
                    PlaybackDiagnostics.shared.log("🍽 estimate", "left to the Mac (on power) for up to 2 min")
                }
                if MealBacklogRouting.canEstimate(item, here: here) { waiting = true }
                continue
            }
            guard working.count < Self.concurrent else { waiting = true; break }
            working.insert(item.id)
            if item.readiedBy == here.installID,
               let at = item.readiedAt, Date().timeIntervalSince(at) < Self.personRecently {
                startedForSomeoneHere = true
            }
            Task { await self.estimate(item) }
        }
        scheduleRecheck(waiting)
        #if os(iOS)
        if startedForSomeoneHere {
            ContinuedMealEstimates.startIfNeeded(meals: pendingHere.count)
        }
        #endif
    }

    private static let personRecently: TimeInterval = 10 * 60

    private func scheduleRecheck(_ needed: Bool) {
        guard needed else {
            recheck?.invalidate()
            recheck = nil
            return
        }
        guard recheck == nil else { return }
        recheck = Timer.scheduledTimer(withTimeInterval: 30, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.recheck = nil
                self?.kick()
            }
        }
    }

    private func repeatFromPhotos(_ item: MealInboxItem, wellness: WellnessStore) async -> MealProposal? {
        guard let new = await prints(of: item) else { return nil }
        let candidates = await candidates(wellness)
        guard let found = RepeatPhotoMeal.match(new, candidates: candidates),
              RepeatPhotoMeal.wordsAgree(item.note, with: found.meal) else {
            if let near = RepeatPhotoMeal.nearest(new, among: candidates) {
                PlaybackDiagnostics.shared.log("🍽 estimate", "photo: nearest logged meal \(String(format: "%.3f", near.distance)) "
                                                + "(a match is under \(RepeatPhotoMeal.threshold)), estimating it")
            }
            return nil
        }
        PlaybackDiagnostics.shared.log("🍽 estimate", "photo looks like \"\(PlaybackDiagnostics.personal(found.meal.name))\" of "
                                        + "\(found.meal.date.formatted(date: .abbreviated, time: .shortened)), distance "
                                        + "\(String(format: "%.3f", found.distance)): its numbers, no model")
        return RepeatPhotoMeal.proposal(copying: found.meal)
    }

    func suggestedWords(for item: MealInboxItem) async -> String? {
        guard let wellness, let new = await prints(of: item) else { return nil }
        return await suggestedWords(new, wellness: wellness)
    }

    func suggestedWords(forPhotos jpegs: [Data]) async -> String? {
        guard let wellness, !jpegs.isEmpty else { return nil }
        let new = await Task.detached(priority: .userInitiated) {
            jpegs.compactMap { data in
                MealPhotoImage.downscaled(data, maxPixels: MealPhotoImage.keptPixels).flatMap(MealPhotoPrints.make)
            }
        }.value
        guard new.count == jpegs.count else { return nil }
        return await suggestedWords(new, wellness: wellness)
    }

    private func suggestedWords(_ new: [[Float]], wellness: WellnessStore) async -> String? {
        RepeatPhotoMeal.suggestion(new, candidates: await candidates(wellness))
    }

    private func prints(of item: MealInboxItem) async -> [[Float]]? {
        let made = await MealPhotoPrints.shared.prints(files(item.photos.map(\.id)))
        let new = item.photos.compactMap { made[$0.id] }
        return !new.isEmpty && new.count == item.photos.count ? new : nil
    }

    private func candidates(_ wellness: WellnessStore) async -> [(meal: MealEntry, prints: [[Float]])] {
        let meals = wellness.meals.filter { RepeatPhotoMeal.isCandidate($0, now: Date()) }
        guard !meals.isEmpty else { return [] }
        let prints = await MealPhotoPrints.shared.prints(files(meals.flatMap(\.photoIDs)))
        return meals.map { (meal: $0, prints: $0.photoIDs.compactMap { prints[$0] }) }
    }

    private func files(_ ids: [UUID]) -> [UUID: URL] {
        Dictionary(ids.map { ($0, photos.url($0)) }, uniquingKeysWith: { first, _ in first })
    }

    private func context(for item: MealInboxItem, wellness: WellnessStore) async -> GroundedFoodEstimate.Context {
        let portions = await wellness.portionLookup()
        return GroundedFoodEstimate.Context(
            usualNames: UsualFoods.names(at: item.eatenAt, meals: wellness.meals, myFoods: MyFoodsStore.shared.foods),
            measurements: MealPhotoDepth.lines(item.photos.compactMap(\.depth)),
            portionFactor: portions
        )
    }

    private func estimate(_ item: MealInboxItem) async {
        #if os(iOS)
        var background = UIBackgroundTaskIdentifier.invalid
        background = UIApplication.shared.beginBackgroundTask(withName: "meal estimate") { [weak self] in
            self?.suspending()
            if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
            background = .invalid
        }
        defer { if background != .invalid { UIApplication.shared.endBackgroundTask(background) } }
        #endif
        defer {
            working.remove(item.id)
            noteInFlight()
            kick()
        }
        guard FeatureAccessStore.fitnessAllowed, let wellness else { return }
        let note = item.note

        if !item.trimmedNote.isEmpty, let past = RepeatMeal.match(note, in: wellness.meals) {
            let items = past.items.map { old -> MealItem in
                var copy = old
                copy.id = UUID()
                return copy
            }
            let name = past.name.isEmpty ? GroundedFoodEstimate.mealName("", items: items) : past.name
            let estimate = MealEstimate(estimator: GroundedFoodEstimate.version, from: .repeatedWords,
                                        foods: items.map { EstimatedFood($0, amount: .repeated) })
            inbox.propose(item.id, MealProposal(name: name, items: items, warnings: ["Same as your \(past.date.formatted(.dateTime.weekday(.wide).month().day())) meal"],
                                                estimator: GroundedFoodEstimate.version, estimate: estimate),
                          forNote: note)
            return
        }

        var images: [CGImage] = []
        for photo in item.photos.prefix(Self.maxPhotos) {
            guard let image = photos.image(photo.id) else { return }
            images.append(image)
        }

        noteInFlight()
        if item.hasPhotos, !item.notTheSame, let proposal = await repeatFromPhotos(item, wellness: wellness) {
            inbox.propose(item.id, proposal, forNote: note)
            return
        }
        let outcome = await GroundedFoodEstimate.meal(images: images, note: note, eatenAt: item.eatenAt,
                                                      learned: wellness.learnedLookup(), myFoods: MyFoodsStore.shared.foods,
                                                      context: await context(for: item, wellness: wellness))
        switch outcome {
        case .proposal(let proposal):
            inbox.propose(item.id, proposal, forNote: note)
        case .failed(let reason, _), .unavailable(let reason):
            inbox.fail(item.id, reason, forNote: note)
            Telemetry.shared.record(.failure(.mealEstimate))
        }
        PlaybackDiagnostics.shared.log("🍽 estimate", "\(item.photos.count) photo(s), \(note.isEmpty ? "no words" : "with words") → \(String(describing: outcome).prefix(80))")
    }
}
#endif
