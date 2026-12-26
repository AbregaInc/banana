#if !BANANA_PUBLIC
import Foundation

@MainActor enum MailNotYet {

    private(set) static var reachedNames: Set<String> = []

    static let status = MailStatus(emptyStatus)

    static let badges = MailBadges(emptyBadges)

    static var onReach: ((String) -> Void)?

    static func reached(_ name: String) {
        reachedNames.insert(name)
        onReach?(name)
    }

    static func reset() {
        reachedNames = []
        status.value = emptyStatus
        badges.value = emptyBadges
    }

    static var emptyStatus: MailStatusValue {
        MailStatusValue(isOnline: true, lastChecked: nil, unreachableSince: nil, slowedSince: nil,
                        asked: nil, waitingChanges: 0, waitingSince: nil, waitingMessages: 0,
                        refused: [], downloads: [], store: .notOpened, questions: [])
    }

    static var emptyBadges: MailBadgeCounts {
        MailBadgeCounts(unreadInFirstSplit: 0, needsAnswer: 0)
    }

    static var emptyReceipt: MailReceipt {
        MailReceipt(sequence: 0, count: 0)
    }
}

extension MailSource {

    var supportsSenderBlocking: Bool { MailNotYet.reached(#function); return false }
    func senderPolicyStatus(account: String, sender: String) -> MailSenderPolicyStatus {
        MailNotYet.reached(#function)
        let value = MailSenderPolicyStatus(); value.loading = false; value.failed = true; return value
    }
    func setSenderBlocked(_ blocked: Bool, account: String, sender: String) async throws {
        MailNotYet.reached(#function); throw MailSenderPolicyError.unavailable
    }
    var canCompose: Bool {
        MailNotYet.reached(#function)
        return true
    }
    var supportsScheduledSend: Bool {
        MailNotYet.reached(#function)
        return true
    }
    var supportsAccountSwitching: Bool {
        MailNotYet.reached(#function)
        return true
    }

    func activate() {
        MailNotYet.reached(#function)
    }

    func setVisible(_ visible: Bool) {
        MailNotYet.reached(#function)
    }

    var accounts: [MailAccount] {
        MailNotYet.reached(#function)
        return []
    }

    var syncLimit: MailSyncLimit {
        MailNotYet.reached(#function)
        return .standard
    }

    func setSyncLimit(_ limit: MailSyncLimit) {
        MailNotYet.reached(#function)
    }

    func conversationsBeyond(_ limit: MailSyncLimit) async -> Int {
        MailNotYet.reached(#function)
        return 0
    }

    func observeAccounts(_ onChange: @escaping @MainActor ([MailAccount]) -> Void) -> MailObservation {
        MailNotYet.reached(#function)
        return MailObservation {}
    }

    func observePlaces(_ onChange: @escaping @MainActor (MailPlaces) -> Void) -> MailObservation {
        MailNotYet.reached(#function)
        return MailObservation {}
    }

    func cachedFirstPage(_ scope: MailScope) -> MailListSnapshot? {
        MailNotYet.reached(#function)
        return nil
    }

    func observeList(_ scope: MailScope, limit: Int,
                     _ onChange: @escaping @MainActor (MailListSnapshot) -> Void) -> MailObservation {
        MailNotYet.reached(#function)
        return MailObservation {}
    }

    func observeConversation(
        _ id: MailConversationID,
        _ onChange: @escaping @MainActor (MailConversation?) -> Void
    ) -> MailObservation {
        MailNotYet.reached(#function)
        return MailObservation {}
    }

    func conversation(_ id: MailConversationID) async -> MailConversation? {
        MailNotYet.reached(#function)
        return nil
    }

    func cachedConversation(_ id: MailConversationID) async -> MailConversation? {
        MailNotYet.reached(#function)
        return nil
    }

    func reportHTML(_ id: MailMessageID) async throws -> String? {
        try await originalHTML(id)
    }

    func originalHTML(_ id: MailMessageID) async throws -> String? {
        MailNotYet.reached(#function)
        return nil
    }

    func body(_ id: MailMessageID) async -> MailBody {
        MailNotYet.reached(#function)
        return .notOnDevice
    }

    func body(_ id: MailMessageID, onOpening: @escaping MailBodyOpening) async -> MailBody {
        await body(id)
    }

    func resource(_ url: URL, for message: MailMessageID,
                  presentation: MailPresentation) async -> MailResource? {
        MailNotYet.reached(#function)
        return nil
    }

    func suggestions(for text: String) async -> [MailSuggestion] {
        MailNotYet.reached(#function)
        return []
    }

    func people(matching text: String, limit: Int) async -> [MailPerson] {
        MailNotYet.reached(#function)
        return []
    }

    func queryTokens(_ text: String) -> [MailQueryToken] {
        MailNotYet.reached(#function)
        return []
    }

    func decideLink(_ url: URL, in message: MailMessageID) async -> MailLinkDecision {
        MailNotYet.reached(#function)
        return .refuse
    }

    func draft(_ id: MailDraftID) async -> MailDraft? {
        MailNotYet.reached(#function)
        return nil
    }

    var status: MailStatus {
        MailNotYet.reached(#function)
        return MailNotYet.status
    }

    var badges: MailBadges {
        MailNotYet.reached(#function)
        return MailNotYet.badges
    }

    func attachmentProgress(_ id: MailAttachmentID) -> MailProgress {
        MailNotYet.reached(#function)
        return MailProgress()
    }

    func storageUsed() async -> MailStorage {
        MailNotYet.reached(#function)
        return MailStorage(bodies: 0, attachments: 0, search: 0, index: 0)
    }

    @discardableResult func apply(_ change: MailChange, to target: MailTarget) -> MailReceipt {
        MailNotYet.reached(#function)
        return MailNotYet.emptyReceipt
    }

    @discardableResult func undo(_ receipt: MailReceipt) -> MailReceipt {
        MailNotYet.reached(#function)
        return MailNotYet.emptyReceipt
    }

    func retry(_ receipt: MailReceipt) {
        MailNotYet.reached(#function)
    }

    func discard(_ receipt: MailReceipt) {
        MailNotYet.reached(#function + " receipt")
    }

    func addAttachment(_ file: URL, to draft: MailDraftID, basedOn editToken: String?) async -> MailDraftAttachment? {
        await addAttachment(file, to: draft)
    }

    func removeAttachment(_ id: String, from draft: MailDraftID, basedOn editToken: String?) {
        removeAttachment(id, from: draft)
    }

    func freshDraft(_ kind: MailDraftKind) async -> MailDraft? {
        MailNotYet.reached(#function)
        return nil
    }

    func newDraft(_ kind: MailDraftKind) async -> MailDraft {
        MailNotYet.reached(#function)
        let account: String
        switch kind {
        case .new(let chosen):
            account = chosen ?? ""
        case .reply(let message), .replyAll(let message), .forward(let message):
            account = message.account
        case .toAddress:
            account = ""
        }
        let id = MailDraftID(raw: UUID().uuidString)
        return MailDraft(
            id: id,
            conversation: MailConversationID(account: account, thread: "local:" + id.raw),
            account: account,
            isReply: false,
            isForward: false,
            from: MailIdentity(account: account, address: account, name: nil,
                               isDefault: true, hasSignature: false),
            to: [], cc: [], bcc: [],
            subject: "",
            body: MailText(blocks: []),
            signature: nil,
            quote: nil,
            attachments: [],
            format: .banana,
            schedule: nil,
            remindIfNoReply: nil,
            delivery: nil,
            encodedBytes: 0,
            editedAt: Date())
    }

    func save(_ draft: MailDraft) {
        MailNotYet.reached(#function)
    }

    func addAttachment(_ file: URL, to draft: MailDraftID) async -> MailDraftAttachment? {
        MailNotYet.reached(#function)
        return nil
    }

    func removeAttachment(_ id: String, from draft: MailDraftID) {
        MailNotYet.reached(#function)
    }

    func resolveDraftQuestion(_ draft: MailDraftID, choice: MailChoice) async throws -> MailDraft? {
        MailNotYet.reached(#function)
        throw MailDraftResolutionFailure.unavailable
    }

    func makeEditable(_ draft: MailDraftID) async -> MailDraft? {
        MailNotYet.reached(#function)
        return nil
    }

    func quoteAsText(in draft: MailDraftID) async -> MailDraft? {
        MailNotYet.reached(#function)
        return nil
    }

    func changeIdentity(of draft: MailDraftID, to address: String) async -> MailDraft? {
        MailNotYet.reached(#function)
        return nil
    }

    func resource(_ url: URL, forDraft draft: MailDraftID,
                  presentation: MailPresentation) async -> MailResource? {
        MailNotYet.reached(#function)
        return nil
    }

    @discardableResult func discard(_ request: MailDraftDiscard) -> MailReceipt {
        MailNotYet.reached(#function + " draft")
        return MailNotYet.emptyReceipt
    }

    @discardableResult func send(_ draft: MailDraftID, _ options: MailSendOptions) -> MailReceipt {
        MailNotYet.reached(#function)
        return MailNotYet.emptyReceipt
    }

    func cancelSend(_ draft: MailDraftID) async -> Bool {
        MailNotYet.reached(#function)
        return false
    }

    func retrySend(_ draft: MailDraftID) {
        MailNotYet.reached(#function)
    }

    var hasUnfinishedSends: Bool {
        MailNotYet.reached(#function)
        return false
    }

    func finishSends(within limit: TimeInterval) async {
        MailNotYet.reached(#function)
    }

    func answer(_ question: MailQuestion.ID, _ choice: MailChoice) {
        MailNotYet.reached(#function)
    }

    func checkNow() {
        MailNotYet.reached(#function)
    }

    func askGmail(_ scope: MailScope) {
        MailNotYet.reached(#function)
    }

    func wants(_ ids: [MailConversationID]) {
        MailNotYet.reached(#function)
    }

    func onScreen(_ ids: [MailConversationID]) {
        MailNotYet.reached(#function)
    }

    func fetchBody(_ id: MailMessageID) {
        MailNotYet.reached(#function)
    }

    func fetchAttachment(_ id: MailAttachmentID) {
        MailNotYet.reached(#function)
    }

    func showPictures(in id: MailMessageID, always grant: MailPictureGrant?) {
        MailNotYet.reached(#function)
    }

    func pictureRules() async -> [MailPictureRule] {
        MailNotYet.reached(#function)
        return []
    }

    func removePictureRule(_ rule: MailPictureRule) {
        MailNotYet.reached(#function)
    }

    func requestPermission(account: String) async -> MailPermissionResult {
        MailNotYet.reached(#function)
        return .failed
    }

    @discardableResult func saveSplits(_ splits: [MailSplit]) -> [String] {
        MailNotYet.reached(#function)
        return splits.map(\.id)
    }

    func createLabel(named name: String, account: String) -> MailLabelRef {
        MailNotYet.reached(#function)
        return MailLabelRef(id: "local:" + name, name: name, colorHex: nil)
    }

    func unsubscribe(_ id: MailConversationID, expected: URL) async -> MailUnsubscribeResult {
        MailNotYet.reached(#function)
        return .unavailable
    }

    func removeDownloadedMail(account: String?) async {
        MailNotYet.reached(#function)
    }

    func reconsiderKeptMail(account: String) {
        MailNotYet.reached(#function)
    }

    func observeEvents(_ onEvent: @escaping @MainActor (MailEvent) -> Void) -> MailObservation {
        MailNotYet.reached(#function)
        return MailObservation {}
    }
}

#endif
