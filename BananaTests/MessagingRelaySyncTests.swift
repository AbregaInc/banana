import CryptoKit
import XCTest

@MainActor
private final class FakeMessagingRelaySyncSource: MessagingRelaySyncSource {
    var states: [String: MessagingRelayState] = [:]
    var threads: [String: MessagingRelayThread] = [:]
    var actions: [String: MessagingRelayAction] = [:]
    var removed: [(type: String, ids: [String])] = []
    var missingKeyNoted = false

    func syncSnapshotMessagingStates() -> [String: MessagingRelayState] { states }
    func syncSnapshotMessagingThreads() -> [String: MessagingRelayThread] { threads }
    func syncSnapshotMessagingActions() -> [String: MessagingRelayAction] { actions }

    func adoptSyncedMessagingStates(_ incoming: [(id: String, state: MessagingRelayState)]) -> [String: SyncApplied] {
        var result: [String: SyncApplied] = [:]
        for (id, value) in incoming {
            states[id] = value
            result[id] = .taken
        }
        return result
    }

    func adoptSyncedMessagingThreads(_ incoming: [(id: String, thread: MessagingRelayThread)]) -> [String: SyncApplied] {
        var result: [String: SyncApplied] = [:]
        for (id, value) in incoming {
            threads[id] = value
            result[id] = .taken
        }
        return result
    }

    func adoptSyncedMessagingActions(_ incoming: [(id: String, action: MessagingRelayAction)]) -> [String: SyncApplied] {
        var result: [String: SyncApplied] = [:]
        for (id, value) in incoming {
            actions[id] = value
            result[id] = .taken
        }
        return result
    }

    func removeSyncedMessagingRecords(type: String, ids: [String]) {
        removed.append((type: type, ids: ids))
        for id in ids {
            switch type {
            case MessagingSyncAdapter.stateType: states.removeValue(forKey: id)
            case MessagingSyncAdapter.threadType: threads.removeValue(forKey: id)
            case MessagingSyncAdapter.actionType: actions.removeValue(forKey: id)
            default: break
            }
        }
    }

    func noteMissingMessagingSyncKey() {
        missingKeyNoted = true
    }
}

@MainActor
final class MessagingRelaySyncTests: XCTestCase {
    private let ownerJID = "15550100001@s.whatsapp.net"
    private let contactJID = "15550100002@s.whatsapp.net"
    private let groupJID = "120363000000000001@g.us"

