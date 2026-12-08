import Foundation

@MainActor
final class KeyValueLegacyChannel: LegacyChannel {
    let name: String
    let tier: LegacyTier
    let types: Set<String>

    init(tier: LegacyTier) {
        self.tier = tier
        name = tier == .health ? "key-value store (health)" : "key-value store"
        types = tier == .health ? LegacyInventory.kvsHealth : LegacyInventory.kvs
    }

    func setMode(_ mode: LegacyCloudMode) {}

    func drainToEnd() async throws -> DrainResult {
        LegacyKVS.shared.synchronize()
        return DrainResult()
    }
}

#if BANANA_MODULE_PODCASTS && BANANA_MODULE_NOTES
@MainActor
final class DriveLegacyChannel: LegacyChannel {
    let name = "iCloud Drive"
    let tier = LegacyTier.personal
    let types = LegacyInventory.drive

    func setMode(_ mode: LegacyCloudMode) {}

    func drainToEnd() async throws -> DrainResult {
        await VoiceNoteStore.shared.refreshFromCloud(force: true)
        return DrainResult()
    }
}
#endif

extension LegacyCloud {
    @MainActor static func registerChannels() {
        guard channels.isEmpty else { return }
        #if BANANA_MODULE_PODCASTS && BANANA_MODULE_NOTES
        let drive: any LegacyChannel = DriveLegacyChannel()
        #else
        let drive: any LegacyChannel = UncarriedLegacyChannel("iCloud Drive", .personal, LegacyInventory.drive)
        #endif
        let all: [any LegacyChannel] = [
            KeyValueLegacyChannel(tier: .personal),
            KeyValueLegacyChannel(tier: .health),
            drive,
        ]
        kept = all
        for channel in all { register(channel) }
    }

    @MainActor private static var kept: [any LegacyChannel] = []
}

@MainActor
final class UncarriedLegacyChannel: LegacyChannel {
    struct NotCarried: Error {}
    let name: String
    let tier: LegacyTier
    let types: Set<String>

    init(_ name: String, _ tier: LegacyTier, _ types: Set<String>) {
        self.name = name + " (module not in this build)"
        self.tier = tier
        self.types = types
    }

    func setMode(_ mode: LegacyCloudMode) {}
    func drainToEnd() async throws -> DrainResult { throw NotCarried() }
}
