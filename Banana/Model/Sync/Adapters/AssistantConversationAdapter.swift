import Foundation

/// What `AssistantConversationAdapter` reads and hands back (`AssistantStore`; a fake in tests).
@MainActor
protocol AssistantConversationSyncSource: AnyObject {
    func syncSnapshotConversations() -> [String: AssistantSyncedConversation]
    func syncSeedClock(for syncId: String) -> Date?
    func adoptSyncedConversationsFromCloud(_ incoming: [AssistantSyncedConversation]) -> [String: SyncApplied]
    func removeSyncedConversationsFromCloud(_ ids: [String])
}

/// `assistant.conversation`: E2EE Pi Durable assistant conversations (`whole`, `T1`, `any`, `edited`).
enum AssistantConversationAdapter {
    static let type = "assistant.conversation"

    @MainActor
    static func adapter(_ source: AssistantConversationSyncSource,
                        crypto: AssistantSyncCrypto = .shared) -> BoundAdapter {
        BoundAdapter("assistant conversations", [binding(source, crypto: crypto)])
    }

    @MainActor
    static func binding(_ source: AssistantConversationSyncSource,
                        crypto: AssistantSyncCrypto = .shared) -> SyncBinding {
        weak var weakSource = source
        var binding = SyncBinding(
            type: type,
            snapshot: {
                guard let source = weakSource, crypto.canSeal() else { return [:] }
                return source.syncSnapshotConversations().mapValues { conversation -> any Encodable & Sendable in
                    PreparedItem {
                        guard let envelope = crypto.seal(conversation) else {
                            throw SyncShapeError.missingValue
                        }
                        return try SyncShape.fields.encode(envelope)
                    }
                }
            },
            apply: { records in
                var results: [String: SyncApplied] = [:]
                var decoded: [AssistantSyncedConversation] = []
                for record in records {
                    guard let envelope = try? SyncShape.fields.decode(AssistantSyncEnvelope.self, from: record.fields) else {
                        results[record.id] = .taken
                        continue
                    }
                    switch crypto.open(envelope, recordID: record.id) {
                    case .ok(let conversation):
                        decoded.append(conversation)
                    case .missingKey:
                        results[record.id] = .notYet
                    case .invalid:
                        results[record.id] = .taken
                    }
                }
                if !decoded.isEmpty, let source = weakSource {
                    let outcomes = source.adoptSyncedConversationsFromCloud(decoded)
                    for (id, outcome) in outcomes {
                        results[id] = outcome
                    }
                    for conversation in decoded where results[conversation.syncId] == nil {
                        results[conversation.syncId] = .taken
                    }
                } else {
                    for conversation in decoded {
                        results[conversation.syncId] = .taken
                    }
                }
                return results
            },
            remove: { ids in
                weakSource?.removeSyncedConversationsFromCloud(ids)
            }
        )
        binding.seedClock = { id in weakSource?.syncSeedClock(for: id) }
        return binding
    }
}