    func testCryptoRoundTripTamperResistanceAndKeyImport() throws {
        let keyA = SymmetricKey(size: .bits256)
        let keyB = SymmetricKey(size: .bits256)
        let cryptoA = MessagingSyncCrypto(key: keyA)
        let cryptoB = MessagingSyncCrypto(key: keyB)
        let cryptoEmpty = MessagingSyncCrypto(keys: [])

        let sample = MessagingRelayState(
            ownerJID: ownerJID,
            accountID: "acct-test",
            macOnline: true,
            updatedAtMS: 1_760_100_000_000,
            chats: [
                MessagingRelayChat(
                    jid: contactJID,
                    name: "Noor Haddad",
                    title: "Noor Haddad",
                    kind: "dm",
                    lastMessageMS: 1_760_100_000_000,
                    archived: false,
                    unread: true,
                    preview: "Dinner at 7"
                )
            ],
            names: [contactJID: "Noor Haddad"],
            groups: [groupJID: "Family"],
            aliases: [:]
        )

        var refreshed = sample
        refreshed.updatedAtMS += 1
        XCTAssertTrue(sample.hasSameContent(as: refreshed))
        refreshed.macOnline.toggle()
        XCTAssertFalse(sample.hasSameContent(as: refreshed))

        let envelope = try XCTUnwrap(
            cryptoA.seal(
                sample,
                syncType: MessagingSyncAdapter.stateType,
                recordID: MessagingSyncAdapter.whatsAppStateID,
                updatedAt: sample.updatedAtMS
            )
        )
        XCTAssertFalse(envelope.sealed.contains("Dinner at 7"))
        XCTAssertFalse(envelope.sealed.contains("Noor Haddad"))
        XCTAssertFalse(envelope.sealed.contains(ownerJID))

        let wrongAAD = cryptoA.open(
            MessagingRelayState.self,
            envelope: envelope,
            syncType: MessagingSyncAdapter.threadType,
            recordID: MessagingSyncAdapter.whatsAppStateID
        )
        XCTAssertEqual(wrongAAD, .invalid)

        let wrongRecordID = cryptoA.open(
            MessagingRelayState.self,
            envelope: envelope,
            syncType: MessagingSyncAdapter.stateType,
            recordID: "other-id"
        )
        XCTAssertEqual(wrongRecordID, .invalid)

        var tampered = envelope
        var bytes = try XCTUnwrap(Data(base64Encoded: tampered.sealed))
        bytes[bytes.count - 1] ^= 0xff
        tampered.sealed = bytes.base64EncodedString()
        XCTAssertEqual(
            cryptoA.open(
                MessagingRelayState.self,
                envelope: tampered,
                syncType: MessagingSyncAdapter.stateType,
                recordID: MessagingSyncAdapter.whatsAppStateID
            ),
            .invalid
        )

        XCTAssertEqual(
            cryptoB.open(
                MessagingRelayState.self,
                envelope: envelope,
                syncType: MessagingSyncAdapter.stateType,
                recordID: MessagingSyncAdapter.whatsAppStateID
            ),
            .missingKey
        )

        XCTAssertEqual(
            cryptoEmpty.open(
                MessagingRelayState.self,
                envelope: envelope,
                syncType: MessagingSyncAdapter.stateType,
                recordID: MessagingSyncAdapter.whatsAppStateID
            ),
            .missingKey
        )

        let exported = try XCTUnwrap(cryptoA.exportPrimaryKeyBase64())
        XCTAssertTrue(cryptoEmpty.importKeyBase64(exported))
        XCTAssertEqual(
            cryptoEmpty.open(
                MessagingRelayState.self,
                envelope: envelope,
                syncType: MessagingSyncAdapter.stateType,
                recordID: MessagingSyncAdapter.whatsAppStateID
            ),
            .ok(sample)
        )
    }

