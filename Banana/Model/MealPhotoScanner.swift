#if BANANA_MODULE_FOOD
#if os(iOS) || os(macOS)
#if os(iOS)
import BackgroundTasks
import UIKit
#else
import AppKit
import IOKit.ps
#endif
import Combine
import Foundation
import Photos
import Vision

@MainActor
final class MealPhotoScanner: NSObject, ObservableObject {
    static let shared = MealPhotoScanner()
    static let taskID = "com.boris.banana.meals.scan"

    static let activeThrottle: TimeInterval = 10 * 60
    static let changeDebounce: Duration = .seconds(20)
    static let backgroundInterval: TimeInterval = 3_600
    static let foregroundCap = 300
    static let backgroundCap = 120
    static let backgroundBudget: TimeInterval = 20
    static let macInterval: TimeInterval = 15 * 60

    static var isMac: Bool { DeviceRole.current == .mac }
    static var deviceName: String {
        switch DeviceRole.current {
        case .phone: "iPhone"
        case .pad: "iPad"
        case .mac: "Mac"
        }
    }

    @Published private(set) var isChecking = false
    @Published private(set) var state = MealPhotoScanState()
    @Published private(set) var access: MealPhotoAccess = .notAsked

    private var inForeground = false
    private var lastPrefs: MealPhotoScanPrefs?
    private var observingLibrary = false
    private var asking = false
    private var passAgain = false
    private var pendingPass: Task<Void, Never>?
    private var foregroundPass: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var moduleWatch: AnyCancellable?

    private static var prefs: MealPhotoScanPrefs {
        var prefs = MealPhotoScanPrefs.current
        if !ModuleStore.shared.includes(.food) { prefs.enabled = false }
        return prefs
    }
    private var macTimer: Timer?
    private let stateURL = AppSupport.directory.appending(path: "meal-photo-scan.json")

    private override init() {
        super.init()
        if let data = try? Data(contentsOf: stateURL),
           let stored = try? JSONDecoder().decode(MealPhotoScanState.self, from: data) {
            state = stored
        }
    }

