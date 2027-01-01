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
private final class ClaimingHost: MessagingRelaySyncSource {
    let device: String
    let engine: SpaceSync
    var records: [String: MessagingRelayAction] = [:]
    var executed: [MessagingRelayAction] = []
    var published: [String] = []
    var nowMS: Int64 = 1_760_100_000_000
    var pauses: [Duration] = []
    var onPause: @MainActor (ClaimingHost, Duration) async -> Bool = { host, duration in
        host.nowMS += Int64(duration.components.seconds) * 1_000
        await Task.yield()
        return host.pauses.count < 20
    }
    private(set) var claims: MessagingRelayClaims!

    init(device: String, owner: String?, server: MemorySyncServer, catalog: DataCatalog, crypto: MessagingSyncCrypto) async throws {
        self.device = device
        var config = SpaceSync.Configuration(device: device, isHub: false, catalog: catalog)
        config.debounce = .seconds(3_600)
        engine = try SpaceSync(mirror: RecordMirror(), transport: MemoryTransport(server: server, device: device), config: config)
        let type = MessagingSyncAdapter.actionType
        let engine = self.engine
        claims = MessagingRelayClaims(.init(
            device: device,
            now: { [unowned self] in self.nowMS },
            owner: { owner },
            settled: { _ in nil },
            publish: { [unowned self] id, action in
                self.records[id] = action
                self.published.append(id)
                engine.changed(type: type, ids: [id])
            },
            withdraw: { [unowned self] ids in
                ids.forEach { self.records[$0] = nil }
                engine.deleted(type: type, ids: ids)
            },
            exchange: { sent in await engine.exchange(type: type, sent: sent, reason: "claim") },
            execute: { [unowned self] action in
                self.executed.append(action)
                var receipt = action
                receipt.status = .done
                receipt.messageID = "sent-by-" + device
                receipt.updatedAtMS = self.nowMS
                return receipt
            },
            pause: { [unowned self] duration in
                self.pauses.append(duration)
                return await self.onPause(self, duration)
            }
        ))
        await engine.registerAdapter(MessagingSyncAdapter.adapter(self, crypto: crypto))
        await engine.setHubPresence(.seeded(Set(MessagingSyncAdapter.allTypes)))
        await engine.seed(types: MessagingSyncAdapter.allTypes)
    }

    func syncSnapshotMessagingStates() -> [String: MessagingRelayState] { [:] }
    func syncSnapshotMessagingThreads() -> [String: MessagingRelayThread] { [:] }
    func syncSnapshotMessagingActions() -> [String: MessagingRelayAction] { records }
    func adoptSyncedMessagingStates(_ incoming: [(id: String, state: MessagingRelayState)]) -> [String: SyncApplied] { [:] }
    func adoptSyncedMessagingThreads(_ incoming: [(id: String, thread: MessagingRelayThread)]) -> [String: SyncApplied] { [:] }

    func adoptSyncedMessagingActions(_ incoming: [(id: String, action: MessagingRelayAction)]) -> [String: SyncApplied] {
        for (id, action) in incoming { claims.adopt(recordID: id, action: action) }
        return [:]
    }

    func removeSyncedMessagingRecords(type: String, ids: [String]) {
        ids.forEach { records[$0] = nil }
        claims.remove(recordIDs: ids)
    }

    func noteMissingMessagingSyncKey() {}

    func settle() async {
        let deadline = ContinuousClock.now + .seconds(20)
        while !claims.isIdle, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        await engine.syncNow(reason: "settle")
    }
}

@MainActor
final class MessagingRelaySyncTests: XCTestCase {
    private let ownerJID = "15550100001@s.whatsapp.net"
    private let contactJID = "15550100002@s.whatsapp.net"
    private let groupJID = "120363000000000001@g.us"

    private func listing(_ count: Int, unread: Set<Int> = [], preview: Int = 10) -> [MessagingRelayChat] {
        (0..<count).map { index in
            MessagingRelayChat(jid: "1555010\(String(format: "%04d", index))@s.whatsapp.net", name: "", title: "Contact \(index)", kind: "dm",
                               lastMessageMS: Int64(1_760_000_000_000 + index), archived: false, unread: unread.contains(index),
                               preview: String(repeating: "x", count: preview))
        }
    }

