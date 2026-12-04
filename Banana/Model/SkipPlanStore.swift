#if BANANA_MODULE_PODCASTS
import Foundation
import os

struct StoredSkipPlan: Codable, Sendable {
    var plan: EpisodeSkipPlan
    var usedTranscript: Bool = false
    var usedDeclaredSlots: Bool = false
    var usedLocalAudio: Bool = false

    func improvedBy(transcript: Bool, declaredSlots: Bool, localAudio: Bool) -> Bool {
        (transcript && !usedTranscript)
            || (declaredSlots && !usedDeclaredSlots)
            || (localAudio && !usedLocalAudio)
    }
}

extension StoredSkipPlan {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        plan = try c.decode(EpisodeSkipPlan.self, forKey: .plan)
        usedTranscript = try c.decodeIfPresent(Bool.self, forKey: .usedTranscript) ?? false
        usedDeclaredSlots = try c.decodeIfPresent(Bool.self, forKey: .usedDeclaredSlots) ?? false
        usedLocalAudio = try c.decodeIfPresent(Bool.self, forKey: .usedLocalAudio) ?? false
    }
}

struct DeclaredAdSlots: Codable, Sendable {
    var episodeID: String
    var headers: [String: String] = [:]
    var byteCount: Int64?
    var capturedAt: Date = Date()

    var isEmpty: Bool { headers.isEmpty }

    static let freshness: TimeInterval = 5 * 60

    func isFresh(at moment: Date) -> Bool {
        moment.timeIntervalSince(capturedAt) <= Self.freshness
    }

    static let interestingHeaderPrefixes = [
        "x-megaphone-", "x-adserver-", "x-ad-", "x-cdn-ad", "x-podtrac-", "x-omny-",
    ]

    static func capture(episodeID: String, headers rawHeaders: [AnyHashable: Any],
                        byteCount: Int64?, now: Date = Date()) -> DeclaredAdSlots {
        var kept: [String: String] = [:]
        for (key, value) in rawHeaders {
            guard let name = (key as? String)?.lowercased(), let text = value as? String else { continue }
            guard interestingHeaderPrefixes.contains(where: { name.hasPrefix($0) }) else { continue }
            kept[name] = text
        }
        return DeclaredAdSlots(episodeID: episodeID, headers: kept, byteCount: byteCount, capturedAt: now)
    }
}

extension DeclaredAdSlots {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        episodeID = try c.decode(String.self, forKey: .episodeID)
        headers = try c.decodeIfPresent([String: String].self, forKey: .headers) ?? [:]
        byteCount = try c.decodeIfPresent(Int64.self, forKey: .byteCount)
        capturedAt = try c.decodeIfPresent(Date.self, forKey: .capturedAt) ?? Date()
    }
}

@MainActor
final class SkipPlanStore {
    private static let log = Logger(subsystem: "com.boris.banana", category: "adskip")

    private let directory: URL

    private var plans: [String: StoredSkipPlan] = [:]
    private var declared: [String: DeclaredAdSlots] = [:]
    private(set) var corrections = SkipCorrectionBook()

    private var correctionsSaveIsUnsafe = false

    private var plansDirty = false
    private var declaredDirty = false

