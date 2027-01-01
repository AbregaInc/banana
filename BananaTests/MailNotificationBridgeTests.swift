import XCTest
import Security

@MainActor
final class MailNotificationBridgeTests: XCTestCase {
    private final class StubAccess: MailAccountAccess {
        var connectedAccountIDs = ["noor@plan.example"]
        var grant = MailGrant.granted
        func mailGrant(accountID: String) -> MailGrant { grant }
        func mailAccessToken(accountID: String) async throws -> MailAccessToken {
            MailAccessToken(value: "fixture", scopes: [MailScopes.gmailModify])
        }
        func dropMailAccessToken(accountID: String) {}
        func requestMailAccess(accountID: String) async -> MailAccessOutcome { .granted }
        func cancelMailTokenRequests() {}
    }

    func testParseMailAlertHandlesSingleBurstAndUnrelatedPayloads() {
        let single = MailNotificationBridge.parseMailAlert(userInfo: [
            "b": ["k": "mail-alert", "a": " Noor@Plan.Example ", "t": "t-42", "m": "m-99"],
        ])
        XCTAssertEqual(single, .init(account: "noor@plan.example", thread: "t-42", messageID: "m-99"))

        let burst = MailNotificationBridge.parseMailAlert(userInfo: [
            "b": ["k": "mail-alert", "a": "noor@plan.example"],
        ])
        XCTAssertEqual(burst, .init(account: "noor@plan.example", thread: nil, messageID: nil))

        XCTAssertNil(MailNotificationBridge.parseMailAlert(userInfo: ["b": ["k": "mail", "a": "noor@plan.example"]]))
        XCTAssertNil(MailNotificationBridge.parseMailAlert(userInfo: ["b": ["k": "mail-alert", "a": "   "]]))
    }

    func testKeychainAuthStoreUsesTeamScopedAccessGroup() throws {
        let store = MailNotificationBridge.KeychainAuthStore(
            service: "org.example.banana.beta.notification-service.auth",
            team: "TEAM123456"
        )
        XCTAssertEqual(
            store.accessGroupEntry()[kSecAttrAccessGroup as String] as? String,
            "TEAM123456.org.example.banana.beta.notification-service.auth"
        )

        var storedData: Data?
        var savedGroup: String?
        let saved = store.save(
            .init(host: "beta-api.plan.example", session: "tok-1"),
            update: { _, _ in errSecItemNotFound },
            insert: { dict in
                let raw = dict as NSDictionary
                storedData = raw[kSecValueData as String] as? Data
                savedGroup = raw[kSecAttrAccessGroup as String] as? String
                return errSecSuccess
            }
        )
        XCTAssertTrue(saved)
        XCTAssertEqual(savedGroup, "TEAM123456.org.example.banana.beta.notification-service.auth")

        let loaded = store.load { _, out in
            out?.pointee = storedData as CFTypeRef?
            return errSecSuccess
        }
        XCTAssertEqual(loaded, .init(host: "beta-api.plan.example", session: "tok-1"))
        XCTAssertTrue(store.clear { _ in errSecItemNotFound })
    }