    func testOpaqueHashedThreadIDsAndPayloadCaps() throws {
        let idLower = MessagingSyncAdapter.threadRecordID(ownerJID: ownerJID, chatJID: contactJID)
        let idUpper = MessagingSyncAdapter.threadRecordID(ownerJID: ownerJID.uppercased(), chatJID: contactJID.uppercased())
        XCTAssertEqual(idLower, idUpper)
        XCTAssertTrue(idLower.hasPrefix("wa:"))
        XCTAssertFalse(idLower.contains("15550100001"))
        XCTAssertFalse(idLower.contains("15550100002"))

        var manyChats: [MessagingRelayChat] = []
        for idx in 0..<80 {
            manyChats.append(
                MessagingRelayChat(
                    jid: "1555010\(String(format: "%04d", idx))@s.whatsapp.net",
                    name: "Contact \(idx)",
                    title: "Contact \(idx)",
                    kind: "dm",
                    lastMessageMS: Int64(1_760_000_000_000 + idx),
                    archived: false,
                    unread: false,
                    preview: String(repeating: "x", count: 400)
                )
            )
        }
        let wideState = MessagingRelayState(
            ownerJID: ownerJID,
            accountID: "acct",
            macOnline: true,
            updatedAtMS: 1_760_100_000_000,
            chats: manyChats,
            names: [:],
            groups: [:],
            aliases: [:]
        )
        let cappedState = wideState.capped(maxChats: 40, maxBytes: 15_000)
        XCTAssertLessThanOrEqual(cappedState.chats.count, 40)
        XCTAssertEqual(cappedState.chats.first?.lastMessageMS, 1_760_000_000_079)
        let stateBytes = try JSONEncoder().encode(cappedState)
        XCTAssertLessThanOrEqual(stateBytes.count, 15_000)

        var manyMessages: [MessagingRelayMessage] = []
        for idx in 0..<70 {
            manyMessages.append(
                MessagingRelayMessage(
                    chatJID: groupJID,
                    msgID: "msg-\(idx)",
                    senderName: "Noor Haddad",
                    senderJID: contactJID,
                    timestampMS: Int64(1_760_000_000_000 + idx * 1_000),
                    chatName: "Family",
                    quotedMsgID: nil,
                    quotedSenderJID: nil,
                    mediaCaption: nil,
                    filename: nil,
                    reactionToID: nil,
                    reactionEmoji: nil,
                    fromMe: idx.isMultiple(of: 2),
                    displayText: "Message \(idx) " + String(repeating: "abc ", count: 20),
                    text: "Message \(idx)",
                    mediaType: "",
                    revoked: false,
                    deletedForMe: false,
                    location: nil,
                    pollTarget: nil,
                    poll: nil,
                    archiveNotice: nil,
                    payloadKind: nil,
                    buttons: nil,
                    readBy: nil,
                    deliveredTo: nil,
                    edited: nil,
                    isForwarded: nil,
                    mentions: nil
                )
            )
        }
        let longThread = MessagingRelayThread(
            ownerJID: ownerJID,
            chatJID: groupJID,
            updatedAtMS: 1_760_100_000_000,
            hasEarlierOnMac: false,
            messages: manyMessages
        )
        let cappedThread = longThread.capped(maxMessages: 45, maxBytes: 12_000)
        XCTAssertLessThanOrEqual(cappedThread.messages.count, 45)
        XCTAssertEqual(cappedThread.messages.last?.msgID, "msg-69")
        let threadBytes = try JSONEncoder().encode(cappedThread)
        XCTAssertLessThanOrEqual(threadBytes.count, 12_000)
    }

