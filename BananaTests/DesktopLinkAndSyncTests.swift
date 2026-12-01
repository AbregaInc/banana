import CryptoKit
import Foundation
import XCTest

@MainActor
final class DesktopLinkAndSyncTests: XCTestCase {
    private final class FakeConversationSyncSource: AssistantConversationSyncSource {
        var conversations: [String: AssistantSyncedConversation] = [:]
        var removedIDs: [String] = []

        func syncSnapshotConversations() -> [String: AssistantSyncedConversation] {
            conversations
        }

        func syncSeedClock(for syncId: String) -> Date? {
            guard let updated = conversations[syncId]?.updatedAt, updated > 0 else { return nil }
            return Date(timeIntervalSince1970: updated / 1000.0)
        }

        func adoptSyncedConversationsFromCloud(_ incoming: [AssistantSyncedConversation]) -> [String: SyncApplied] {
            var results: [String: SyncApplied] = [:]
            for item in incoming {
                let (merged, localHadNewerOrExtra) = AssistantSyncedConversation.merged(local: conversations[item.syncId], incoming: item)
                conversations[item.syncId] = merged
                results[item.syncId] = localHadNewerOrExtra ? .keptOwn : .taken
            }
            return results
        }

        func removeSyncedConversationsFromCloud(_ ids: [String]) {
            removedIDs.append(contentsOf: ids)
            for id in ids {
                conversations.removeValue(forKey: id)
            }
        }
    }