    func testDropBoxSavesOrdersPrunesAndDiscardsCorruptOrExpiredFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "nse-dropbox-" + UUID().uuidString, directoryHint: .isDirectory)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let box = MailNotificationBridge.PrefetchDropBox(directory: dir)
        let now: Int64 = 1_800_000_000_000

        let expired = MailNotificationBridge.PrefetchedMailEntry(
            version: MailNotificationBridge.currentPayloadVersion,
            fetchedAtMS: now - MailNotificationBridge.maxEntryAgeMS - 5_000,
            account: "noor@plan.example",
            thread: "t-old",
            messageID: "m-old",
            contentResponseData: Data("{\"messages\":[]}".utf8)
        )
        try box.save(expired, nowMS: expired.fetchedAtMS)

        let fresh = MailNotificationBridge.PrefetchedMailEntry(
            version: MailNotificationBridge.currentPayloadVersion,
            fetchedAtMS: now - 1_000,
            account: "noor@plan.example",
            thread: "t-new",
            messageID: "m/new:1",
            contentResponseData: Data("{\"messages\":[]}".utf8)
        )
        try box.save(fresh, nowMS: now)
        try Data("not-json".utf8).write(to: dir.appending(path: "\(now)-corrupt.json"))

        let entries = box.pendingEntries(nowMS: now)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.entry, fresh)
        XCTAssertEqual(entries.first?.url.lastPathComponent, "\(fresh.fetchedAtMS)-m_new_1.json")

        for i in 0..<(MailNotificationBridge.maxStoredEntries + 5) {
            let item = MailNotificationBridge.PrefetchedMailEntry(
                version: MailNotificationBridge.currentPayloadVersion,
                fetchedAtMS: now + Int64(i),
                account: "noor@plan.example",
                thread: "t-\(i)",
                messageID: "m-\(i)",
                contentResponseData: Data("{\"messages\":[]}".utf8)
            )
            try box.save(item, nowMS: now + Int64(i))
        }
        let capped = box.pendingEntries(nowMS: now + 100)
        XCTAssertEqual(capped.count, MailNotificationBridge.maxStoredEntries)
    }

    func testPrefetchClientBuildsHTTPSBearerRequestAndStoresValidResponse() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "nse-client-" + UUID().uuidString, directoryHint: .isDirectory)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let box = MailNotificationBridge.PrefetchDropBox(directory: dir)
        let now: Int64 = 1_800_000_000_000

        XCTAssertNil(MailNotificationBridge.MailPrefetchClient.contentRequest(
            host: "https://evil.example/path",
            session: "tok",
            account: "noor@plan.example",
            messageID: "m1"
        ))

        let target = MailNotificationBridge.MailAlertTarget(account: "noor@plan.example", thread: "t1", messageID: "m1")
        let creds = MailNotificationBridge.AuthCredentials(host: "beta-api.plan.example", session: "secret-session")

        let ok = await MailNotificationBridge.MailPrefetchClient.prefetch(
            target: target,
            credentials: creds,
            dropBox: box,
            nowMS: now,
            transport: { request in
                XCTAssertEqual(request.url?.absoluteString, "https://beta-api.plan.example/v1/mail/content")
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer secret-session")
                let body = try XCTUnwrap(request.httpBody)
                let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
                XCTAssertEqual(decoded["email"] as? String, "noor@plan.example")
                XCTAssertEqual(decoded["ids"] as? [String], ["m1"])
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data("{\"messages\":[{\"id\":\"m1\"}]}".utf8), response)
            }
        )
        XCTAssertTrue(ok)
        let saved = box.pendingEntries(nowMS: now)
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved.first?.entry.messageID, "m1")

        let rejected = await MailNotificationBridge.MailPrefetchClient.prefetch(
            target: target,
            credentials: creds,
            dropBox: box,
            nowMS: now + 1,
            transport: { request in
                let response = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
                return (Data("{\"error\":\"signed_out\"}".utf8), response)
            }
        )
        XCTAssertFalse(rejected)
    }

    func testMailLiveSourceDrainsPrefetchedNotificationIntoLocalStoreWithoutNetwork() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "nse-ingest-" + UUID().uuidString)
        let dropDir = root.appending(path: "MailPrefetch", directoryHint: .isDirectory)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        let stores = try await Task.detached {
            try MailStores.open(MailDirectories(root: root), migrations: MailSlices.migrations())
        }.value
        let access = StubAccess()
        let api = GmailPageLoaderTests.Provider(count: 0)
        let source = MailLiveSource(stores: stores, access: access, api: api)
        let intent = try await Task.detached { try MailIntentStore(directories: stores.directories) }.value
        try await source.prepareActions(intent: intent)

        let bodyEncoded = Data("Meet at 9am sharp.".utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let contentJSON = """
        {
          "messages": [
            {
              "id": "m-nse-1",
              "message": {
                "id": "m-nse-1",
                "threadId": "t-nse-1",
                "labelIds": ["INBOX", "UNREAD"],
                "snippet": "Meet at 9am sharp.",
                "historyId": "9001",
                "internalDate": "1798589153000",
                "payload": {
                  "mimeType": "text/plain",
                  "headers": [
                    { "name": "From", "value": "Sam Rivera <sam@plan.example>" },
                    { "name": "To", "value": "noor@plan.example" },
                    { "name": "Subject", "value": "Instant NSE Arrival" }
                  ],
                  "body": { "size": 18, "data": "\(bodyEncoded)" }
                }
              }
            }
          ]
        }
        """
        let dropBox = MailNotificationBridge.PrefetchDropBox(directory: dropDir)
        let now: Int64 = Int64(Date().timeIntervalSince1970 * 1_000)
        try dropBox.save(
            .init(
                version: MailNotificationBridge.currentPayloadVersion,
                fetchedAtMS: now,
                account: "noor@plan.example",
                thread: "t-nse-1",
                messageID: "m-nse-1",
                contentResponseData: Data(contentJSON.utf8)
            ),
            nowMS: now
        )

        let drained = await source.drainPrefetchedNotifications(dropBox: dropBox)
        XCTAssertEqual(drained, 1)
        XCTAssertTrue(dropBox.pendingEntries(nowMS: now).isEmpty)

        let loaded = await source.conversation(MailConversationID(account: "noor@plan.example", thread: "t-nse-1"))
        let conversation = try XCTUnwrap(loaded)
        XCTAssertEqual(conversation.subject, "Instant NSE Arrival")
        XCTAssertEqual(conversation.messages.first?.body, .text)
    }
}
