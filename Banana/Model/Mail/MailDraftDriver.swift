#if !BANANA_PUBLIC
import Foundation
import SwiftSoup

actor MailDraftDriver {
    enum Failure: Error { case notFound, changed, notEditable, unsupportedSchedule, attachmentsNotReady }
    static let importRules = 2
    static let maximumReferences = 100
    let scope: String
    private let store: MailIntentStore
    private let api: any GmailDraftAPI
    private let token: @Sendable (String) async throws -> String
    private let allowed: @Sendable (String) async -> Bool
    private let compose: @Sendable (MailDraftRecord.Snapshot) throws -> GmailDraftComposition
    private let sendAs: @Sendable (String) async -> Set<String>
    private let changed: @Sendable (MailDraftRecord, _ becamePending: Bool) -> Void
    private var running = Set<MailDraftID>()
    init(scope: String, store: MailIntentStore, api: any GmailDraftAPI,
         token: @escaping @Sendable (String) async throws -> String,
         allowed: @escaping @Sendable (String) async -> Bool,
         compose: @escaping @Sendable (MailDraftRecord.Snapshot) throws -> GmailDraftComposition,
         sendAs: @escaping @Sendable (String) async -> Set<String> = { _ in [] },
         changed: @escaping @Sendable (MailDraftRecord, Bool) -> Void = { _, _ in }) {
        self.scope = scope; self.store = store; self.api = api; self.token = token
        self.allowed = allowed; self.compose = compose; self.sendAs = sendAs; self.changed = changed
    }
    func record(_ id: MailDraftID) async throws -> MailDraftRecord? { try await store.draftRecord(scope: scope, id: id) }
    func create(_ draft: MailDraft, inReplyTo: String? = nil, forwardMessageID: String? = nil,
                awaitingFirstEdit: Bool = false, requireNewReply: Bool = false) async throws {
        var value = MailDraftRecord(scope: scope, snapshot: .init(draft))
        value.snapshot.inReplyTo = inReplyTo
        value.snapshot.forwardMessageID = forwardMessageID
        if awaitingFirstEdit { value.awaitingFirstEdit = true }
        guard try await store.putDraftRecord(value, expectedGeneration: nil, requireNewReply: requireNewReply) else { throw Failure.changed }
        changed(value, value.needsDelivery)
    }
    func permitsOvernightDraft(conversation: MailConversationID, anchor: String) async throws -> Bool {
        try await store.permitsOvernightDraft(scope: scope, conversation: conversation, anchor: anchor)
    }

    func insertOvernightDraft(_ record: MailDraftRecord, anchor: MailMessageID, stores: MailStores,
                              isEnabled: @escaping @Sendable () -> Bool) async throws -> Bool {
        guard record.scope == scope else { return false }
        return try await store.insertOvernightDraft(record, anchor: anchor, stores: stores, isEnabled: isEnabled)
    }
    func insertOvernightOutcome(_ payload: Data, conversation: MailConversationID, anchor: MailMessageID, rfcID: String,
                                stores: MailStores, isEnabled: @escaping @Sendable () -> Bool) async throws -> Bool {
        try await store.insertOvernightOutcome(payload, scope: scope, conversation: conversation, anchor: anchor,
                                               rfcID: rfcID, stores: stores, isEnabled: isEnabled)
    }
    func recordOvernightOutcome(_ payload: Data, conversation: MailConversationID, anchor: String) async throws {
        try await store.recordOvernightOutcome(payload, scope: scope, conversation: conversation, anchor: anchor)
    }
    func overnightOutcome(conversation: MailConversationID) async throws -> (anchor: String, payload: Data)? {
        try await store.overnightOutcome(scope: scope, conversation: conversation)
    }
    func overnightReviewPage(account: String, after: String, limit: Int) async throws -> [MailOvernightRecord] {
        try await store.overnightReviewPage(scope: scope, account: account, after: after, limit: limit)
    }
    func isCurrentOvernightReview(_ record: MailOvernightRecord) async throws -> Bool {
        guard record.scope == scope else { return false }
        return try await store.isCurrentOvernightReview(record)
    }
    func clearOvernightOutcome(matching record: MailOvernightRecord) async throws -> Bool {
        try await store.clearOvernightOutcome(scope: scope, matching: record)
    }
    @discardableResult private func mutate(_ id: MailDraftID, _ update: (inout MailDraftRecord) throws -> Void) async throws -> MailDraftRecord {
        for _ in 0..<20 {
            guard var value = try await record(id) else { throw Failure.notFound }
            let generation = value.generation, wasPending = value.needsDelivery
            let priorRevision = value.revision
            let wasAttributed = value.hasOvernightAttribution
            try update(&value)
            if value.revision != priorRevision, wasAttributed {
                value.snapshot.receivedOvernight = false
            }
            if try await store.putDraftRecord(value, expectedGeneration: generation) {
                value.generation = generation + 1
                changed(value, !wasPending && value.needsDelivery)
                return value
            }
        }
        throw Failure.changed
    }
    func pendingRecords(after: String = "") async throws -> [MailDraftRecord] {
        try await store.pendingDraftRecords(scope: scope, after: after)
    }
    func deliverPending(at now: Date = Date()) async throws -> Date? {
        var cursor = "", next: Date?
        let retry = now.addingTimeInterval(30)
        while true {
            try Task.checkCancellation()
            let records = try await pendingRecords(after: cursor)
            guard let last = records.last else { return next }
            for record in records {
                try Task.checkCancellation()
                if record.state == .held, let due = record.sendAt, due > now,
                   record.acknowledgedRevision == record.revision, record.pending == nil, !record.wantsDelete {
                    next = min(next ?? due, due)
                } else {
                    let due = record.state == .held ? record.sendAt : nil
                    let wake = due.flatMap { $0 > now ? min(retry, $0) : nil } ?? retry
                    next = min(next ?? wake, wake)
                    do { try await flush(record.snapshot.id, now: now) }
                    catch is CancellationError { throw CancellationError() }
                    catch { continue }
                }
            }
            cursor = last.snapshot.id.raw
        }
    }
    func forConversation(_ conversation: MailConversationID) async throws -> MailDraftRecord? {
        try await store.draftForConversation(scope: scope, conversation: conversation)
    }
    func editableReply(in conversation: MailConversationID, message: MailMessageID, rfcID: String?) async throws -> MailDraftRecord? {
        try await store.editableReply(scope: scope, conversation: conversation, message: message, rfcID: rfcID)
    }
    func conversationsWithDrafts(among conversations: [MailConversationID]) async throws -> Set<MailConversationID> {
        try await store.conversationsWithDrafts(scope: scope, among: conversations)
    }
    func draftStates(among conversations: [MailConversationID]) async throws -> (active: Set<MailConversationID>, aiActive: Set<MailConversationID>, suppressed: Set<MailConversationID>) {
        try await store.draftStates(scope: scope, among: conversations)
    }
    func page(account: String?, outbox: Bool, before: MailOrderKey?, limit: Int) async throws -> [MailDraftRecord] {
        try await store.draftPage(scope: scope, account: account, outbox: outbox, before: before, limit: limit)
    }
    func hasPendingSends() async throws -> Bool { try await store.hasPendingDraftSends(scope: scope) }
    func records(after: String = "") async throws -> [MailDraftRecord] {
        try await store.draftRecords(scope: scope, after: after)
    }
    func syncPage(account: String, pageToken: String? = nil, scan: String? = nil) async throws -> String? {
        guard await allowed(account) else { return nil }
        let reference = try await token(account)
        let page = try await api.drafts(token: reference, pageToken: pageToken)
        let aliases = await sendAs(account)
        for item in page.drafts ?? [] {
            try Task.checkCancellation()
            guard await allowed(account) else { return nil }
            guard let remoteID = item.id, let messageID = item.message?.id else { continue }
            let existing = try await store.draftRecord(scope: scope, account: account, remoteID: remoteID)
            if let scan { try await store.markDraftSeen(scope: scope, account: account, remoteID: remoteID, scan: scan) }
            if let existing, existing.remote?.message.id == messageID,
               existing.snapshot.format != .foreign || (existing.snapshot.importRules == Self.importRules
                   && !aliases.contains(existing.snapshot.from.address.lowercased())) { continue }
            if let existing {
                _ = try await revokeStaleAttribution(existing, observedMessage: messageID)
                if existing.pending != nil { continue }
            }
            let wire = try await api.draft(token: reference, id: remoteID)
            guard wire.id == remoteID, await allowed(account) else { continue }
            try await importScannedDraft(wire, account: account)
            if let scan { try await store.markDraftSeen(scope: scope, account: account, remoteID: remoteID, scan: scan) }
        }
        return page.nextPageToken
    }
    private func revokeStaleAttribution(_ record: MailDraftRecord, observedMessage: String) async throws -> MailDraftRecord {
        guard record.hasOvernightAttribution, record.remote?.message.id != observedMessage else { return record }
        return try await mutate(record.snapshot.id) { current in
            guard current.generation == record.generation else { throw Failure.changed }
            current.snapshot.receivedOvernight = false
        }
    }
    private static func hasLocalChanges(_ record: MailDraftRecord) -> Bool {
        record.needsDelivery || record.conflict ||
            (record.state == .failed && record.revision > record.acknowledgedRevision)
    }
    func finishScan(account: String, scan: String) async throws {
        guard await allowed(account) else { return }
        let reference = try await token(account)
        var cursor = ""
        repeat {
            try Task.checkCancellation()
            guard await allowed(account) else { return }
            let records = try await store.unseenDraftRecords(scope: scope, account: account, scan: scan, after: cursor)
            guard let last = records.last else { return }
            for record in records {
                guard record.pending == nil, let remote = record.remote else { continue }
                do {
                    let wire = try await api.draft(token: reference, id: remote.id)
                    guard await allowed(account) else { return }
                    try await importScannedDraft(wire, account: account)
                    try await store.markDraftSeen(scope: scope, account: account, remoteID: remote.id, scan: scan)
                } catch GmailError.notFound {
                    guard await allowed(account) else { return }
                    _ = try await mutate(record.snapshot.id) { current in
                        guard current.pending == nil, current.remote == record.remote else { throw Failure.changed }
                        if Self.hasLocalChanges(current) { current.conflict = true }
                        else { current.state = .deleted }
                    }
                }
            }
            cursor = last.snapshot.id.raw
        } while true
    }
    private func importScannedDraft(_ wire: GmailDraftValue, account: String) async throws {
        do { try await importDraft(wire, account: account) }
        catch Failure.notEditable, Failure.notFound { return }
    }
    func importDraft(_ wire: GmailDraftValue, account: String, replacingConflict: Int? = nil) async throws {
        guard let messageID = wire.message.id else { throw Failure.notFound }
        var existing = try await store.draftRecord(scope: scope, account: account, remoteID: wire.id)
        if let replacingConflict, existing?.generation != replacingConflict { throw Failure.changed }
        if let prior = existing {
            existing = try await revokeStaleAttribution(prior, observedMessage: messageID)
        }
        guard let payload = wire.message.payload else { throw Failure.notFound }
        guard existing?.pending == nil || (replacingConflict != nil && existing?.state == .failed && existing?.conflict == true) else { return }
        if let existing, replacingConflict == nil, Self.hasLocalChanges(existing) {
            if existing.remote?.message.id != messageID {
                _ = try await mutate(existing.snapshot.id) { value in
                    guard value.pending == nil else { throw Failure.changed }
                    value.conflict = true
                }
            }
            return
        }
        if replacingConflict == nil, existing?.snapshot.format == .banana,
           existing?.remote?.message.id == messageID { return }
        let headers = MessageHeaders(payload: payload), extracted = MIMEStructure.extract(payload)
        guard extracted.structure.cut == nil, extracted.missingBodyPartIDs.isEmpty, !extracted.bodyTooLarge, !extracted.malformedBody else { throw Failure.notEditable }
        func preparedText(plain: String?, html: String?) throws -> MailText {
            try Task.checkCancellation()
            do { return try MailHTMLPreparer.prepare(plain: plain, html: html, preserveBlankLines: true).text }
            catch is CancellationError { throw CancellationError() }
            catch { throw Failure.notEditable }
        }
        var body = try preparedText(plain: extracted.plain, html: extracted.html)
        if let plain = extracted.plain, extracted.html != nil,
           body.blocks.allSatisfy({ block in
               block.kind == .paragraph && block.runs.allSatisfy { $0.style.isEmpty && $0.link == nil }
           }) {
            let rendered = body.blocks.map { $0.runs.map(\.text).joined() }.joined(separator: " ")
            if rendered.split(whereSeparator: \.isWhitespace) == plain.split(whereSeparator: \.isWhitespace) {
                body = try preparedText(plain: plain, html: nil)
            }
        }
        let editable = extracted.html.flatMap { try? MailHTMLPreparer.editableDraftHTML($0) }
        let references = headers.value("References")?.split(whereSeparator: \.isWhitespace).map(String.init)
        let aliases = await sendAs(account)
        let canEditDirectly = Self.editableDraftMIME(payload) && Self.bananaCanWrite(headers, account: account, aliases: aliases)
        func people(_ name: String) -> [MailPerson] {
            headers.addresses(name).mailboxes.map {
                MailPerson(name: MailAddressRules.displayName($0.name, address: $0.address), address: $0.address,
                    isMe: $0.key == account.lowercased(), isKnown: false, fromTheirMail: false)
            }
        }
        if canEditDirectly, let editable {
            let written = try preparedText(plain: nil, html: editable.body)
            if editable.signature != nil || editable.quote != nil || Self.writtenByBanana(written, html: editable.body) { body = written }
        }
        let id = existing?.snapshot.id ?? MailDraftID(raw: UUID().uuidString.lowercased())
        let from = headers.sender
        let draft = MailDraft(id: id, conversation: .init(account: account, thread: wire.message.threadId ?? "draft:" + wire.id),
            account: account, isReply: headers.value("In-Reply-To") != nil, isForward: false,
            from: .init(account: account, address: from?.address ?? account, name: from?.name, isDefault: from?.key == account.lowercased(), hasSignature: false),
            to: people("To"), cc: people("Cc"), bcc: people("Bcc"), subject: headers.subject ?? "", body: body,
            signature: canEditDirectly ? editable?.signature : nil, quote: canEditDirectly ? editable?.quote : nil,
            attachments: extracted.structure.attachments.map {
                MailDraftAttachment(id: $0.partID, name: $0.name, bytes: $0.size ?? 0,
                                    file: nil, isExecutable: false, mimeType: $0.mimeType, contentID: $0.contentID)
            }, format: canEditDirectly ? .banana : .foreign, schedule: nil, remindIfNoReply: nil, delivery: nil,
            encodedBytes: wire.message.sizeEstimate ?? 0, editedAt: Date(timeIntervalSince1970: Double(wire.message.internalDate ?? 0) / 1000))
        var value = MailDraftRecord(scope: scope, snapshot: .init(draft))
        value.snapshot.importRules = Self.importRules
        value.snapshot.receivedOvernight = wire.confirmedOvernight && draft.isReply && canEditDirectly
        value.snapshot.inReplyTo = headers.value("In-Reply-To")
        value.snapshot.references = references.map(Self.keptReferences)
        let replyTo = people("Reply-To")
        value.snapshot.replyTo = replyTo.isEmpty ? nil : replyTo
        if canEditDirectly {
            value.snapshot.originalPlain = extracted.plain
            value.snapshot.originalHTML = extracted.html
            if !draft.attachments.isEmpty { value.snapshot.attachmentMessageID = messageID }
        }
        if let existing, existing.snapshot.inReplyTo == value.snapshot.inReplyTo {
            value.snapshot.replyToMessage = existing.snapshot.replyToMessage
        }
        value.snapshot.editToken = UUID().uuidString.lowercased()
        value.remote = .init(id: wire.id, message: .init(id: messageID, threadId: wire.message.threadId))
        value.acknowledgedRevision = value.revision
        guard try await store.putDraftRecord(value, expectedGeneration: existing?.generation) else { throw Failure.changed }
        value.generation = (existing?.generation ?? -1) + 1
        changed(value, false)
    }

    private static func editableDraftMIME(_ part: GmailPart) -> Bool {
        let type = part.mimeType?.lowercased()
        if let name = part.filename, !name.isEmpty {
            return (part.parts ?? []).isEmpty && type?.hasPrefix("message/") != true && type?.hasPrefix("multipart/") != true
        }
        if type == "multipart/mixed" || type == "multipart/alternative" || type == "multipart/related" {
            return (part.parts ?? []).allSatisfy(editableDraftMIME)
        }
        return (part.parts ?? []).isEmpty && type?.hasPrefix("message/") != true && type?.hasPrefix("multipart/") != true
    }

    static func writtenByBanana(_ text: MailText, html: String) -> Bool {
        guard let written = try? SwiftSoup.parseBodyFragment(MailBodyHTML.html(text)).body()?.html(),
              let found = try? SwiftSoup.parseBodyFragment(html).body()?.html() else { return false }
        return written == found
    }

    static func bananaCanWrite(_ headers: MessageHeaders, account: String, aliases: Set<String> = []) -> Bool {
        let sender = headers.sender?.key ?? account.lowercased()
        return (headers.value("From") == nil || headers.sender != nil)
            && (sender == account.lowercased() || aliases.contains(sender))
            && ["To", "Cc", "Bcc", "Reply-To"].allSatisfy {
                let list = headers.addresses($0)
                return list.isComplete && !list.hasGroup
            }
    }

    static func keptReferences(_ references: [String]) -> [String] {
        guard references.count > maximumReferences, let first = references.first else { return references }
        return [first] + references.suffix(maximumReferences - 1)
    }
    func keepLegacyAsDraft(_ id: MailDraftID) async throws {
        _ = try await mutate(id) { value in
            guard value.legacyReview == true else { throw Failure.notEditable }
            value.legacyReview = nil; value.state = .editing; value.sendAt = nil
            value.revision += 1
        }
    }
    func resolveConflict(_ id: MailDraftID, keepMine: Bool) async throws {
        guard let before = try await record(id), before.conflict, let remote = before.remote,
              before.pending == nil || before.state == .failed,
              await allowed(before.snapshot.account) else { throw Failure.notEditable }
        let reference = try await token(before.snapshot.account)
        let fetched: GmailDraftValue?
        do { fetched = try await api.draft(token: reference, id: remote.id) }
        catch GmailError.notFound { fetched = nil }
        guard await allowed(before.snapshot.account) else { throw Failure.changed }
        if keepMine, before.snapshot.forwardMessageID == nil,
           (before.snapshot.attachmentMessageID == nil || before.snapshot.attachmentMessageID != fetched?.message.id),
           before.snapshot.attachments.contains(where: { $0.file == nil }) {
            throw Failure.attachmentsNotReady
        }
        guard let latest = fetched else {
            _ = try await mutate(id) { value in
                guard value.generation == before.generation else { throw Failure.changed }
                value.clearPending(); value.conflict = false
                value.sendAt = nil; value.wantsDelete = false
                if keepMine {
                    value.remote = nil; value.acknowledgedRevision = 0; value.revision += 1; value.state = .editing
                } else { value.state = .deleted }
            }
            return
        }
        guard latest.id == remote.id, let version = latest.message.id else { throw Failure.changed }
        guard try await record(id)?.generation == before.generation else { throw Failure.changed }
        if !keepMine {
            try await importDraft(latest, account: before.snapshot.account, replacingConflict: before.generation)
            return
        }
        _ = try await mutate(id) { value in
            guard value.generation == before.generation else { throw Failure.changed }
            value.remote = .init(id: remote.id, message: .init(id: version, threadId: latest.message.threadId))
            value.clearPending(); value.conflict = false
            value.state = .editing; value.sendAt = nil; value.wantsDelete = false
            value.revision += 1
        }
    }
    func save(_ draft: MailDraft) async throws {
        if try await record(draft.id) == nil { try await create(draft); return }
        _ = try await mutate(draft.id) { value in
            try Self.save(draft, into: &value)
        }
    }
    private static func save(_ draft: MailDraft, into value: inout MailDraftRecord) throws {
        guard !value.wantsDelete else { throw Failure.notEditable }
        guard value.legacyReview != true, value.state == .editing || value.state == .failed || (value.pending?.action != .send && value.state == .uncertain) else { throw Failure.notEditable }
        if value.state == .failed {
            value.clearPending(); value.state = .editing; value.sendAt = nil
        }
        guard value.snapshot.account == draft.account else { throw Failure.changed }
        var incoming = MailDraftRecord.Snapshot(draft)
        incoming.receivedOvernight = value.snapshot.receivedOvernight
        incoming.inReplyTo = value.snapshot.inReplyTo
        incoming.references = value.snapshot.references
        let sameVersion = draft.editToken == (value.snapshot.editToken ?? "local")
        if sameVersion { incoming.attachmentMessageID = value.snapshot.attachmentMessageID }
        incoming.importRules = value.snapshot.importRules
        incoming.replyTo = value.snapshot.replyTo
        if incoming.body == value.snapshot.body, incoming.signature == value.snapshot.signature, incoming.quote == value.snapshot.quote {
            incoming.originalPlain = value.snapshot.originalPlain
            incoming.originalHTML = value.snapshot.originalHTML
        }
        incoming.forwardMessageID = value.snapshot.forwardMessageID
        if sameVersion {
            incoming.attachments = incoming.attachments.map { attachment in
                guard attachment.file == nil, let stored = value.snapshot.attachments.first(where: { $0.id == attachment.id }), stored.file != nil else { return attachment }
                return stored
            }
        }
        var comparable = incoming
        comparable.editedAt = value.snapshot.editedAt
        comparable.encodedBytes = value.snapshot.encodedBytes
        if comparable == value.snapshot { return }
        if !sameVersion { value.conflict = true }
        if value.snapshot.format == .foreign && !value.conflict { throw Failure.notEditable }
        value.snapshot = incoming; value.revision += 1; value.awaitingFirstEdit = nil
    }
    func makeEditable(_ id: MailDraftID) async throws -> MailDraft {
        guard let before = try await record(id), before.state == .editing, !before.conflict,
              before.pending == nil, before.snapshot.format == .foreign, let remote = before.remote,
              await allowed(before.snapshot.account) else { throw Failure.notEditable }
        let reference = try await token(before.snapshot.account)
        let wire = try await api.draft(token: reference, id: remote.id)
        guard wire.id == remote.id, await allowed(before.snapshot.account) else { throw Failure.changed }
        try await importDraft(wire, account: before.snapshot.account)
        guard let after = try await record(id), after.snapshot.format == .banana else { throw Failure.notEditable }
        return after.presentedDraft
    }
    func addAttachment(_ url: URL, to id: MailDraftID, basedOn editToken: String? = nil) async throws -> MailDraftAttachment {
        guard let record = try await record(id), record.state == .editing, record.snapshot.format == .banana else { throw Failure.notEditable }
        let file = try MailDraftFiles.keep(url, directory: store.attachmentDirectory)
        do {
            _ = try await mutate(id) { value in
                guard !value.wantsDelete, value.state == .editing, value.snapshot.format == .banana else { throw Failure.notEditable }
                if let editToken, editToken != (value.snapshot.editToken ?? "local") { throw Failure.changed }
                guard value.snapshot.attachments.reduce(0, { $0 + $1.bytes }) + file.bytes <= MailDraftFiles.maximumBytes else { throw Failure.attachmentsNotReady }
                value.snapshot.attachments.append(file); value.revision += 1; value.awaitingFirstEdit = nil
            }
            return file
        } catch {
            if let file = file.file { try? FileManager.default.removeItem(at: file) }
            throw error
        }
    }
    func removeAttachment(_ attachment: String, from id: MailDraftID, basedOn editToken: String? = nil) async throws {
        _ = try await mutate(id) { value in
            guard !value.wantsDelete, value.state == .editing, value.snapshot.format == .banana else { throw Failure.notEditable }
            if let editToken, editToken != (value.snapshot.editToken ?? "local") { throw Failure.changed }
            value.snapshot.attachments.removeAll { $0.id == attachment }; value.revision += 1
        }
    }
    private func materializeFiles(_ before: MailDraftRecord, forUndo: Bool = false) async throws -> MailDraftRecord {
        let missing = Set(before.snapshot.attachments.filter { $0.file == nil }.map(\.id))
        guard !missing.isEmpty else { return before }
        guard let downloadAPI = api as? any GmailAPI, await allowed(before.snapshot.account) else { throw Failure.attachmentsNotReady }
        let reference = try await token(before.snapshot.account)
        let message: GmailMessage
        if let messageID = before.snapshot.forwardMessageID {
            message = try await downloadAPI.message(token: reference, id: messageID, format: .full)
            guard message.id == messageID else { throw Failure.changed }
        } else if let version = before.snapshot.attachmentMessageID, let remote = before.remote,
                  version == remote.message.id {
            let fetched = try await api.draft(token: reference, id: remote.id)
            guard fetched.id == remote.id, fetched.message.id == version else {
                _ = try await mutate(before.snapshot.id) { value in
                    guard value.generation == before.generation else { throw Failure.changed }
                    value.conflict = true
                }
                throw Failure.changed
            }
            message = fetched.message
        } else {
            throw Failure.attachmentsNotReady
        }
        let files = try await MailDraftFiles.download(message, token: reference, api: downloadAPI,
            directory: store.attachmentDirectory, selected: missing)
        do {
            guard Set(files.map(\.id)) == missing, await allowed(before.snapshot.account) else { throw Failure.attachmentsNotReady }
            return try await mutate(before.snapshot.id) { value in
                guard [.editing, .held].contains(value.state), value.pending == nil,
                      value.generation == before.generation else { throw Failure.changed }
                value.snapshot.attachments = value.snapshot.attachments.map { original in
                    original.file == nil ? (files.first { $0.id == original.id } ?? original) : original
                }
                if !forUndo { value.revision += 1 }
            }
        } catch {
            for file in files { if let url = file.file { try? FileManager.default.removeItem(at: url) } }
            throw error
        }
    }
    private func uploadParts(_ value: MailDraftRecord, token: String) async throws {
        guard let operation = value.pending, let attachments = operation.content?.attachments, !attachments.isEmpty else { return }
        guard let files = value.pendingFiles, files.count == attachments.count else { throw Failure.attachmentsNotReady }
        for (file, description) in zip(files, attachments) {
            guard let url = file.file else { throw Failure.attachmentsNotReady }
            let input = try FileHandle(forReadingFrom: url); defer { try? input.close() }
            var bytes = 0
            for hash in description.chunks {
                try Task.checkCancellation()
                guard await allowed(value.snapshot.account), let data = try MailDraftFiles.readChunk(input),
                      MailDraftFiles.hash(data) == hash else { throw Failure.changed }
                bytes += data.count
                try await api.uploadDraftPart(token: token, operationID: operation.operationID, hash: hash, data: data)
            }
            guard bytes == description.bytes, (try input.read(upToCount: 1))?.isEmpty != false else { throw Failure.changed }
        }
    }
    func queueSend(_ id: MailDraftID, options: MailSendOptions, now: Date = Date(), expectedEditToken: String? = nil) async throws {
        guard options.at == nil else { throw Failure.unsupportedSchedule }
        _ = try await mutate(id) { value in
            guard value.state == .editing, !value.wantsDelete, !value.conflict else { throw Failure.notEditable }
            if let expectedEditToken, expectedEditToken != (value.snapshot.editToken ?? "local") { throw Failure.changed }
            guard value.snapshot.forwardMessageID != nil
                || (value.snapshot.attachmentMessageID != nil && value.snapshot.attachmentMessageID == value.remote?.message.id)
                || value.snapshot.attachments.allSatisfy({ $0.file != nil })
                || (value.remote != nil && value.revision == value.acknowledgedRevision) else { throw Failure.attachmentsNotReady }
            value.state = .held; value.awaitingFirstEdit = nil
            value.thenDone = options.thenDone; value.sendAt = now.addingTimeInterval(max(0, options.hold ?? 10))
        }
    }
    func cancelSend(_ id: MailDraftID) async throws -> Bool {
        do {
            _ = try await mutate(id) { value in
                guard value.state == .held, value.pending?.action != .send else { throw Failure.notEditable }
                value.state = .editing; value.sendAt = nil
            }; return true
        } catch Failure.notEditable { return false }
    }
    private static func verifyDiscard(_ request: MailDraftDiscard, against value: MailDraftRecord) throws {
        guard value.state == .editing, value.pending?.action != .send, value.pending?.action != .delete,
              !value.conflict, value.legacyReview != true, !value.wantsDelete else { throw Failure.notEditable }
        guard value.presentedDraft.discardContent == MailDraftRecord.Snapshot(request.viewed).value.discardContent else {
            throw Failure.changed
        }
        if request.onlyIfUnsubmitted {
            guard value.awaitingFirstEdit == true, value.remote == nil, value.pending == nil,
                  request.unsaved == nil, value.revision == 1 else { throw Failure.changed }
        }
    }
    @discardableResult func discard(_ request: MailDraftDiscard) async throws -> UUID {
        try await prepareDiscard(request)
        return try await commitDiscard(request)
    }
    func prepareDiscard(_ request: MailDraftDiscard) async throws {
        let viewed = request.viewed
        guard let before = try await record(viewed.id) else { throw Failure.notFound }
        try Self.verifyDiscard(request, against: before)
        if before.remote != nil || before.pending != nil {
            guard before.snapshot.format == .banana else { throw Failure.notEditable }
            _ = try await materializeFiles(before, forUndo: true)
        }
    }
    func commitDiscard(_ request: MailDraftDiscard) async throws -> UUID {
        let viewed = request.viewed
        let discardID = UUID()
        _ = try await mutate(viewed.id) { value in
            try Self.verifyDiscard(request, against: value)
            if let unsaved = request.unsaved {
                guard unsaved.id == viewed.id, unsaved.editToken == viewed.editToken, unsaved.account == viewed.account,
                      unsaved.attachments.map(\.id) == viewed.attachments.map(\.id) else { throw Failure.changed }
                try Self.save(unsaved, into: &value)
            }
            if value.remote != nil || value.pending != nil {
                guard value.snapshot.format == .banana else { throw Failure.notEditable }
                for file in value.snapshot.attachments { _ = try MailDraftFiles.describe(file) }
                _ = try compose(value.snapshot)
            }
            value.wantsDelete = true
            value.discardID = discardID
            if value.remote == nil && value.pending == nil { value.state = .deleted }
        }
        return discardID
    }
    func restore(_ id: MailDraftID, discardID: UUID) async throws {
        _ = try await mutate(id) { value in
            guard value.wantsDelete, value.discardID == discardID, !value.conflict,
                  value.state == .editing || value.state == .deleted else { throw Failure.changed }
            guard value.pending?.action != .send else { throw Failure.notEditable }
            if value.state == .deleted {
                value.remote = nil
                value.acknowledgedRevision = 0
                value.revision += 1
                value.state = .editing
            }
            value.discardID = nil
            value.wantsDelete = false
        }
    }
    func retry(_ id: MailDraftID) async throws {
        if let value = try await record(id), value.state == .failed, !value.conflict {
            _ = try await mutate(id) { current in
                guard current.state == .failed, !current.conflict else { throw Failure.changed }
                current.state = current.pending?.action == .send ? .held : .editing
                current.sendAt = current.state == .held ? Date() : nil
                current.clearPending()
            }
        }
        try await flush(id)
    }
    func flush(_ id: MailDraftID, now: Date = Date()) async throws {
        guard running.insert(id).inserted else { return }
        defer { running.remove(id) }
        for _ in 0..<20 {
            try Task.checkCancellation()
            guard var value = try await record(id), value.legacyReview != true, ![.sent, .deleted, .failed].contains(value.state), !value.conflict else { return }
            guard value.awaitingFirstEdit != true else { return }
            guard await allowed(value.snapshot.account) else { return }
            if value.pending == nil {
                let action: GmailDraftMutation.Action
                if value.wantsDelete, value.remote != nil { action = .delete }
                else if value.acknowledgedRevision < value.revision { action = value.remote == nil ? .create : .update }
                else if value.state == .held, let sendAt = value.sendAt, sendAt <= now { action = .send }
                else { return }
                if action == .create || action == .update {
                    do { value = try await materializeFiles(value) }
                    catch { _ = try await mutate(id) { $0.deliveryFailed = true }; throw error }
                    guard !value.conflict, value.pending == nil else { return }
                    if value.wantsDelete || ![.editing, .held].contains(value.state) { continue }
                    if (action == .create) != (value.remote == nil) { continue }
                }
                var content = (action == .create || action == .update) ? try compose(value.snapshot) : nil
                if content != nil { content?.attachments = try value.snapshot.attachments.map(MailDraftFiles.describe) }
                let operation = GmailDraftMutation(operationID: UUID().uuidString.lowercased(), email: value.snapshot.account,
                    action: action, id: value.remote?.id, expectedMessageID: value.remote?.message.id, content: content,
                    overnight: action == .create && value.initialOvernightReply ? true : nil)
                let generation = value.generation
                value.pending = operation; value.pendingRevision = value.revision
                value.pendingFiles = content == nil ? nil : value.snapshot.attachments
                if action == .send { value.state = .sending }
                guard try await store.putDraftRecord(value, expectedGeneration: generation) else { continue }
                value.generation += 1; changed(value, false)
            }
            guard let pending = value.pending else { return }
            do {
                let reference = try await token(value.snapshot.account)
                guard await allowed(value.snapshot.account) else { return }
                try await uploadParts(value, token: reference)
                try Task.checkCancellation()
                guard await allowed(value.snapshot.account) else { return }
                let data: Data
                do { data = try await api.mutateDraft(token: reference, request: pending) }
                catch let refusal as GmailDraftRejection where refusal.badRequest { throw GmailDraftValidationFailure.badRequest }
                struct Sent: Decodable { var id: String; var threadId: String? }
                let sent = pending.action == .send ? try JSONDecoder().decode(Sent.self, from: data) : nil
                let remote: GmailDraftReference? = [.create, .update].contains(pending.action)
                    ? try JSONDecoder().decode(GmailDraftReference.self, from: data) : nil
                _ = try await mutate(id) { current in
                    guard current.pending?.operationID == pending.operationID else { throw Failure.changed }
                    if let remote {
                        current.remote = remote
                        if remote.requiresReview == true {
                            current.clearPending()
                            current.wantsDelete = false
                            current.discardID = nil
                            current.snapshot.receivedOvernight = false
                            current.conflict = true
                            current.state = .failed
                            current.deliveryFailed = true
                            current.sendAt = nil
                            current.thenDone = false
                            return
                        }
                        current.acknowledgedRevision = current.pendingRevision ?? 0
                    }
                    current.clearPending()
                    if pending.action == .send {
                        current.state = .sent
                        if let message = sent?.id { current.sentMessage = MailMessageID(account: current.snapshot.account, message: message) }
                        if let thread = sent?.threadId { current.snapshot.conversation = MailConversationID(account: current.snapshot.account, thread: thread) }
                    }
                    else if pending.action == .delete {
                        if current.wantsDelete {
                            current.state = .deleted
                        } else {
                            current.remote = nil
                            current.acknowledgedRevision = 0
                            current.revision += 1
                        }
                    }
                    else if current.state == .uncertain { current.state = .editing }
                }
            } catch {
                _ = try await mutate(id) { current in
                    guard current.pending?.operationID == pending.operationID else { throw Failure.changed }
                    if error is GmailDraftValidationFailure,
                       pending.action == .create || pending.action == .update {
                        let superseded = current.pendingRevision != current.revision || current.wantsDelete
                        current.clearPending()
                        if current.wantsDelete && current.remote == nil { current.state = .deleted }
                        else if !superseded { current.state = .failed; current.deliveryFailed = true }
                        return
                    }
                    current.deliveryFailed = true
                    if let refusal = error as? GmailDraftRejection, refusal.terminal {
                        if pending.action == .delete || current.wantsDelete {
                            current.clearPending()
                            current.wantsDelete = false
                            current.discardID = nil
                            current.deliveryFailed = true
                        }
                        current.state = .failed; current.conflict = refusal.status == 409
                    } else if pending.action == .send { current.state = .uncertain }
                }
                throw error
            }
        }
    }
}
#endif