    private func relayState(_ chats: [MessagingRelayChat], names: [String: String] = [:]) -> MessagingRelayState {
        MessagingRelayState(ownerJID: "15550001111@s.whatsapp.net", accountID: "acct", macOnline: true, updatedAtMS: 1,
                            chats: chats, names: names, groups: [:], aliases: [:])
    }

    func testAnUnreadChatStaysListedHoweverOldItIs() {
        let state = relayState(listing(300, unread: [0, 7, 250]))
        let capped = state.capped(maxChats: 200, maxUnreadBeyond: 200)
        XCTAssertEqual(capped.chats.count, 202)
        XCTAssertEqual(capped.chats.first?.title, "Contact 299")
        XCTAssertEqual(capped.chats.suffix(2).map(\.title), ["Contact 7", "Contact 0"])
        XCTAssertEqual(capped.chats.prefix(200).map(\.title), (100..<300).reversed().map { "Contact \($0)" })

        let bounded = relayState(listing(300, unread: Set(0..<100))).capped(maxChats: 200, maxUnreadBeyond: 30)
        XCTAssertEqual(bounded.chats.count, 230)
        XCTAssertEqual(bounded.chats.last?.title, "Contact 70")
        XCTAssertEqual(relayState(listing(50, unread: [3])).capped().chats.count, 50)
    }

    func testTheByteCapGivesUpUnlistedNamesThenTheOldestReadChatsBeforeAnUnreadOne() throws {
        let chats = listing(60, unread: [0, 1], preview: 200)
        var names: [String: String] = [:]
        for index in 0..<2_000 { names["2\(index)@lid"] = "Person \(index)" }
        for chat in chats { names[chat.jid] = chat.title }
        let whole = relayState(chats, names: names)
        let limit = try JSONEncoder().encode(relayState(chats, names: names.filter { key, _ in chats.contains { $0.jid == key } })).count
        let trimmed = whole.capped(maxBytes: limit)
        XCTAssertEqual(trimmed.chats.count, 60)
        XCTAssertEqual(trimmed.names.count, 60)
        XCTAssertEqual(trimmed.names[chats[0].jid], "Contact 0")

        let tight = whole.capped(maxBytes: limit / 2)
        XCTAssertLessThan(tight.chats.count, 60)
        XCTAssertLessThanOrEqual(try JSONEncoder().encode(tight).count, limit / 2)
        XCTAssertEqual(tight.chats.suffix(2).map(\.title), ["Contact 1", "Contact 0"])
        XCTAssertEqual(tight.chats.first?.title, "Contact 59")
        XCTAssertEqual(whole.capped(), whole.capped(maxBytes: MessagingRelayState.maxPlaintextBytes))
    }

