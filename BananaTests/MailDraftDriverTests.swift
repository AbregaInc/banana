import XCTest
import SwiftSoup

final class MailDraftDriverTests: XCTestCase {
    actor Provider: GmailDraftAPI, GmailAPI {
        var requests: [GmailDraftMutation] = []
        var loseReply = false
        var fetched: GmailDraftValue?
        var fetchedByID: [String: GmailDraftValue] = [:]
        func setFetchedByID(_ values: [GmailDraftValue]) {
            fetchedByID = Dictionary(uniqueKeysWithValues: values.map { ($0.id, $0) })
        }
        var listing: GmailDraftPage?
        var reads = 0
        var parts: [(String, String, Int)] = []
        var losePart = false
        func setLostPart(_ value: Bool) { losePart = value }
        func uploadDraftPart(token: String, operationID: String, hash: String, data: Data) async throws {
            parts.append((operationID, hash, data.count))
            if losePart { throw GmailError.unknownOutcome }
        }
        var missing = false
        func setMissing(_ value: Bool) { missing = value }
        func setListing(_ value: GmailDraftPage) { listing = value }
        func setFetched(_ value: GmailDraftValue) { fetched = value }
        var onWrite: (@Sendable () async throws -> Void)?
        var recoveredRevision = false
        func recoverOnNextWrite() { recoveredRevision = true }
        func setLost(_ value: Bool) { loseReply = value }
        func setHook(_ value: @escaping @Sendable () async throws -> Void) { onWrite = value }
        func drafts(token: String, pageToken: String?) async throws -> GmailDraftPage { guard let listing else { throw GmailError.networkDisabled }; return listing }
        func draft(token: String, id: String) async throws -> GmailDraftValue {
            if missing { throw GmailError.notFound }
            guard let value = fetchedByID[id] ?? fetched else { throw GmailError.networkDisabled }
            reads += 1
            return value
        }
        func profile(token: String) async throws -> GmailProfile { GmailProfile(emailAddress: "noor@plan.example") }
        func labels(token: String) async throws -> [GmailLabel] { [] }
        func listMessages(token: String, labelIDs: [String], query: String?, includeSpamTrash: Bool, pageToken: String?, maxResults: Int) async throws -> GmailIDPage { GmailIDPage(messages: []) }
        func history(token: String, start: String, pageToken: String?, maxResults: Int) async throws -> GmailHistoryPage { throw GmailError.networkDisabled }
        func message(token: String, id: String, format: GmailFormat) async throws -> GmailMessage { guard let fetched else { throw GmailError.networkDisabled }; return fetched.message }
        func thread(token: String, id: String, format: GmailFormat) async throws -> GmailThread { throw GmailError.networkDisabled }
        func attachment(token: String, messageID: String, attachmentID: String) async throws -> GmailPartBody { GmailPartBody(size: 42, data: Data(repeating: 7, count: 42).base64EncodedString()) }
        func modify(token: String, id: String, add: [String], remove: [String]) async throws { throw GmailError.networkDisabled }
        func trash(token: String, id: String) async throws { throw GmailError.networkDisabled }
        func untrash(token: String, id: String) async throws { throw GmailError.networkDisabled }
        func mutateDraft(token: String, request: GmailDraftMutation) async throws -> Data {
            requests.append(request)
            if let hook = onWrite { onWrite = nil; try await hook() }
            if loseReply { throw GmailError.unknownOutcome }
            if recoveredRevision {
                recoveredRevision = false
                return Data(#"{"id":"remote-draft","message":{"id":"newer","threadId":"thread"},"requiresReview":true}"#.utf8)
            }
            if request.action == .send { return Data(#"{"id":"sent","labelIds":["SENT"]}"#.utf8) }
            return try JSONEncoder().encode(GmailDraftReference(id: request.id ?? "gmail-draft", message: .init(id: request.operationID, threadId: "thread")))
        }
    }
    private func draft(id: MailDraftID = MailDraftID(raw: UUID().uuidString)) -> MailDraft {
        return MailDraft(id: id, conversation: .init(account: "noor@plan.example", thread: "local:" + id.raw),
            account: "noor@plan.example", isReply: false, isForward: false,
            from: .init(account: "noor@plan.example", address: "noor@plan.example", name: "Noor", isDefault: true, hasSignature: false),
            to: [], cc: [], bcc: [], subject: "First", body: .init(blocks: []), signature: nil, quote: nil,
            attachments: [], format: .banana, schedule: nil, remindIfNoReply: nil, delivery: nil, encodedBytes: 0, editedAt: Date())
    }
    private func setup() async throws -> (MailDirectories, MailIntentStore, Provider) {
        let root = FileManager.default.temporaryDirectory.appending(path: "mail-draft-test-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let values = try await Task.detached { () -> (MailDirectories, MailIntentStore) in
            let directories = try MailDirectories(root: root)
            return (directories, try MailIntentStore(directories: directories))
        }.value
        return (values.0, values.1, Provider())
    }
    actor Aliases {
        var addresses: Set<String> = []
        func set(_ value: Set<String>) { addresses = value }
    }
    private func driver(_ store: MailIntentStore, _ api: Provider, scope: String = "account-context",
                        aliases: Aliases = Aliases()) -> MailDraftDriver {
        MailDraftDriver(scope: scope, store: store, api: api, token: { _ in "routing-reference" }, allowed: { _ in true },
                        compose: { try GmailDraftComposition(snapshot: $0) }, sendAs: { _ in await aliases.addresses })
    }
    private func remote(_ version: String, subject: String, attachment: Bool = false) -> GmailDraftValue {
        let body = GmailPart(partId: "body", mimeType: "text/plain", body: GmailPartBody(size: 5, data: Data("Hello".utf8).base64EncodedString()))
        let payload = GmailPart(mimeType: "multipart/mixed", headers: [GmailHeader(name: "Subject", value: subject)],
            parts: attachment ? [body, GmailPart(partId: "file", mimeType: "application/pdf", filename: "notes.pdf", body: GmailPartBody(attachmentId: "file-id", size: 42))] : [body])
        return GmailDraftValue(id: "remote-draft", message: GmailMessage(id: version, threadId: "thread", internalDate: 1000, payload: payload))
    }

    private func gmailDraft(_ html: String, plain: String? = nil, headers extra: [GmailHeader] = [],
                            from: String = "Noor Haddad <noor@plan.example>", to: String = "Sam Lee <sam@lee.example>",
                            cc: String? = nil) -> GmailDraftValue {
        func part(_ id: String, _ type: String, _ text: String) -> GmailPart {
            GmailPart(partId: id, mimeType: type, headers: [GmailHeader(name: "Content-Type", value: type + "; charset=utf-8")],
                      body: GmailPartBody(size: text.utf8.count, data: Data(text.utf8).base64EncodedString()))
        }
        var headers = [GmailHeader(name: "Subject", value: "Plans"), GmailHeader(name: "From", value: from),
                       GmailHeader(name: "To", value: to)]
        if let cc { headers.append(GmailHeader(name: "Cc", value: cc)) }
        let payload = GmailPart(partId: "", mimeType: "multipart/alternative", headers: headers + extra,
                                parts: [part("0.0", "text/plain", plain ?? ""), part("0.1", "text/html", html)])
        return GmailDraftValue(id: "remote-draft", message: GmailMessage(id: "gmail-version", threadId: "thread", internalDate: 1000, payload: payload))
    }
    private func legacyReadOnly(_ wire: GmailDraftValue, source: MailDraftDriver, store: MailIntentStore) async throws -> MailDraftID {
        try await source.importDraft(wire, account: "noor@plan.example")
        let records = try await source.records()
        var record = try XCTUnwrap(records.first)
        let generation = record.generation
        record.snapshot.format = .foreign; record.snapshot.importRules = nil
        record.snapshot.signature = nil; record.snapshot.quote = nil
        record.snapshot.originalHTML = nil; record.snapshot.originalPlain = nil; record.snapshot.attachmentMessageID = nil
        let replaced = try await store.putDraftRecord(record, expectedGeneration: generation)
        XCTAssertTrue(replaced)
        return record.snapshot.id
    }

    func testBananaSignatureRoundTripsWithTheProductionLinkBeforeTheQuote() throws {
        var message = draft()
        message.body = MailPlainText.text("Hello")
        message.signature = MailBodyHTML.bananaSignature
        message.quote = MailDraftPart(fragment: MailFragment(html: "<blockquote>Earlier message</blockquote>"),
            body: .text(MailPlainText.text("> Earlier message"), quoteStartsAt: nil, notices: []))
        let composed = try GmailDraftComposition(snapshot: .init(message))
        XCTAssertEqual(composed.plain, "Hello\n\n-- \nSent from Banana (https://bananatheapp.com/)\n\n> Earlier message")
        XCTAssertEqual(composed.html, #"<p>Hello</p><div class="gmail_signature"><p>Sent from <a href="https://bananatheapp.com/">Banana</a></p></div><blockquote>Earlier message</blockquote>"#)

        let imported = try XCTUnwrap(MailHTMLPreparer.editableDraftHTML(composed.html))
        XCTAssertEqual(imported.signature?.text, message.signature?.text)
        XCTAssertFalse(imported.body.contains("Sent from Banana"))
        XCTAssertNotNil(imported.quote)

        message.signature = nil
        let removed = try GmailDraftComposition(snapshot: .init(message))
        XCTAssertFalse(removed.html.contains("bananatheapp.com"))
        XCTAssertFalse(removed.plain.contains("bananatheapp.com"))
    }

    func testPlainImportedDraftIsEditableAndMarksOnlyItsConversation() async throws {
        let (_, store, api) = try await setup()
        let source = driver(store, api)
        let account = "noor@plan.example"
        let message = "First line\n\nSecond line"
        var wire = remote("version", subject: "Draft")
        wire.message.payload?.parts?[0].body = GmailPartBody(size: message.utf8.count,
            data: Data(message.utf8).base64EncodedString())
        try await source.importDraft(wire, account: account)
        let records = try await source.records()
        let draft = try XCTUnwrap(records.first?.snapshot)
        XCTAssertEqual(draft.format, .banana)
        XCTAssertEqual(draft.body.blocks.flatMap(\.runs).map(\.text).joined(), message)
        let otherAccount = MailConversationID(account: "other@plan.example", thread: draft.conversation.thread)
        let marked = try await source.conversationsWithDrafts(among: [draft.conversation, otherAccount])
        XCTAssertEqual(marked, [draft.conversation])
        try await source.queueSend(draft.id, options: .init(hold: 0, thenDone: false))
        let pending = try await source.conversationsWithDrafts(among: [draft.conversation])
        XCTAssertTrue(pending.isEmpty)
    }

    func testGmailEchoDoesNotTurnAnEditableReplyIntoAnImportedDraft() async throws {
        let (_, store, api) = try await setup()
        let source = driver(store, api)
        var editable = draft()
        editable.isReply = true
        editable.replyToMessage = .init(account: editable.account, message: "received")
        var record = MailDraftRecord(scope: "account-context", snapshot: .init(editable))
        record.remote = .init(id: "remote-draft", message: .init(id: "echo", threadId: "thread"))
        record.acknowledgedRevision = record.revision
        let inserted = try await store.putDraftRecord(record, expectedGeneration: nil)
        XCTAssertTrue(inserted)

        var echoed = remote("echo", subject: "First")
        echoed.message.payload?.parts?[0].mimeType = "text/html"
        try await source.importDraft(echoed, account: editable.account)

        let saved = try await source.record(editable.id)
        XCTAssertEqual(saved?.snapshot, record.snapshot)
        XCTAssertEqual(saved?.snapshot.format, .banana)
    }
    func testRemoteDraftKeepsIdentityAcrossUpdatesAndSendsOriginalAttachments() async throws {
        let (_, store, api) = try await setup(); let source = driver(store, api)
        try await source.importDraft(remote("v1", subject: "Original", attachment: true), account: "noor@plan.example")
        let first = try await source.records(); let id = try XCTUnwrap(first.first?.snapshot.id)
        try await source.importDraft(remote("v2", subject: "Newer", attachment: true), account: "noor@plan.example")
        let records = try await source.records()
        XCTAssertEqual(records.count, 1); XCTAssertEqual(records.first?.snapshot.id, id)
        XCTAssertEqual(records.first?.snapshot.subject, "Newer")
        XCTAssertEqual(records.first?.snapshot.attachments.first?.name, "notes.pdf")
        var opened = try XCTUnwrap(records.first?.snapshot.value); opened.editedAt = Date()
        try await source.save(opened)
        try await source.queueSend(id, options: .init(hold: 0, thenDone: false))
        try await source.flush(id, now: Date.distantFuture)
        let requests = await api.requests
        XCTAssertEqual(requests.map(\.action), [.send])
        XCTAssertEqual(requests.first?.expectedMessageID, "v2"); XCTAssertNil(requests.first?.content)
    }
    func testRemoteChangePreservesUnsavedLocalCompositionAndMarksConflict() async throws {
        let (_, store, api) = try await setup(); let source = driver(store, api); var local = draft()
        try await source.create(local); try await source.flush(local.id)
        local.subject = "Local precious edit"; try await source.save(local)
        var incoming = remote("other-version", subject: "Other device")
        incoming.id = "gmail-draft"
        try await source.importDraft(incoming, account: local.account)
        let value = try await source.record(local.id)
        XCTAssertEqual(value?.snapshot.subject, "Local precious edit"); XCTAssertEqual(value?.conflict, true)
        try await source.flush(local.id)
        let requests = await api.requests; XCTAssertEqual(requests.count, 1)
    }
    func testExplicitConflictResolutionUsesFreshProviderVersionAndNeverAutoSends() async throws {
        let (_, store, api) = try await setup(); let source = driver(store, api); var local = draft()
        try await source.create(local); try await source.flush(local.id)
        local.subject = "Keep this"; try await source.save(local)
        var incoming = remote("v2", subject: "Other device"); incoming.id = "gmail-draft"
        try await source.importDraft(incoming, account: local.account); await api.setFetched(incoming)
        try await source.resolveConflict(local.id, keepMine: true)
        try await source.flush(local.id)
        let requests = await api.requests
        XCTAssertEqual(requests.map(\.action), [.create, .update])
        XCTAssertEqual(requests.last?.expectedMessageID, "v2")
        XCTAssertEqual(requests.last?.content?.subject, "Keep this")
        local.subject = "Another local edit"; try await source.save(local)
        incoming.message.id = "v3"; incoming.message.payload?.headers = [GmailHeader(name: "Subject", value: "Use this instead")]
        try await source.importDraft(incoming, account: local.account); await api.setFetched(incoming)
        try await source.resolveConflict(local.id, keepMine: false)
        let resolved = try await source.record(local.id)
        XCTAssertEqual(resolved?.snapshot.subject, "Use this instead")
        XCTAssertEqual(resolved?.state, .editing); XCTAssertEqual(resolved?.conflict, false)
        XCTAssertEqual(resolved?.needsDelivery, false)
    }
    func testRejectedCompositionCanBeCorrectedWithoutReplayingStaleContent() async throws {
        let (_, store, api) = try await setup()
        let source = driver(store, api)
        var local = draft()
        local.subject = String(repeating: "a", count: 999)
        try await source.create(local)
        await api.setHook { throw GmailDraftRejection(status: 400, body: Data(#"{"error":"bad_request"}"#.utf8)) }
        do { try await source.flush(local.id); XCTFail() }
        catch GmailDraftValidationFailure.badRequest {}
        let failed = try await source.record(local.id)
        XCTAssertEqual(failed?.state, .failed)
        XCTAssertEqual(failed?.needsDelivery, false)
        XCTAssertNil(failed?.pending)
        local.subject = "Corrected"
        try await source.save(local)
        try await source.flush(local.id)
        let requests = await api.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertNotEqual(requests.first?.operationID, requests.last?.operationID)
        XCTAssertEqual(requests.last?.content?.subject, "Corrected")
        let corrected = try await source.record(local.id)
        XCTAssertEqual(corrected?.needsDelivery, false)
        XCTAssertNil(corrected?.deliveryFailed)
    }

    func testRejectedUpdateSurvivesRemoteEditsAndDeletionUntilUserResolvesIt() async throws {
        for deleted in [false, true] {
            let (_, store, api) = try await setup()
            let source = driver(store, api)
            let account = "noor@plan.example"
            try await source.importDraft(remote("v1", subject: "Original"), account: account)
            let imported = try await source.records()
            var local = try XCTUnwrap(imported.first?.snapshot.value)
            local.subject = String(repeating: "a", count: 999)
            try await source.save(local)
            await api.setHook { throw GmailDraftRejection(status: 400, body: Data(#"{"error":"bad_request"}"#.utf8)) }
            do { try await source.flush(local.id); XCTFail() }
            catch GmailDraftValidationFailure.badRequest {}

            await api.setMissing(deleted)
            await api.setFetched(remote("v2", subject: "Another device"))
            let reopened = driver(store, api)
            try await reopened.finishScan(account: account, scan: "scan")
            let saved = try await reopened.record(local.id)
            XCTAssertEqual(saved?.snapshot.subject, local.subject)
            XCTAssertEqual(saved?.state, .failed)
            XCTAssertEqual(saved?.conflict, true)
            XCTAssertEqual(saved?.needsDelivery, false)

            try await reopened.resolveConflict(local.id, keepMine: false)
            let resolved = try await reopened.record(local.id)
            XCTAssertEqual(resolved?.conflict, false)
            XCTAssertEqual(resolved?.state, deleted ? .deleted : .editing)
            if !deleted { XCTAssertEqual(resolved?.snapshot.subject, "Another device") }
        }
    }

    func testCorrectionDuringValidationAndAmbiguousResponsePreserveTheRightOperation() async throws {
        let (_, store, api) = try await setup()
        let source = driver(store, api)
        let local = draft()
        try await source.create(local)
        await api.setHook {
            var edit = local
            edit.subject = "Revised"
            try await source.save(edit)
            throw GmailDraftValidationFailure.requestTooLarge
        }
        do { try await source.flush(local.id); XCTFail() }
        catch GmailDraftValidationFailure.requestTooLarge {}
        await api.setHook { throw GmailError.responseTooLarge }
        do { try await source.flush(local.id); XCTFail() }
        catch GmailError.responseTooLarge {}
        try await source.flush(local.id)
        let requests = await api.requests
        XCTAssertEqual(requests.map { $0.content?.subject }, ["First", "Revised", "Revised"])
        XCTAssertEqual(Set(requests.map(\.operationID)).count, 2)
        XCTAssertEqual(requests.last, requests.dropLast().last)
    }

    func testMalformedBodyPreservesLastSeenDraftAndAllowsRemainingPages() async throws {
        let (_, store, api) = try await setup()
        let source = driver(store, api)
        let account = "noor@plan.example"
        try await source.importDraft(remote("v1", subject: "Previously saved"), account: account)
        var bad = remote("v2", subject: "Broken")
        bad.message.payload = GmailPart(mimeType: "text/plain", body: GmailPartBody(size: 4, data: "!!!!"))
        var valid = remote("v3", subject: "Second")
        valid.id = "second"
        var last = remote("v4", subject: "Last")
        last.id = "last"
        await api.setFetchedByID([bad, valid, last])
        await api.setListing(GmailDraftPage(drafts: [bad, valid].map { .init(id: $0.id, message: $0.message) }, nextPageToken: "more"))
        let cursor = try await source.syncPage(account: account, scan: "scan")
        XCTAssertEqual(cursor, "more")
        await api.setListing(GmailDraftPage(drafts: [.init(id: last.id, message: last.message)], nextPageToken: nil))
        _ = try await source.syncPage(account: account, pageToken: cursor, scan: "scan")
        await api.setMissing(true)
        try await source.finishScan(account: account, scan: "scan")
        let records = try await source.records()
        XCTAssertEqual(Set(records.filter { $0.state == .editing }.map { $0.snapshot.subject }), ["Previously saved", "Second", "Last"])
    }

    func testProviderListingImportsChangedVersionsWithoutRepeatedBodyReads() async throws {
        let (_, store, api) = try await setup(); let source = driver(store, api)
        let wire = remote("v1", subject: "Cross-device draft")
        await api.setFetched(wire)
        await api.setListing(GmailDraftPage(drafts: [.init(id: wire.id, message: wire.message)], nextPageToken: "next"))
        let cursor = try await source.syncPage(account: "noor@plan.example")
        XCTAssertEqual(cursor, "next")
        _ = try await source.syncPage(account: "noor@plan.example")
        let reads = await api.reads; XCTAssertEqual(reads, 1)
        let records = try await source.records()
        XCTAssertEqual(records.count, 1); XCTAssertEqual(records.first?.snapshot.subject, "Cross-device draft")
    }

    func testConfirmedExternalDeletionRemovesCleanDraftButPreservesDirtyDraft() async throws {
        let (_, store, api) = try await setup(); let source = driver(store, api)
        try await source.importDraft(remote("v1", subject: "Other device draft"), account: "noor@plan.example")
        await api.setMissing(true)
        try await source.finishScan(account: "noor@plan.example", scan: "complete-list")
        let imported = try await source.records()
        XCTAssertEqual(imported.first?.state, .deleted)
        var local = draft(); try await source.create(local); try await source.flush(local.id)
        local.subject = "Keep local edit"; try await source.save(local)
        try await source.finishScan(account: local.account, scan: "next-complete-list")
        let conflict = try await source.record(local.id)
        XCTAssertEqual(conflict?.conflict, true); XCTAssertEqual(conflict?.snapshot.subject, "Keep local edit")
        try await source.resolveConflict(local.id, keepMine: true)
        let recovered = try await source.record(local.id)
        XCTAssertEqual(recovered?.state, .editing); XCTAssertNil(recovered?.remote)
        XCTAssertEqual(recovered?.snapshot.subject, "Keep local edit")
        let requests = await api.requests; XCTAssertFalse(requests.contains { $0.action == .send })
    }

    func testUnconfirmedDisappearanceNeverDeletesCachedDraft() async throws {
        let (_, store, api) = try await setup(); let source = driver(store, api)
        try await source.importDraft(remote("v1", subject: "Still kept"), account: "noor@plan.example")
        do { try await source.finishScan(account: "noor@plan.example", scan: "complete-list"); XCTFail("Read unavailable") } catch {}
        let records = try await source.records(); XCTAssertEqual(records.first?.state, .editing)
    }

    func testAttachmentCopyAndPendingPartsSurviveSourceRemovalAndNewerEdits() async throws {
        let (directories, store, api) = try await setup(); let source = driver(store, api); let local = draft()
        try await source.create(local)
        let original = directories.root.appending(path: "notes.txt")
        try Data(repeating: 42, count: MailDraftFiles.chunkBytes + 3).write(to: original)
        let kept = try await source.addAttachment(original, to: local.id)
        XCTAssertNotEqual(kept.file, original)
        try FileManager.default.removeItem(at: original)
        await api.setLostPart(true)
        do { try await source.flush(local.id); XCTFail("Part acknowledgement lost") } catch {}
        let pending = try await source.record(local.id)
        XCTAssertEqual(pending?.pending?.content?.attachments.first?.chunks.count, 2)
        XCTAssertEqual(pending?.pendingFiles?.first?.id, kept.id)
        try await source.removeAttachment(kept.id, from: local.id)
        await api.setLostPart(false); try await source.flush(local.id)
        let writes = await api.requests, parts = await api.parts
        XCTAssertEqual(writes.map(\.action), [.create, .update])
        XCTAssertEqual(writes.first?.operationID, pending?.pending?.operationID)
        XCTAssertEqual(writes.first?.content?.attachments.count, 1)
        XCTAssertEqual(writes.last?.content?.attachments.count, 0)
        XCTAssertEqual(parts.map { $0.2 }, [MailDraftFiles.chunkBytes, MailDraftFiles.chunkBytes, 3])
        XCTAssertEqual(parts[0].0, parts[1].0); XCTAssertEqual(parts[0].1, parts[1].1)
        let saved = try await source.record(local.id)
        XCTAssertNil(saved?.pendingFiles); XCTAssertNil(saved?.deliveryFailed)
    }

    func testStaleOpenEditorCannotSilentlyOverwriteARefreshedProviderBaseline() async throws {
        let (_, store, api) = try await setup(); let source = driver(store, api); var opened = draft()
        try await source.create(opened); try await source.flush(opened.id)
        var external = remote("new-version", subject: "Edited on another device"); external.id = "gmail-draft"
        try await source.importDraft(external, account: opened.account)
        opened.subject = "Typing in the still-open editor"
        try await source.save(opened)
        let retained = try await source.record(opened.id)
        XCTAssertEqual(retained?.snapshot.subject, opened.subject)
        XCTAssertEqual(retained?.remote?.message.id, "new-version")
        XCTAssertEqual(retained?.conflict, true)
        try await source.flush(opened.id)
        let requests = await api.requests; XCTAssertEqual(requests.count, 1)
    }
    func testSavedDraftQueriesRemainIndexedAndHideOfflineDiscardsUntilRestored() async throws {
        let (_, store, api) = try await setup()
        let source = driver(store, api)
        let plans = try await store.explainSavedDraftLookups()
        XCTAssertEqual(plans.count, 5)
        XCTAssertTrue(plans.first?.contains("draft_outbox_conversation") == true)
        for (index, plan) in plans.enumerated() {
            XCTAssertTrue(plan.contains("SEARCH") && plan.contains("draft_outbox_"), plan)
            XCTAssertFalse(plan.contains("SCAN "), plan)
            if index > 0 {
                XCTAssertTrue(plan.contains("draft_outbox_page"), plan)
                XCTAssertFalse(plan.contains("TEMP B-TREE"), plan)
            }
        }
        let opened = draft()
        try await source.create(opened)
        try await source.flush(opened.id)
        let operation = try await source.discard(MailDraftDiscard(viewed: opened))
        let pending = try await source.forConversation(opened.conversation)
        let hidden = try await store.draftPage(scope: "account-context", account: opened.account, outbox: false, before: nil, limit: 5)
        XCTAssertNil(pending)
        XCTAssertTrue(hidden.isEmpty)
        try await source.restore(opened.id, discardID: operation)
        let visible = try await store.draftPage(scope: "account-context", account: nil, outbox: false, before: nil, limit: 5)
        XCTAssertEqual(visible.map(\.snapshot.id), [opened.id])
    }

    func testRecoveryByMessageIDNeverSendsOrDeletesAnUnseenProviderVersion() async throws {
        for queuedSend in [true, false] {
            let (_, store, api) = try await setup()
            let source = driver(store, api)
            let current = draft()
            try await source.create(current)
            await api.setLost(true)
            do { try await source.flush(current.id); XCTFail("Accepted lost reply") } catch {}
            if queuedSend {
                try await source.queueSend(current.id, options: .init(hold: 0, thenDone: true))
            } else {
                try await source.discard(MailDraftDiscard(viewed: current))
            }
            await api.setLost(false)
            await api.recoverOnNextWrite()
            try await source.flush(current.id)
            try await source.retry(current.id)
            let stopped = try await source.record(current.id)
            XCTAssertEqual(stopped?.conflict, true)
            XCTAssertEqual(stopped?.state, .failed)
            XCTAssertEqual(stopped?.wantsDelete, false)
            XCTAssertNil(stopped?.pending)
            XCTAssertNil(stopped?.discardID)
            XCTAssertFalse(stopped?.hasOvernightAttribution ?? true)
            let requests = await api.requests
            XCTAssertEqual(requests.map(\.action), [.create, .create])
            XCTAssertEqual(Set(requests.map(\.operationID)).count, 1)
            await api.setFetched(remote("newer", subject: "Saved by someone else"))
            try await source.resolveConflict(current.id, keepMine: false)
            let reviewed = try await source.record(current.id)
            XCTAssertEqual(reviewed?.snapshot.subject, "Saved by someone else")
            XCTAssertEqual(reviewed?.conflict, false)
            XCTAssertEqual(reviewed?.needsDelivery, false)
            let afterReview = await api.requests
            XCTAssertEqual(afterReview.count, 2)
        }
    }

    func testSendingAfterUndoDuringClaimedDeleteKeepsTheHoldThenSendsOnlyOnce() async throws {
        let (_, store, api) = try await setup()
        let source = driver(store, api)
        let current = draft()
        let now = Date(timeIntervalSince1970: 1_000)
        try await source.create(current)
        try await source.flush(current.id)
        let operation = try await source.discard(MailDraftDiscard(viewed: current))
        await api.setHook {
            try await source.restore(current.id, discardID: operation)
            try await source.queueSend(current.id, options: .init(hold: 10, thenDone: true), now: now)
        }
        try await source.flush(current.id, now: now)
        let held = try await source.record(current.id)
        XCTAssertEqual(held?.state, .held)
        XCTAssertEqual(held?.thenDone, true)
        XCTAssertEqual(held?.sendAt, now.addingTimeInterval(10))
        let before = await api.requests
        XCTAssertEqual(before.map(\.action), [.create, .delete, .create])
        try await source.flush(current.id, now: now.addingTimeInterval(11))
        try await source.flush(current.id, now: now.addingTimeInterval(12))
        let sent = try await source.record(current.id)
        let after = await api.requests
        XCTAssertEqual(sent?.state, .sent)
        XCTAssertEqual(after.map(\.action), [.create, .delete, .create, .send])
        XCTAssertEqual(after.last?.expectedMessageID, before.last?.operationID)
    }

    func testRejectedSaveRacingDiscardReturnsTheLastEditAndCancelsTheDelete() async throws {
        for existing in [false, true] {
            for status in [403, 409] {
                let (_, store, api) = try await setup()
                let source = driver(store, api)
                var draft = draft()
                try await source.create(draft)
                if existing {
                    try await source.flush(draft.id)
                    draft.subject = "A change"
                    try await source.save(draft)
                }
                let viewed = draft
                await api.setHook {
                    var unsaved = viewed
                    unsaved.subject = "Keep this edit"
                    try await source.discard(MailDraftDiscard(viewed: viewed, unsaved: unsaved))
                    throw GmailDraftRejection(status: status, body: Data(#"{"bananaOperation":{"state":"done"}}"#.utf8))
                }
                do { try await source.flush(viewed.id); XCTFail("Accepted a rejected write") }
                catch is GmailDraftRejection {}
                try await source.flush(viewed.id)
                let retained = try await source.record(viewed.id)
                XCTAssertEqual(retained?.state, .failed)
                XCTAssertEqual(retained?.deliveryFailed, true)
                XCTAssertEqual(retained?.wantsDelete, false)
                XCTAssertNil(retained?.discardID)
                XCTAssertNil(retained?.pending)
                XCTAssertEqual(retained?.snapshot.subject, "Keep this edit")
                XCTAssertEqual(retained?.conflict, status == 409)
                let page = try await store.draftPage(scope: "account-context", account: viewed.account, outbox: false, before: nil, limit: 5)
                XCTAssertEqual(page.map(\.snapshot.id), [viewed.id])
                let before = await api.requests
                XCTAssertEqual(before.map(\.action), existing ? [.create, .update] : [.create])
                try await source.retry(viewed.id)
                let results = await api.requests
                XCTAssertFalse(results.contains { $0.action == .delete })
                XCTAssertEqual(results.count, before.count + (status == 403 ? 1 : 0))
                if status == 403 {
                    let recovered = try await source.record(viewed.id)
                    XCTAssertEqual(recovered?.state, .editing)
                    XCTAssertEqual(recovered?.acknowledgedRevision, recovered?.revision)
                    XCTAssertEqual(recovered?.snapshot.subject, "Keep this edit")
                }
            }
        }
    }

    func testDefinitivelyRejectedDeleteReturnsARecoverableDraftWithoutReplaying() async throws {
        for status in [403, 409] {
            let (_, store, api) = try await setup()
            let source = driver(store, api)
            let current = draft()
            try await source.create(current)
            try await source.flush(current.id)
            let operation = try await source.discard(MailDraftDiscard(viewed: current))
            await api.setHook {
                throw GmailDraftRejection(status: status, body: Data(#"{"bananaOperation":{"state":"done"}}"#.utf8))
            }
            do { try await source.flush(current.id); XCTFail("Accepted a rejected delete") }
            catch is GmailDraftRejection {}
            try await source.flush(current.id)
            let retained = try await source.record(current.id)
            XCTAssertEqual(retained?.state, .failed)
            XCTAssertEqual(retained?.wantsDelete, false)
            XCTAssertNil(retained?.pending)
            XCTAssertNil(retained?.discardID)
            XCTAssertEqual(retained?.snapshot.subject, current.subject)
            XCTAssertEqual(retained?.conflict, status == 409)
            do { try await source.restore(current.id, discardID: operation); XCTFail("Reused failed Undo") } catch {}
            if status == 403 {
                var updated = current
                updated.subject = "Still editable"
                do { try await source.save(updated) } catch { XCTFail("Could not resume editing") }
                let edited = try await source.record(updated.id)
                XCTAssertEqual(edited?.snapshot.subject, updated.subject)
            }
            let requests = await api.requests
            XCTAssertEqual(requests.map(\.action), [.create, .delete])
        }
    }

    func testUncertainDeletePreservesTheOperationThroughRetryAndUndo() async throws {
        let (_, store, api) = try await setup()
        let source = driver(store, api)
        let current = draft()
        try await source.create(current)
        try await source.flush(current.id)
        let operation = try await source.discard(MailDraftDiscard(viewed: current))
        await api.setLost(true)
        do { try await source.flush(current.id); XCTFail("Accepted missing confirmation") } catch {}
        let waiting = try await source.record(current.id)
        XCTAssertEqual(waiting?.pending?.action, .delete)
        XCTAssertEqual(waiting?.wantsDelete, true)
        try await source.restore(current.id, discardID: operation)
        await api.setLost(false)
        try await source.flush(current.id)
        let requests = await api.requests
        XCTAssertEqual(requests.map(\.action), [.create, .delete, .delete, .create])
        guard requests.count == 4 else { return }
        XCTAssertEqual(requests[1].operationID, requests[2].operationID)
        let kept = try await source.record(current.id)
        XCTAssertEqual(kept?.state, .editing)
        XCTAssertFalse(kept?.needsDelivery ?? true)
    }

    func testUndoDuringClaimedDeleteRecreatesTheDraftExactlyOnce() async throws {
        let (_, store, api) = try await setup()
        let source = driver(store, api)
        let current = draft()
        try await source.create(current)
        try await source.flush(current.id)
        let operation = try await source.discard(MailDraftDiscard(viewed: current))
        await api.setHook { try await source.restore(current.id, discardID: operation) }
        try await source.flush(current.id)
        let kept = try await source.record(current.id)
        XCTAssertEqual(kept?.state, .editing)
        XCTAssertEqual(kept?.snapshot.subject, current.subject)
        XCTAssertEqual(kept?.wantsDelete, false)
        XCTAssertNil(kept?.discardID)
        XCTAssertEqual(kept?.acknowledgedRevision, kept?.revision)
        let requests = await api.requests
        XCTAssertEqual(requests.map(\.action), [.create, .delete, .create])
    }

    func testRemoteAttachmentMustBeRecoverableBeforeDeleteAndSurvivesUndo() async throws {
        let (_, store, api) = try await setup()
        let source = driver(store, api)
        let imported = remote("attachment", subject: "With file", attachment: true)
        try await source.importDraft(imported, account: "noor@plan.example")
        let records = try await source.records()
        let opened = try XCTUnwrap(records.first?.snapshot.value)
        XCTAssertNil(opened.attachments.first?.file)
        let request = MailDraftDiscard(viewed: opened)
        do {
            try await source.discard(request)
            XCTFail("Do not delete when the attachment cannot be backed up")
        } catch GmailError.networkDisabled {}
        let untouched = try await source.record(opened.id)
        XCTAssertEqual(untouched?.wantsDelete, false)
        let none = await api.requests
        XCTAssertTrue(none.isEmpty)
        await api.setFetched(imported)
        let operation = try await source.discard(request)
        try await source.flush(opened.id)
        let deleted = try await source.record(opened.id)
        XCTAssertEqual(deleted?.state, .deleted)
        await api.setMissing(true)
        try await source.restore(opened.id, discardID: operation)
        try await source.flush(opened.id)
        let restored = try await source.record(opened.id)
        let file = try XCTUnwrap(restored?.snapshot.attachments.first?.file)
        XCTAssertEqual(try Data(contentsOf: file), Data(repeating: 7, count: 42))
        let requests = await api.requests
        XCTAssertEqual(requests.map(\.action), [.delete, .create])
        XCTAssertEqual(requests.last?.content?.attachments.count, 1)
        XCTAssertEqual(restored?.snapshot.body, opened.body)
    }

    func testImplicitCleanupOnlyDropsAnUntouchedLocalShell() async throws {
        let (_, store, api) = try await setup()
        let source = driver(store, api)
        let fresh = draft()
        try await source.create(fresh, awaitingFirstEdit: true)
        try await source.discard(MailDraftDiscard(viewed: fresh, onlyIfUnsubmitted: true))
        let cleaned = try await source.record(fresh.id)
        XCTAssertEqual(cleaned?.state, .deleted)
        let saved = draft()
        try await source.create(saved)
        do {
            try await source.discard(MailDraftDiscard(viewed: saved, onlyIfUnsubmitted: true))
            XCTFail("Automatic cleanup cannot discard a saved reply")
        } catch MailDraftDriver.Failure.changed {}
        let retained = try await source.record(saved.id)
        XCTAssertEqual(retained?.state, .editing)
        let requests = await api.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testStaleImportedPreviewCannotDiscardTheNewerUnseenDraft() async throws {
        let (_, store, api) = try await setup()
        let source = driver(store, api)
        try await source.importDraft(remote("first", subject: "Previously seen"), account: "noor@plan.example")
        let existing = try await source.records()
        let opened = try XCTUnwrap(existing.first?.snapshot.value)
        try await source.importDraft(remote("second", subject: "Human edit", attachment: true), account: opened.account)
        let replacement = try await source.record(opened.id)
        XCTAssertNotEqual(replacement?.snapshot.value.editToken, opened.editToken)
        do {
            try await source.discard(MailDraftDiscard(viewed: opened))
            XCTFail("An older preview discarded a newer edit")
        } catch MailDraftDriver.Failure.changed {}
        let retained = try await source.record(opened.id)
        XCTAssertEqual(retained?.snapshot.subject, "Human edit")
        XCTAssertEqual(retained?.snapshot.attachments.count, 1)
        XCTAssertEqual(retained?.wantsDelete, false)
        XCTAssertEqual(retained?.state, .editing)
        try await source.flush(opened.id)
        let requests = await api.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testCurrentImportedPreviewCanDiscardAndRestoreAnUnchangedDraft() async throws {
        let (_, store, api) = try await setup()
        let source = driver(store, api)
        try await source.importDraft(remote("current", subject: "Current draft"), account: "noor@plan.example")
        let existing = try await source.records()
        let opened = try XCTUnwrap(existing.first?.snapshot.value)
        let operation = try await source.discard(MailDraftDiscard(viewed: opened))
        let discarded = try await source.record(opened.id)
        XCTAssertEqual(discarded?.wantsDelete, true)
        try await source.restore(opened.id, discardID: operation)
        let restored = try await source.record(opened.id)
        XCTAssertEqual(restored?.wantsDelete, false)
        XCTAssertEqual(restored?.snapshot.subject, opened.subject)
        let requests = await api.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testStalePreviewDoesNotDiscardAnAcknowledgedLocalEditWithTheSameImportToken() async throws {
        let (_, store, api) = try await setup()
        let source = driver(store, api)
        let original = draft()
        try await source.create(original)
        try await source.flush(original.id)
        var edited = original
        edited.body = MailPlainText.text("Revised while viewing")
        try await source.save(edited)
        try await source.flush(original.id)
        let latest = try await source.record(original.id)
        XCTAssertEqual(latest?.acknowledgedRevision, latest?.revision)
        XCTAssertEqual(latest?.snapshot.value.editToken, original.editToken)
        do {
            try await source.discard(MailDraftDiscard(viewed: original, unsaved: original))
            XCTFail("The editor must observe the new content before discarding")
        } catch MailDraftDriver.Failure.changed {}
        try await source.flush(original.id)
        let retained = try await source.record(original.id)
        XCTAssertEqual(retained?.snapshot.body, edited.body)
        XCTAssertEqual(retained?.wantsDelete, false)
        let requests = await api.requests
        XCTAssertEqual(requests.map(\.action), [.create, .update])
    }

    func testUnseenAttachmentPreventsDiscardEvenWhenTheTextMatches() async throws {
        let (directory, store, api) = try await setup()
        let source = driver(store, api)
        let original = draft()
        try await source.create(original)
        let url = directory.root.appending(path: "attachment.txt")
        try Data("Document".utf8).write(to: url)
        let file = try await source.addAttachment(url, to: original.id)
        do {
            try await source.discard(MailDraftDiscard(viewed: original))
            XCTFail("A new attachment cannot be discarded from stale text")
        } catch MailDraftDriver.Failure.changed {}
        let retained = try await source.record(original.id)
        XCTAssertEqual(retained?.snapshot.attachments, [file])
        XCTAssertEqual(retained?.wantsDelete, false)
        let requests = await api.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testClaimedDeleteRejectsLateEditsAndUndoTargetsOnlyOneDeletion() async throws {
        let (_, store, api) = try await setup()
        let source = driver(store, api)
        let original = draft()
        try await source.create(original)
        try await source.flush(original.id)
        var changed = original
        changed.body = MailPlainText.text("Visible unsaved words")
        let operation = try await source.discard(MailDraftDiscard(viewed: original, unsaved: changed))
        await api.setHook {
            do {
                try await source.save(original)
                XCTFail("A write cannot disappear behind a deletion")
            } catch MailDraftDriver.Failure.notEditable {}
        }
        try await source.flush(original.id)
        let deleted = try await source.record(original.id)
        XCTAssertEqual(deleted?.state, .deleted)
        try await source.restore(original.id, discardID: operation)
        try await source.flush(original.id)
        let restored = try await source.record(original.id)
        XCTAssertEqual(restored?.snapshot.body, changed.body)
        XCTAssertEqual(restored?.state, .editing)
        XCTAssertEqual(restored?.acknowledgedRevision, restored?.revision)
        let requests = await api.requests
        XCTAssertEqual(requests.map(\.action), [.create, .delete, .create])
        let later = try await source.discard(MailDraftDiscard(viewed: changed))
        do {
            try await source.restore(original.id, discardID: operation)
            XCTFail("An old Undo restored a later deletion")
        } catch MailDraftDriver.Failure.changed {}
        let pending = try await source.record(original.id)
        XCTAssertEqual(pending?.discardID, later)
        XCTAssertEqual(pending?.wantsDelete, true)
    }

    func testLocalUndoPreservesTheLastUnsubmittedWordsWithoutAProviderWrite() async throws {
        let (_, store, api) = try await setup()
        let source = driver(store, api)
        let initial = draft()
        try await source.create(initial, awaitingFirstEdit: true)
        var last = initial
        last.body = MailPlainText.text("Words just typed")
        let operation = try await source.discard(MailDraftDiscard(viewed: initial, unsaved: last))
        let deleted = try await source.record(initial.id)
        XCTAssertEqual(deleted?.state, .deleted)
        try await source.restore(initial.id, discardID: operation)
        let restored = try await source.record(initial.id)
        XCTAssertEqual(restored?.snapshot.body, last.body)
        XCTAssertEqual(restored?.state, .editing)
        XCTAssertEqual(restored?.needsDelivery, true)
        let requests = await api.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testStaleForeignPreviewCannotSendTheNewerUnseenDraft() async throws {
        let (_, store, api) = try await setup(); let source = driver(store, api)
        try await source.importDraft(remote("v1", subject: "Seen"), account: "noor@plan.example")
        let values = try await source.records(); let opened = try XCTUnwrap(values.first?.snapshot.value)
        try await source.importDraft(remote("v2", subject: "Not seen"), account: opened.account)
        do { try await source.queueSend(opened.id, options: .init(hold: 0, thenDone: false), expectedEditToken: opened.editToken); XCTFail("Sent unseen content") } catch {}
        let requests = await api.requests; XCTAssertTrue(requests.isEmpty)
    }

    func testLegacyReadOnlyDraftBecomesEditableOnOpenAndKeepsProviderAttachments() async throws {
        let (_, store, api) = try await setup(); let source = driver(store, api)
        var wire = remote("v1", subject: "Imported", attachment: true)
        let html = "<table><tr><td>Keep this layout</td></tr></table>"
        wire.message.payload?.parts?[0].mimeType = "text/html"
        wire.message.payload?.parts?[0].body = .init(size: html.utf8.count, data: Data(html.utf8).base64EncodedString())
        await api.setFetched(wire)
        let id = try await legacyReadOnly(wire, source: source, store: store)
        let editable = try await source.makeEditable(id)
        XCTAssertEqual(editable.format, .banana); XCTAssertEqual(editable.attachments.count, 1)
        XCTAssertEqual(editable.id, id)
        var edit = editable
        edit.subject = "Edited after opening"
        try await source.save(edit)
        try await source.flush(id)
        let requests = await api.requests, parts = await api.parts
        XCTAssertEqual(requests.map(\.action), [.update]); XCTAssertEqual(requests.first?.id, "remote-draft")
        XCTAssertEqual(requests.first?.content?.attachments.first?.bytes, 42)
        XCTAssertEqual(requests.first?.content?.html, html)
        XCTAssertEqual(parts.count, 1)
    }

    func testLegacyReadOnlyDraftBecomesEditableOnTheNextScanWithoutBeingOpened() async throws {
        let (_, store, api) = try await setup(); let source = driver(store, api)
        let wire = gmailDraft(##"<div dir="ltr">Hello <font color="#888">there</font></div>"##)
        await api.setFetched(wire)
        let id = try await legacyReadOnly(wire, source: source, store: store)
        await api.setListing(GmailDraftPage(drafts: [GmailDraft(id: wire.id, message: GmailMessage(id: wire.message.id, threadId: wire.message.threadId))]))
        _ = try await source.syncPage(account: "noor@plan.example")
        let converted = try await source.record(id)
        XCTAssertEqual(converted?.snapshot.format, .banana)
        let reads = await api.reads
        _ = try await source.syncPage(account: "noor@plan.example")
        let readsAfter = await api.reads
        XCTAssertEqual(readsAfter, reads, "a converted draft is not downloaded again")
    }

    func testADraftFromAnAliasTheAccountSendsAsOpensEditableAndKeepsItsFrom() async throws {
        let (_, store, api) = try await setup(); let aliases = Aliases(); await aliases.set(["hello@plan.example"])
        let source = driver(store, api, aliases: aliases)
        try await source.importDraft(gmailDraft(#"<div dir="ltr">Hello</div>"#, plain: "Hello", from: "Plan Desk <Hello@plan.example>"),
                                     account: "noor@plan.example")
        let records = try await source.records()
        let imported = try XCTUnwrap(records.first?.snapshot)
        XCTAssertEqual(imported.format, .banana)
        XCTAssertEqual(imported.from.address.lowercased(), "hello@plan.example")
        XCTAssertEqual(imported.from.name, "Plan Desk")
        XCTAssertFalse(imported.from.isDefault)
    }

    func testADraftFromAnAddressTheAccountCannotSendAsStaysWithGmail() async throws {
        let (_, store, api) = try await setup(); let aliases = Aliases(); await aliases.set(["hello@plan.example"])
        let source = driver(store, api, aliases: aliases)
        try await source.importDraft(gmailDraft(#"<div dir="ltr">Hello</div>"#, plain: "Hello", from: "Sam Lee <sam@lee.example>"),
                                     account: "noor@plan.example")
        let records = try await source.records()
        XCTAssertEqual(records.first?.snapshot.format, .foreign)
    }

    func testAnAliasDraftReadBeforeItsAliasWasKnownBecomesEditableOnTheNextScan() async throws {
        let (_, store, api) = try await setup(); let aliases = Aliases(); let source = driver(store, api, aliases: aliases)
        let wire = gmailDraft(#"<div dir="ltr">Hello</div>"#, plain: "Hello", from: "Plan Desk <hello@plan.example>")
        await api.setFetched(wire)
        try await source.importDraft(wire, account: "noor@plan.example")
        let records = try await source.records()
        let id = try XCTUnwrap(records.first?.snapshot.id)
        let before = try await source.record(id)
        XCTAssertEqual(before?.snapshot.format, .foreign)
        await api.setListing(GmailDraftPage(drafts: [GmailDraft(id: wire.id, message: GmailMessage(id: wire.message.id, threadId: wire.message.threadId))]))
        let reads = await api.reads
        _ = try await source.syncPage(account: "noor@plan.example")
        let readsWhileUnknown = await api.reads
        XCTAssertEqual(readsWhileUnknown, reads, "an unchanged draft from an unknown address is not downloaded again")
        await aliases.set(["hello@plan.example"])
        _ = try await source.syncPage(account: "noor@plan.example")
        let after = try await source.record(id)
        XCTAssertEqual(after?.snapshot.format, .banana)
        XCTAssertEqual(after?.snapshot.from.address, "hello@plan.example")
    }

    func testGmailAuthoredReplyOpensEditableWithItsFormattingSignatureAndQuote() async throws {
        let (_, store, api) = try await setup(); let source = driver(store, api)
        let signature = #"<span class="gmail_signature_prefix">-- </span><br><div dir="ltr" class="gmail_signature" data-smartmail="gmail_signature"><div dir="ltr"><b>Noor Haddad</b><div><img src="https://plan.example/logo.png" width="96" height="24"></div></div></div>"#
        let quote = #"<div class="gmail_quote gmail_quote_container"><div dir="ltr" class="gmail_attr">On Tue, Dec 15, 2026 at 9:45 AM Sam Lee &lt;<a href="mailto:sam@lee.example" target="_blank">sam@lee.example</a>&gt; wrote:<br></div><blockquote class="gmail_quote" style="margin:0px 0px 0px 0.8ex;border-left:1px solid rgb(204,204,204);padding-left:1ex"><table cellpadding="0" style="width:100%"><tbody><tr><td style="font-family:Arial">Hours <b>1.25</b></td></tr></tbody></table><p style="color:#333">Can you check the timesheet?</p></blockquote></div>"#
        let html = #"<div dir="ltr"><div>Hi Sam,</div><div><br></div><div>Thanks, <i>this</i> looks <span style="color:rgb(0,0,255)">right</span>. Notes are <a href="https://plan.example/notes" target="_blank">here</a>.</div><div><br clear="all"></div><div><br></div>"# + signature + "</div><br>" + quote
        let wire = gmailDraft(html, plain: "Hi Sam,\n\nThanks, this looks right.")
        await api.setFetched(wire)
        try await source.importDraft(wire, account: "noor@plan.example")
        let rows = try await source.records()
        let imported = try XCTUnwrap(rows.first?.snapshot)
        XCTAssertEqual(imported.format, .banana)
        let words = imported.body.blocks.map { $0.runs.map(\.text).joined() }.joined(separator: "\n")
        XCTAssertEqual(words.split(whereSeparator: \.isWhitespace).joined(separator: " "), "Hi Sam, Thanks, this looks right. Notes are here.")
        XCTAssertTrue(imported.body.blocks.flatMap(\.runs).contains { $0.text == "this" && $0.style.contains(.italic) })
        XCTAssertTrue(imported.body.blocks.flatMap(\.runs).contains { $0.text == "here" && $0.link?.absoluteString == "https://plan.example/notes" })
        XCTAssertEqual(imported.signature?.fragment.html.contains(#"src="https://plan.example/logo.png""#), true)
        XCTAssertEqual(imported.signature?.fragment.html.hasPrefix(#"<span class="gmail_signature_prefix">"#), true)
        XCTAssertFalse(MailPlainText.string(imported.body).contains("Noor Haddad"))
        XCTAssertFalse(MailPlainText.string(imported.body).contains("timesheet"))
        let keptQuote = try XCTUnwrap(imported.quote?.fragment.html)
        XCTAssertEqual(try SwiftSoup.parseBodyFragment(keptQuote).body()?.html(), try SwiftSoup.parseBodyFragment(quote).body()?.html())
        XCTAssertTrue(MailPlainText.string(try XCTUnwrap(imported.quote?.text)).contains("Can you check the timesheet?"))

        var edit = imported.value
        edit.body = MailPlainText.text("Hi Sam,\n\nConfirmed, thank you.")
        try await source.save(edit)
        try await source.flush(edit.id)
        let requests = await api.requests
        let sent = try XCTUnwrap(requests.last?.content?.html)
        XCTAssertTrue(sent.contains("Confirmed, thank you."))
        XCTAssertTrue(sent.contains("Hours <b>1.25</b>"))
        XCTAssertTrue(sent.contains(#"src="https://plan.example/logo.png""#))
        XCTAssertTrue(sent.contains("gmail_quote"))
        XCTAssertFalse(sent.contains("looks"))
    }

    func testBananaHTMLFromEveryComposingPathOpensOnAnotherDeviceExactlyAsWritten() async throws {
        let (_, store, api) = try await setup(); let source = driver(store, api)
        let sam = MailPerson(name: "Sam Lee", address: "sam@lee.example", isMe: false, isKnown: true, fromTheirMail: true)
        let lin = MailPerson(name: "Lin", address: "lin@plan.example", isMe: false, isKnown: true, fromTheirMail: true)
        let original = MailMessage(id: .init(account: "noor@plan.example", message: "incoming"), from: sam, to: [lin], cc: [],
            bcc: [], replyTo: [], deliveredTo: nil, listName: nil, date: Date(timeIntervalSince1970: 0), isUnread: false,
            isMine: false, firstLine: "Plans", body: .text, attachments: [], delivery: nil, draft: nil)
        let originalBody = MailBody.text(MailText(blocks: [
            .init(kind: .paragraph, runs: [.init(text: "Can we meet Tuesday? It's 5 < 6 & \"close\".")]),
            .init(kind: .item(ordered: false, depth: 0, number: nil), runs: [.init(text: "Agenda")]),
            .init(kind: .quote(depth: 1), runs: [.init(text: "Earlier note")]),
        ]), quoteStartsAt: nil, notices: [])
        let replyQuote = MailReplyRules.quote(message: original, body: originalBody, subject: "Plans", forward: false)
        let forwardQuote = MailReplyRules.quote(message: original, body: originalBody, subject: "Plans", forward: true)
        let handWritten = MailPlainText.text("Hi Sam,\n\nTuesday works.  See you then.\n\nNoor")
        let assistant = MailText(blocks: [
            .init(kind: .paragraph, runs: [.init(text: "Hi Sam,")]),
            .init(kind: .paragraph, runs: []),
            .init(kind: .paragraph, runs: [.init(text: "Here is the "), .init(text: "plan", style: [.bold]), .init(text: " with "),
                                           .init(text: "notes", link: URL(string: "https://plan.example/notes")), .init(text: ":")]),
            .init(kind: .item(ordered: true, depth: 0, number: 1), runs: [.init(text: "Arrive at 9")]),
            .init(kind: .item(ordered: true, depth: 0, number: 2), runs: [.init(text: "Leave by "), .init(text: "noon", style: [.italic])]),
            .init(kind: .quote(depth: 1), runs: [.init(text: "Quoted in my own words")]),
            .init(kind: .paragraph, runs: [.init(text: "Best,\nNoor")]),
        ])
        let paths: [(name: String, body: MailText, signature: MailDraftPart?, quote: MailDraftPart?, isReply: Bool, isForward: Bool, cc: [MailPerson])] = [
            ("new by hand", handWritten, MailBodyHTML.bananaSignature, nil, false, false, []),
            ("new without signature", handWritten, nil, nil, false, false, []),
            ("reply by hand", handWritten, MailBodyHTML.bananaSignature, replyQuote, true, false, []),
            ("reply all", handWritten, MailBodyHTML.bananaSignature, replyQuote, true, false, [lin]),
            ("reply without signature", handWritten, nil, replyQuote, true, false, []),
            ("assistant reply", assistant, MailBodyHTML.bananaSignature, replyQuote, true, false, []),
            ("assistant reply all", assistant, MailBodyHTML.bananaSignature, replyQuote, true, false, [lin]),
            ("forward", handWritten, MailBodyHTML.bananaSignature, forwardQuote, false, true, []),
            ("forward without words", MailText(blocks: []), nil, forwardQuote, false, true, []),
        ]
        for (index, path) in paths.enumerated() {
            var written = draft()
            written.body = path.body; written.signature = path.signature; written.quote = path.quote
            written.isReply = path.isReply; written.isForward = path.isForward
            written.to = [sam]; written.cc = path.cc
            let composed = try GmailDraftComposition(snapshot: .init(written))
            var wire = gmailDraft(composed.html, plain: composed.plain, to: "Sam Lee <sam@lee.example>",
                                  cc: path.cc.isEmpty ? nil : "Lin <lin@plan.example>")
            wire.id = "path-\(index)"; wire.message.id = "message-\(index)"
            try await source.importDraft(wire, account: "noor@plan.example")
            let rows = try await source.records()
            let opened = try XCTUnwrap(rows.first { $0.remote?.id == wire.id }?.snapshot, path.name)
            XCTAssertEqual(opened.format, .banana, path.name)
            XCTAssertEqual(MailBodyHTML.html(opened.body), MailBodyHTML.html(path.body), path.name)
            XCTAssertEqual(opened.signature?.fragment, path.signature?.fragment, path.name)
            XCTAssertEqual(opened.signature?.text, path.signature.map(MailDraftRecord.Part.init)?.text, path.name)
            XCTAssertEqual(opened.quote?.fragment, path.quote?.fragment, path.name)
            XCTAssertEqual(opened.cc.map(\.address), path.cc.map(\.address), path.name)
            let reopened = MailBodyHTML.message(body: opened.body, signature: opened.signature?.value, quote: opened.quote?.value)
            XCTAssertEqual(reopened.html, composed.html, path.name)
        }
    }

    func testInlinePicturesAndReplyToSurviveEditingAGmailDraft() async throws {
        let (_, store, api) = try await setup(); let source = driver(store, api)
        let html = #"<div dir="ltr">Price list below.<div class="gmail_signature"><img src="cid:logo@plan.example" alt="Plan"></div></div>"#
        let picture = GmailPart(partId: "1", mimeType: "image/png", filename: "logo.png",
            headers: [GmailHeader(name: "Content-ID", value: "<logo@plan.example>"), GmailHeader(name: "Content-Disposition", value: "inline; filename=logo.png")],
            body: GmailPartBody(attachmentId: "logo-part", size: 42))
        var wire = gmailDraft(html, plain: "Price list below.", headers: [GmailHeader(name: "Reply-To", value: "Front desk <desk@plan.example>")])
        let alternative = try XCTUnwrap(wire.message.payload)
        wire.message.payload = GmailPart(partId: "", mimeType: "multipart/related", headers: alternative.headers,
            parts: [GmailPart(partId: "0", mimeType: alternative.mimeType, parts: alternative.parts), picture])
        await api.setFetched(wire)
        try await source.importDraft(wire, account: "noor@plan.example")
        let rows = try await source.records()
        let imported = try XCTUnwrap(rows.first?.snapshot)
        XCTAssertEqual(imported.format, .banana)
        XCTAssertEqual(imported.attachments.map(\.contentID), ["logo@plan.example"])
        XCTAssertEqual(imported.replyTo?.map(\.address), ["desk@plan.example"])
        var edit = imported.value
        edit.body = MailPlainText.text("Updated price list below.")
        try await source.save(edit)
        try await source.flush(edit.id)
        let requests = await api.requests
        let content = try XCTUnwrap(requests.last?.content)
        XCTAssertEqual(content.replyTo, [.init(address: "desk@plan.example", name: "Front desk")])
        XCTAssertEqual(content.attachments.map(\.contentID), ["logo@plan.example"])
        XCTAssertTrue(content.html.contains("cid:logo@plan.example"))
    }

    func testOnlyADraftFromAnAddressBananaCannotSendFromStaysWithGmail() async throws {
        let (_, store, api) = try await setup(); let source = driver(store, api)
        let wire = gmailDraft("<div>From the team address</div>", from: "Team <team@plan.example>")
        await api.setFetched(wire)
        try await source.importDraft(wire, account: "noor@plan.example")
        let rows = try await source.records()
        let imported = try XCTUnwrap(rows.first?.snapshot)
        XCTAssertEqual(imported.format, .foreign)
        do { _ = try await source.makeEditable(imported.id); XCTFail("Banana cannot write as another address") }
        catch MailDraftDriver.Failure.notEditable {}
        XCTAssertEqual(MailDraftDriver.keptReferences((0..<150).map { "<r\($0)@plan.example>" }).count, MailDraftDriver.maximumReferences)
        XCTAssertEqual(MailDraftDriver.keptReferences((0..<150).map { "<r\($0)@plan.example>" }).first, "<r0@plan.example>")
        XCTAssertEqual(MailDraftDriver.keptReferences((0..<150).map { "<r\($0)@plan.example>" }).last, "<r149@plan.example>")
    }

    func testGmailFormattedDraftEditsTheSameProviderDraftAndKeepsFiles() async throws {
        let (_, store, api) = try await setup(); let source = driver(store, api)
        let html = #"<div dir="ltr">Hello <b>world</b><div class="gmail_signature">Noor</div></div><br><div class="gmail_quote gmail_quote_container"><blockquote>Earlier message</blockquote></div>"#
        var wire = remote("gmail-version", subject: "Original", attachment: true)
        wire.message.payload?.parts?[0].mimeType = "text/html"
        wire.message.payload?.parts?[0].body = .init(size: html.utf8.count, data: Data(html.utf8).base64EncodedString())
        wire.message.payload?.headers?.append(.init(name: "References", value: "<first@plan.example> <second@plan.example>"))
        await api.setFetched(wire)
        try await source.importDraft(wire, account: "noor@plan.example")
        let rows = try await source.records()
        let imported = try XCTUnwrap(rows.first?.snapshot)
        XCTAssertEqual(imported.format, .banana)
        XCTAssertTrue(imported.body.blocks.flatMap(\.runs).contains { $0.text == "world" && $0.style.contains(.bold) })
        XCTAssertEqual(imported.signature?.fragment.html.contains("Noor"), true)
        XCTAssertEqual(imported.quote?.fragment.html.contains("Earlier message"), true)
        var edit = imported.value
        edit.subject = "Edited on phone"
        try await source.save(edit)
        let saved = try await source.record(edit.id)
        XCTAssertEqual(saved?.snapshot.originalHTML, html)
        XCTAssertEqual(saved?.snapshot.references, ["<first@plan.example>", "<second@plan.example>"])
        try await source.flush(edit.id)
        let requests = await api.requests
        XCTAssertEqual(requests.map(\.action), [.update])
        XCTAssertEqual(requests.first?.id, wire.id)
        XCTAssertEqual(requests.first?.expectedMessageID, "gmail-version")
        XCTAssertEqual(requests.first?.content?.html, html)
        XCTAssertEqual(requests.first?.content?.references, ["<first@plan.example>", "<second@plan.example>"])
        XCTAssertEqual(requests.first?.content?.attachments.first?.mimeType, "application/pdf")
        XCTAssertEqual(requests.first?.content?.attachments.first?.chunks, [MailDraftFiles.hash(Data(repeating: 7, count: 42))])
        let savedInGmail = try await source.record(edit.id)
        edit = try XCTUnwrap(savedInGmail?.snapshot.value)
        edit.body = try MailHTMLPreparer.prepare(plain: nil, html: "<div>Edited <b>again</b></div>").text
        try await source.save(edit)
        try await source.flush(edit.id)
        let subsequent = await api.requests
        let changed = try XCTUnwrap(subsequent.last?.content?.html)
        XCTAssertEqual(subsequent.map(\.id), [wire.id, wire.id])
        XCTAssertTrue(changed.contains("Edited"))
        XCTAssertTrue(changed.contains("Earlier message"))
        XCTAssertTrue(changed.contains("Noor"))
        XCTAssertFalse(changed.contains("world"))
    }

    func testStaleEditorCannotReplaceAnAttachmentWithTheSamePartID() async throws {
        let (_, store, api) = try await setup(); let source = driver(store, api)
        let account = "noor@plan.example"
        try await source.importDraft(remote("v1", subject: "Original", attachment: true), account: account)
        let initial = try await source.records()
        var stale = try XCTUnwrap(initial.first?.snapshot.value)
        let newer = remote("v2", subject: "Other device", attachment: true)
        await api.setFetched(newer)
        try await source.importDraft(newer, account: account)
        do { try await source.removeAttachment("file", from: stale.id, basedOn: stale.editToken); XCTFail("Changed a newer attachment") }
        catch MailDraftDriver.Failure.changed {}
        let afterRemove = try await source.record(stale.id)
        XCTAssertEqual(afterRemove?.snapshot.attachments.map(\.id), ["file"])
        stale.subject = "Local edits"
        try await source.save(stale)
        do { try await source.resolveConflict(stale.id, keepMine: true); XCTFail("Previous attachment has not been downloaded") }
        catch MailDraftDriver.Failure.attachmentsNotReady {}
        let conflicted = try await source.record(stale.id)
        XCTAssertEqual(conflicted?.snapshot.subject, "Local edits")
        XCTAssertEqual(conflicted?.snapshot.attachmentMessageID, "v1")
        XCTAssertEqual(conflicted?.conflict, true)
        let requests = await api.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testDraftsListsTwoDraftsInOneThreadAcrossPageBoundary() async throws {
        let (_, store, api) = try await setup(); let source = driver(store, api)
        var first = draft()
        first.isReply = true
        first.replyToMessage = .init(account: first.account, message: "received")
        var second = draft()
        second.conversation = first.conversation
        second.editedAt = first.editedAt
        try await source.create(first)
        try await source.create(second)
        let page = try await source.page(account: first.account, outbox: false, before: nil, limit: 1)
        let shown = try XCTUnwrap(page.first?.snapshot)
        let cursor = MailOrderKey(group: 0, sortKey: Int64(shown.editedAt.timeIntervalSince1970 * 1000),
                                  tie: MailMessageImporter.tie(account: shown.account, thread: shown.id.raw))
        let rest = try await source.page(account: first.account, outbox: false, before: cursor, limit: 1)
        XCTAssertEqual(Set((page + rest).map(\.snapshot.id)), Set([first.id, second.id]))
        let exact = try await source.editableReply(in: first.conversation, message: try XCTUnwrap(first.replyToMessage), rfcID: nil)
        XCTAssertEqual(exact?.snapshot.id, first.id)
    }
    func testForwardMaterializesAttachmentsBeforeCreatingTheGmailDraft() async throws {
        let (_, store, api) = try await setup(); let source = driver(store, api)
        await api.setFetched(remote("original", subject: "Original", attachment: true))
        var local = draft(); local.isForward = true
        local.attachments = [.init(id: "file", name: "notes.pdf", bytes: 42, file: nil, isExecutable: false)]
        try await source.create(local, forwardMessageID: "original")
        try await source.flush(local.id)
        let requests = await api.requests
        XCTAssertEqual(requests.map(\.action), [.create])
        XCTAssertEqual(requests.first?.content?.attachments.first?.bytes, 42)
        local.subject = "Later edit"; try await source.save(local)
        let saved = try await source.record(local.id)
        XCTAssertNotNil(saved?.snapshot.attachments.first?.file)
    }

    func testDraftAndUnknownCreateIdentitySurviveReopeningWithoutCrossAccountReads() async throws {
        let (directories, store, api) = try await setup(); let source = driver(store, api); let value = draft()
        try await source.create(value); await api.setLost(true)
        do { try await source.flush(value.id); XCTFail("Expected unknown outcome") } catch {}
        let beforeRead = try await source.record(value.id)
        let before = try XCTUnwrap(beforeRead)
        let reopened = try await Task.detached { try MailIntentStore(directories: directories) }.value
        let next = driver(reopened, api)
        await api.setLost(false); try await next.flush(value.id)
        let requests = await api.requests
        XCTAssertEqual(requests.count, 2); XCTAssertEqual(requests[0], requests[1])
        XCTAssertEqual(before.pending?.operationID, requests[1].operationID)
        let afterRead = try await next.record(value.id)
        let after = try XCTUnwrap(afterRead)
        XCTAssertNil(after.pending); XCTAssertEqual(after.remote?.id, "gmail-draft")
        let other = try await driver(reopened, api, scope: "different-account").record(value.id)
        XCTAssertNil(other)
    }
    func testEmptyAndHeldDraftDeliveryWorkAcrossAnHour() async throws {
        let (_, store, api) = try await setup()
        let source = driver(store, api)
        let start = Date(timeIntervalSince1970: 100)
        let end = start.addingTimeInterval(3600)
        func countPasses(reference: Bool) async throws -> Int {
            var due: Date? = start, passes = 0
            while let now = due, now <= end {
                passes += 1
                guard passes <= 130 else { throw MailDraftDriver.Failure.changed }
                if reference {
                    var cursor = "", wake = now.addingTimeInterval(30)
                    while true {
                        let records = try await source.pendingRecords(after: cursor)
                        guard let last = records.last else { break }
                        for record in records {
                            if record.state == .held, let date = record.sendAt, date > now { wake = min(wake, date) }
                            try await source.flush(record.snapshot.id, now: now)
                        }
                        cursor = last.snapshot.id.raw
                    }
                    due = wake
                } else {
                    due = try await source.deliverPending(at: now)
                }
            }
            return passes
        }
        let emptyReference = try await countPasses(reference: true)
        let empty = try await countPasses(reference: false)
        XCTAssertEqual(emptyReference, 121)
        XCTAssertEqual(empty, 1)
        let value = draft()
        try await source.create(value)
        try await source.flush(value.id, now: start)
        try await source.queueSend(value.id, options: .init(hold: 7200, thenDone: false), now: start)
        let held = try await countPasses(reference: false)
        let heldReference = try await countPasses(reference: true)
        XCTAssertEqual(heldReference, 121)
        XCTAssertEqual(held, 1)
        let requests = await api.requests
        XCTAssertEqual(requests.map(\.action), [.create])
        let evidence = XCTAttachment(string: "simulatedSeconds=3600 emptyPasses=\(emptyReference),\(empty) heldPasses=\(heldReference),\(held) providerWrites=\(requests.count)")
        evidence.name = "Draft delivery scheduler work"
        evidence.lifetime = .keepAlways
        add(evidence)
    }

    func testDeliverySleepsUntilHeldSendAndStopsForAnEmptyOutbox() async throws {
        let (directories, store, api) = try await setup()
        let source = driver(store, api)
        let now = Date(timeIntervalSince1970: 100)
        let empty = try await source.deliverPending(at: now)
        XCTAssertNil(empty)
        let value = draft()
        try await source.create(value)
        _ = try await source.deliverPending(at: now)
        let quiet = try await source.deliverPending(at: now)
        XCTAssertNil(quiet)
        try await source.queueSend(value.id, options: .init(hold: 90, thenDone: false), now: now)
        let due = now.addingTimeInterval(90)
        let wake = try await source.deliverPending(at: now)
        XCTAssertEqual(wake, due)
        let beforeSend = await api.requests
        XCTAssertEqual(beforeSend.map(\.action), [.create])
        await api.setLost(true)
        let retry = try await source.deliverPending(at: due)
        XCTAssertEqual(retry, due.addingTimeInterval(30))
        let attempted = await api.requests
        XCTAssertEqual(attempted.map(\.action), [.create, .send])
        let reopened = try await Task.detached { try MailIntentStore(directories: directories) }.value
        let afterRelaunch = driver(reopened, api)
        await api.setLost(false)
        _ = try await afterRelaunch.deliverPending(at: try XCTUnwrap(retry))
        let recovered = try await afterRelaunch.record(value.id)
        let final = await api.requests
        XCTAssertEqual(recovered?.state, .sent)
        XCTAssertEqual(final.count, 3)
        XCTAssertEqual(final.last, attempted.last, "Retry the persisted operation after a lost response")
        let drained = try await afterRelaunch.deliverPending(at: due.addingTimeInterval(60))
        XCTAssertNil(drained)
    }

    func testAcknowledgementCannotEraseAnEditMadeDuringUpload() async throws {
        let (_, store, api) = try await setup(); let source = driver(store, api); var value = draft()
        try await source.create(value); value.subject = "Newer edit"; let edited = value
        await api.setHook { try await source.save(edited) }
        try await source.flush(value.id)
        let requests = await api.requests
        XCTAssertEqual(requests.map(\.action), [.create, .update])
        XCTAssertEqual(requests[1].content?.subject, "Newer edit")
        let resultRead = try await source.record(value.id)
        let result = try XCTUnwrap(resultRead)
        XCTAssertEqual(result.snapshot.subject, "Newer edit"); XCTAssertEqual(result.revision, result.acknowledgedRevision)
    }
    func testCancelBeforeHandoffAndUncertainSendReuseOnlyTheSavedIdentity() async throws {
        let (_, store, api) = try await setup(); let source = driver(store, api); let value = draft()
        try await source.create(value); try await source.flush(value.id)
        let now = Date(timeIntervalSince1970: 100)
        try await source.queueSend(value.id, options: .init(hold: 10, thenDone: false), now: now)
        let cancelled = try await source.cancelSend(value.id); XCTAssertTrue(cancelled)
        try await source.queueSend(value.id, options: .init(hold: 0, thenDone: false), now: now)
        await api.setLost(true)
        do { try await source.flush(value.id, now: now); XCTFail("Expected unknown outcome") } catch {}
        let cannotCancel = try await source.cancelSend(value.id); XCTAssertFalse(cannotCancel)
        await api.setLost(false); try await source.flush(value.id, now: now)
        let requests = await api.requests
        XCTAssertEqual(requests[1].action, .send); XCTAssertEqual(requests[1], requests[2])
        let result = try await source.record(value.id); XCTAssertEqual(result?.state, .sent)
        XCTAssertEqual(result?.sentMessage, MailMessageID(account: value.account, message: "sent"))
    }
}

extension MailDraftDriverTests {
    func testLegacyUnknownSendWaitsForExplicitKeepAsDraftAndNeverResends() async throws {
        let (_, store, api) = try await setup()
        let value = draft()
        var record = MailDraftRecord(scope: "account-context", snapshot: .init(value))
        record.state = .uncertain; record.legacyReview = true
        let saved = try await store.putDraftRecord(record, expectedGeneration: nil)
        XCTAssertTrue(saved)
        let source = driver(store, api)
        try await source.flush(value.id)
        let before = await api.requests
        XCTAssertTrue(before.isEmpty)
        do { try await source.save(value); XCTFail("Unconfirmed legacy send became editable") }
        catch { XCTAssertTrue(error is MailDraftDriver.Failure) }
        try await source.keepLegacyAsDraft(value.id)
        try await source.flush(value.id)
        let actions = await api.requests.map(\.action)
        XCTAssertEqual(actions, [.create])
        let recovered = try await source.record(value.id)
        XCTAssertEqual(recovered?.state, .editing)
        XCTAssertNil(recovered?.legacyReview)
    }

    func testDraftStatesSuppressProviderDraftAfterSendOrDeleteAndUseConversationIndex() async throws {
        let (directories, store, api) = try await setup()
        let source = driver(store, api)
        let plan = try await store.explainDraftStatesQuery()
        XCTAssertTrue(plan.contains("draft_outbox_conversation"), plan)
        XCTAssertFalse(plan.contains("TEMP B-TREE"), plan)

        var value = draft()
        value.conversation = MailConversationID(account: value.account, thread: "thread-stale-draft")
        try await source.create(value)

        let editing = try await source.draftStates(among: [value.conversation])
        XCTAssertEqual(editing.active, [value.conversation])
        XCTAssertTrue(editing.suppressed.isEmpty)

        try await source.queueSend(value.id, options: .init(hold: 0, thenDone: false))
        let queued = try await source.draftStates(among: [value.conversation])
        XCTAssertTrue(queued.active.isEmpty)
        XCTAssertEqual(queued.suppressed, [value.conversation])

        try await source.flush(value.id, now: Date.distantFuture)
        let sent = try await source.draftStates(among: [value.conversation])
        XCTAssertTrue(sent.active.isEmpty)
        XCTAssertEqual(sent.suppressed, [value.conversation])

        let stores = try await Task.detached {
            try MailStores.open(directories, migrations: MailSlices.migrations())
        }.value
        try await stores.index.write { db in
            try db.execute(sql: "INSERT INTO account(account_pk, email) VALUES (1, ?)", arguments: [value.account])
            try db.execute(sql: "INSERT INTO thread(thread_pk, account_pk, gmail_id, tie, flags) VALUES (1, 1, ?, 1, ?)",
                           arguments: [value.conversation.thread, MailThreadFlags.hasDraft.rawValue])
            try db.execute(sql: "INSERT INTO label(label_pk, account_pk, gmail_id, name, kind) VALUES (1, 1, 'INBOX', 'INBOX', 0), (2, 1, 'DRAFT', 'DRAFT', 0)")
            try db.execute(sql: "INSERT INTO message(msg_pk, account_pk, thread_pk, gmail_id, internal_date, fetch_state, flags) VALUES (1, 1, 1, 'incoming', 1000, 1, 0), (2, 1, 1, 'draft-msg', 2000, 1, ?)",
                           arguments: [MailMessageFlags.fromMe.rawValue])
            try db.execute(sql: "INSERT INTO message_label(msg_pk, label_pk) VALUES (1, 1), (2, 2)")
            _ = try MailIndexWriter.rebuildThread(1, facts: MailMessageImporter.facts(threadPK: 1, in: db), myAddresses: [value.account], in: db)
            let beforeFlags = try Int.fetchOne(db, sql: "SELECT flags FROM thread WHERE thread_pk=1") ?? 0
            XCTAssertTrue(MailThreadFlags(rawValue: beforeFlags).contains(.hasDraft))

            _ = try MailIndexWriter.pruneConsumedDraftMessage(account: value.account, gmailID: "draft-msg", myAddresses: [value.account], in: db)
            let afterFlags = try Int.fetchOne(db, sql: "SELECT flags FROM thread WHERE thread_pk=1") ?? 0
            XCTAssertFalse(MailThreadFlags(rawValue: afterFlags).contains(.hasDraft))
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM message"), 1)
        }
    }

    func testHTMLDraftImportPreservesBlankLinesForGmailAndBananaMarkup() async throws {
        let (_, store, api) = try await setup()
        let source = driver(store, api)
        let html = "<div>First paragraph</div><div><br></div><div>Second paragraph</div><div>\u{00A0}</div><div>Third paragraph</div><div class=\"gmail_quote\"><blockquote>Quoted</blockquote></div>"
        let part = GmailPart(partId: "html", mimeType: "text/html",
                             body: GmailPartBody(size: html.utf8.count, data: Data(html.utf8).base64EncodedString()))
        let wire = GmailDraftValue(id: "draft-blanks",
                                   message: GmailMessage(id: "msg-blanks", threadId: "t-blanks", internalDate: 1000,
                                                         payload: GmailPart(mimeType: "text/html",
                                                                            headers: [GmailHeader(name: "Subject", value: "Blanks")],
                                                                            body: part.body)))
        try await source.importDraft(wire, account: "noor@plan.example")
        let records = try await source.records()
        let imported = try XCTUnwrap(records.first?.snapshot)
        XCTAssertEqual(MailRichText.attributed(imported.body).characters.map(String.init).joined(),
                       "First paragraph\n\nSecond paragraph\n\nThird paragraph")
        XCTAssertEqual(MailBodyHTML.html(imported.body),
                       "<p>First paragraph</p><p>Second paragraph</p><p>Third paragraph</p>")

        let pHTML = "<p>Alpha</p><p><br></p><p>Beta</p>"
        let pPrepared = try MailHTMLPreparer.prepare(plain: nil, html: pHTML, preserveBlankLines: true)
        XCTAssertEqual(String(MailRichText.attributed(pPrepared.text).characters), "Alpha\n\n\nBeta")
        XCTAssertEqual(MailBodyHTML.html(pPrepared.text), "<p>Alpha</p><p><br></p><p>Beta</p>")
    }

    func testScopedServiceReplyThroughGmailReadAndFreshLocalDraftImport() async throws {
        let raw = Data(#"{"id":"gmail-draft","message":{"id":"message-1","threadId":"thread","labelIds":["DRAFT"],"payload":{"mimeType":"text/plain","headers":[{"name":"Subject","value":"Private draft"},{"name":"In-Reply-To","value":"<original@plan.example>"}],"body":{"size":12,"data":"UHJpdmF0ZSBib2R5"}}}}"#.utf8)
        for revision: String? in [nil, "other", "message-1"] {
            let (_, store, provider) = try await setup()
            let receiver = driver(store, provider)
            let cloud = GmailHTTP(cloudTransport: { _, _, _, _, _ in
                .init(data: raw, overnightRevision: revision)
            }, networkAllowed: { true })
            let response = try await cloud.draft(token: "opaque-route", id: "gmail-draft")
            try await receiver.importDraft(response, account: "noor@plan.example")
            let values = try await receiver.records()
            let record = try XCTUnwrap(values.first)
            XCTAssertEqual(values.count, 1)
            XCTAssertEqual(record.presentedDraft.format, .banana)
            XCTAssertTrue(record.presentedDraft.isReply)
            XCTAssertEqual(MailPlainText.string(record.presentedDraft.body), "Private body")
            let states = try await receiver.draftStates(among: [record.snapshot.conversation])
            XCTAssertEqual(states.active, [record.snapshot.conversation])
            XCTAssertEqual(states.aiActive.contains(record.snapshot.conversation), revision == "message-1")
            XCTAssertEqual(record.presentedDraft.receivedOvernight, revision == "message-1")
            XCTAssertFalse(record.snapshot.id.isOvernightAI)
            XCTAssertFalse(record.needsDelivery)
            let writes = await provider.requests
            XCTAssertTrue(writes.isEmpty)
        }
    }

    func testOrdinaryDraftPreventsThreadWideAttributionInEitherOrder() async throws {
        for ordinaryFirst in [true, false] {
            let (_, store, api) = try await setup()
            let source = driver(store, api)
            let ordinary = draft()
            let conversation = ordinary.conversation
            let anchor = MailMessageID(account: ordinary.account, message: "original")
            var assistant = draft(id: MailOvernightDrafts.draftID(for: conversation, anchor: anchor))
            assistant.conversation = conversation
            for each in ordinaryFirst ? [ordinary, assistant] : [assistant, ordinary] {
                try await source.create(each)
            }
            let states = try await source.draftStates(among: [conversation])
            XCTAssertTrue(states.aiActive.isEmpty)
            XCTAssertEqual(states.active, [conversation])
            XCTAssertTrue(states.suppressed.isEmpty)
        }
    }

    func testChangedRevisionLosingItsBodyRevokesOnlyTheBadgeWithoutFetchingUnchangedDrafts() async throws {
        let (_, store, api) = try await setup()
        let source = driver(store, api)
        let account = "noor@plan.example"
        var wire = remote("original", subject: "Saved")
        wire.message.payload?.headers?.append(.init(name: "In-Reply-To", value: "<original@plan.example>"))
        wire.confirmedOvernight = true
        try await source.importDraft(wire, account: account)
        let before = try await source.records()
        let initial = try XCTUnwrap(before.first)
        XCTAssertTrue(initial.hasOvernightAttribution)
        await api.setListing(.init(drafts: [.init(id: wire.id, message: wire.message)], nextPageToken: nil))
        _ = try await source.syncPage(account: account)
        let noReads = await api.reads
        XCTAssertEqual(noReads, 0)
        wire.message.id = "replacement"
        wire.message.payload = nil
        wire.confirmedOvernight = false
        await api.setListing(.init(drafts: [.init(id: wire.id, message: wire.message)], nextPageToken: nil))
        await api.setFetched(wire)
        _ = try await source.syncPage(account: account)
        let after = try await source.records()
        let saved = try XCTUnwrap(after.first)
        XCTAssertEqual(saved.snapshot.id, initial.snapshot.id)
        XCTAssertEqual(saved.snapshot.body, initial.snapshot.body)
        XCTAssertEqual(saved.snapshot.subject, "Saved")
        XCTAssertEqual(saved.remote, initial.remote)
        XCTAssertEqual(saved.revision, initial.revision)
        XCTAssertFalse(saved.hasOvernightAttribution)
        XCTAssertFalse(saved.needsDelivery)
        let changes = await api.requests
        XCTAssertTrue(changes.isEmpty)
    }

    func testEditingLocallyGeneratedTextDoesNotRetainAnOvernightBadgeFromItsID() async throws {
        let (_, store, api) = try await setup()
        let source = driver(store, api)
        let thread = MailConversationID(account: "noor@plan.example", thread: "reply")
        let anchor = MailMessageID(account: thread.account, message: "original")
        var local = draft(id: MailOvernightDrafts.draftID(for: thread, anchor: anchor))
        local.conversation = thread
        local.isReply = true
        try await source.create(local, inReplyTo: "<original@plan.example>")
        let before = try await source.draftStates(among: [thread])
        XCTAssertEqual(before.aiActive, [thread])
        local.subject = "Edited"
        try await source.save(local)
        let after = try await source.draftStates(among: [thread])
        XCTAssertEqual(after.active, [thread])
        XCTAssertTrue(after.aiActive.isEmpty)
        let saved = try await source.record(local.id)
        XCTAssertEqual(saved?.snapshot.receivedOvernight, false)
        XCTAssertEqual(saved?.snapshot.subject, "Edited")
        XCTAssertTrue(local.id.isOvernightAI)
    }

    func testDisplayOnlyProvenanceCannotSimulateAnEditOrBlockExplicitDiscard() async throws {
        let (_, store, api) = try await setup()
        let source = driver(store, api)
        let current = draft()
        try await source.create(current)
        var displayed = current
        displayed.receivedOvernight = false
        try await source.save(displayed)
        let saved = try await source.record(current.id)
        XCTAssertEqual(saved?.revision, 1)
        try await source.discard(MailDraftDiscard(viewed: displayed))
        let removed = try await source.record(current.id)
        XCTAssertEqual(removed?.state, .deleted)
    }

    func testLegacyPrefixCannotAttributeAReplacedOrEditedRevision() async throws {
        let (_, store, api) = try await setup()
        let source = driver(store, api)
        let thread = MailConversationID(account: "noor@plan.example", thread: "legacy")
        for kind in ["edited", "replaced", "conflict"] {
            let anchor = MailMessageID(account: thread.account, message: kind)
            var reply = draft(id: MailOvernightDrafts.draftID(for: thread, anchor: anchor))
            reply.conversation = thread
            reply.replyToMessage = anchor
            reply.isReply = true
            var record = MailDraftRecord(scope: "account-context", snapshot: .init(reply))
            record.snapshot.inReplyTo = "<original@plan.example>"
            XCTAssertTrue(record.hasOvernightAttribution)
            switch kind {
            case "edited": record.revision += 1
            case "replaced": record.snapshot.editToken = "imported"
            default: record.conflict = true
            }
            XCTAssertFalse(record.hasOvernightAttribution)
            XCTAssertFalse(record.initialOvernightReply)
            XCTAssertEqual(record.presentedDraft.receivedOvernight, false)
            let inserted = try await store.putDraftRecord(record, expectedGeneration: nil)
            XCTAssertTrue(inserted)
            let state = try await source.draftStates(among: [thread])
            XCTAssertTrue(state.active.contains(thread))
            XCTAssertTrue(state.aiActive.isEmpty)
        }
    }

    func testOnlyAnUnchangedLocalOvernightCreateCanRequestAttribution() throws {
        let target = MailConversationID(account: "noor@plan.example", thread: "thread")
        let anchor = MailMessageID(account: target.account, message: "original")
        var ai = draft(id: MailOvernightDrafts.draftID(for: target, anchor: anchor))
        ai.conversation = target
        ai.isReply = true
        var record = MailDraftRecord(scope: "sample", snapshot: .init(ai))
        record.snapshot.inReplyTo = "<original@plan.example>"
        XCTAssertTrue(record.initialOvernightReply)
        record.revision += 1
        XCTAssertFalse(record.initialOvernightReply)
        record.revision = 1
        record.snapshot.receivedOvernight = true
        XCTAssertFalse(record.initialOvernightReply)
        record.snapshot.receivedOvernight = nil
        record.snapshot.importRules = 1
        XCTAssertFalse(record.initialOvernightReply)
        record.snapshot.importRules = nil
        record.state = .held
        XCTAssertFalse(record.initialOvernightReply)
        record.state = .editing
        record.snapshot.id = MailDraftID(raw: "manual")
        XCTAssertFalse(record.initialOvernightReply)
    }

    func testRemoteOriginIsDisplayOnlyAndClearsForLocalAndRemoteEdits() async throws {
        for editLocally in [true, false] {
            let (_, store, api) = try await setup()
            let source = driver(store, api)
            let account = "noor@plan.example"
            var wire = remote("first", subject: "Reply")
            wire.message.payload?.headers?.append(.init(name: "In-Reply-To", value: "<original@plan.example>"))
            wire.confirmedOvernight = true
            try await source.importDraft(wire, account: account)
            let imported = try await source.records()
            let initial = try XCTUnwrap(imported.first)
            let id = initial.snapshot.id
            let thread = initial.snapshot.conversation
            XCTAssertFalse(id.isOvernightAI)
            XCTAssertTrue(initial.snapshot.value.receivedOvernight == true)
            let marked = try await source.draftStates(among: [thread])
            XCTAssertEqual(marked.aiActive, [thread])
            if editLocally {
                var changed = initial.snapshot.value
                changed.subject = "Changed"
                try await source.save(changed)
            } else {
                wire.message.id = "second"
                wire.confirmedOvernight = false
                try await source.importDraft(wire, account: account)
            }
            let records = try await source.records()
            let after = try XCTUnwrap(records.first)
            XCTAssertEqual(after.snapshot.id, id)
            XCTAssertEqual(after.snapshot.value.receivedOvernight, false)
            let current = try await source.draftStates(among: [thread])
            XCTAssertTrue(current.aiActive.isEmpty)
            XCTAssertEqual(current.active, [thread])
        }
    }

    func testDraftStatesIdentifyOvernightAIDraftsSeparatelyFromHumanDrafts() async throws {
        let (_, store, api) = try await setup()
        let source = driver(store, api)

        var human = draft()
        human.conversation = MailConversationID(account: human.account, thread: "thread-human")
        try await source.create(human)

        let aiConversation = MailConversationID(account: human.account, thread: "thread-overnight")
        let anchor = MailMessageID(account: human.account, message: "msg-1")
        var ai = draft(id: MailOvernightDrafts.draftID(for: aiConversation, anchor: anchor))
        ai.conversation = aiConversation
        try await source.create(ai)

        let states = try await source.draftStates(among: [human.conversation, aiConversation])
        XCTAssertEqual(states.active, [human.conversation, aiConversation])
        XCTAssertEqual(states.aiActive, [aiConversation])
        XCTAssertTrue(states.suppressed.isEmpty)
    }
}