    init(directory: URL? = nil) {
        let dir = directory ?? AppSupport.directory.appendingPathComponent("AdSkip", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.directory = dir
        loadCorrections()
        loadPlans()
        loadDeclared()
    }

    private var plansURL: URL { directory.appendingPathComponent("skip-plans.json") }
    private var declaredURL: URL { directory.appendingPathComponent("declared-ad-slots.json") }
    private var correctionsURL: URL { directory.appendingPathComponent("skip-corrections.json") }

    func plan(for episodeID: String, audioByteCount: Int64?) -> EpisodeSkipPlan? {
        guard let stored = plans[episodeID] else { return nil }
        guard stored.plan.isValid(forByteCount: audioByteCount) else {
            Self.log.notice("dropping skip plan for \(episodeID, privacy: .public): built against different audio")
            plans[episodeID] = nil
            plansDirty = true
            savePlansSoon()
            return nil
        }
        return stored.plan
    }

    func record(for episodeID: String) -> StoredSkipPlan? { plans[episodeID] }

    func store(_ stored: StoredSkipPlan) {
        plans[stored.plan.episodeID] = stored
        plansDirty = true
        savePlansSoon()
        ControlChangeReporter.changed(.skipPlan, stored.plan.episodeID)
    }

    func forgetPlan(for episodeID: String) {
        guard plans.removeValue(forKey: episodeID) != nil else { return }
        plansDirty = true
        savePlansSoon()
    }

    func prune(keeping episodeIDs: Set<String>) {
        let goneFromPlans = plans.keys.filter { !episodeIDs.contains($0) }
        let goneFromDeclared = declared.keys.filter { !episodeIDs.contains($0) }
        guard !goneFromPlans.isEmpty || !goneFromDeclared.isEmpty else { return }
        for id in goneFromPlans { plans[id] = nil }
        for id in goneFromDeclared { declared[id] = nil }
        plansDirty = plansDirty || !goneFromPlans.isEmpty
        declaredDirty = declaredDirty || !goneFromDeclared.isEmpty
        savePlansSoon()
    }

    func declaredSlots(for episodeID: String) -> DeclaredAdSlots? { declared[episodeID] }

    func forgetDeclaredSlots(for episodeID: String) {
        guard declared.removeValue(forKey: episodeID) != nil else { return }
        forgetPlan(for: episodeID)
        declaredDirty = true
        savePlansSoon()
    }

    func store(_ slots: DeclaredAdSlots) {
        guard !slots.isEmpty else { return }
        if let existing = declared[slots.episodeID], existing.byteCount != slots.byteCount {
            forgetPlan(for: slots.episodeID)
        }
        declared[slots.episodeID] = slots
        declaredDirty = true
        savePlansSoon()
        ControlChangeReporter.changed(.adSlots, slots.episodeID)
    }

    func recordCorrection(for span: SkipSpan, podcastID: UUID) {
        corrections.recordCorrection(for: span, podcastID: podcastID)
        saveCorrections()
        ControlChangeReporter.changed(.skipCorrection, SkipCorrectionBook.key(podcastID: podcastID, source: span.source, sponsor: span.sponsor))
        let total = corrections.corrections(for: span, podcastID: podcastID)
        Self.log.notice("correction recorded: \(span.source.rawValue, privacy: .public) on show \(podcastID.uuidString, privacy: .public), now at \(total, privacy: .public)")
    }

    func retiredDetectors(forShow podcastID: UUID) -> [SkipSource] {
        corrections.retiredDetectors(forShow: podcastID)
    }

    private func loadCorrections() {
        switch SnapshotLoader.load(from: correctionsURL, as: SkipCorrectionBook.self) {
        case .empty:
            corrections = SkipCorrectionBook()
        case let .loaded(book):
            corrections = book
        case let .corrupt(error, quarantinedTo):
            corrections = SkipCorrectionBook()
            if let quarantinedTo {
                Self.log.error("skip-corrections.json failed to decode (\(String(describing: error), privacy: .public)); original preserved at \(quarantinedTo.lastPathComponent, privacy: .public). Starting from no corrections.")
            } else {
                correctionsSaveIsUnsafe = true
                Self.log.fault("skip-corrections.json failed to decode (\(String(describing: error), privacy: .public)) AND could not be quarantined — no backup exists. Refusing to save corrections until this is resolved by hand; the original is untouched at its original path.")
            }
        }
    }

    private func loadPlans() {
        switch SnapshotLoader.load(from: plansURL, as: LossyDictionary<StoredSkipPlan>.self) {
        case .empty:
            plans = [:]
        case let .loaded(lossy):
            if lossy.droppedCount > 0 {
                Self.log.notice("skip-plans.json: dropped \(lossy.droppedCount, privacy: .public) unreadable plan(s); they rebuild on next play")
            }
            plans = lossy.elements
        case let .corrupt(error, quarantinedTo):
            plans = [:]
            Self.log.notice("skip-plans.json failed to decode (\(String(describing: error), privacy: .public)); \(quarantinedTo?.lastPathComponent ?? "not quarantined", privacy: .public). Plans rebuild on next play.")
        }
    }

    private func loadDeclared() {
        switch SnapshotLoader.load(from: declaredURL, as: LossyDictionary<DeclaredAdSlots>.self) {
        case .empty:
            declared = [:]
        case let .loaded(lossy):
            declared = lossy.elements
        case let .corrupt(error, quarantinedTo):
            declared = [:]
            Self.log.notice("declared-ad-slots.json failed to decode (\(String(describing: error), privacy: .public)); \(quarantinedTo?.lastPathComponent ?? "not quarantined", privacy: .public). Headers are re-read on next download or stream.")
        }
    }

    private var saveTask: Task<Void, Never>?

    private func savePlansSoon() {
        guard saveTask == nil else { return }
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self else { return }
            self.saveTask = nil
            self.savePlansNow()
        }
    }

    func savePlansNow() {
        if plansDirty, let data = try? JSONEncoder().encode(plans) {
            try? data.write(to: plansURL, options: .atomic)
            plansDirty = false
        }
        if declaredDirty, let data = try? JSONEncoder().encode(declared) {
            try? data.write(to: declaredURL, options: .atomic)
            declaredDirty = false
        }
    }

    private func saveCorrections() {
        guard !correctionsSaveIsUnsafe else {
            Self.log.fault("refusing to save skip corrections: no backup of the previously-corrupt file exists, so writing now would risk destroying the only copy. Resolve by hand and relaunch.")
            return
        }
        guard let data = try? JSONEncoder().encode(corrections) else { return }
        try? data.write(to: correctionsURL, options: .atomic)
    }
}

extension SkipPlanStore: CloudControlSource {
    func cloudItemIDs(_ kind: ControlKind) -> [String] {
        switch kind {
        case .skipPlan: Array(plans.keys)
        case .adSlots: Array(declared.keys)
        case .skipCorrection: Array(corrections.allCounts.keys)
        default: []
        }
    }

    func cloudItem(_ kind: ControlKind, id: String) -> Data? {
        let encoder = JSONEncoder()
        switch kind {
        case .skipPlan: return plans[id].flatMap { try? encoder.encode($0) }
        case .adSlots: return declared[id].flatMap { try? encoder.encode($0) }
        case .skipCorrection: return corrections.allCounts[id].flatMap { try? encoder.encode($0) }
        default: return nil
        }
    }

    func applyCloud(_ kind: ControlKind, id: String, item: Data?) -> Bool {
        let decoder = JSONDecoder()
        switch kind {
        case .skipPlan:
            if let item {
                guard let stored = try? decoder.decode(StoredSkipPlan.self, from: item) else { return true }
                plans[id] = stored
            } else {
                plans[id] = nil
            }
            plansDirty = true
            savePlansSoon()
        case .adSlots:
            if let item {
                guard let slots = try? decoder.decode(DeclaredAdSlots.self, from: item) else { return true }
                declared[id] = slots
            } else {
                declared[id] = nil
            }
            declaredDirty = true
            savePlansSoon()
        case .skipCorrection:
            let count = item.flatMap { try? decoder.decode(Int.self, from: $0) }
            if item != nil, count == nil { return true }
            corrections.setCount(count, forKey: id)
            saveCorrections()
        default:
            break
        }
        return true
    }
}

#endif