    private func makeCatalog() throws -> DataCatalog {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "DataCatalog", withExtension: "json"))
        return try DataCatalog.decode(Data(contentsOf: url))
    }

    func testAssistantSyncCryptoRoundTripAndSecurityBoundaries() throws {
        let key = SymmetricKey(size: .bits256)
        let crypto = AssistantSyncCrypto(key: key)
        let otherCrypto = AssistantSyncCrypto(key: SymmetricKey(size: .bits256))
        let secretPrompt = "Private medical appointment on Friday morning"

        let conversation = AssistantSyncedConversation(
            syncId: "conv-123",
            title: "Friday morning",
            updatedAt: 1_760_000_002_000,
            deletedAt: nil,
            messages: [
                AssistantSyncedMessage(id: "devA:1", role: "user", text: secretPrompt, timestamp: 1_760_000_001_000),
                AssistantSyncedMessage(id: "devA:2", role: "assistant", text: "You have an appointment at 9:30 AM.", timestamp: 1_760_000_002_000),
            ]
        )

        let envelope = try XCTUnwrap(crypto.seal(conversation))
        XCTAssertEqual(envelope.v, 1)
        XCTAssertEqual(envelope.kid, AssistantSyncCrypto.keyID(for: key))
        let rawEnvelope = String(decoding: try JSONEncoder().encode(envelope), as: UTF8.self)
        XCTAssertFalse(rawEnvelope.contains("Private medical"), "Plaintext must never appear in sealed envelope")
        XCTAssertFalse(rawEnvelope.contains("appointment at 9:30"), "Plaintext must never appear in sealed envelope")

        XCTAssertEqual(crypto.open(envelope, recordID: "conv-123"), .ok(conversation))
        XCTAssertEqual(otherCrypto.open(envelope, recordID: "conv-123"), .missingKey)
        XCTAssertEqual(crypto.open(envelope, recordID: "different-record"), .invalid)

        var badVersion = envelope
        badVersion.v = 2
        XCTAssertEqual(crypto.open(badVersion, recordID: "conv-123"), .invalid)
    }

    func testAssistantSyncCryptoDeterministicPrimaryKidAcrossMultiKeyStore() throws {
        let key1 = SymmetricKey(data: Data(repeating: 0x11, count: 32))
        let key2 = SymmetricKey(data: Data(repeating: 0x22, count: 32))
        let expectedPrimary = [AssistantSyncCrypto.keyID(for: key1), AssistantSyncCrypto.keyID(for: key2)].min()

        let storeA = AssistantSyncCrypto(keys: [key1, key2])
        let storeB = AssistantSyncCrypto(keys: [key2, key1])
        let conv = AssistantSyncedConversation(
            syncId: "conv-multi",
            title: "Multi",
            updatedAt: 5000,
            deletedAt: nil,
            messages: [AssistantSyncedMessage(id: "a:1", role: "user", text: "Hello", timestamp: 5000)]
        )

        let envA = try XCTUnwrap(storeA.seal(conv))
        let envB = try XCTUnwrap(storeB.seal(conv))
        XCTAssertEqual(envA.kid, expectedPrimary)
        XCTAssertEqual(envB.kid, expectedPrimary)
        XCTAssertEqual(storeB.open(envA, recordID: "conv-multi"), .ok(conv))
    }

    func testMergedConversationDeterministicOrderingAndTombstones() {
        let m1 = AssistantSyncedMessage(id: "phone:1", role: "user", text: "Q1", timestamp: 1000)
        let m2a = AssistantSyncedMessage(id: "phone:2", role: "assistant", text: "Local branch", timestamp: 2000)
        let m2b = AssistantSyncedMessage(id: "ipad:2", role: "user", text: "Concurrent Q", timestamp: 2000)

        let local = AssistantSyncedConversation(syncId: "c1", title: "Q1", updatedAt: 2000, deletedAt: nil, messages: [m1, m2a])
        let incoming = AssistantSyncedConversation(syncId: "c1", title: "Q1", updatedAt: 2000, deletedAt: nil, messages: [m2b, m1])

        let (merged, localHadExtra) = AssistantSyncedConversation.merged(local: local, incoming: incoming)
        XCTAssertTrue(localHadExtra, "Local has message m2a missing from incoming")
        XCTAssertEqual(merged.messages.map(\.id), ["phone:1", "ipad:2", "phone:2"])

        let (_, secondMergeExtra) = AssistantSyncedConversation.merged(local: merged, incoming: merged)
        XCTAssertFalse(secondMergeExtra, "Idempotent merge of identical state must not report local extra")

        let tombstone = AssistantSyncedConversation(syncId: "c1", title: "Deleted", updatedAt: 3000, deletedAt: 3000, messages: [])
        let (afterDelete, keepLocalAfterDelete) = AssistantSyncedConversation.merged(local: merged, incoming: tombstone)
        XCTAssertFalse(keepLocalAfterDelete)
        XCTAssertEqual(afterDelete.deletedAt, 3000)
        XCTAssertTrue(afterDelete.messages.isEmpty)

        let newerEdit = AssistantSyncedConversation(
            syncId: "c1",
            title: "Resurrected",
            updatedAt: 4000,
            deletedAt: nil,
            messages: [AssistantSyncedMessage(id: "phone:9", role: "user", text: "Back", timestamp: 4000)]
        )
        let (afterResurrect, resurrectedKeepLocal) = AssistantSyncedConversation.merged(local: afterDelete, incoming: newerEdit)
        XCTAssertFalse(resurrectedKeepLocal)
        XCTAssertNil(afterResurrect.deletedAt)
        XCTAssertEqual(afterResurrect.messages.map(\.id), ["phone:9"])
    }

    func testAssistantConversationAdapterEndToEndEncryptedSyncAndReplay() async throws {
        let catalog = try makeCatalog()
        let entry = try XCTUnwrap(catalog[AssistantConversationAdapter.type])
        XCTAssertEqual(entry.tier, .t1)
        XCTAssertEqual(entry.merge, .whole)
        XCTAssertEqual(entry.writers, .any)
        XCTAssertEqual(entry.seed, .edited)
        XCTAssertTrue(EverythingElseTypes.all.contains(AssistantConversationAdapter.type))
        XCTAssertTrue(LegacyInventory.withoutLegacy.contains(AssistantConversationAdapter.type))

        let server = MemorySyncServer(catalog: catalog)
        server.hubDevices = ["phone"]

        let sharedKey = SymmetricKey(size: .bits256)
        let phoneCrypto = AssistantSyncCrypto(key: sharedKey)
        let ipadCrypto = AssistantSyncCrypto(keys: [])

        let phoneSource = FakeConversationSyncSource()
        let conv = AssistantSyncedConversation(
            syncId: "sync-chat-1",
            title: "Dentist appointment",
            updatedAt: 1_760_100_000_000,
            deletedAt: nil,
            messages: [
                AssistantSyncedMessage(id: "p:1", role: "user", text: "Move my dentist to Thursday", timestamp: 1_760_099_990_000),
                AssistantSyncedMessage(id: "p:2", role: "assistant", text: "Moved to Thursday at 2:00 PM.", timestamp: 1_760_100_000_000),
            ]
        )
        phoneSource.conversations[conv.syncId] = conv

        var phoneConfig = SpaceSync.Configuration(device: "phone", isHub: true, catalog: catalog)
        phoneConfig.debounce = .seconds(3_600)
        let phoneEngine = try SpaceSync(mirror: RecordMirror(), transport: MemoryTransport(server: server, device: "phone"), config: phoneConfig)
        await phoneEngine.registerAdapter(AssistantConversationAdapter.adapter(phoneSource, crypto: phoneCrypto))
        await phoneEngine.seed(types: [AssistantConversationAdapter.type])
        await phoneEngine.syncNow(reason: "test-upload")

        let serverRecord = try XCTUnwrap(server.record(AssistantConversationAdapter.type, conv.syncId))
        XCTAssertEqual(serverRecord.fields.keys.sorted(), ["kid", "sealed", "updatedAt", "v"])
        XCTAssertNil(serverRecord.fields["messages"])
        XCTAssertEqual(serverRecord.fields["v"], .int(1))

        // Peer without Keychain key yet holds record as .notYet rather than discarding or corrupting.
        let ipadSource = FakeConversationSyncSource()
        var ipadConfig = SpaceSync.Configuration(device: "ipad", isHub: false, catalog: catalog)
        ipadConfig.debounce = .seconds(3_600)
        let ipadEngine = try SpaceSync(mirror: RecordMirror(), transport: MemoryTransport(server: server, device: "ipad"), config: ipadConfig)
        await ipadEngine.registerAdapter(AssistantConversationAdapter.adapter(ipadSource, crypto: ipadCrypto))
        await ipadEngine.setHubPresence(.seeded([AssistantConversationAdapter.type]))
        await ipadEngine.seed(types: [AssistantConversationAdapter.type])
        await ipadEngine.syncNow(reason: "before-key")
        XCTAssertNil(ipadSource.conversations[conv.syncId], "Conversation must wait until key arrives")

        // Key arrives via iCloud Keychain -> replay decrypts the held record.
        ipadCrypto.registerTestKey(sharedKey)
        await ipadEngine.replay(types: [AssistantConversationAdapter.type])
        XCTAssertEqual(ipadSource.conversations[conv.syncId], conv)
    }

    func testDesktopPeerResponseIsTerminalAndCloudRelayChunkAAD() throws {
        XCTAssertTrue(DesktopPeerLink.Response(payload: "ok", error: nil).isTerminal)
        XCTAssertTrue(DesktopPeerLink.Response(payload: "done", error: nil, kind: "final").isTerminal)
        XCTAssertTrue(DesktopPeerLink.Response(payload: nil, error: "failed", kind: "delta").isTerminal)
        XCTAssertFalse(DesktopPeerLink.Response(payload: "Hello", error: nil, kind: "delta").isTerminal)
        XCTAssertFalse(DesktopPeerLink.Response(payload: "Loading", error: nil, kind: "status").isTerminal)

        let pairing = DesktopPeerLink.Pairing()
        let requestID = DesktopCloudRelay.nonce()
        let challenge = DesktopCloudRelay.nonce()
        let chunk = DesktopPeerLink.Response(payload: "Partial token", error: nil, kind: "delta")
        let chunkFrame = try DesktopCloudRelay.sealChunk(chunk, id: requestID, challenge: challenge, pairing: pairing)
        XCTAssertEqual(chunkFrame.first, 0x2b)
        XCTAssertEqual(try DesktopCloudRelay.openChunk(frame: chunkFrame, id: requestID, challenge: challenge, pairing: pairing), chunk)
        XCTAssertThrowsError(try DesktopCloudRelay.open(DesktopPeerLink.Response.self, frame: chunkFrame, id: requestID, challenge: challenge, pairing: pairing, response: true))
    }
}
