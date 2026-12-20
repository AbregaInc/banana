#if !BANANA_PUBLIC
import Combine
import Foundation
import os

@MainActor
struct MailOvernightPass {
    typealias Classifier = ([String: Any]) async throws -> String
    typealias Reply = (_ context: MailComposerModel.AssistantDraftContext, _ writer: MailAIModel,
                       _ voice: MailVoiceProfile?, _ retryHint: String?) async throws -> MailAIRun

    static let attemptsPerMessage = 3
    static let progressKey = "mailOvernightDraftProgress"

    let suiteName: String?
    let clock: @Sendable () -> Date
    let accounts: [String]
    let isEnabled: (String) -> Bool

    private var defaults: UserDefaults { suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    private enum Outcome { case drafted, notNeeded, needsOwner, unchanged, retry }

    static func failureName(_ error: Error) -> String {
        let bridged = error as NSError
        return "\(bridged.domain) \(bridged.code)"
    }

    @discardableResult
    func run(night: MailDraftNight, source: MailLiveSource, isEditing: (MailConversationID) -> Bool,
             invalidations: AnyPublisher<Void, Never>, moduleEnabled: () -> Bool, makeProvider: () -> Classifier,
             makeWriter: () -> MailAIModel, calendarAuthorized: (String) -> Bool, reply: Reply,
             onVoiceFeedback: (@Sendable (MailVoiceDraftEvent) -> Void)?, log: (String) -> Void) async -> MailOvernightRunSummary? {
        let clock = self.clock
        let defaults = self.defaults
        let key = Self.progressKey
        var totalDrafted = 0
        var totalNotNeeded = 0
        var totalNeedsOwner = 0
        var totalFailed = 0
        var errors: [String] = []
        for account in accounts {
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
            let writer = makeWriter()
            var tally = MailOvernightTally()
            defer {
                if let line = tally.line(account: account, model: writer.modelId ?? writer.provider) { log(line) }
                totalDrafted += tally.drafted
                totalNotNeeded += tally.notNeeded
                totalNeedsOwner += tally.needsOwner
                totalFailed += tally.failed
            }
            let page: (conversations: [MailConversation], next: MailOrderKey?)
            do {
                page = try await source.overnightCandidates(since: night.start.addingTimeInterval(-86400), limit: 12, accounts: [account], before: scan.before)
            } catch is CancellationError {
                return nil
            } catch {
                let reason = Self.failureName(error)
                log("\(account): couldn’t list mail · \(reason)")
                if errors.count < 5 { errors.append("\(account): couldn’t list mail (\(reason))") }
                continue
            }
            for conversation in page.conversations {
                guard enabled() else { return nil }
                if isEditing(conversation.id) { continue }
                guard let latest = conversation.messages.last, !scan.processed.contains(latest.id),
                      let identity = source.accounts.first(where: { $0.id == account && $0.state == .connected })?.identities.first(where: \.isDefault) else { continue }
                func attempted() {
                    var failures = scan.failures ?? [:]
                    failures[latest.id, default: 0] += 1
                    if failures[latest.id, default: 0] >= Self.attemptsPerMessage {
                        failures[latest.id] = nil
                        scan.processed.insert(latest.id)
                    }
                    scan.failures = failures.isEmpty ? nil : failures
                    persist()
                }
                do {
                    let outcome = try await draft(conversation, latest: latest, identity: identity, account: account, night: night,
                        source: source, writer: writer, enabled: enabled, isEditing: isEditing, invalidations: invalidations,
                        makeProvider: makeProvider, calendarAuthorized: calendarAuthorized, reply: reply, onVoiceFeedback: onVoiceFeedback)
                    switch outcome {
                    case .drafted: tally.drafted += 1
                    case .notNeeded: tally.notNeeded += 1
                    case .needsOwner: tally.needsOwner += 1
                    case .unchanged: continue
                    case .retry: attempted(); continue
                    }
                    scan.processed.insert(latest.id)
                    scan.failures?[latest.id] = nil
                    persist()
                } catch is CancellationError {
                    return nil
                } catch {
                    tally.failed += 1
                    let reason = Self.failureName(error)
                    log("\(account): one email failed · \(reason)")
                    if errors.count < 5 { errors.append("\(account): \(reason)") }
                    attempted()
                }
            }
            if enabled() {
                scan.before = page.next
                scan.notBefore = clock().addingTimeInterval(15 * 60)
                persist()
            }
        }
        let summary = MailOvernightRunSummary(
            finishedAt: clock(),
            drafted: totalDrafted,
            notNeeded: totalNotNeeded,
            needsOwner: totalNeedsOwner,
            failed: totalFailed,
            errors: errors
        )
        return summary.hasActivity ? summary : nil
    }

    private func draft(_ conversation: MailConversation, latest: MailMessage, identity: MailIdentity, account: String,
                       night: MailDraftNight, source: MailLiveSource, writer: MailAIModel, enabled: () -> Bool,
                       isEditing: (MailConversationID) -> Bool, invalidations: AnyPublisher<Void, Never>,
                       makeProvider: () -> Classifier, calendarAuthorized: (String) -> Bool, reply: Reply,
                       onVoiceFeedback: (@Sendable (MailVoiceDraftEvent) -> Void)?) async throws -> Outcome {
        let suite = suiteName
        let clock = self.clock
        let nightEnd = night.end
        let addresses = Set(source.accounts.flatMap { $0.identities.map { $0.address.lowercased() } } + [account])
        let body = await source.body(latest.id)
        guard body != .notOnDevice else { return .unchanged }
        let provider = makeProvider()
        let decision = try await MailAutomaticReplyEligibility.decide(conversation, ownerAddresses: addresses,
            body: body, for: latest.id, calendarAuthorized: calendarAuthorized(account), generate: { request in
                guard enabled(), !isEditing(conversation.id) else { throw CancellationError() }
                try source.checkComposerEvidenceAccess(for: conversation.id)
                let result = try await provider(request)
                try source.checkComposerEvidenceAccess(for: conversation.id)
                return result
            })
        guard case .candidate(let anchor) = decision, anchor == latest.id else { return .notNeeded }
        let recipients = MailOvernightDrafts.replyRecipients(to: latest, myAddresses: addresses)
        guard !recipients.to.isEmpty else { return .notNeeded }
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
        let run: MailAIRun
        do {
            run = try await MailVoiceCandidateSelector.choose(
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
            return .needsOwner
        } catch is MailDraftPrompt.UnverifiedLink {
            return .needsOwner
        }
        guard enabled(), !isEditing(conversation.id) else { return .unchanged }
        guard let current = try await source.overnightConversation(conversation.id),
              let last = current.messages.last,
              last == latest, current.subject == conversation.subject else { return .unchanged }
        let freshBody = await source.body(anchor)
        guard enabled(), !isEditing(conversation.id), freshBody == body,
              MailAutomaticReplyEligibility.canRevalidate(current, ownerAddresses: addresses, body: freshBody, for: anchor) else { return .unchanged }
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
        return .needsOwner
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