    func testAChatCarriesItsPreviewTimeAndAChatFromAnOlderMacStillDecodes() throws {
        let current = MessagingRelayChat(jid: "15550001111@s.whatsapp.net", name: "Noor Haddad", title: "Noor Haddad", kind: "dm",
                                         lastMessageMS: 1_800_000_600_000, archived: false, unread: false,
                                         preview: "You: On my way", previewMS: 1_800_000_000_000)
        let decoded = try JSONDecoder().decode(MessagingRelayChat.self, from: JSONEncoder().encode(current))
        XCTAssertEqual(decoded, current)
        XCTAssertEqual(decoded.previewMS, 1_800_000_000_000)

        let older = Data(#"{"jid":"15550001111@s.whatsapp.net","name":"Noor Haddad","title":"Noor Haddad","kind":"dm","lastMessageMS":1800000600000,"archived":false,"unread":false,"preview":"Dinner at 7"}"#.utf8)
        let fromOlderMac = try JSONDecoder().decode(MessagingRelayChat.self, from: older)
        XCTAssertNil(fromOlderMac.previewMS)
        XCTAssertEqual(fromOlderMac.preview, "Dinner at 7")
    }

    func testASendCarriesItsMentionsAndOlderPeersStillReadIt() throws {
        let noor = MessagingRelayMention(location: 3, length: 12, jid: "15550100123@s.whatsapp.net", name: "Noor Haddad")
        let current = MessagingRelayAction(id: "send-1", ownerJID: "15550001111@s.whatsapp.net", kind: .send,
                                           chatJID: "120363000000000001@g.us", text: "Hi @Noor Haddad", createdAtMS: 1,
                                           updatedAtMS: 1, status: .pending, mentions: [noor])
        let encoded = try JSONEncoder().encode(current)
        XCTAssertEqual(try JSONDecoder().decode(MessagingRelayAction.self, from: encoded), current)

        struct OlderMacAction: Decodable { let id: String; let kind: String; let chatJID: String; let text: String? }
        let onOlderMac = try JSONDecoder().decode(OlderMacAction.self, from: encoded)
        XCTAssertEqual(onOlderMac.text, "Hi @Noor Haddad")

        var plain = current
        plain.mentions = nil
        XCTAssertEqual(try JSONDecoder().decode(MessagingRelayAction.self, from: JSONEncoder().encode(plain)), plain)
        let fromOlderPhone = Data(#"{"id":"send-2","ownerJID":"15550001111@s.whatsapp.net","kind":"send","chatJID":"120363000000000001@g.us","text":"Hi all","createdAtMS":1,"updatedAtMS":1,"status":"pending"}"#.utf8)
        let decoded = try JSONDecoder().decode(MessagingRelayAction.self, from: fromOlderPhone)
        XCTAssertNil(decoded.mentions)
        XCTAssertEqual(decoded.text, "Hi all")

        let media = MessagingRelayAttachment(uploadID: "pending:noor-media", filename: "photo.jpg", bytes: 4096)
        let mediaWithMention = MessagingRelayAction(id: "send-3", ownerJID: "15550001111@s.whatsapp.net", kind: .send,
                                                    chatJID: "120363000000000001@g.us", text: "Look @Noor Haddad", createdAtMS: 1,
                                                    updatedAtMS: 1, status: .pending, mentions: [noor], attachment: media)
        let decodedMedia = try JSONDecoder().decode(MessagingRelayAction.self, from: JSONEncoder().encode(mediaWithMention))
        XCTAssertEqual(decodedMedia.attachment, media)
        XCTAssertEqual(decodedMedia.mentions, [noor])
    }

    func testAnUnreadCountTravelsWithItsChatAndAnOlderMacSendsNone() throws {
        var chat = listing(1, unread: [0]).first!
        chat.unreadCount = 4
        let encoded = try JSONEncoder().encode(relayState([chat]))
        XCTAssertEqual(try JSONDecoder().decode(MessagingRelayState.self, from: encoded).chats.first?.unreadCount, 4)

        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var chats = try XCTUnwrap(object["chats"] as? [[String: Any]])
        chats[0].removeValue(forKey: "unreadCount")
        object["chats"] = chats
        let older = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(MessagingRelayState.self, from: older).chats.first
        XCTAssertEqual(decoded?.unread, true)
        XCTAssertNil(decoded?.unreadCount)

        let read = listing(1).first!
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(read), as: UTF8.self).contains("unreadCount"))
    }

    func testACloudCopyWaitsWhileTheMacAnswersDirectly() {
        XCTAssertTrue(MessagingRelayState.cloudCopyApplies(sinceLive: nil))
        XCTAssertFalse(MessagingRelayState.cloudCopyApplies(sinceLive: .seconds(5)))
        XCTAssertTrue(MessagingRelayState.cloudCopyApplies(sinceLive: .seconds(30)))
    }

    func testAMacSharesWhatsAppChatsOnlyAfterReadingTheLinkedAccountsList() {
        var listing = MessagingRelayListing()
        XCTAssertNil(listing.publishable(linked: "noor", usable: true))

        listing.read("noor")
        XCTAssertEqual(listing.publishable(linked: "noor", usable: true), "noor")
        XCTAssertNil(listing.publishable(linked: "noor", usable: false))
        XCTAssertNil(listing.publishable(linked: "another", usable: true))
        XCTAssertNil(listing.publishable(linked: nil, usable: true))
        XCTAssertNil(listing.publishable(linked: "", usable: true))

        listing.forget()
        XCTAssertNil(listing.publishable(linked: "noor", usable: true))
        listing.read("noor")
        XCTAssertEqual(listing.publishable(linked: "noor", usable: true), "noor")
    }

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

