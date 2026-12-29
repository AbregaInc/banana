#if !BANANA_PUBLIC
import Combine
import Foundation
import os

@MainActor
struct MailOvernightPass {
    typealias Reply = (_ context: MailComposerModel.AssistantDraftContext, _ writer: MailAIModel,
                       _ voice: MailVoiceProfile?, _ retryHint: String?) async throws -> MailAIRun

    static let attemptsPerMessage = 3
    static let progressKey = "mailOvernightDraftProgress"
    static let rotationKey = "mailOvernightAccountRotation"

    let suiteName: String?
    let clock: @Sendable () -> Date
    let accounts: [String]
    let isEnabled: (String) -> Bool

    private var defaults: UserDefaults { suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    private enum Outcome: String { case drafted, ruleSkipped, ruleAbstained, skipped, abstained, noRecipient, needsOwner, unchanged, retry }

    var report: (String) -> Void = { _ in }

    static func failureName(_ error: Error) -> String {
        let bridged = error as NSError
        return "\(bridged.domain) \(bridged.code)"
    }

    @discardableResult
    func run(night: MailDraftNight, source: MailLiveSource, isEditing: (MailConversationID) -> Bool,
             invalidations: AnyPublisher<Void, Never>, moduleEnabled: () -> Bool,
             makeWriter: () -> MailAIModel, calendarAuthorized: (String) -> Bool, reply: Reply,
             onVoiceFeedback: (@Sendable (MailVoiceDraftEvent) -> Void)?, log: (String) -> Void) async -> MailOvernightRunSummary? {
        let clock = self.clock
        let defaults = self.defaults
        let key = Self.progressKey
        var totalDrafted = 0
        var totalNotNeeded = 0
        var totalSkipped = 0
        var totalNeedsOwner = 0
        var errors: [String] = []
        var memoryDeferred = false
        var interrupted = false
        let rotation = MailOvernightAccountRotation.resume(defaults.data(forKey: Self.rotationKey), night: night)
        var beganPage = false
        accountLoop: for account in rotation.order(accounts) {
            let cursors = defaults.dictionary(forKey: key) as? [String: Data] ?? [:]
            var scan = MailOvernightScan.resume(cursors[account], night: night)
            if let next = scan.notBefore, clock() < next { continue }
            func persist() {
                guard let data = try? JSONEncoder().encode(scan) else { return }
                var all = defaults.dictionary(forKey: key) as? [String: Data] ?? [:]
                all[account] = data
                defaults.set(all, forKey: key)
            }
            func enabled() -> Bool {
                !Task.isCancelled && isEnabled(account) && clock() < night.end && moduleEnabled()
            }
            guard enabled() else { continue }
            beganPage = true
            let writer = makeWriter()
            var tally = MailOvernightTally()
            defer {
                if let line = tally.line(account: account, model: writer.modelId ?? writer.provider) { log(line) }
                totalDrafted += tally.drafted
                totalNotNeeded += tally.noReply
                totalSkipped += tally.skipped
                totalNeedsOwner += tally.needsOwner
            }
            let page: (conversations: [MailConversation], next: MailOrderKey?)
            do {
                page = try await source.overnightCandidates(since: night.start.addingTimeInterval(-86400), limit: 12, accounts: [account], before: scan.before)
            } catch is CancellationError {
                interrupted = true
                break accountLoop
            } catch {
                let reason = Self.failureName(error)
                log("\(account): couldn’t list mail · \(reason)")
                if errors.count < 5 { errors.append("\(account): couldn’t list mail (\(reason))") }
                continue
            }
            for conversation in page.conversations {
                guard enabled() else {
                    interrupted = true
                    break accountLoop
                }
                if isEditing(conversation.id) { continue }
                guard let latest = conversation.messages.last, !scan.processed.contains(latest.id),
                      let identity = source.accounts.first(where: { $0.id == account && $0.state == .connected })?.identities.first(where: \.isDefault) else { continue }
                do {
                    let outcome = try await draft(conversation, latest: latest, identity: identity, account: account, night: night,
                        source: source, writer: writer, enabled: enabled, isEditing: isEditing, invalidations: invalidations,
                        calendarAuthorized: calendarAuthorized, reply: reply, onVoiceFeedback: onVoiceFeedback)
                    report(outcome.rawValue)
                    switch outcome {
                    case .drafted: tally.drafted += 1
                    case .ruleSkipped: tally.ruleSkipped += 1
                    case .ruleAbstained: tally.ruleAbstained += 1
                    case .skipped: tally.notNeeded += 1
                    case .abstained: tally.abstained += 1
                    case .noRecipient: tally.noRecipient += 1
                    case .needsOwner: tally.needsOwner += 1
                    case .unchanged: continue
                    case .retry:
                        scan.attempted(latest.id, failed: false, limit: Self.attemptsPerMessage)
                        persist()
                        continue
                    }
                    scan.completed(latest.id)
                    persist()
                } catch is CancellationError {
                    interrupted = true
                    break accountLoop
                } catch {
                    if error is MailModelResourceFailure {
                        if let next = rotation.afterMemoryPause(count: accounts.count) {
                            defaults.set(next, forKey: Self.rotationKey)
                        }
                        report("memoryDeferred")
                        memoryDeferred = true
                        log("Paused overnight drafting for memory")
                        break accountLoop
                    }
                    report("failed")
                    tally.failed += 1
                    let reason = Self.failureName(error)
                    log("\(account): one email failed · \(reason)")
                    if errors.count < 5 { errors.append("\(account): \(reason)") }
                    scan.attempted(latest.id, failed: true, limit: Self.attemptsPerMessage)
                    persist()
                }
            }
            if enabled() {
                scan.before = page.next
                scan.notBefore = clock().addingTimeInterval(15 * 60)
                persist()
            }
        }
        if beganPage && !memoryDeferred && !interrupted && !Task.isCancelled {
            defaults.removeObject(forKey: Self.rotationKey)
        }
        if interrupted && totalDrafted + totalNotNeeded + totalSkipped + totalNeedsOwner == 0 && errors.isEmpty { return nil }
        let saved = defaults.dictionary(forKey: key) as? [String: Data] ?? [:]
        let unresolved = accounts.reduce(0) { count, account in
            count + (MailOvernightScan.resume(saved[account], night: night).failedMessages?.count ?? 0)
        }
        let summary = MailOvernightRunSummary(
            finishedAt: clock(),
            drafted: totalDrafted,
            notNeeded: totalNotNeeded,
            needsOwner: totalNeedsOwner,
            failed: unresolved,
            errors: errors, nightStart: night.start, memoryDeferred: memoryDeferred,
            skipped: totalSkipped > 0 ? totalSkipped : nil
        )
        return summary.hasActivity ? summary : nil
    }

    private func draft(_ conversation: MailConversation, latest: MailMessage, identity: MailIdentity, account: String,
                       night: MailDraftNight, source: MailLiveSource, writer: MailAIModel, enabled: () -> Bool,
                       isEditing: (MailConversationID) -> Bool, invalidations: AnyPublisher<Void, Never>,
                       calendarAuthorized: (String) -> Bool, reply: Reply,
                       onVoiceFeedback: (@Sendable (MailVoiceDraftEvent) -> Void)?) async throws -> Outcome {
        let suite = suiteName
        let clock = self.clock
        let nightEnd = night.end
        let addresses = Set(source.accounts.flatMap { $0.identities.map { $0.address.lowercased() } } + [account])
        let body = await source.body(latest.id)
        guard body != .notOnDevice else { return .unchanged }
        var classified = false
        let decision = try await MailAutomaticReplyEligibility.decide(conversation, ownerAddresses: addresses,
            body: body, for: latest.id, calendarAuthorized: calendarAuthorized(account), generate: { request in
                guard enabled(), !isEditing(conversation.id) else { throw CancellationError() }
                try source.checkComposerEvidenceAccess(for: conversation.id)
                classified = true
                let result = try await writer.classify(request)
                try source.checkComposerEvidenceAccess(for: conversation.id)
                return result
            })
        let anchor = latest.id
        let recipients = MailOvernightDrafts.replyRecipients(to: latest, myAddresses: addresses)
        let ownerQuestion: String?
        let run: MailAIRun
        switch decision {
        case .askOwner(let id, let text) where id == anchor:
            guard !recipients.to.isEmpty else { return .noRecipient }
            ownerQuestion = text
            let question = MailReplyPicker.Question(question: text, control: .text, options: [], quote: text)
            run = MailAIRun(outcome: .questions(.init(reply: .needed, questions: [question])), model: nil, thinking: .off)
        case .candidate(let id) where id == anchor:
            guard !recipients.to.isEmpty else { return .noRecipient }
            ownerQuestion = nil
            guard let result = try await write(conversation, latest: latest, identity: identity, account: account,
                recipients: recipients, body: body, source: source, writer: writer, enabled: enabled, isEditing: isEditing,
                reply: reply, onVoiceFeedback: onVoiceFeedback) else { return .abstained }
            run = result
        default:
            if classified { return decision == .skip ? .skipped : .abstained }
            return decision == .skip ? .ruleSkipped : .ruleAbstained
        }
        guard enabled(), !isEditing(conversation.id) else { return .unchanged }
        guard let current = try await source.overnightConversation(conversation.id),
              let last = current.messages.last,
              last == latest, current.subject == conversation.subject else { return .unchanged }
        let freshBody = await source.body(anchor)
        guard enabled(), !isEditing(conversation.id), freshBody == body,
              MailAutomaticReplyEligibility.canRevalidate(current, ownerAddresses: addresses, body: freshBody, for: anchor,
                                                           ownerQuestion: ownerQuestion) else { return .unchanged }
        let permit = OSAllocatedUnfairLock(initialState: true)
        let observation = invalidations.sink { permit.withLock { $0 = false } }
        defer { observation.cancel() }
        let isEnabled: @Sendable () -> Bool = {
            let settings = suite.flatMap(UserDefaults.init(suiteName:)) ?? .standard
            return permit.withLock { $0 } && !Task.isCancelled && clock() < nightEnd &&
                MailOvernightDraftPreferences.read(from: settings).isEnabled(for: account)
        }
        let stored = MailAIStoredOutcome(run, anchor: anchor.message).data
        if case .draft(let text) = run.outcome {
            guard try await source.saveOvernightDraft(body: text, for: conversation.id, anchor: anchor, isEnabled: isEnabled) else { return .retry }
            if let stored { try? await source.recordOvernightOutcome(stored, for: conversation.id, anchor: anchor) }
            return .drafted
        }
        guard let stored, try await source.saveOvernightOutcome(stored, for: conversation.id, anchor: anchor, isEnabled: isEnabled) else { return .retry }
        if case .noReply = run.outcome { return .skipped }
        return .needsOwner
    }

    private func write(_ conversation: MailConversation, latest: MailMessage, identity: MailIdentity, account: String,
                       recipients: MailReplyRules.Recipients, body: MailBody, source: MailLiveSource, writer: MailAIModel,
                       enabled: () -> Bool, isEditing: (MailConversationID) -> Bool, reply: Reply,
                       onVoiceFeedback: (@Sendable (MailVoiceDraftEvent) -> Void)?) async throws -> MailAIRun? {
        let context = Self.context(conversation, latest: latest, identity: identity, recipients: recipients, body: body)
        let quotedText = context.quote.flatMap(\.text).map { MailPlainText.string($0) } ?? ""
        let voiceProfile: MailVoiceProfile?
        do {
            voiceProfile = try await source.voiceProfile(for: conversation.id,
                                                         recipients: recipients.to.map(\.address) + recipients.cc.map(\.address))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            voiceProfile = nil
        }
        do {
            return try await MailVoiceCandidateSelector.choose(
                maxCandidates: MailVoiceCandidateSelector.defaultMaxCandidates,
                inboundText: quotedText,
                profile: voiceProfile,
                shouldContinue: { enabled() && !isEditing(conversation.id) },
                draftText: { candidate in
                    if case .draft(let text) = candidate.outcome { return text }
                    return nil
                },
                onRejected: { rejectedDraft, _ in
                    let nowMillis = Int64(clock().timeIntervalSince1970 * 1_000)
                    let register = voiceProfile?.register.rawValue ?? MailVoiceRegister.external.rawValue
                    let inboundPrompt = MailVoiceFeedbackClassifier.boundedInboundPrompt(instruction: nil, quotedEmail: quotedText)
                    if let event = MailVoiceFeedbackClassifier.gateRejectedEvent(account: account, register: register,
                        inboundPrompt: inboundPrompt, generatedDraft: rejectedDraft, nowMillis: nowMillis) {
                        onVoiceFeedback?(event)
                    }
                },
                generate: { _, retryHint in try await reply(context, writer, voiceProfile, retryHint) }
            )
        } catch is MailDraftWorkflow.NeedsInput {
            return nil
        } catch is MailDraftPrompt.UnverifiedLink {
            return nil
        }
    }

    private static func context(_ conversation: MailConversation, latest: MailMessage, identity: MailIdentity,
                                recipients: MailReplyRules.Recipients, body: MailBody) -> MailComposerModel.AssistantDraftContext {
        typealias Envelope = MailDraftPrompt.Envelope
        func party(_ p: MailPerson) -> Envelope.Party { .init(name: p.name, address: p.address) }
        let anchor = latest.id
        let header = Envelope.SelectedMessage(account: anchor.account, threadID: conversation.id.thread,
            messageID: anchor.message, direction: .incoming, from: party(latest.from), to: latest.to.map(party), cc: latest.cc.map(party))
        let envelope = Envelope(mode: .reply, from: .init(name: identity.name, address: identity.address),
            to: recipients.to.map(party), cc: recipients.cc.map(party), selectedMessage: header)
        return .init(draftID: nil, conversation: conversation.id, sender: identity,
            subject: MailReplyRules.subject(for: .reply(to: anchor), original: conversation.subject),
            quote: MailReplyRules.quote(message: latest, body: body, subject: conversation.subject, forward: false),
            recipients: [recipients.to, recipients.cc, []], typedRecipients: [],
            replyStyle: recipients.to.count + recipients.cc.count > 1 ? .replyAll : .reply,
            selectedMessageID: anchor, envelope: envelope, outgoingAttachmentCount: 0)
    }
}
#endif