    func testDeliveryJoinsLiveAndCloudAndKeepsInterruptedSendsUnconfirmed() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let deliveries = MessagingRelayDeliveries(file: file)
        let action = MessagingRelayAction(
            id: "same-action", ownerJID: ownerJID, kind: .send, chatJID: groupJID, text: "Yes",
            createdAtMS: 1, updatedAtMS: 1, status: .pending
        )
        let owner = ownerJID
        var dispatches = 0
        var suspended: CheckedContinuation<Void, Never>?
        let dispatch: @MainActor () async -> MessagingRelayAction = {
            dispatches += 1
            if dispatches == 1 {
                await withCheckedContinuation { suspended = $0 }
            }
            var sent = action
            sent.status = .done
            sent.messageID = "server-1"
            return sent
        }
        let rejected = try await deliveries.execute(action, owner: contactJID) {
            XCTFail("A relinked account must not dispatch the previous owner's action")
            return action
        }
        XCTAssertEqual(rejected.status, .failed)
        let live = Task { try await deliveries.execute(action, owner: owner, dispatch: dispatch) }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        while suspended == nil, clock.now < deadline { await Task.yield() }
        let release = try XCTUnwrap(suspended)
        let restarted = MessagingRelayDeliveries(file: file)
        let uncertain = try await restarted.execute(action, owner: owner, dispatch: dispatch)
        XCTAssertEqual(uncertain.deliveryUnconfirmed, true)
        Task { release.resume() }
        let second = try await deliveries.execute(action, owner: owner, dispatch: dispatch)
        let first = try await live.value
        XCTAssertEqual(first.messageID, "server-1")
        XCTAssertEqual(first, second)
        let replay = try await MessagingRelayDeliveries(file: file).execute(action, owner: owner, dispatch: dispatch)
        XCTAssertEqual(replay, first)
        XCTAssertEqual(dispatches, 1)
    }

    func testRelinkedCloudCopyKeepsTheOriginalReceiptAndRefreshesOnlyOnce() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let deliveries = MessagingRelayDeliveries(file: file)
        let action = MessagingRelayAction(
            id: "relinked", ownerJID: ownerJID, kind: .send, chatJID: groupJID, text: "Yes",
            createdAtMS: 1, updatedAtMS: 1, status: .pending
        )
        var refreshes = 0
        let refresh: @MainActor () -> Void = { refreshes += 1 }
        let original = try await deliveries.execute(action, owner: ownerJID, afterDelivery: refresh) {
            var receipt = action
            receipt.status = .done
            receipt.messageID = "confirmed"
            return receipt
        }
        for host in [deliveries, MessagingRelayDeliveries(file: file)] {
            let replay = try await host.execute(action, owner: contactJID, afterDelivery: refresh) {
                XCTFail("A linked account cannot dispatch another owner's send")
                return action
            }
            XCTAssertEqual(replay, original)
        }
        XCTAssertEqual(refreshes, 1)
        let missing = action.missingReceipt(error: "Store unavailable")
        XCTAssertEqual(missing.status, .failed)
        XCTAssertEqual(missing.deliveryUnconfirmed, true)
        var read = action
        read.kind = .read
        XCTAssertEqual(read.missingReceipt(error: "Store unavailable").error, "Store unavailable")
    }

    func testRelayCacheSeparatesOwnersAndIgnoresFreshnessOnlyChanges() throws {
        var cache = MessagingRelayThreadCache()
        var thread = MessagingRelayThread(
            ownerJID: ownerJID, chatJID: groupJID, updatedAtMS: 1, hasEarlierOnMac: false, messages: []
        )
        XCTAssertTrue(cache.adopt(thread))
        let disk = try JSONEncoder().encode(thread)
        var other = thread
        other.ownerJID = contactJID
        other.hasEarlierOnMac = true
        XCTAssertTrue(cache.adopt(other))
        var reloaded = MessagingRelayThreadCache()
        XCTAssertTrue(reloaded.adopt(other))
        XCTAssertTrue(reloaded.adopt(try JSONDecoder().decode(MessagingRelayThread.self, from: disk)))
        XCTAssertEqual(reloaded.threads(owner: contactJID)[groupJID], other)
        XCTAssertEqual(reloaded.threads(owner: ownerJID)[groupJID], thread)
        XCTAssertTrue(reloaded.threads(owner: "unlinked").isEmpty)
        var previous = thread
        var oldWrites = 0
        var newWrites = 0
        for time in 2...9 {
            thread.updatedAtMS = Int64(time)
            if previous != thread { oldWrites += 1 }
            previous = thread
            if cache.adopt(thread) { newWrites += 1 }
        }
        XCTAssertEqual(oldWrites, 8)
        XCTAssertEqual(newWrites, 0)
        thread.hasEarlierOnMac = true
        thread.updatedAtMS = 8
        XCTAssertFalse(cache.adopt(thread))
        thread.updatedAtMS = 10
        XCTAssertTrue(cache.adopt(thread))
    }

    func testSpaceSyncEndToEndKeyHandoffActionsAndDowngradePurge() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "DataCatalog", withExtension: "json"))
        let catalog = try DataCatalog.decode(Data(contentsOf: url))

        for type in MessagingSyncAdapter.allTypes {
            let entry = try XCTUnwrap(catalog[type])
            XCTAssertEqual(entry.tier, .t1)
            XCTAssertEqual(entry.merge, .whole)
            XCTAssertEqual(entry.writers, .any)
            XCTAssertEqual(entry.seed, .edited)
            XCTAssertTrue(EverythingElseTypes.all.contains(type))
            XCTAssertTrue(LegacyInventory.withoutLegacy.contains(type))
        }

        let server = MemorySyncServer(catalog: catalog)
        server.hubDevices = ["phone"]

        let sharedKey = SymmetricKey(size: .bits256)
        let macCrypto = MessagingSyncCrypto(key: sharedKey)
        let iosCrypto = MessagingSyncCrypto(keys: [])

        let macSource = FakeMessagingRelaySyncSource()
        let state = MessagingRelayState(
            ownerJID: ownerJID,
            accountID: "acct-mac",
            macOnline: true,
            updatedAtMS: 1_760_100_000_000,
            chats: [
                MessagingRelayChat(
                    jid: contactJID,
                    name: "Noor Haddad",
                    title: "Noor Haddad",
                    kind: "dm",
                    lastMessageMS: 1_760_100_000_000,
                    archived: false,
                    unread: true,
                    preview: "Dinner at 7"
                )
            ],
            names: [contactJID: "Noor Haddad"],
            groups: [:],
            aliases: [:]
        )
        let threadID = MessagingSyncAdapter.threadRecordID(ownerJID: ownerJID, chatJID: contactJID)
        let thread = MessagingRelayThread(
            ownerJID: ownerJID,
            chatJID: contactJID,
            updatedAtMS: 1_760_100_000_000,
            hasEarlierOnMac: true,
            messages: [
                MessagingRelayMessage(
                    chatJID: contactJID,
                    msgID: "m1",
                    senderName: "Noor Haddad",
                    senderJID: contactJID,
                    timestampMS: 1_760_100_000_000,
                    chatName: "Noor Haddad",
                    quotedMsgID: nil,
                    quotedSenderJID: nil,
                    mediaCaption: nil,
                    filename: nil,
                    reactionToID: nil,
                    reactionEmoji: nil,
                    fromMe: false,
                    displayText: "Dinner at 7",
                    text: "Dinner at 7",
                    mediaType: "",
                    revoked: false,
                    deletedForMe: false,
                    location: nil,
                    pollTarget: nil,
                    poll: nil,
                    archiveNotice: nil,
                    payloadKind: nil,
                    buttons: nil,
                    readBy: nil,
                    deliveredTo: nil,
                    edited: nil,
                    isForwarded: nil,
                    mentions: nil
                )
            ]
        )

        macSource.states[MessagingSyncAdapter.whatsAppStateID] = state
        macSource.threads[threadID] = thread

        var macConfig = SpaceSync.Configuration(device: "macos", isHub: false, catalog: catalog)
        macConfig.debounce = .seconds(3_600)
        let macEngine = try SpaceSync(mirror: RecordMirror(), transport: MemoryTransport(server: server, device: "macos"), config: macConfig)
        await macEngine.registerAdapter(MessagingSyncAdapter.adapter(macSource, crypto: macCrypto))
        await macEngine.setHubPresence(.seeded(Set(MessagingSyncAdapter.allTypes)))
        await macEngine.seed(types: MessagingSyncAdapter.allTypes)
        await macEngine.syncNow(reason: "mac-publish")

        let serverState = try XCTUnwrap(server.record(MessagingSyncAdapter.stateType, MessagingSyncAdapter.whatsAppStateID))
        XCTAssertEqual(serverState.fields.keys.sorted(), ["v"])
        let serverThread = try XCTUnwrap(server.record(MessagingSyncAdapter.threadType, threadID))
        XCTAssertEqual(serverThread.fields.keys.sorted(), ["v"])

        let serializedState = String(decoding: try JSONEncoder().encode(serverState.fields), as: UTF8.self)
        let serializedThread = String(decoding: try JSONEncoder().encode(serverThread.fields), as: UTF8.self)
        XCTAssertFalse(serializedState.contains("Noor Haddad"))
        XCTAssertFalse(serializedState.contains("15550100001"))
        XCTAssertFalse(serializedThread.contains("Dinner at 7"))
        XCTAssertFalse(serializedThread.contains("15550100002"))

        let iosSource = FakeMessagingRelaySyncSource()
        var iosConfig = SpaceSync.Configuration(device: "phone", isHub: true, catalog: catalog)
        iosConfig.debounce = .seconds(3_600)
        let iosEngine = try SpaceSync(mirror: RecordMirror(), transport: MemoryTransport(server: server, device: "phone"), config: iosConfig)
        await iosEngine.registerAdapter(MessagingSyncAdapter.adapter(iosSource, crypto: iosCrypto))
        await iosEngine.setHubPresence(.seeded(Set(MessagingSyncAdapter.allTypes)))
        await iosEngine.seed(types: MessagingSyncAdapter.allTypes)
        await iosEngine.syncNow(reason: "before-key")

        XCTAssertTrue(iosSource.missingKeyNoted)
        XCTAssertNil(iosSource.states[MessagingSyncAdapter.whatsAppStateID])
        XCTAssertNil(iosSource.threads[threadID])

        iosCrypto.registerTestKey(sharedKey)
        await iosEngine.replay(types: MessagingSyncAdapter.allTypes)
        XCTAssertEqual(iosSource.states[MessagingSyncAdapter.whatsAppStateID], state)
        XCTAssertEqual(iosSource.threads[threadID], thread)

        let action = MessagingRelayAction(
            id: "act-1",
            ownerJID: ownerJID,
            kind: .send,
            chatJID: contactJID,
            text: "See you at 7",
            messageID: nil,
            senderJID: nil,
            options: nil,
            createdAtMS: 1_760_100_005_000,
            updatedAtMS: 1_760_100_005_000,
            status: .pending,
            error: nil
        )
        let actionRecordID = MessagingSyncAdapter.actionRecordID(action.id)
        iosSource.actions[actionRecordID] = action
        iosEngine.changed(type: MessagingSyncAdapter.actionType, ids: [actionRecordID])
        await iosEngine.syncNow(reason: "queue-action")

        await macEngine.syncNow(reason: "mac-pull-action")
        XCTAssertEqual(macSource.actions[actionRecordID], action)

        var receipt = action
        receipt.status = .done
        receipt.updatedAtMS = 1_760_100_010_000
        macSource.actions[actionRecordID] = receipt
        macEngine.changed(type: MessagingSyncAdapter.actionType, ids: [actionRecordID])
        await macEngine.syncNow(reason: "mac-receipt")

        await iosEngine.syncNow(reason: "ios-pull-receipt")
        XCTAssertEqual(iosSource.actions[actionRecordID]?.status, .done)

        let cancelledAction = MessagingRelayAction(
            id: "act-2",
            ownerJID: ownerJID,
            kind: .send,
            chatJID: contactJID,
            text: "Never mind",
            messageID: nil,
            senderJID: nil,
            options: nil,
            createdAtMS: 1_760_100_011_000,
            updatedAtMS: 1_760_100_011_000,
            status: .pending,
            error: nil
        )
        let cancelledID = MessagingSyncAdapter.actionRecordID(cancelledAction.id)
        iosSource.actions[cancelledID] = cancelledAction
        iosEngine.changed(type: MessagingSyncAdapter.actionType, ids: [cancelledID])
        await iosEngine.syncNow(reason: "queue-second")
        await macEngine.syncNow(reason: "mac-sees-second")
        XCTAssertEqual(macSource.actions[cancelledID]?.status, .pending)

        iosSource.actions.removeValue(forKey: cancelledID)
        iosEngine.deleted(type: MessagingSyncAdapter.actionType, ids: [cancelledID])
        await iosEngine.syncNow(reason: "cancel-second")
        XCTAssertNotNil(server.record(MessagingSyncAdapter.actionType, cancelledID)?.deleted)
        await macEngine.syncNow(reason: "mac-sees-cancel")
        XCTAssertNil(macSource.actions[cancelledID])

        macSource.states.removeAll()
        macSource.threads.removeAll()
        macSource.actions.removeAll()
        macEngine.deleted(type: MessagingSyncAdapter.stateType, ids: [MessagingSyncAdapter.whatsAppStateID])
        macEngine.deleted(type: MessagingSyncAdapter.threadType, ids: [threadID])
        macEngine.deleted(type: MessagingSyncAdapter.actionType, ids: [actionRecordID])
        await macEngine.syncNow(reason: "downgrade-mode-a")

        XCTAssertNotNil(server.record(MessagingSyncAdapter.stateType, MessagingSyncAdapter.whatsAppStateID)?.deleted)
        XCTAssertNotNil(server.record(MessagingSyncAdapter.threadType, threadID)?.deleted)
        XCTAssertNotNil(server.record(MessagingSyncAdapter.actionType, actionRecordID)?.deleted)

        await iosEngine.syncNow(reason: "ios-observes-purge")
        XCTAssertTrue(iosSource.removed.contains { $0.type == MessagingSyncAdapter.stateType && $0.ids.contains(MessagingSyncAdapter.whatsAppStateID) })
        XCTAssertTrue(iosSource.removed.contains { $0.type == MessagingSyncAdapter.threadType && $0.ids.contains(threadID) })
    }

    func testClientSyncCryptoAvoidsLocalKeyGenerationAndPrefersMacHubKey() throws {
        var stored: [Data] = []
        var inserts = 0
        let suiteName = "MessagingRelaySyncClientTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let clientCrypto = MessagingSyncCrypto(
            read: { stored.isEmpty ? .missing : .found(stored) },
            insert: { _, bytes in
                inserts += 1
                stored.append(bytes)
                return errSecSuccess
            },
            allowsGeneration: false,
            preferredKeyStorageKey: "messaging.sync.preferredKeyID",
            defaults: defaults
        )

        XCTAssertFalse(clientCrypto.hasExistingKey())
        XCTAssertFalse(clientCrypto.canSeal())
        XCTAssertEqual(inserts, 0)

        let strayKey = SymmetricKey(data: Data(repeating: 0x01, count: 32))
        var hubBytes = Data(repeating: 0xfe, count: 32)
        var hubKey = SymmetricKey(data: hubBytes)
        while MessagingSyncCrypto.keyID(for: strayKey) >= MessagingSyncCrypto.keyID(for: hubKey) {
            hubBytes[0] &-= 1
            hubKey = SymmetricKey(data: hubBytes)
        }
        let macCrypto = MessagingSyncCrypto(key: hubKey)
        let exported = try XCTUnwrap(macCrypto.exportPrimaryKeyBase64())

        XCTAssertTrue(clientCrypto.importKeyBase64(strayKey.withUnsafeBytes { Data($0) }.base64EncodedString()))
        XCTAssertTrue(clientCrypto.importKeyBase64(exported, prefer: true))

        let state = MessagingRelayState(
            ownerJID: ownerJID,
            accountID: "acct-mac",
            macOnline: true,
            updatedAtMS: 1_760_100_000_000,
            chats: [],
            names: [:],
            groups: [:],
            aliases: [:]
        )
        let sealedFromMac = try XCTUnwrap(
            macCrypto.seal(
                state,
                syncType: MessagingSyncAdapter.stateType,
                recordID: MessagingSyncAdapter.whatsAppStateID,
                updatedAt: state.updatedAtMS
            )
        )
        XCTAssertEqual(
            clientCrypto.open(
                MessagingRelayState.self,
                envelope: sealedFromMac,
                syncType: MessagingSyncAdapter.stateType,
                recordID: MessagingSyncAdapter.whatsAppStateID
            ),
            .ok(state)
        )

        let action = MessagingRelayAction(
            id: "act-prefer-hub",
            ownerJID: ownerJID,
            kind: .archive,
            chatJID: contactJID,
            text: nil,
            messageID: nil,
            senderJID: nil,
            options: nil,
            createdAtMS: 1_760_100_001_000,
            updatedAtMS: 1_760_100_001_000,
            status: .pending,
            error: nil
        )
        let sealedFromClient = try XCTUnwrap(
            clientCrypto.seal(
                action,
                syncType: MessagingSyncAdapter.actionType,
                recordID: MessagingSyncAdapter.actionRecordID(action.id),
                updatedAt: action.updatedAtMS
            )
        )
        XCTAssertEqual(sealedFromClient.kid, MessagingSyncCrypto.keyID(for: hubKey))
        XCTAssertEqual(
            macCrypto.open(
                MessagingRelayAction.self,
                envelope: sealedFromClient,
                syncType: MessagingSyncAdapter.actionType,
                recordID: MessagingSyncAdapter.actionRecordID(action.id)
            ),
            .ok(action)
        )
    }
}
