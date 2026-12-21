import CryptoKit
import Security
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

    func testSyncKeyReadFailureCannotGenerateReplacement() {
        let bytes = Data(repeating: 42, count: 32)
        var read = SyncKeyStore.Read.unavailable
        var creations = 0
        let store = SyncKeyStore(read: { read }, insert: { _, _ in
            creations += 1
            return errSecSuccess
        })
        XCTAssertNil(store.primaryKey())
        read = .found([Data()])
        XCTAssertNil(store.primaryKey())
        read = .found([bytes])
        XCTAssertEqual(store.exportPrimaryKeyBase64(), bytes.base64EncodedString())
        XCTAssertEqual(creations, 0)
    }

    func testAccountKeyIsUsedEvenWhenTheKeychainCannotBeReadOrWritten() throws {
        let local = Data(repeating: 7, count: 32)
        let account = Data(repeating: 9, count: 32)
        let unreadable = SyncKeyStore(read: { .unavailable }, insert: { _, _ in errSecMissingEntitlement })
        XCTAssertNil(unreadable.primaryKey())
        XCTAssertNil(unreadable.adoptPreferredKeyBase64("not a key"))
        XCTAssertEqual(unreadable.adoptPreferredKeyBase64(account.base64EncodedString()), true)
        XCTAssertEqual(unreadable.exportPrimaryKeyBase64(), account.base64EncodedString())
        XCTAssertEqual(unreadable.adoptPreferredKeyBase64(account.base64EncodedString()), false)

        let holdingAnother = SyncKeyStore(read: { .found([local]) }, insert: { _, _ in errSecSuccess })
        XCTAssertEqual(holdingAnother.exportPrimaryKeyBase64(), local.base64EncodedString())
        XCTAssertEqual(holdingAnother.adoptPreferredKeyBase64(account.base64EncodedString()), true)
        XCTAssertEqual(holdingAnother.exportPrimaryKeyBase64(), account.base64EncodedString())
        XCTAssertNotNil(holdingAnother.key(for: SyncKeyStore.keyID(for: SymmetricKey(data: local))))
    }

    func testSyncKeyIsCreatedOnceAfterConfirmedAbsence() throws {
        var writes: [Data] = []
        let store = SyncKeyStore(read: { .missing }, insert: { id, bytes in
            XCTAssertEqual(id, SyncKeyStore.keyID(for: SymmetricKey(data: bytes)))
            writes.append(bytes)
            return errSecSuccess
        })
        XCTAssertNil(store.key(for: "unknown"))
        XCTAssertTrue(writes.isEmpty)
        let primary = try XCTUnwrap(store.primaryKey())
        XCTAssertEqual(store.primaryKey()?.kid, primary.kid)
        XCTAssertEqual(writes.count, 1)
        XCTAssertEqual(writes.first?.count, 32)
    }

    func testNonGeneratingSyncKeyStoreDoesNotCreateAndPrefersImportedKey() throws {
        var stored: [Data] = []
        var inserts = 0
        let suiteName = "SyncKeyStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let clientStore = SyncKeyStore(
            read: { stored.isEmpty ? .missing : .found(stored) },
            insert: { _, bytes in
                inserts += 1
                stored.append(bytes)
                return errSecSuccess
            },
            allowsGeneration: false,
            preferredKeyStorageKey: "preferred",
            defaults: defaults
        )

        XCTAssertNil(clientStore.existingPrimaryKey())
        XCTAssertNil(clientStore.primaryKey())
        XCTAssertEqual(inserts, 0)

        let strayKey = SymmetricKey(data: Data(repeating: 0x00, count: 32))
        var hubBytes = Data(repeating: 0xff, count: 32)
        var hubKey = SymmetricKey(data: hubBytes)
        while SyncKeyStore.keyID(for: strayKey) >= SyncKeyStore.keyID(for: hubKey) {
            hubBytes[0] &-= 1
            hubKey = SymmetricKey(data: hubBytes)
        }
        let strayBase64 = strayKey.withUnsafeBytes { Data($0) }.base64EncodedString()
        let hubBase64 = hubKey.withUnsafeBytes { Data($0) }.base64EncodedString()

        XCTAssertTrue(clientStore.importKeyBase64(strayBase64))
        XCTAssertEqual(clientStore.existingPrimaryKey()?.kid, SyncKeyStore.keyID(for: strayKey))

        XCTAssertTrue(clientStore.importKeyBase64(hubBase64, prefer: true))
        XCTAssertEqual(clientStore.existingPrimaryKey()?.kid, SyncKeyStore.keyID(for: hubKey))
        XCTAssertEqual(clientStore.primaryKey()?.kid, SyncKeyStore.keyID(for: hubKey))
        XCTAssertNotNil(clientStore.key(for: SyncKeyStore.keyID(for: strayKey)))
        XCTAssertNotNil(clientStore.key(for: SyncKeyStore.keyID(for: hubKey)))

        let reloaded = SyncKeyStore(
            read: { stored.isEmpty ? .missing : .found(stored) },
            insert: { _, _ in errSecDuplicateItem },
            allowsGeneration: false,
            preferredKeyStorageKey: "preferred",
            defaults: defaults
        )
        XCTAssertEqual(reloaded.existingPrimaryKey()?.kid, SyncKeyStore.keyID(for: hubKey))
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
        XCTAssertEqual(serverRecord.fields.keys.sorted(), ["v"], "a whole-record kind carries one field, or the service refuses it")
        guard case .object(let sealed)? = serverRecord.fields["v"] else { return XCTFail("the envelope is the one field") }
        XCTAssertEqual(sealed.keys.sorted(), ["kid", "sealed", "updatedAt", "v"])
        XCTAssertNil(sealed["messages"])
        XCTAssertEqual(sealed["v"], .int(1))

        let ipadSource = FakeConversationSyncSource()
        var ipadConfig = SpaceSync.Configuration(device: "ipad", isHub: false, catalog: catalog)
        ipadConfig.debounce = .seconds(3_600)
        let ipadEngine = try SpaceSync(mirror: RecordMirror(), transport: MemoryTransport(server: server, device: "ipad"), config: ipadConfig)
        await ipadEngine.registerAdapter(AssistantConversationAdapter.adapter(ipadSource, crypto: ipadCrypto))
        await ipadEngine.setHubPresence(.seeded([AssistantConversationAdapter.type]))
        await ipadEngine.seed(types: [AssistantConversationAdapter.type])
        await ipadEngine.syncNow(reason: "before-key")
        XCTAssertNil(ipadSource.conversations[conv.syncId], "Conversation must wait until key arrives")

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

    func testDesktopPeerCryptoPerDeviceNoiseIKRevocationAndChunks() throws {
        let macKey = Curve25519.KeyAgreement.PrivateKey()
        let phoneKey = Curve25519.KeyAgreement.PrivateKey()
        let ipadKey = Curve25519.KeyAgreement.PrivateKey()

        let macIdentity = DesktopDeviceIdentity(privateKey: macKey, deviceId: "mac-01")
        let phoneIdentity = DesktopDeviceIdentity(privateKey: phoneKey, deviceId: "phone-01")
        let ipadIdentity = DesktopDeviceIdentity(privateKey: ipadKey, deviceId: "ipad-01")

        let challenge = DesktopCloudRelay.nonce()
        let requestID = DesktopCloudRelay.nonce()
        let request = DesktopPeerLink.Request("assistant.model.v1", payload: "{\"ping\":true}")

        let (phonePayload, phoneSession) = try DesktopPeerCrypto.sealRequest(
            request,
            requestID: requestID,
            challenge: challenge,
            clientPrivateKey: phoneIdentity.privateKey,
            hostPublicKey: macIdentity.publicKey
        )

        let revokedSet: Set<Data> = [ipadIdentity.publicKeyData]
        let authorize: (Data) -> DesktopPeerCrypto.PeerAuthorization = { pub in
            if revokedSet.contains(pub) { return .revoked }
            if pub == phoneIdentity.publicKeyData { return .allowed }
            return .unknown
        }

        let openedPhone = try DesktopPeerCrypto.openRequest(
            DesktopPeerLink.Request.self,
            payload: phonePayload,
            requestID: requestID,
            challenge: challenge,
            hostPrivateKey: macIdentity.privateKey,
            authorize: authorize
        )
        XCTAssertEqual(openedPhone.authorization, .allowed)
        XCTAssertEqual(openedPhone.clientPublicKey, phoneIdentity.publicKeyData)
        XCTAssertEqual(openedPhone.value.operation, "assistant.model.v1")

        let chunk0 = try DesktopPeerCrypto.sealChunk(
            DesktopPeerLink.Response(payload: "Hello", error: nil, kind: "delta"),
            sequence: 0,
            session: openedPhone.session
        )
        let chunk1 = try DesktopPeerCrypto.sealChunk(
            DesktopPeerLink.Response(payload: " world", error: nil, kind: "delta"),
            sequence: 1,
            session: openedPhone.session
        )
        XCTAssertEqual(
            try DesktopPeerCrypto.openChunk(DesktopPeerLink.Response.self, payload: chunk0, expectedSequence: 0, session: phoneSession).payload,
            "Hello"
        )
        XCTAssertThrowsError(
            try DesktopPeerCrypto.openChunk(DesktopPeerLink.Response.self, payload: chunk0, expectedSequence: 1, session: phoneSession)
        ) { error in
            XCTAssertEqual(error as? DesktopPeerCrypto.Failure, .outOfOrderChunk)
        }
        XCTAssertEqual(
            try DesktopPeerCrypto.openChunk(DesktopPeerLink.Response.self, payload: chunk1, expectedSequence: 1, session: phoneSession).payload,
            " world"
        )

        let finalPayload = try DesktopPeerCrypto.sealResponse(
            DesktopPeerLink.Response(payload: "done", error: nil, kind: "final"),
            session: openedPhone.session
        )
        XCTAssertEqual(
            try DesktopPeerCrypto.openResponse(DesktopPeerLink.Response.self, payload: finalPayload, session: phoneSession).payload,
            "done"
        )

        let ipadReqID = DesktopCloudRelay.nonce()
        let (ipadPayload, _) = try DesktopPeerCrypto.sealRequest(
            request,
            requestID: ipadReqID,
            challenge: challenge,
            clientPrivateKey: ipadIdentity.privateKey,
            hostPublicKey: macIdentity.publicKey
        )
        let openedIPad = try DesktopPeerCrypto.openRequest(
            DesktopPeerLink.Request.self,
            payload: ipadPayload,
            requestID: ipadReqID,
            challenge: challenge,
            hostPrivateKey: macIdentity.privateKey,
            authorize: authorize
        )
        XCTAssertEqual(openedIPad.authorization, .revoked)
        XCTAssertEqual(openedIPad.clientPublicKey, ipadIdentity.publicKeyData)

        var tampered = phonePayload
        tampered[tampered.count - 1] ^= 0xff
        XCTAssertThrowsError(
            try DesktopPeerCrypto.openRequest(
                DesktopPeerLink.Request.self,
                payload: tampered,
                requestID: requestID,
                challenge: challenge,
                hostPrivateKey: macIdentity.privateKey,
                authorize: authorize
            )
        )
        XCTAssertThrowsError(
            try DesktopPeerCrypto.openRequest(
                DesktopPeerLink.Request.self,
                payload: phonePayload,
                requestID: requestID,
                challenge: DesktopCloudRelay.nonce(),
                hostPrivateKey: macIdentity.privateKey,
                authorize: authorize
            )
        )

        let secret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let token = DesktopPeerCrypto.enrollmentToken(bootstrapSecret: secret, clientPublicKey: phoneIdentity.publicKeyData, deviceId: phoneIdentity.deviceId)
        XCTAssertTrue(DesktopPeerCrypto.verifyEnrollmentToken(token, bootstrapSecret: secret, clientPublicKey: phoneIdentity.publicKeyData, deviceId: phoneIdentity.deviceId))
        XCTAssertFalse(DesktopPeerCrypto.verifyEnrollmentToken(token, bootstrapSecret: secret, clientPublicKey: ipadIdentity.publicKeyData, deviceId: phoneIdentity.deviceId))
        XCTAssertFalse(DesktopPeerCrypto.verifyEnrollmentToken(token, bootstrapSecret: secret, clientPublicKey: phoneIdentity.publicKeyData, deviceId: ipadIdentity.deviceId))
    }

    func testPairingQRv3AndCloudRelayV2Framing() throws {
        let macKey = Curve25519.KeyAgreement.PrivateKey()
        let phoneKey = Curve25519.KeyAgreement.PrivateKey()
        let secret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }

        let qrWithTS = try XCTUnwrap(DesktopPeerLink.PairingQR(
            hostPublicKey: macKey.publicKey.rawRepresentation,
            bootstrapSecret: secret,
            tailscaleAddress: "100.64.0.12"
        ))
        let parsedWithTS = try XCTUnwrap(DesktopPeerLink.PairingQR(payload: qrWithTS.payload))
        XCTAssertEqual(parsedWithTS, qrWithTS)
        XCTAssertEqual(parsedWithTS.tailscaleAddress, "100.64.0.12")

        let qrNoTS = try XCTUnwrap(DesktopPeerLink.PairingQR(
            hostPublicKey: macKey.publicKey.rawRepresentation,
            bootstrapSecret: secret,
            tailscaleAddress: nil
        ))
        let parsedManual = try XCTUnwrap(DesktopPeerLink.PairingQR(manualCode: qrNoTS.manualCode))
        XCTAssertEqual(parsedManual, qrNoTS)
        XCTAssertNil(parsedManual.tailscaleAddress)

        let id = DesktopCloudRelay.nonce()
        let challenge = DesktopCloudRelay.nonce()
        let req = DesktopPeerLink.Request("desktop.hello.v1", payload: "hello")
        let (reqFrame, clientSession) = try DesktopCloudRelay.sealRequestV2(
            req,
            id: id,
            challenge: challenge,
            clientPrivateKey: phoneKey,
            hostPublicKey: macKey.publicKey
        )
        XCTAssertGreaterThanOrEqual(reqFrame.count, 60)
        XCTAssertNotEqual(reqFrame.first, DesktopPeerCrypto.chunkPrefixByte)

        let opened = try DesktopCloudRelay.openRequestV2(
            frame: reqFrame,
            id: id,
            challenge: challenge,
            hostPrivateKey: macKey
        ) { pub in
            pub == phoneKey.publicKey.rawRepresentation ? .allowed : .unknown
        }
        XCTAssertEqual(opened.authorization, .allowed)
        XCTAssertEqual(opened.value.operation, "desktop.hello.v1")

        let chunkFrame = try DesktopCloudRelay.sealChunkV2(
            DesktopPeerLink.Response(payload: "chunk", error: nil, kind: "delta"),
            id: id,
            sequence: 0,
            session: opened.session
        )
        XCTAssertGreaterThanOrEqual(chunkFrame.count, 61)
        XCTAssertEqual(chunkFrame.first, DesktopPeerCrypto.chunkPrefixByte)
        XCTAssertEqual(
            try DesktopCloudRelay.openChunkV2(frame: chunkFrame, id: id, expectedSequence: 0, session: clientSession).payload,
            "chunk"
        )

        let respFrame = try DesktopCloudRelay.sealResponseV2(
            DesktopPeerLink.Response(payload: "ready", error: nil),
            id: id,
            session: opened.session
        )
        XCTAssertGreaterThanOrEqual(respFrame.count, 60)
        XCTAssertEqual(
            try DesktopCloudRelay.openResponseV2(frame: respFrame, id: id, session: clientSession).payload,
            "ready"
        )
    }

    func testCloudRelayV1AndV2FrameBoundaryErrors() throws {
        func assertInvalidMessage<T>(_ expression: () throws -> T) {
            XCTAssertThrowsError(try expression()) { error in
                guard case .invalidMessage = error as? DesktopPeerLink.Failure else {
                    XCTFail("Expected DesktopPeerLink.Failure.invalidMessage, got \(error)")
                    return
                }
            }
        }

        let pairing = DesktopPeerLink.Pairing()
        let macKey = Curve25519.KeyAgreement.PrivateKey()
        let phoneKey = Curve25519.KeyAgreement.PrivateKey()
        let id = DesktopCloudRelay.nonce()
        let otherID = DesktopCloudRelay.nonce()
        let challenge = DesktopCloudRelay.nonce()
        let invalidID = "bad"
        let uppercaseID = String(repeating: "A", count: 32)
        let invalidChallenge = "not-a-valid-challenge"

        let request = DesktopPeerLink.Request("desktop.hello.v1", payload: "hello")
        let chunk = DesktopPeerLink.Response(payload: "chunk", error: nil, kind: "delta")
        let response = DesktopPeerLink.Response(payload: "ready", error: nil)

        let v1RequestFrame = try DesktopCloudRelay.seal(request, id: id, challenge: challenge, pairing: pairing, response: false)
        let v1ChunkFrame = try DesktopCloudRelay.sealChunk(chunk, id: id, challenge: challenge, pairing: pairing)

        let (v2RequestFrame, clientSession) = try DesktopCloudRelay.sealRequestV2(
            request,
            id: id,
            challenge: challenge,
            clientPrivateKey: phoneKey,
            hostPublicKey: macKey.publicKey
        )
        let openedV2 = try DesktopCloudRelay.openRequestV2(
            frame: v2RequestFrame,
            id: id,
            challenge: challenge,
            hostPrivateKey: macKey
        ) { _ in .allowed }
        let v2ChunkFrame = try DesktopCloudRelay.sealChunkV2(chunk, id: id, sequence: 0, session: openedV2.session)
        let v2ResponseFrame = try DesktopCloudRelay.sealResponseV2(response, id: id, session: openedV2.session)

        for badID in [invalidID, uppercaseID] {
            assertInvalidMessage { try DesktopCloudRelay.seal(request, id: badID, challenge: challenge, pairing: pairing, response: false) }
            assertInvalidMessage { try DesktopCloudRelay.sealChunk(chunk, id: badID, challenge: challenge, pairing: pairing) }
            assertInvalidMessage { try DesktopCloudRelay.open(DesktopPeerLink.Request.self, frame: v1RequestFrame, id: badID, challenge: challenge, pairing: pairing, response: false) }
            assertInvalidMessage { try DesktopCloudRelay.openChunk(frame: v1ChunkFrame, id: badID, challenge: challenge, pairing: pairing) }
            assertInvalidMessage { try DesktopCloudRelay.sealRequestV2(request, id: badID, challenge: challenge, clientPrivateKey: phoneKey, hostPublicKey: macKey.publicKey) }
            assertInvalidMessage { try DesktopCloudRelay.sealResponseV2(response, id: badID, session: openedV2.session) }
            assertInvalidMessage { try DesktopCloudRelay.sealChunkV2(chunk, id: badID, sequence: 0, session: openedV2.session) }
            assertInvalidMessage { try DesktopCloudRelay.openRequestV2(frame: v2RequestFrame, id: badID, challenge: challenge, hostPrivateKey: macKey) { _ in .allowed } }
            assertInvalidMessage { try DesktopCloudRelay.openResponseV2(frame: v2ResponseFrame, id: badID, session: clientSession) }
            assertInvalidMessage { try DesktopCloudRelay.openChunkV2(frame: v2ChunkFrame, id: badID, expectedSequence: 0, session: clientSession) }
        }

        assertInvalidMessage { try DesktopCloudRelay.seal(request, id: id, challenge: invalidChallenge, pairing: pairing, response: false) }
        assertInvalidMessage { try DesktopCloudRelay.sealChunk(chunk, id: id, challenge: invalidChallenge, pairing: pairing) }
        assertInvalidMessage { try DesktopCloudRelay.open(DesktopPeerLink.Request.self, frame: v1RequestFrame, id: id, challenge: invalidChallenge, pairing: pairing, response: false) }
        assertInvalidMessage { try DesktopCloudRelay.openChunk(frame: v1ChunkFrame, id: id, challenge: invalidChallenge, pairing: pairing) }
        assertInvalidMessage { try DesktopCloudRelay.sealRequestV2(request, id: id, challenge: invalidChallenge, clientPrivateKey: phoneKey, hostPublicKey: macKey.publicKey) }
        assertInvalidMessage { try DesktopCloudRelay.openRequestV2(frame: v2RequestFrame, id: id, challenge: invalidChallenge, hostPrivateKey: macKey) { _ in .allowed } }

        assertInvalidMessage { try DesktopCloudRelay.open(DesktopPeerLink.Request.self, frame: v1RequestFrame, id: otherID, challenge: challenge, pairing: pairing, response: false) }
        assertInvalidMessage { try DesktopCloudRelay.openChunk(frame: v1ChunkFrame, id: otherID, challenge: challenge, pairing: pairing) }
        assertInvalidMessage { try DesktopCloudRelay.openRequestV2(frame: v2RequestFrame, id: otherID, challenge: challenge, hostPrivateKey: macKey) { _ in .allowed } }
        assertInvalidMessage { try DesktopCloudRelay.openResponseV2(frame: v2ResponseFrame, id: otherID, session: clientSession) }
        assertInvalidMessage { try DesktopCloudRelay.openChunkV2(frame: v2ChunkFrame, id: otherID, expectedSequence: 0, session: clientSession) }

        var wrongPrefixV1 = v1ChunkFrame
        wrongPrefixV1[0] = 0x2c
        assertInvalidMessage { try DesktopCloudRelay.openChunk(frame: wrongPrefixV1, id: id, challenge: challenge, pairing: pairing) }

        var wrongPrefixV2 = v2ChunkFrame
        wrongPrefixV2[0] = 0x2c
        assertInvalidMessage { try DesktopCloudRelay.openChunkV2(frame: wrongPrefixV2, id: id, expectedSequence: 0, session: clientSession) }

        let undersizedFrame = Data(id.utf8) + Data(repeating: 0, count: 27)
        assertInvalidMessage { try DesktopCloudRelay.open(DesktopPeerLink.Request.self, frame: undersizedFrame, id: id, challenge: challenge, pairing: pairing, response: false) }
        assertInvalidMessage { try DesktopCloudRelay.openRequestV2(frame: undersizedFrame, id: id, challenge: challenge, hostPrivateKey: macKey) { _ in .allowed } }
        assertInvalidMessage { try DesktopCloudRelay.openResponseV2(frame: undersizedFrame, id: id, session: clientSession) }

        let undersizedChunk = Data([DesktopPeerCrypto.chunkPrefixByte]) + Data(id.utf8) + Data(repeating: 0, count: 27)
        assertInvalidMessage { try DesktopCloudRelay.openChunk(frame: undersizedChunk, id: id, challenge: challenge, pairing: pairing) }
        assertInvalidMessage { try DesktopCloudRelay.openChunkV2(frame: undersizedChunk, id: id, expectedSequence: 0, session: clientSession) }

        let oversizedFrame = Data(id.utf8) + Data(repeating: 0, count: DesktopCloudRelay.maximumFrame - 31)
        assertInvalidMessage { try DesktopCloudRelay.open(DesktopPeerLink.Request.self, frame: oversizedFrame, id: id, challenge: challenge, pairing: pairing, response: false) }
        assertInvalidMessage { try DesktopCloudRelay.openRequestV2(frame: oversizedFrame, id: id, challenge: challenge, hostPrivateKey: macKey) { _ in .allowed } }
        assertInvalidMessage { try DesktopCloudRelay.openResponseV2(frame: oversizedFrame, id: id, session: clientSession) }

        let oversizedChunk = Data([DesktopPeerCrypto.chunkPrefixByte]) + Data(id.utf8) + Data(repeating: 0, count: DesktopCloudRelay.maximumFrame - 32)
        assertInvalidMessage { try DesktopCloudRelay.openChunk(frame: oversizedChunk, id: id, challenge: challenge, pairing: pairing) }
        assertInvalidMessage { try DesktopCloudRelay.openChunkV2(frame: oversizedChunk, id: id, expectedSequence: 0, session: clientSession) }

        let hugePayload = String(repeating: "a", count: DesktopCloudRelay.maximumFrame)
        assertInvalidMessage { try DesktopCloudRelay.seal(DesktopPeerLink.Request("desktop.big.v1", payload: hugePayload), id: id, challenge: challenge, pairing: pairing, response: false) }
        assertInvalidMessage { try DesktopCloudRelay.sealChunk(DesktopPeerLink.Response(payload: hugePayload, error: nil, kind: "delta"), id: id, challenge: challenge, pairing: pairing) }
    }

    func testHostOrderTriesTheMacThatLastAnsweredThenTheChosenOneThenTheRest() {
        let hosts = ["study", "kitchen", "office"]

        XCTAssertEqual(DesktopHostOrder.order(hosts, answered: "office", chosen: "kitchen"), ["office", "kitchen", "study"])
        XCTAssertEqual(DesktopHostOrder.order(hosts, answered: nil, chosen: "kitchen"), ["kitchen", "study", "office"])
        XCTAssertEqual(DesktopHostOrder.order(hosts, answered: "gone", chosen: "study"), ["study", "kitchen", "office"])
        XCTAssertEqual(DesktopHostOrder.order(hosts, answered: "study", chosen: "study"), ["study", "kitchen", "office"])
        XCTAssertEqual(DesktopHostOrder.order([], answered: "study", chosen: nil), [])
    }

    func testHostOrderPutsMacsOfferingWhatsAppAheadAndMacsLackingItLast() {
        let hosts = ["study", "kitchen", "office"]

        XCTAssertEqual(DesktopHostOrder.order(hosts, answered: nil, chosen: "study", offering: ["office"], lacking: ["study"]),
                       ["office", "kitchen", "study"])
        XCTAssertEqual(DesktopHostOrder.order(hosts, answered: "study", chosen: nil, offering: [], lacking: ["study"]),
                       ["kitchen", "office", "study"])
        XCTAssertEqual(DesktopHostOrder.order(hosts, answered: "kitchen", chosen: "study", offering: ["office"]),
                       ["kitchen", "office", "study"])
    }

    func testPeerRecordSaysWhetherWhatsAppIsLinkedAndReadsRecordsThatDoNot() throws {
        XCTAssertTrue(DesktopPeerRecord.whatsAppLinked(available: true, account: "one", sessionLost: false))
        XCTAssertFalse(DesktopPeerRecord.whatsAppLinked(available: true, account: "one", sessionLost: true))
        XCTAssertFalse(DesktopPeerRecord.whatsAppLinked(available: true, account: nil, sessionLost: false))
        XCTAssertFalse(DesktopPeerRecord.whatsAppLinked(available: false, account: "one", sessionLost: false))

        var record = DesktopPeerRecord(deviceId: "mac", name: "mac", platform: "macos", role: .host, publicKey: "key", updatedAtMS: 1)
        let older = try JSONDecoder().decode(DesktopPeerRecord.self, from: JSONEncoder().encode(record))
        XCTAssertNil(older.whatsAppLinked)
        record.whatsAppLinked = true
        XCTAssertEqual(try JSONDecoder().decode(DesktopPeerRecord.self, from: JSONEncoder().encode(record)).whatsAppLinked, true)
    }

    func testACallGoesToTheTailscaleAddressOfTheMacItIsFor() {
        let study = "100.64.0.2"
        let office = "100.64.0.3"
        XCTAssertEqual(DesktopHostAddress.away(own: office, configured: study, claimed: [study]), office)
        XCTAssertEqual(DesktopHostAddress.away(own: office, configured: nil, claimed: []), office)
        XCTAssertNil(DesktopHostAddress.away(own: nil, configured: study, claimed: [study]))
        XCTAssertEqual(DesktopHostAddress.away(own: nil, configured: study, claimed: [office]), study)
        XCTAssertEqual(DesktopHostAddress.away(own: "", configured: study, claimed: []), study)
        XCTAssertEqual(DesktopHostAddress.away(own: "192.168.1.20", configured: study, claimed: []), study)
        XCTAssertNil(DesktopHostAddress.away(own: nil, configured: nil, claimed: []))
        XCTAssertNil(DesktopHostAddress.away(own: nil, configured: "192.168.1.20", claimed: []))
    }

    func testEachCallToAMacLogsWhereItFailedOnceAndWhenItAnswersAgain() {
        var journal = LinkCallJournal()
        XCTAssertNil(journal.note("whatsapp.hub.media.v1", host: "Studio", step: "Local network", reason: nil))
        XCTAssertEqual(journal.note("whatsapp.hub.media.v1", host: "Studio", step: "no route", reason: "Can’t reach your Mac."),
                       "whatsapp.hub.media.v1 to Studio failed at no route: Can’t reach your Mac.")
        XCTAssertNil(journal.note("whatsapp.hub.media.v1", host: "Studio", step: "no route", reason: "Can’t reach your Mac."))
        XCTAssertEqual(journal.note("whatsapp.hub.media.v1", host: "Studio", step: "Banana Cloud", reason: "Timed out."),
                       "whatsapp.hub.media.v1 to Studio failed at Banana Cloud: Timed out.")
        XCTAssertEqual(journal.note("whatsapp.hub.key.v1", host: "no Mac", step: "choice", reason: "Can’t reach your Mac."),
                       "whatsapp.hub.key.v1 to no Mac failed at choice: Can’t reach your Mac.")
        XCTAssertEqual(journal.note("whatsapp.hub.media.v1", host: "Studio", step: "Banana Cloud", reason: nil),
                       "whatsapp.hub.media.v1 to Studio answered")
        XCTAssertNil(journal.note("whatsapp.hub.media.v1", host: "Studio", step: "Local network", reason: nil))
    }

    func testAnAbandonedRequestSaysNothingAboutWhetherTheMacCanBeReached() {
        XCTAssertTrue(ReachabilityJournal.saysNothing(CancellationError()))
        XCTAssertTrue(ReachabilityJournal.saysNothing(URLError(.cancelled)))
        XCTAssertFalse(ReachabilityJournal.saysNothing(URLError(.timedOut)))
        XCTAssertFalse(ReachabilityJournal.saysNothing(nil))
        XCTAssertTrue(ReachabilityJournal.saysNothing(POSIXError(.ECANCELED)))
        XCTAssertFalse(ReachabilityJournal.saysNothing(POSIXError(.ECONNREFUSED)))
        XCTAssertTrue(ReachabilityJournal.settled(DesktopPeerLink.Failure.timeout, cancelled: true) is CancellationError)
        XCTAssertTrue(ReachabilityJournal.settled(POSIXError(.ECANCELED), cancelled: false) is CancellationError)
        XCTAssertFalse(ReachabilityJournal.settled(DesktopPeerLink.Failure.timeout, cancelled: false) is CancellationError)
    }

    func testReachabilityJournalSpeaksOnTheFirstFailureAndOnEveryChange() {
        var journal = ReachabilityJournal()

        XCTAssertEqual(journal.note(reachable: false, reason: "timed out", peer: "Mac"), "Mac not reachable: timed out")
        XCTAssertNil(journal.note(reachable: false, reason: "timed out", peer: "Mac"))
        XCTAssertEqual(journal.note(reachable: false, reason: "refused", peer: "Mac"), "Mac not reachable: refused")
        XCTAssertEqual(journal.note(reachable: true, reason: "ignored", peer: "Mac"), "Mac reachable")
        XCTAssertNil(journal.note(reachable: true, peer: "Mac"))
        XCTAssertEqual(journal.note(reachable: false, peer: "Mac"), "Mac not reachable")
    }

    func testHostRetryBacksOffToFiveMinutesAndStartsOverOnceListening() {
        var retry = DesktopHostRetry()

        XCTAssertEqual((0..<8).map { _ in retry.failed() }, [5, 10, 20, 40, 80, 160, 300, 300])
        retry.started()
        XCTAssertEqual(retry.failed(), 5)
    }

    func testHostMemoryKeepsOnlyHostRecordsAndReportsChanges() throws {
        func record(_ id: String, _ role: DesktopPeerRecord.Role) -> DesktopPeerRecord {
            DesktopPeerRecord(deviceId: id, name: id, platform: "test", role: role, publicKey: "key-" + id, updatedAtMS: 1)
        }
        let mac = record("mac", .host)
        let phone = record("phone", .client)
        var memory = DesktopHostMemory()

        XCTAssertTrue(memory.remember(["peer:mac": mac, "peer:phone": phone]))
        XCTAssertEqual(Set(memory.records.keys), ["peer:mac"])
        XCTAssertFalse(memory.remember(["peer:mac": mac, "peer:phone": phone]))

        let restored = try JSONDecoder().decode(DesktopHostMemory.self, from: JSONEncoder().encode(memory))
        XCTAssertEqual(restored, memory)
        XCTAssertEqual(restored.records["peer:mac"], mac)

        XCTAssertTrue(memory.remember(["peer:phone": phone]))
        XCTAssertTrue(memory.records.isEmpty)
    }

    func testDesktopPeerSyncAdapterEndToEndAndRevocation() async throws {
        let catalog = try makeCatalog()
        let entry = try XCTUnwrap(catalog[DesktopPeerSyncAdapter.type])
        XCTAssertEqual(entry.tier, .t1)
        XCTAssertEqual(entry.merge, .whole)
        XCTAssertEqual(entry.writers, .any)
        XCTAssertEqual(entry.seed, .edited)
        XCTAssertTrue(EverythingElseTypes.all.contains(DesktopPeerSyncAdapter.type))
        XCTAssertTrue(LegacyInventory.withoutLegacy.contains(DesktopPeerSyncAdapter.type))

        final class FakePeerSource: DesktopPeerSyncSource {
            var records: [String: DesktopPeerRecord] = [:]
            var missingKeyNoted = false
            var removed: [String] = []

            func syncSnapshotDesktopPeers() -> [String: DesktopPeerRecord] { records }
            func adoptSyncedDesktopPeers(_ incoming: [(id: String, record: DesktopPeerRecord)]) -> [String: SyncApplied] {
                var result: [String: SyncApplied] = [:]
                for (id, record) in incoming {
                    records[id] = record
                    result[id] = .taken
                }
                return result
            }
            func removeSyncedDesktopPeers(_ ids: [String]) {
                removed.append(contentsOf: ids)
                for id in ids { records.removeValue(forKey: id) }
            }
            func noteMissingDesktopPeerSyncKey() { missingKeyNoted = true }
        }

        let server = MemorySyncServer(catalog: catalog)
        server.hubDevices = ["phone-01"]

        let sharedKey = SymmetricKey(size: .bits256)
        let macCrypto = DesktopPeerSyncCrypto(key: sharedKey)
        let ipadCrypto = DesktopPeerSyncCrypto(keys: [])

        let macPub = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        let phonePub = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        let ipadPub = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation.base64EncodedString()

        let macRecord = DesktopPeerRecord(
            deviceId: "mac-01",
            name: "Noor's Mac",
            platform: "macos",
            role: .host,
            publicKey: macPub,
            serviceName: DesktopDeviceIdentity.serviceName(for: Data(base64Encoded: macPub)!),
            tailscaleAddress: "100.64.0.10",
            hostingEnabled: true,
            revokedDeviceIDs: [],
            revokedPublicKeys: [],
            updatedAtMS: 1_760_200_000_000
        )
        let macID = DesktopPeerSyncAdapter.recordID(for: "mac-01")
        let macSource = FakePeerSource()
        macSource.records[macID] = macRecord

        var macConfig = SpaceSync.Configuration(device: "mac-01", isHub: false, catalog: catalog)
        macConfig.debounce = .seconds(3_600)
        let macEngine = try SpaceSync(mirror: RecordMirror(), transport: MemoryTransport(server: server, device: "mac-01"), config: macConfig)
        await macEngine.registerAdapter(DesktopPeerSyncAdapter.adapter(macSource, crypto: macCrypto))
        await macEngine.setHubPresence(.seeded([DesktopPeerSyncAdapter.type]))
        await macEngine.seed(types: [DesktopPeerSyncAdapter.type])
        await macEngine.syncNow(reason: "mac-host-publish")

        let serverHost = try XCTUnwrap(server.record(DesktopPeerSyncAdapter.type, macID))
        XCTAssertEqual(serverHost.fields.keys.sorted(), ["v"])
        let encodedServerHost = String(decoding: try JSONEncoder().encode(serverHost.fields), as: UTF8.self)
        XCTAssertFalse(encodedServerHost.contains("Noor's Mac"))
        XCTAssertFalse(encodedServerHost.contains("100.64.0.10"))
        XCTAssertFalse(encodedServerHost.contains(macPub))

        let ipadSource = FakePeerSource()
        var ipadConfig = SpaceSync.Configuration(device: "ipad-01", isHub: false, catalog: catalog)
        ipadConfig.debounce = .seconds(3_600)
        let ipadEngine = try SpaceSync(mirror: RecordMirror(), transport: MemoryTransport(server: server, device: "ipad-01"), config: ipadConfig)
        await ipadEngine.registerAdapter(DesktopPeerSyncAdapter.adapter(ipadSource, crypto: ipadCrypto))
        await ipadEngine.setHubPresence(.seeded([DesktopPeerSyncAdapter.type]))
        await ipadEngine.seed(types: [DesktopPeerSyncAdapter.type])
        await ipadEngine.syncNow(reason: "ipad-before-key")
        XCTAssertTrue(ipadSource.missingKeyNoted)
        XCTAssertNil(ipadSource.records[macID])

        ipadCrypto.registerTestKey(sharedKey)
        await ipadEngine.replay(types: [DesktopPeerSyncAdapter.type])
        XCTAssertEqual(ipadSource.records[macID], macRecord)

        let phoneRecord = DesktopPeerRecord(
            deviceId: "phone-01",
            name: "Noor's iPhone",
            platform: "iphone",
            role: .client,
            publicKey: phonePub,
            serviceName: nil,
            tailscaleAddress: nil,
            hostingEnabled: nil,
            revokedDeviceIDs: nil,
            revokedPublicKeys: nil,
            updatedAtMS: 1_760_200_005_000
        )
        let phoneID = DesktopPeerSyncAdapter.recordID(for: "phone-01")
        let phoneSource = FakePeerSource()
        phoneSource.records[phoneID] = phoneRecord
        var phoneConfig = SpaceSync.Configuration(device: "phone-01", isHub: true, catalog: catalog)
        phoneConfig.debounce = .seconds(3_600)
        let phoneEngine = try SpaceSync(mirror: RecordMirror(), transport: MemoryTransport(server: server, device: "phone-01"), config: phoneConfig)
        await phoneEngine.registerAdapter(DesktopPeerSyncAdapter.adapter(phoneSource, crypto: DesktopPeerSyncCrypto(key: sharedKey)))
        await phoneEngine.setHubPresence(.seeded([DesktopPeerSyncAdapter.type]))
        await phoneEngine.seed(types: [DesktopPeerSyncAdapter.type])
        await phoneEngine.syncNow(reason: "phone-publish")

        await macEngine.syncNow(reason: "mac-sees-phone")
        XCTAssertEqual(macSource.records[phoneID], phoneRecord)

        var updatedMac = macRecord
        updatedMac.revokedDeviceIDs = ["ipad-01"]
        updatedMac.revokedPublicKeys = [ipadPub]
        updatedMac.updatedAtMS = 1_760_200_010_000
        macSource.records[macID] = updatedMac
        macEngine.changed(type: DesktopPeerSyncAdapter.type, ids: [macID])
        await macEngine.syncNow(reason: "mac-revokes-ipad")

        await ipadEngine.syncNow(reason: "ipad-receives-revocation")
        XCTAssertEqual(ipadSource.records[macID]?.revokedDeviceIDs, ["ipad-01"])
        XCTAssertEqual(ipadSource.records[macID]?.revokedPublicKeys, [ipadPub])
    }
}
