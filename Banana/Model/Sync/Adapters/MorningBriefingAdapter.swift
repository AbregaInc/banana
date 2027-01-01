import Foundation

enum MorningBriefingAdapter {
    static let type = "assistant.morningBriefing"

    @MainActor
    static func adapter(_ source: MorningBriefingSyncSource,
                        crypto: AssistantSyncCrypto = .shared) -> BoundAdapter {
        BoundAdapter("morning briefings", [binding(source, crypto: crypto)])
    }

    @MainActor
    static func binding(_ source: MorningBriefingSyncSource,
                        crypto: AssistantSyncCrypto = .shared) -> SyncBinding {
        weak var weakSource = source
        var binding = SyncBinding(
            type: type,
            snapshot: {
                guard let source = weakSource, crypto.canSeal() else { return [:] }
                return source.syncSnapshotBriefings().mapValues { briefing -> any Encodable & Sendable in
                    PreparedItem {
                        guard let envelope = crypto.sealBriefing(briefing) else {
                            throw SyncShapeError.missingValue
                        }
                        return try SyncShape.wrapped.encode(envelope)
                    }
                }
            },
            apply: { records in
                var results: [String: SyncApplied] = [:]
                var decoded: [MorningBriefingSnapshot] = []
                for record in records {
                    guard let envelope = (try? SyncShape.wrapped.decode(AssistantSyncEnvelope.self, from: record.fields))
                            ?? (try? SyncShape.fields.decode(AssistantSyncEnvelope.self, from: record.fields)) else {
                        results[record.id] = .taken
                        continue
                    }
                    switch crypto.openBriefing(envelope, recordID: record.id) {
                    case .ok(let briefing):
                        decoded.append(briefing)
                    case .missingKey:
                        results[record.id] = .notYet
                    case .invalid:
                        results[record.id] = .taken
                    }
                }
                if !decoded.isEmpty, let source = weakSource {
                    let outcomes = source.adoptSyncedBriefingsFromCloud(decoded)
                    for (id, outcome) in outcomes {
                        results[id] = outcome
                    }
                    for briefing in decoded where results[briefing.dayKey] == nil {
                        results[briefing.dayKey] = .taken
                    }
                } else {
                    for briefing in decoded {
                        results[briefing.dayKey] = .taken
                    }
                }
                return results
            },
            remove: { ids in
                weakSource?.removeSyncedBriefingsFromCloud(ids)
            }
        )
        binding.seedClock = { id in weakSource?.syncBriefingSeedClock(for: id) }
        return binding
    }
}