    static func register() {
        #if os(iOS)
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskID, using: nil) { task in
            guard let task = task as? BGAppRefreshTask else { task.setTaskCompleted(success: false); return }
            Task { @MainActor in await shared.run(task) }
        }
        #endif
        shared.start()
    }

    private func start() {
        #if DEBUG && os(iOS)
        guard !VisualAuditRoute.matches() else { return }
        #endif
        let center = NotificationCenter.default
        moduleWatch = ModuleStore.shared.$choice.combineLatest(ModuleStore.shared.$fitnessEligible).dropFirst().sink { _ in
            Task { @MainActor in MealPhotoScanner.shared.settingsChanged() }
        }
        observers = [
            center.addObserver(forName: AppSettings.mealPhotoScanDidChange, object: nil, queue: .main) { _ in
                Task { @MainActor in MealPhotoScanner.shared.settingsChanged() }
            },
        ]
        #if os(iOS)
        observers += [
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { MealPhotoScanner.shared.appBecameActive() }
            },
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { MealPhotoScanner.shared.appEnteredBackground() }
            },
        ]
        #else
        inForeground = true
        observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MealPhotoScanner.shared.appBecameActive() }
        })
        macTimer = Timer.scheduledTimer(withTimeInterval: Self.macInterval, repeats: true) { _ in
            Task { @MainActor in
                guard MealPhotoScanPace.timerLooks(Self.power) else { return }
                await MealPhotoScanner.shared.activate(reason: "timer", force: false)
            }
        }
        appBecameActive()
        #endif
    }

    private var mayLook: Bool {
        #if os(iOS)
        inForeground && UIApplication.shared.applicationState == .active
        #else
        true
        #endif
    }

    static var power: MealPhotoScanPace.Power {
        let info = ProcessInfo.processInfo
        if info.thermalState == .serious || info.thermalState == .critical { return .hot }
        if info.isLowPowerModeEnabled { return .lowPower }
        #if os(macOS)
        let sources = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        if let type = IOPSGetProvidingPowerSourceType(sources)?.takeUnretainedValue() as String?,
           type != kIOPMACPowerKey {
            return .battery
        }
        return .mains
        #else
        return .battery
        #endif
    }

    private var canAsk: Bool {
        #if os(iOS)
        inForeground
        #else
        NSApp.isActive
        #endif
    }

    private func appBecameActive() {
        inForeground = true
        pendingPass?.cancel()
        pendingPass = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await self?.activate(reason: "active", force: false)
        }
    }

    #if os(iOS)
    private func appEnteredBackground() {
        inForeground = false
        pendingPass?.cancel()
        pendingPass = nil
        foregroundPass?.cancel()
        passAgain = false
        stopObservingLibrary()
        schedule()
    }
    #endif

    private func settingsChanged() {
        let prefs = Self.prefs
        let before = lastPrefs
        lastPrefs = prefs
        guard prefs.enabled != before?.enabled || prefs.since != before?.since else { return }
        guard prefs.enabled else {
            pendingPass?.cancel()
            foregroundPass?.cancel()
            stopObservingLibrary()
            #if os(iOS)
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.taskID)
            #endif
            publishStatus(prefs)
            return
        }
        guard inForeground else {
            refreshAccess()
            publishStatus(prefs)
            #if os(iOS)
            schedule()
            #endif
            return
        }
        Task { await activate(reason: "setting changed", force: true) }
    }

    private func activate(reason: String, force: Bool) async {
        let prefs = Self.prefs
        lastPrefs = prefs
        guard prefs.enabled, inForeground else {
            if !prefs.enabled { stopObservingLibrary() }
            publishStatus(prefs)
            return
        }
        if !asking, canAsk {
            asking = true
            if PHPhotoLibrary.authorizationStatus(for: .readWrite) == .notDetermined {
                _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            }
            #if os(iOS)
            if force, prefs.ask, DeviceRole.current.isHub { await MealPhotoNotifications.requestPermissionIfUndecided() }
            #endif
            asking = false
        }
        refreshAccess()
        publishStatus(prefs)
        guard access == .full, inForeground else {
            stopObservingLibrary()
            return
        }
        startObservingLibrary()
        let due = force || state.classifierVersion != MealPhotoClassifier.version || state.remaining > 0 || state.countingFrom != prefs.effectiveSince()
            || state.lastCheck.map { Date().timeIntervalSince($0) >= Self.activeThrottle } ?? true
        if due { startForegroundPass(reason: reason) }
    }

    private func startForegroundPass(reason: String) {
        guard inForeground else { return }
        guard foregroundPass == nil, !isChecking else {
            passAgain = true
            return
        }
        foregroundPass = Task { [weak self] in
            guard let self else { return }
            repeat {
                self.passAgain = false
                let outcome = await self.pass(background: false, reason: reason)
                if !outcome.stopped, outcome.classified > 0, self.state.remaining > 0 { self.passAgain = true }
            } while self.passAgain && self.inForeground && !Task.isCancelled
            self.foregroundPass = nil
        }
    }

    private func startObservingLibrary() {
        guard !observingLibrary else { return }
        observingLibrary = true
        PHPhotoLibrary.shared().register(self)
    }

    private func stopObservingLibrary() {
        guard observingLibrary else { return }
        observingLibrary = false
        PHPhotoLibrary.shared().unregisterChangeObserver(self)
    }

    private func libraryChanged() {
        guard mayLook else { return }
        #if os(macOS)
        guard let wait = MealPhotoScanPace.afterChange(Self.power) else { return }
        let debounce: Duration = .seconds(wait)
        #else
        let debounce = Self.changeDebounce
        #endif
        pendingPass?.cancel()
        pendingPass = Task { [weak self] in
            try? await Task.sleep(for: debounce)
            guard !Task.isCancelled, let self, self.mayLook else { return }
            self.startForegroundPass(reason: "library changed")
        }
    }

    #if os(iOS)
    func schedule() {
        guard Self.prefs.enabled, Self.currentAccess() == .full else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.taskID)
        request.earliestBeginDate = Date().addingTimeInterval(Self.backgroundInterval)
        do {
            try BGTaskScheduler.shared.submit(request)
            Log.sync.notice("meal photos: background scan scheduled")
        } catch {
            Log.sync.error("meal photos: submit FAILED — \(error.localizedDescription, privacy: .public)")
        }
    }

    private func run(_ task: BGAppRefreshTask) async {
        schedule()
        let work = Task { @MainActor () -> Outcome in
            await SpaceSyncLaunch.syncAndWait(reason: "meal background task")
            let macCovers = MealPhotoScanShare.macKeepingUp(MealPhotoScanReports.shared.all,
                                                            except: MealInboxStore.installID)
            guard !macCovers, Self.power == .battery else { return Outcome() }
            return await self.pass(background: true, reason: "background")
        }
        task.expirationHandler = { work.cancel() }
        let outcome = await work.value
        if !inForeground, UIApplication.shared.applicationState != .active {
            await MealPhotoNotifications.askAboutNew()
        }
        task.setTaskCompleted(success: !outcome.stopped)
    }
    #endif

    struct Outcome {
        var newItems: [MealInboxItem] = []
        var classified = 0
        var stopped = false
    }

    private func pass(background: Bool, reason: String) async -> Outcome {
        let prefs = Self.prefs
        guard prefs.enabled, !isChecking else { return Outcome() }
        refreshAccess()
        guard access == .full else {
            publishStatus(prefs)
            return Outcome()
        }
        isChecking = true
        defer { isChecking = false }

        let startedAt = Date()
        let since = prefs.effectiveSince(now: startedAt)
        state.prepareClassifier(since: since, now: startedAt)
        saveState()
        let recentOnly = state.recoveryFrom == nil && !Self.isMac && MealPhotoScanShare.macKeepingUp(
            MealPhotoScanReports.shared.all, except: MealInboxStore.installID, now: startedAt)
        let from = MealPhotoScanShare.windowStart(own: state.windowStart(since: since), onBattery: !Self.isMac,
                                                  macKeepingUp: recentOnly, now: startedAt)
        self.recentOnly = recentOnly
        let skipping = state.skipping.union(MealInboxStore.shared.knownAssetIDs)
        let cap = background ? Self.backgroundCap : Self.foregroundCap
        let deadline = background ? startedAt.addingTimeInterval(Self.backgroundBudget) : nil

        let worker = Task.detached(priority: .utility) {
            await MealPhotoLibraryReader.read(from: from, skipping: skipping, cap: cap, deadline: deadline,
                                              background: background)
        }
        let read = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }

        let inbox = MealInboxStore.shared
        let known = inbox.knownCloudKeys
        let fresh = read.food.filter { photo in
            guard let key = photo.ref.cloudKey else { return true }
            return !known.contains(key) && !MealPhotoLedger.shared.contains(key)
        }
        for photo in fresh { MealPhotoStore.shared.save(photo.jpeg, id: photo.ref.id, offer: photo.ref.cloudKey != nil) }
        let refs = fresh.map(\.ref)
        let groups = MealPhotoGrouping.group(refs, takenAt: { $0.takenAt })
        var newItems: [MealInboxItem] = []
        for decision in MealPhotoScanMerge.plan(groups: groups, existing: inbox.items) {
            switch decision {
            case .join(let id, let photos):
                inbox.addPhotos(photos, to: id)
            case .new(let photos):
                let eatenAt = photos.compactMap(\.takenAt).min() ?? startedAt
                newItems.append(MealInboxItem(id: MealPhotoIdentity.mealID(photos: photos) ?? UUID(), eatenAt: eatenAt,
                                              photos: photos, state: .awaitingNote, origin: .scanned))
            }
        }
        inbox.add(newItems, offer: true)
        MealPhotoLedger.shared.record(refs)
        MealPhotoLedger.shared.prune(before: since)

        var foodTaken: [String: Date] = [:]
        for photo in read.food {
            if let asset = photo.ref.assetID, let taken = photo.ref.takenAt { foodTaken[asset] = taken }
        }
        let stopped = read.stopped || Task.isCancelled
        state.record(MealPhotoScanState.Pass(
            startedAt: startedAt, classified: read.classified, food: foodTaken, newMeals: newItems.count,
            remaining: read.remaining, complete: !stopped && read.remaining == 0), since: since)
        saveState()
        publishStatus(prefs)
        PlaybackDiagnostics.shared.log(
            "meal photos: \(background ? "background" : "foreground") pass",
            "\(reason); classified \(read.classified.count), food \(read.food.count) (\(read.food.count - fresh.count) already found elsewhere), "
                + "new meals \(newItems.count), second looks \(read.secondLooks), recovered \(read.recovered), unreadable \(read.unreadable), \(read.remaining) left\(stopped ? ", stopped early" : "")\(recentOnly ? ", recent only" : "")")
        return Outcome(newItems: newItems, classified: read.classified.count, stopped: stopped)
    }

    private func saveState() {
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? HealthFileProtection.write(data, to: stateURL)
    }

    private var recentOnly = false

    private func publishStatus(_ prefs: MealPhotoScanPrefs) {
        MealPhotoScanReports.shared.publish(prefs.enabled ? report(for: prefs) : nil)
    }

    var report: MealPhotoScanReport { report(for: MealPhotoScanPrefs.current) }

    private func report(for prefs: MealPhotoScanPrefs) -> MealPhotoScanReport {
        let since = prefs.effectiveSince()
        let current = state.countingFrom == since
        return MealPhotoScanReport(access: access, checkedAt: current ? state.lastCheck : nil,
                                   found: state.meals(countingFrom: since), remaining: current ? state.remaining : 0,
                                   device: Self.deviceName,
                                   completedAt: current && state.coveredFrom == since ? state.lastPass : nil,
                                   recentOnly: recentOnly,
                                   onPower: Self.isMac ? Self.power == .mains : nil)
    }

    func refreshAccess() {
        let now = Self.currentAccess()
        if now != access { access = now }
    }

    static func currentAccess() -> MealPhotoAccess {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        #if os(iOS)
        if status == .limited { return .limited }
        #endif
        switch status {
        case .authorized: return .full
        case .denied, .restricted: return .denied
        case .notDetermined: return .notAsked
        default: return .denied
        }
    }
}