    private struct QueuedWorld {
        let server: MemorySyncServer
        let catalog: DataCatalog
        let crypto: MessagingSyncCrypto
        let phone: SpaceSync
        let phoneSource: FakeMessagingRelaySyncSource
    }

    private func queuedWorld() async throws -> QueuedWorld {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "DataCatalog", withExtension: "json"))
        let catalog = try DataCatalog.decode(Data(contentsOf: url))
        let server = MemorySyncServer(catalog: catalog)
        server.hubDevices = ["phone"]
        let crypto = MessagingSyncCrypto(key: SymmetricKey(size: .bits256))
        let source = FakeMessagingRelaySyncSource()
        var config = SpaceSync.Configuration(device: "phone", isHub: true, catalog: catalog)
        config.debounce = .seconds(3_600)
        let phone = try SpaceSync(mirror: RecordMirror(), transport: MemoryTransport(server: server, device: "phone"), config: config)
        await phone.registerAdapter(MessagingSyncAdapter.adapter(source, crypto: crypto))
        await phone.seed(types: MessagingSyncAdapter.allTypes)
        return QueuedWorld(server: server, catalog: catalog, crypto: crypto, phone: phone, phoneSource: source)
    }

    private func queue(_ kind: MessagingRelayAction.Kind, id: String, in world: QueuedWorld) async -> String {
        let action = MessagingRelayAction(
            id: id, ownerJID: ownerJID, kind: kind, chatJID: contactJID, text: kind == .send ? "See you at 7" : nil,
            createdAtMS: 1_760_100_000_000, updatedAtMS: 1_760_100_000_000, status: .pending
        )
        let recordID = MessagingSyncAdapter.actionRecordID(id)
        world.phoneSource.actions[recordID] = action
        world.phone.changed(type: MessagingSyncAdapter.actionType, ids: [recordID])
        await world.phone.syncNow(reason: "queue")
        return recordID
    }

    private func stored(_ recordID: String, in world: QueuedWorld) throws -> MessagingRelayAction? {
        guard let state = world.server.record(MessagingSyncAdapter.actionType, recordID), state.isVisible else { return nil }
        let envelope = try SyncShape.wrapped.decode(MessagingSyncEnvelope.self, from: state.fields)
        guard case .ok(let action) = world.crypto.open(MessagingRelayAction.self, envelope: envelope,
                                                         syncType: MessagingSyncAdapter.actionType, recordID: recordID) else { return nil }
        return action
    }

    private func claimIDs(in world: QueuedWorld) -> [String] {
        world.server.visible(type: MessagingSyncAdapter.actionType).keys.filter { $0.hasPrefix("claim:") }.sorted()
    }

    func testTwoMacsRacingOnOneQueuedSendDeliverItOnce() async throws {
        for round in 0..<8 {
            let world = try await queuedWorld()
            let first = try await ClaimingHost(device: "mac-a", owner: ownerJID, server: world.server, catalog: world.catalog, crypto: world.crypto)
            let second = try await ClaimingHost(device: "mac-b", owner: ownerJID, server: world.server, catalog: world.catalog, crypto: world.crypto)
            let hosts = round.isMultiple(of: 2) ? [first, second] : [second, first]
            for host in hosts {
                host.onPause = { _, _ in
                    let deadline = ContinuousClock.now + .seconds(20)
                    while first.executed.count + second.executed.count == 0, ContinuousClock.now < deadline {
                        try? await Task.sleep(for: .milliseconds(5))
                    }
                    for other in [first, second] { await other.engine.syncNow(reason: "receipt") }
                    return true
                }
            }
            let recordID = await queue(.send, id: "race-\(round)", in: world)
            async let one: Void = hosts[0].engine.syncNow(reason: "see")
            async let two: Void = hosts[1].engine.syncNow(reason: "see")
            _ = await (one, two)
            for host in hosts { await host.settle() }
            for host in hosts { await host.settle() }

            XCTAssertEqual(first.executed.count + second.executed.count, 1, "round \(round)")
            for host in hosts {
                XCTAssertTrue(host.published.contains(MessagingSyncAdapter.claimRecordID(actionID: "race-\(round)", device: host.device)))
            }
            let receipt = try XCTUnwrap(stored(recordID, in: world))
            XCTAssertEqual(receipt.status, .done)
            XCTAssertNil(receipt.deliveryUnconfirmed)
            XCTAssertNil(receipt.claimedBy)
            let winner = first.executed.isEmpty ? second : first
            XCTAssertEqual(receipt.messageID, "sent-by-" + winner.device)
            XCTAssertEqual(claimIDs(in: world), [])
            await world.phone.syncNow(reason: "receipt")
            XCTAssertEqual(world.phoneSource.actions[recordID]?.status, .done)
            XCTAssertEqual(world.phoneSource.actions.keys.filter { $0.hasPrefix("claim:") }, [])
        }
    }

    func testAClaimThatExpiresIsTakenOverForARepeatableActionAndLeavesASendUnconfirmed() async throws {
        for kind in [MessagingRelayAction.Kind.read, .send] {
            let world = try await queuedWorld()
            let recordID = await queue(kind, id: "stalled-\(kind.rawValue)", in: world)
            let gone = try await ClaimingHost(device: "mac-a", owner: nil, server: world.server, catalog: world.catalog, crypto: world.crypto)
            let pending = try XCTUnwrap(stored(recordID, in: world))
            let goneClaim = MessagingSyncAdapter.claimRecordID(actionID: pending.id, device: gone.device)
            gone.records[goneClaim] = pending.claim(by: gone.device, at: gone.nowMS)
            gone.engine.changed(type: MessagingSyncAdapter.actionType, ids: [goneClaim])
            await gone.engine.syncNow(reason: "claim-then-stop")
            XCTAssertEqual(claimIDs(in: world), [goneClaim])

            let taker = try await ClaimingHost(device: "mac-b", owner: ownerJID, server: world.server, catalog: world.catalog, crypto: world.crypto)
            var executedBeforeExpiry = -1
            taker.onPause = { host, duration in
                if executedBeforeExpiry < 0 { executedBeforeExpiry = host.executed.count + host.published.filter { $0 == recordID }.count }
                host.nowMS += Int64(duration.components.seconds) * 1_000
                return host.pauses.count < 20
            }
            await taker.engine.syncNow(reason: "see")
            await taker.settle()

            XCTAssertEqual(executedBeforeExpiry, 0)
            XCTAssertEqual(taker.pauses.first, .milliseconds(MessagingRelayClaims.lifetimeMS))
            XCTAssertTrue(gone.executed.isEmpty)
            let receipt = try XCTUnwrap(stored(recordID, in: world))
            if kind == .send {
                XCTAssertTrue(taker.executed.isEmpty)
                XCTAssertEqual(receipt.status, .failed)
                XCTAssertEqual(receipt.deliveryUnconfirmed, true)
            } else {
                XCTAssertEqual(taker.executed.map(\.id), [pending.id])
                XCTAssertEqual(receipt.status, .done)
            }
            XCTAssertEqual(claimIDs(in: world), [goneClaim])
        }
    }

    func testAMacLinkedToAnotherAccountOrToNoneNeverClaims() async throws {
        let world = try await queuedWorld()
        let other = try await ClaimingHost(device: "mac-a", owner: contactJID, server: world.server, catalog: world.catalog, crypto: world.crypto)
        let unlinked = try await ClaimingHost(device: "mac-b", owner: nil, server: world.server, catalog: world.catalog, crypto: world.crypto)
        let recordID = await queue(.send, id: "not-theirs", in: world)
        for host in [other, unlinked] {
            await host.engine.syncNow(reason: "see")
            await host.settle()
            XCTAssertTrue(host.executed.isEmpty)
            XCTAssertTrue(host.published.isEmpty)
            XCTAssertTrue(host.pauses.isEmpty)
        }
        XCTAssertEqual(claimIDs(in: world), [])
        XCTAssertEqual(try stored(recordID, in: world)?.status, .pending)

        let linked = try await ClaimingHost(device: "mac-c", owner: ownerJID, server: world.server, catalog: world.catalog, crypto: world.crypto)
        await linked.engine.syncNow(reason: "see")
        await linked.settle()
        XCTAssertEqual(linked.executed.count, 1)
        XCTAssertEqual(try stored(recordID, in: world)?.status, .done)
    }

    func testAnExchangeReportsOrderOnlyAfterTheClaimReachedTheService() async throws {
        let world = try await queuedWorld()
        let host = try await ClaimingHost(device: "mac-a", owner: nil, server: world.server, catalog: world.catalog, crypto: world.crypto)
        let recordID = await queue(.send, id: "ordered", in: world)
        let pending = try XCTUnwrap(stored(recordID, in: world))
        let claim = MessagingSyncAdapter.claimRecordID(actionID: pending.id, device: host.device)
        host.records[claim] = pending.claim(by: host.device, at: host.nowMS)
        host.engine.changed(type: MessagingSyncAdapter.actionType, ids: [claim])
        world.server.offline = [host.device]
        let offline = await host.engine.exchange(type: MessagingSyncAdapter.actionType, sent: [claim], reason: "offline")
        XCTAssertNil(offline)
        world.server.offline = []
        let online = await host.engine.exchange(type: MessagingSyncAdapter.actionType, sent: [claim], reason: "online")
        let order = try XCTUnwrap(online)
        XCTAssertLessThan(try XCTUnwrap(order[recordID]), try XCTUnwrap(order[claim]))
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

    func testRelayActionsCarryQuoteForwardEditAndRevokeMetadata() throws {
        let quotedSend = MessagingRelayAction(
            id: "act-quote",
            ownerJID: ownerJID,
            kind: .send,
            chatJID: groupJID,
            text: "Count me in",
            messageID: nil,
            senderJID: nil,
            options: nil,
            createdAtMS: 1_760_100_002_000,
            updatedAtMS: 1_760_100_002_000,
            status: .pending,
            error: nil,
            quoteID: "orig-42",
            quoteSenderJID: "42@lid"
        )
        let decodedQuote = try JSONDecoder().decode(MessagingRelayAction.self, from: JSONEncoder().encode(quotedSend))
        XCTAssertEqual(decodedQuote, quotedSend)
        XCTAssertFalse(quotedSend.repeatsSafely)

        let forwardAction = MessagingRelayAction(
            id: "act-forward",
            ownerJID: ownerJID,
            kind: .forward,
            chatJID: groupJID,
            text: nil,
            messageID: "orig-42",
            senderJID: nil,
            options: nil,
            createdAtMS: 1_760_100_003_000,
            updatedAtMS: 1_760_100_003_000,
            status: .pending,
            error: nil,
            destinationChatJID: contactJID
        )
        let decodedForward = try JSONDecoder().decode(MessagingRelayAction.self, from: JSONEncoder().encode(forwardAction))
        XCTAssertEqual(decodedForward, forwardAction)
        XCTAssertFalse(forwardAction.repeatsSafely)
        XCTAssertEqual(forwardAction.missingReceipt(error: "offline").deliveryUnconfirmed, true)

        let editAction = MessagingRelayAction(
            id: "act-edit",
            ownerJID: ownerJID,
            kind: .edit,
            chatJID: groupJID,
            text: "Fixed typo",
            messageID: "orig-42",
            senderJID: nil,
            options: nil,
            createdAtMS: 1_760_100_004_000,
            updatedAtMS: 1_760_100_004_000,
            status: .pending,
            error: nil
        )
        XCTAssertTrue(editAction.repeatsSafely)

        let revokeAction = MessagingRelayAction(
            id: "act-revoke",
            ownerJID: ownerJID,
            kind: .revoke,
            chatJID: groupJID,
            text: nil,
            messageID: "orig-42",
            senderJID: nil,
            options: nil,
            createdAtMS: 1_760_100_005_000,
            updatedAtMS: 1_760_100_005_000,
            status: .pending,
            error: nil
        )
        XCTAssertTrue(revokeAction.repeatsSafely)
    }
}