extension MealPhotoScanner: PHPhotoLibraryChangeObserver {
    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor in MealPhotoScanner.shared.libraryChanged() }
    }
}

enum MealPhotoLibraryReader {
    struct Found {
        var ref: MealPhotoRef
        var jpeg: Data
    }

    struct Read {
        var classified: [String: Date] = [:]
        var food: [Found] = []
        var remaining = 0
        var stopped = false
        var secondLooks = 0
        var recovered = 0
        var unreadable = 0
    }

    static let classifySize = CGSize(width: 512, height: 512)

    static func read(from start: Date, skipping: Set<String>, cap: Int, deadline: Date?,
                     background: Bool) async -> Read {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "creationDate >= %@", start as NSDate)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        #if os(iOS)
        options.includeAssetSourceTypes = [.typeUserLibrary]
        #endif
        let fetched = PHAsset.fetchAssets(with: .image, options: options)
        var byID: [String: PHAsset] = [:]
        var assets: [MealPhotoAsset] = []
        fetched.enumerateObjects { asset, _, _ in
            byID[asset.localIdentifier] = asset
            assets.append(MealPhotoAsset(id: asset.localIdentifier, createdAt: asset.creationDate,
                                         isScreenshot: asset.mediaSubtypes.contains(.photoScreenshot)))
        }
        let plan = MealPhotoScanSelection.select(assets, skipping: skipping, from: start, cap: cap)
        var read = Read(remaining: plan.remaining)
        for (index, id) in plan.ids.enumerated() {
            if Task.isCancelled || deadline.map({ Date() >= $0 }) == true {
                read.remaining += plan.ids.count - index
                read.stopped = true
                break
            }
            guard let asset = byID[id], let taken = asset.creationDate else { continue }
            guard let decision = await classify(asset, background: background) else {
                read.unreadable += 1
                read.remaining += 1
                continue
            }
            if decision.secondLook { read.secondLooks += 1 }
            if decision.recovered { read.recovered += 1 }
            guard decision.meal else {
                read.classified[id] = taken
                continue
            }
            guard let data = await imageData(for: asset),
                  let prepared = MealPhotoImage.prepare(data) else {
                read.unreadable += 1
                read.remaining += 1
                continue
            }
            read.classified[id] = taken
            let depth = await depth(of: prepared, asset: asset)
            read.food.append(Found(ref: MealPhotoRef(takenAt: taken, assetID: id, depth: depth), jpeg: prepared.jpeg))
        }
        let keys = cloudKeys(for: read.food.compactMap(\.ref.assetID))
        for index in read.food.indices {
            guard let asset = read.food[index].ref.assetID, let key = keys[asset] else { continue }
            read.food[index].ref.cloudKey = key
            read.food[index].ref.id = MealPhotoIdentity.photoID(key: key)
        }
        return read
    }

    static func cloudKeys(for localIDs: [String]) -> [String: String] {
        guard !localIDs.isEmpty else { return [:] }
        var keys: [String: String] = [:]
        for (local, result) in PHPhotoLibrary.shared().cloudIdentifierMappings(forLocalIdentifiers: localIDs) {
            guard case .success(let cloud) = result else { continue }
            let text: String
            if #available(iOS 27, macOS 27, *) { text = cloud.archivalStringValue } else { text = cloud.stringValue }
            keys[local] = MealPhotoIdentity.key(cloudIdentifier: text)
        }
        return keys
    }

    struct Classification {
        var meal: Bool
        var secondLook = false
        var recovered = false
    }

    static func classify(_ asset: PHAsset, background: Bool) async -> Classification? {
        guard let (image, orientation) = await smallImage(for: asset) else { return nil }
        let revisions = VNClassifyImageRequest.supportedRevisions
        func labels(revision: Int) -> [(String, Float)]? {
            let request = VNClassifyImageRequest()
            request.revision = revision
            request.preferBackgroundProcessing = background
            do {
                try VNImageRequestHandler(cgImage: image, orientation: orientation, options: [:]).perform([request])
            } catch { return nil }
            guard let results = request.results, !results.isEmpty else { return nil }
            return results.map { ($0.identifier, $0.confidence) }
        }
        let primaryRevision = revisions.contains(VNClassifyImageRequestRevision2)
            ? VNClassifyImageRequestRevision2 : VNClassifyImageRequest.defaultRevision
        guard let primary = labels(revision: primaryRevision) else { return nil }
        if MealPhotoClassifier.isMeal(labels: primary) { return Classification(meal: true) }
        guard primaryRevision != VNClassifyImageRequestRevision1,
              revisions.contains(VNClassifyImageRequestRevision1),
              MealPhotoClassifier.needsSecondLook(primary) else { return Classification(meal: false) }
        guard !Task.isCancelled, let secondary = labels(revision: VNClassifyImageRequestRevision1) else {
            return nil
        }
        let accepted = MealPhotoClassifier.acceptsSecondLook(secondary)
        return Classification(meal: accepted, secondLook: true, recovered: accepted)
    }

    private static func smallImage(for asset: PHAsset) async -> (CGImage, CGImagePropertyOrientation)? {
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        options.version = .current
        let manager = PHImageManager.default()
        let request = PhotoRequest()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<(CGImage, CGImagePropertyOrientation)?, Never>) in
                let id = manager.requestImage(for: asset, targetSize: classifySize, contentMode: .aspectFit,
                                              options: options) { image, info in
                    if (info?[PHImageResultIsDegradedKey] as? Bool) == true { return }
                    guard request.finish() else { return }
                    #if os(iOS)
                    guard let image, let cgImage = image.cgImage else {
                        continuation.resume(returning: nil)
                        return
                    }
                    continuation.resume(returning: (cgImage, CGImagePropertyOrientation(image.imageOrientation)))
                    #else
                    guard let image, let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                        continuation.resume(returning: nil)
                        return
                    }
                    continuation.resume(returning: (cgImage, .up))
                    #endif
                }
                request.started(id)
            }
        } onCancel: {
            request.cancel(with: manager)
        }
    }

    static func depth(of prepared: MealPhotoImage.Prepared, asset: PHAsset) async -> PhotoDepth? {
        guard !prepared.carriesDepth, asset.mediaSubtypes.contains(.photoDepthEffect),
              let original = await imageData(for: asset, version: .original) else { return prepared.depth }
        return MealPhotoDepth.measure(photo: original)
    }

    static func originalDepth(localIdentifier: String) async -> PhotoDepth? {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        #if os(iOS)
        guard status == .authorized || status == .limited else { return nil }
        #else
        guard status == .authorized else { return nil }
        #endif
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject,
              asset.mediaSubtypes.contains(.photoDepthEffect),
              let original = await imageData(for: asset, version: .original) else { return nil }
        return MealPhotoDepth.measure(photo: original)
    }

    static func imageData(for asset: PHAsset, version: PHImageRequestOptionsVersion = .current,
                          network: Bool = true) async -> Data? {
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = network
        options.version = version
        let manager = PHImageManager.default()
        let request = PhotoRequest()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
                let id = manager.requestImageDataAndOrientation(for: asset, options: options) { data, _, _, _ in
                    guard request.finish() else { return }
                    continuation.resume(returning: data)
                }
                request.started(id)
            }
        } onCancel: {
            request.cancel(with: manager)
        }
    }
}

private final class PhotoRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var id: PHImageRequestID?
    private var cancelled = false
    private var finished = false

    func started(_ id: PHImageRequestID) {
        lock.lock()
        self.id = id
        let cancelNow = cancelled && !finished
        lock.unlock()
        if cancelNow { PHImageManager.default().cancelImageRequest(id) }
    }

    func finish() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return false }
        finished = true
        return true
    }

    func cancel(with manager: PHImageManager) {
        lock.lock()
        cancelled = true
        let id = finished ? nil : self.id
        lock.unlock()
        if let id { manager.cancelImageRequest(id) }
    }
}

#if os(iOS)
private extension CGImagePropertyOrientation {
    init(_ orientation: UIImage.Orientation) {
        switch orientation {
        case .up: self = .up
        case .upMirrored: self = .upMirrored
        case .down: self = .down
        case .downMirrored: self = .downMirrored
        case .left: self = .left
        case .leftMirrored: self = .leftMirrored
        case .right: self = .right
        case .rightMirrored: self = .rightMirrored
        @unknown default: self = .up
        }
    }
}
#endif
#endif
#endif
