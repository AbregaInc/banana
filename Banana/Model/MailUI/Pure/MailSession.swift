#if !BANANA_PUBLIC
import Foundation
import Combine

struct MailPendingOvernightAnswer {
    let conversation: MailConversationID
    let anchor: MailMessageID
    let run: MailAIRun
    let record: MailOvernightRecord?
    let task: String
    let answersSummary: String
}

struct MailSenderBlockAsk {
    let message: MailMessageDisplay
    let sender: String
    var isDomain: Bool { sender.hasPrefix("@") }
    var label: String { isDomain ? String(sender.dropFirst()) : sender }
}

@MainActor
final class MailNavigation: ObservableObject {
    static let paneKey = "mailShowsPane"
    static let detailsKey = "mailShowsDetails"
    static let archiveOnSendKey = "mailArchiveOnSend"

    @Published fileprivate(set) var reader: MailReaderModel?
    @Published fileprivate(set) var pagerEpoch: UInt64 = 0
    @Published fileprivate(set) var openWhatsApp: MailConversationID?
    @Published fileprivate(set) var scope: MailScope
    @Published fileprivate(set) var detailsAsks = 0
    fileprivate(set) var detailsAskToggles = false
    @Published fileprivate(set) var showsPane: Bool
    @Published fileprivate(set) var showsDetails: Bool
    @Published fileprivate(set) var archiveOnSend: Bool
    @Published var discardingDrafts = Set<MailDraftID>()
    @Published private(set) var composer: MailComposerModel?
    private(set) var draftRequest: UInt64 = 0
    @Published fileprivate(set) var dock: MailComposerDock?
    @Published fileprivate(set) var snoozeAsk: MailSnoozeAsk?
    @Published fileprivate(set) var senderBlockAsk: MailSenderBlockAsk?
    @Published fileprivate(set) var senderBlockFailed = false
    var pendingOvernightAnswer: MailPendingOvernightAnswer?

    private let defaults: UserDefaults?

    init(scope: MailScope, defaults: UserDefaults?) {
        self.scope = scope
        self.defaults = defaults
        showsPane = defaults?.object(forKey: Self.paneKey) as? Bool ?? true
        showsDetails = defaults?.object(forKey: Self.detailsKey) as? Bool ?? false
        archiveOnSend = defaults?.object(forKey: Self.archiveOnSendKey) as? Bool ?? true
    }

    var open: MailConversationID? { reader?.id ?? openWhatsApp }

    @discardableResult
    func advanceDraftRequest() -> UInt64 {
        draftRequest &+= 1
        return draftRequest
    }

    func setComposer(_ model: MailComposerModel?, full: Bool = false) {
        advanceDraftRequest()
        composer = model
        dock = model.map { _ in MailComposerDock(new: full) }
    }

    func revealComposer() {
        if dock?.isFolded == true { _ = dock?.handle(.resume) }
    }

    func setPane(_ on: Bool, persist: Bool = true) {
        guard showsPane != on else { return }
        showsPane = on
        if persist { defaults?.set(on, forKey: Self.paneKey) }
    }

    func setDetails(_ on: Bool, persist: Bool = true) {
        guard showsDetails != on else { return }
        showsDetails = on
        if persist { defaults?.set(on, forKey: Self.detailsKey) }
    }

    func setArchiveOnSend(_ on: Bool, persist: Bool = true) {
        guard archiveOnSend != on else { return }
        archiveOnSend = on
        if persist { defaults?.set(on, forKey: Self.archiveOnSendKey) }
    }
}

struct MailSnoozeAsk: Identifiable, Equatable {
    let id = UUID()
    var target: MailConversationID?
    var custom: Bool
    var isSnoozed: Bool
}

@MainActor
final class MailCommandState: ObservableObject {
    struct Snapshot: Equatable {
        var scope: MailScope
        var targetIsWhatsApp: Bool
        var archiveArchived: Bool
        var paneWhatsAppID: MailConversationID?
        var paneHasReader: Bool
        var paneArchiveArchived: Bool
        var draft: MailDraftID?
        var draftPreview: MailDraft? = nil
        var hasComposer: Bool
        var canArchive: Bool
        var canPaneArchive: Bool
        var star: MailStarCommand
        var canToggleStar: Bool
        var canToggleRead: Bool
        var canSnooze: Bool
        var canSpam: Bool
        var canTrash: Bool
        var canStepNewer: Bool
        var canStepOlder: Bool
    }

    @Published private(set) var snapshot: Snapshot

    private weak var session: MailSession?
    private var currentScope: MailScope
    private var currentOpenReader: MailReaderModel?
    private var currentOpenWhatsApp: MailConversationID?
    private var currentComposer: MailComposerModel?
    private var currentPaneReader: MailReaderModel?
    private var currentPaneWhatsAppID: MailConversationID?
    private var currentDraft: MailDraftID?
    private var currentDraftPreview: MailDraft?
    private var observedReaderID: ObjectIdentifier?
    private var subs: [AnyCancellable] = []
    private var modelSubs: [AnyCancellable] = []
    private var readerDraftSub: AnyCancellable?

    init(scope: MailScope) {
        currentScope = scope
        snapshot = Snapshot(
            scope: scope,
            targetIsWhatsApp: false,
            archiveArchived: false,
            paneWhatsAppID: nil,
            paneHasReader: false,
            paneArchiveArchived: false,
            draft: nil,
            hasComposer: false,
            canArchive: false,
            canPaneArchive: false,
            star: MailStarCommand([]),
            canToggleStar: false,
            canToggleRead: false,
            canSnooze: false,
            canSpam: false,
            canTrash: false,
            canStepNewer: false,
            canStepOlder: false
        )
    }

    func attach(to session: MailSession) {
        self.session = session
        let navigation = session.navigation
        let pane = session.pane
        currentScope = navigation.scope
        currentOpenReader = navigation.reader
        currentOpenWhatsApp = navigation.openWhatsApp
        currentComposer = navigation.composer
        currentPaneReader = pane.reader
        currentPaneWhatsAppID = pane.whatsAppID

        subs = [
            navigation.$scope.dropFirst().sink { [weak self] scope in
                self?.currentScope = scope
                self?.refresh()
            },
            navigation.$reader.dropFirst().sink { [weak self] reader in
                self?.currentOpenReader = reader
                self?.observeActiveReader()
                self?.refresh()
            },
            navigation.$openWhatsApp.dropFirst().sink { [weak self] id in
                self?.currentOpenWhatsApp = id
                self?.refresh()
            },
            navigation.$composer.dropFirst().sink { [weak self] composer in
                self?.currentComposer = composer
                self?.refresh()
            },
            pane.$reader.dropFirst().sink { [weak self] reader in
                self?.currentPaneReader = reader
                self?.observeActiveReader()
                self?.refresh()
            },
            pane.$whatsAppID.dropFirst().sink { [weak self] id in
                self?.currentPaneWhatsAppID = id
                self?.refresh()
            }
        ]
        observeActiveReader(refreshing: false)
        follow(session.model)
    }

    func follow(_ model: MailListModel) {
        modelSubs = [
            model.markChanges.sink { [weak self] _ in
                self?.refresh()
            },
            model.list.$shown.dropFirst().sink { [weak self] _ in
                self?.refresh()
            }
        ]
        refresh()
    }

    private func observeActiveReader(refreshing: Bool = true) {
        let active = currentOpenReader ?? currentPaneReader
        let nextID = active.map(ObjectIdentifier.init)
        guard nextID != observedReaderID else { return }
        observedReaderID = nextID
        currentDraft = active?.conversation?.draft
        currentDraftPreview = active?.conversation?.draftPreview
        readerDraftSub = active?.$conversation.dropFirst().sink { [weak self] conversation in
            guard let self else { return }
            let draft = conversation?.draft
            if self.currentDraft != draft || self.currentDraftPreview != conversation?.draftPreview {
                self.currentDraft = draft
                self.currentDraftPreview = conversation?.draftPreview
                self.refresh()
            }
        }
        if refreshing { refresh() }
    }

    func refresh() {
        guard let session else { return }
        let model = session.model
        let open = currentOpenReader?.id ?? currentOpenWhatsApp
        let target = open ?? model.cursor
        let archive = MailArchiveCommand(target.flatMap { id in model.rows.first { $0.id == id } })
        let paneArchive = currentPaneWhatsAppID.map { id in
            MailArchiveCommand(model.rows.first { $0.id == id })
        }
        let spamAction: MailAction = currentScope.place == .mailbox(.spam) ? .notSpam : .spam
        let trashAction: MailAction = currentScope.place == .mailbox(.trash) ? .restore : .trash
        let snoozeProbe = MailAction.snooze(until: .distantFuture, ifNoReply: false)
        let star = model.starCommand()
        let next = Snapshot(
            scope: currentScope,
            targetIsWhatsApp: target?.isWhatsApp == true,
            archiveArchived: archive.archived,
            paneWhatsAppID: currentPaneWhatsAppID,
            paneHasReader: currentPaneReader != nil,
            paneArchiveArchived: paneArchive?.archived ?? false,
            draft: currentDraft,
            draftPreview: currentDraftPreview?.id == currentDraft ? currentDraftPreview : nil,
            hasComposer: currentComposer != nil,
            canArchive: session.canPerform(archive.action),
            canPaneArchive: currentPaneWhatsAppID.flatMap { id in
                paneArchive.map { session.canPerform($0.action, on: id) }
            } ?? false,
            star: star.command,
            canToggleStar: session.canPerform(.toggleStar, target: star.target),
            canToggleRead: session.canPerform(.toggleRead),
            canSnooze: session.canPerform(snoozeProbe),
            canSpam: session.canPerform(spamAction),
            canTrash: session.canPerform(trashAction),
            canStepNewer: model.canStep(.newer),
            canStepOlder: model.canStep(.older)
        )
        if next != snapshot { snapshot = next }
    }
}

enum MailHostCommand: Equatable, Sendable {
    case reveal(MailConversationID, beyond: MailDirection?)
    case scrollToTop
    case restore(MailViewport)
}

struct MailSearchOrigin: Equatable {
    var scope: MailScope
    var selection: MessagesAccountSelection?
    var lane: MessagesInboxLane?

    static func kept(entering target: MailScope, from current: MailSearchOrigin, keeping origin: MailSearchOrigin?) -> MailSearchOrigin? {
        guard case .search = target.place else { return nil }
        if case .search = current.scope.place { return origin }
        return current
    }
}

@MainActor
private final class FirstReading {
    private var pending = true
    func take() -> Bool {
        defer { pending = false }
        return pending
    }
}

struct MailTimers {
    var schedule: @MainActor (_ delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> () -> Void

    static let live = MailTimers { delay, work in
        let task = Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            work()
        }
        return { task.cancel() }
    }
}

@MainActor
final class MailSession {

    static let inbox = MailScope(place: .mailbox(.inbox))
    static let idleAfter: TimeInterval = 3

    let isSample: Bool
    let allowsChanges: Bool
    private let composingEnabled: Bool
    var allowsComposing: Bool { composingEnabled && source.canCompose }
    private let supportsAction: @MainActor (MailAction) -> Bool
    private let allowsTarget: @MainActor (MailTarget) -> Bool
    private let targetRestriction: String
    let source: MailSource
    let now: Date
    let navigation: MailNavigation
    let whatsAppReplyTarget = CurrentValueSubject<MailConversationID?, Never>(nil)

    func whatsAppReplyRequests(for id: MailConversationID, inPane: Bool = false) -> AnyPublisher<Void, Never> {
        whatsAppReplyTarget.compactMap { [weak self] target -> Void? in
            guard let self, target == id, whatsAppReplyTarget.value == id,
                  inPane ? navigation.open == nil : navigation.openWhatsApp == id else { return nil }
            whatsAppReplyTarget.send(nil)
            return ()
        }.eraseToAnyPublisher()
    }

    let places: MailPlacesModel
    let pane: MailPaneModel
    let commands: MailCommandState
    var onConversationNotificationClear: ((_ account: String, _ thread: String?, _ message: String?) -> Void)?
    var onRequestConversationLoad: ((_ id: MailConversationID, _ hintMessageID: String?, _ reader: MailReaderModel) -> Void)?
    var onVoiceFeedback: ((MailVoiceDraftEvent) -> Void)?
    var refreshWhatsApp: (@MainActor @Sendable () async -> MailRefreshReport.Part)?
    private var refreshRun: MailRefreshRun?
    var isRefreshing: Bool { refreshRun != nil }

    @discardableResult
    func refreshNow(cap: Duration = MailTuning.refreshCap) async -> MailRefreshReport? {
        guard refreshRun == nil else { return nil }
        let run = MailRefreshRun()
        refreshRun = run
        let source = source
        let report = await run.start(cap: cap, mail: { await source.refreshNow() }, whatsApp: refreshWhatsApp)
        refreshRun = nil
        return report
    }
    let sentAndDone = PassthroughSubject<MailConversationID, Never>()
    let hostCommands = PassthroughSubject<MailHostCommand, Never>()

    func recordVoiceFeedback(_ event: MailVoiceDraftEvent) {
        onVoiceFeedback?(event)
    }

    var undoStack = MailUndoStack()
    private(set) var scope: MailScope

    let present: @MainActor (MailToast, @escaping @MainActor () -> Void) -> Void
    let timers: MailTimers
    let clock: () -> Date
    var displayNow: Date { isSample ? now : clock() }
    let deviceName: String
    var pendingSend: PendingSend?
    var keptNewDraft: MailDraftID?
    var cancelling: Task<Void, Never>?
    private var paneSubscription: AnyCancellable?

    private var lists: [MailScope: (model: MailListModel, marks: MailRowMarks)] = [:]
    let windowRows: Int
    private var observation: MailObservation?
    private var eventObservation: MailObservation?
    private var pendingEvents: [MailEvent] = []
    private var registeringUndo = false
    private var pendingUndos: [MailReceipt: MailUndoEntry] = [:]
    var pendingDraftDiscards: [MailReceipt: PendingDraftDiscard] = [:] {
        didSet { navigation.discardingDrafts = Set(pendingDraftDiscards.values.map(\.draft)) }
    }
    var pendingDeliveryReceipts: [MailDraftID: MailReceipt] = [:]
    var pendingDeliveryRetries: [MailDraftID: MailUndoEntry] = [:]
    private var activeToastReceipt: MailReceipt?
    private let dismissToast: @MainActor () -> Void
    private let defaultScreen = UUID()
    private var visibleScreens = Set<UUID>()
    private var isEntered: Bool { !visibleScreens.isEmpty }
    private var hasActivated = false
    private var answersEntry = false
    private var cancelIdle: (() -> Void)?
    private var queue: [MailListEffect] = []
    private var isDraining = false
    private var preparedReaders: [MailConversationID: MailReaderModel] = [:]
    private var settlingBySwipe = false

    init(source: MailSource, now: Date, deviceName: String, defaults: UserDefaults? = nil,
         timers: MailTimers = .live, clock: @escaping () -> Date = Date.init, isSample: Bool = false, allowsChanges: Bool = true,
         windowRows: Int = MailTuning.listCap,
         allowsComposing: Bool? = nil,
         supportsAction: @escaping @MainActor (MailAction) -> Bool = { _ in true },
         allowsTarget: @escaping @MainActor (MailTarget) -> Bool = { _ in true },
         targetRestriction: String = "Changes aren’t available for this account.",
         dismissToast: @escaping @MainActor () -> Void = {},
         present: @escaping @MainActor (MailToast, @escaping @MainActor () -> Void) -> Void) {
        self.isSample = isSample
        self.allowsChanges = allowsChanges
        self.windowRows = windowRows
        self.composingEnabled = allowsChanges && (allowsComposing ?? true)
        self.supportsAction = supportsAction
        self.allowsTarget = allowsTarget
        self.targetRestriction = targetRestriction
        self.source = source
        self.now = now
        self.deviceName = deviceName
        self.timers = timers
        self.clock = clock
        self.present = present
        self.dismissToast = dismissToast
        scope = Self.inbox
        navigation = MailNavigation(scope: Self.inbox, defaults: defaults)
        places = MailPlacesModel(source: source)
        pane = MailPaneModel(source: source, timers: timers) { [weak source] target in
            guard allowsChanges, allowsTarget(target) else { return }
            _ = source?.apply(.read(true), to: target)
        }
        commands = MailCommandState(scope: Self.inbox)
        eventObservation = source.observeEvents { [weak self] event in self?.received(event) }
        pane.follow(model)
        commands.attach(to: self)
        paneSubscription = pane.$reader.combineLatest(pane.$whatsAppID).dropFirst().sink { [weak self] reader, whatsAppID in
            self?.paneShows(reader?.id ?? whatsAppID)
        }
        pane.onMarkedRead = { [weak self] id in
            self?.noteConversationRead(id)
        }
    }

    var model: MailListModel { list(for: scope).model }
    var marks: MailRowMarks { list(for: scope).marks }
    var feed: MailListFeed { model.list }
    var openConversation: MailConversationID? { navigation.open }

    private func list(for scope: MailScope) -> (model: MailListModel, marks: MailRowMarks) {
        if let existing = lists[scope] { return existing }
        let model = MailListModel(scope: scope, deviceName: deviceName, cap: windowRows,
                                  timePhrase: { MailDateText.full($0) })
        let made = (model, MailRowMarks(model: model))
        lists[scope] = made
        return made
    }

    @discardableResult
    func enter(screen: UUID? = nil) -> Bool {
        guard visibleScreens.insert(screen ?? defaultScreen).inserted, visibleScreens.count == 1 else { return false }
        if !hasActivated {
            hasActivated = true
            source.activate()
        }
        source.setVisible(true)
        begin()
        return true
    }

    func leave(screen: UUID? = nil) {
        guard visibleScreens.remove(screen ?? defaultScreen) != nil, visibleScreens.isEmpty else { return }
        navigation.advanceDraftRequest()
        end()
        source.setVisible(false)
    }

    private func begin() {
        send(.enter)
        answersEntry = true
        let first = FirstReading()
        observation = source.observeList(model.windowScope, limit: model.limit) { [weak self] snapshot in
            self?.received(snapshot, answersRequest: first.take())
        }
    }

    private func end() {
        observation?.cancel()
        observation = nil
        send(.leave)
    }

    private var pendingOpenRestore: MailConversationID?

    func restoreOpen(_ id: MailConversationID) {
        guard navigation.open == nil else { return }
        if model.rows.contains(where: { $0.id == id }) {
            send(.open(id))
        } else if answersEntry {
            pendingOpenRestore = id
        }
    }

    func openFromPush(_ id: MailConversationID, hintMessageID: String? = nil) {
        guard prepareToOpen(id) else { return }
        if scope.isWriting || scope.place != .mailbox(.inbox) {
            show(.inbox)
        }
        onConversationNotificationClear?(id.account, id.thread, nil)
        send(.openExternal(id))
        if let reader = navigation.reader, reader.id == id {
            onRequestConversationLoad?(id, hintMessageID, reader)
        }
        if !model.rows.contains(where: { $0.id == id }) {
            source.askGmail(scope)
        }
    }

    private func received(_ snapshot: MailListSnapshot, answersRequest: Bool = false) {
        let marked = answersEntry
        answersEntry = false
        run(model.handle(.snapshot(snapshot, answersEntry: marked, answersRequest: answersRequest)))
        if marked, let id = pendingOpenRestore {
            pendingOpenRestore = nil
            restoreOpen(id)
        }
    }

    private func received(_ event: MailEvent) {
        if isDraining || registeringUndo { pendingEvents.append(event); return }
        switch event {
        case .applied(let receipt, let count):
            if let discard = pendingDraftDiscards.removeValue(forKey: receipt) {
                finishDiscard(discard, saved: count == 1)
                return
            }
            if let original = pendingUndos.removeValue(forKey: receipt) {
                if count == 0 {
                    showToast(MailToastText.cannotBeUndone)
                } else if receipt.count == nil, case .discard(let draft) = original.kind {
                    showToast(MailToastText.undone(previous: undoStack.top?.description))
                    if composer == nil { begin(.continuing(draft)) }
                }
                return
            }
            undoStack.setCount(count, for: receipt)
            if count == 0, activeToastReceipt == receipt {
                activeToastReceipt = nil
                dismissToast()
            }
        case .batchFailure(let receipt, let failedMail, let remaining):
            if var original = pendingUndos.removeValue(forKey: receipt) {
                original.rowsBefore.removeAll { $0.id.isWhatsApp == failedMail }
                undoStack.restoreFailedUndo(original)
                showToast(MailToastText.notSaved(on: deviceName, problem: .unavailable, chats: !failedMail))
                return
            }
            guard var failed = undoStack.remove(receipt: receipt) else {
                showToast(MailToastText.notSaved(on: deviceName, problem: .unavailable, chats: !failedMail))
                return
            }
            if remaining > 0 {
                var kept = failed
                kept.rowsBefore.removeAll { $0.id.isWhatsApp != failedMail }
                undoStack.restoreFailedUndo(kept)
                undoStack.setCount(remaining, for: receipt)
            }
            failed.rowsBefore.removeAll { $0.id.isWhatsApp == failedMail }
            revert(failed, because: .notSaved(.unavailable))
        case .notSaved(let receipt, let problem):
            if let discard = pendingDraftDiscards.removeValue(forKey: receipt) {
                finishDiscard(discard, saved: false)
                return
            }
            let failedDrafts = pendingDeliveryReceipts.filter { $0.value == receipt }.map(\.key)
            for draft in failedDrafts { pendingDeliveryRetries.removeValue(forKey: draft) }
            pendingDeliveryReceipts = pendingDeliveryReceipts.filter { $0.value != receipt }
            if let original = pendingUndos.removeValue(forKey: receipt) {
                undoStack.restoreFailedUndo(original)
                showToast(MailToastText.notSaved(on: deviceName, problem: problem,
                                                 chats: MailToastText.onlyChats(original.rowsBefore)))
                return
            }
            pendingUndos = pendingUndos.filter { $0.value.receipt != receipt }
            guard let entry = undoStack.remove(receipt: receipt) else {
                showToast(MailToastText.notSaved(on: deviceName, problem: problem)); return
            }
            revert(entry, because: .notSaved(problem))
        case .refused(let receipt, let failure):
            guard let entry = undoStack.remove(receipt: receipt) else {
                showToast(MailToast(text: MailToastText.reason(for: failure), action: nil)); return
            }
            revert(entry, because: .refused(failure))
        case .draftNotSaved(_, let problem):
            showToast(MailToastText.notSaved(on: deviceName, problem: problem))
        case .draftRejected(let draft):
            let receipt = pendingDeliveryReceipts.removeValue(forKey: draft)
            if let receipt { undoStack.remove(receipt: receipt) }
            pendingDeliveryRetries.removeValue(forKey: draft)
            activeToastReceipt = nil
            let context = source.liveMailSource?.draftContext
            let text = receipt == nil ? "Gmail couldn’t save the draft" : "Couldn’t send. Draft kept"
            present(MailToast(text: text, action: .editDraft)) { [weak self] in
                guard let self, self.source.liveMailSource?.draftContext == context else { return }
                if let composer = self.composer, composer.draftID == draft {
                    self.focusComposer()
                    return
                }
                self.requestCloseComposer()
                guard self.composer == nil else { return }
                self.begin(.continuing(draft))
            }
        case .draftSaved(let id, let editedAt, let state):
            composer?.updateSyncState(state, for: id, editedAt: editedAt)
        case .draftRefreshed(let draft):
            composer?.refreshCleanDraft(draft)
        case .sent(let draft, _):
            guard let receipt = pendingDeliveryReceipts.removeValue(forKey: draft) else { break }
            if let retryEntry = pendingDeliveryRetries.removeValue(forKey: draft) {
                undoStack.restoreFailedUndo(retryEntry)
            }
            let canUndoDone = undoStack.confirmedSend(receipt, at: clock())
            if activeToastReceipt == receipt {
                showToast(MailToast(text: canUndoDone ? "Sent and archived" : "Sent", action: canUndoDone ? .undoDone : nil))
            }
        case .sendFailed(let draft, let failure):
            guard let receipt = pendingDeliveryReceipts.removeValue(forKey: draft) else {
                showToast(MailToast(text: MailToastText.reason(for: failure), action: nil)); break
            }
            let retryEntry = undoStack.remove(receipt: receipt) ?? pendingDeliveryRetries.removeValue(forKey: draft)
            activeToastReceipt = nil
            present(MailToast(text: "Couldn’t send. Draft kept", action: .retry, lasts: nil)) { [weak self] in
                guard let self else { return }
                self.trackDelivery(draft, receipt: receipt)
                if var retryEntry {
                    retryEntry.pushedAt = self.clock()
                    self.pendingDeliveryRetries[draft] = retryEntry
                }
                self.activeToastReceipt = receipt
                self.present(MailToast(text: "Sending", action: nil), {})
                self.source.retrySend(draft)
            }
        default:
            break
        }
    }

    private func revert(_ entry: MailUndoEntry, because reason: MailReversal) {
        let effects = list(for: entry.scope).model.handle(.reverted(entry, reason))
        for effect in effects {
            if case .toast(let toast) = effect {
                if case .retry? = toast.action {
                    activeToastReceipt = nil
                    present(toast) { [weak source] in source?.retry(entry.receipt) }
                } else { showToast(toast) }
            } else if entry.scope == scope {
                run([effect])
            }
        }
    }

    func show(_ place: MailMailbox) {
        switchTo(MailScope(place: .mailbox(place)))
    }

    func switchTo(_ target: MailScope) {
        let origin = MailSearchOrigin.kept(entering: target, from: currentPlace, keeping: searchOrigin)
        if move(to: target) { searchOrigin = origin }
    }

    func search(_ target: MailScope, emailOnly: Bool) {
        guard case .search = target.place else { return switchTo(target) }
        let origin = MailSearchOrigin.kept(entering: target, from: currentPlace, keeping: searchOrigin)
        let narrowed = emailOnly ? inboxController.map { MessagesAccountSelection(.email, account: $0.emailAccount) } : nil
        if move(to: target, selection: narrowed) { searchOrigin = origin }
    }

    var isSearching: Bool {
        if case .search = scope.place { return true }
        return false
    }

    var canGoBack: Bool { navigation.composer == nil && (navigation.open != nil || isSearching) }

    func leaveSearch() {
        guard isSearching else { return }
        let origin = searchOrigin
        if move(to: origin?.scope ?? Self.inbox, selection: origin?.selection, lane: origin?.lane) {
            searchOrigin = nil
        }
    }

    func goBack() {
        guard canGoBack else { return }
        if navigation.open != nil { close() } else { leaveSearch() }
    }

    private(set) var searchOrigin: MailSearchOrigin?

    private var inboxController: MessagesInboxController? { (source as? MessagesCompositeSource)?.controller }

    private var currentPlace: MailSearchOrigin {
        MailSearchOrigin(scope: scope, selection: inboxController?.selection, lane: inboxController?.lane)
    }

    private func move(to target: MailScope, selection: MessagesAccountSelection? = nil, lane: MessagesInboxLane? = nil) -> Bool {
        guard target != scope else { return true }
        guard prepareToLeaveComposer() else { return false }
        navigation.advanceDraftRequest()
        pendingOpenRestore = nil
        closeComposer()
        if model.open != nil { run(model.handle(.close)) }
        if isEntered { end() }
        if scope.before != nil { lists.removeValue(forKey: scope) }
        else if case .search = scope.place { lists.removeValue(forKey: scope) }
        if let inboxController {
            if let selection, inboxController.selection != selection { inboxController.selection = selection }
            if let lane, inboxController.lane != lane { inboxController.lane = lane }
        }
        scope = target
        navigation.scope = target
        pane.follow(model)
        commands.follow(model)
        if isEntered { begin() }
        return true
    }

    func retrySearch() {
        guard case .search = scope.place, isEntered else { return }
        if case .done(_, more: true)? = feed.shown.remote {
            source.askGmail(model.scope)
        } else {
            retryPaging()
        }
    }

    func retryPaging() { send(.retryPaging) }

    func togglePane() { navigation.setPane(!navigation.showsPane) }
    func toggleDetails() { navigation.setDetails(!navigation.showsDetails) }
    func askForDetails(toggles: Bool) {
        navigation.detailsAskToggles = toggles
        navigation.detailsAsks &+= 1
    }

    func dock(_ event: MailComposerDock.Event) {
        guard var dock = navigation.dock, let composer else { return }
        let effect = dock.handle(event)
        if navigation.dock != dock { navigation.dock = dock }
        switch effect {
        case .none: break
        case .keepFocus:
            if !composer.editingLink, composer.timePicker == nil { composer.askForFocus() }
        case .putAway: requestCloseComposer()
        }
    }

    func askToSnooze(_ id: MailConversationID? = nil, custom: Bool = false) {
        guard !scope.isWriting else { return }
        let probe = MailAction.snooze(until: .distantFuture, ifNoReply: false)
        guard allowsChanges, supportsAction(probe) else { explainChangesUnavailable(); return }
        guard canPerform(probe, on: id) else {
            present(MailToast(text: targetRestriction, action: nil, lasts: nil), {})
            return
        }
        scheduleIdle()
        navigation.snoozeAsk = MailSnoozeAsk(target: id, custom: custom, isSnoozed: scope.place == .mailbox(.snoozed))
    }

    func snooze(until: Date, on id: MailConversationID? = nil) {
        navigation.snoozeAsk = nil
        act(.snooze(until: until, ifNoReply: false), on: id)
    }

    func unsnooze(_ id: MailConversationID? = nil) {
        navigation.snoozeAsk = nil
        act(.unsnooze, on: id)
    }

    func askToBlockSender(_ message: MailMessageDisplay, sender: String) {
        navigation.senderBlockAsk = MailSenderBlockAsk(message: message, sender: sender)
    }
    func closeSenderBlockConfirmation() { navigation.senderBlockAsk = nil }
    func closeSenderBlockFailure() { navigation.senderBlockFailed = false }
    func changeSenderBlock(_ blocked: Bool, message: MailMessageDisplay, sender: String? = nil) {
        let origin = model
        let conversation = (navigation.reader ?? pane.reader)?.conversation.flatMap { conversation in
            conversation.messages.contains { $0.id == message.id } ? conversation.id : nil
        }
        Task {
            do {
                try await source.setSenderBlocked(blocked, account: message.id.account, sender: sender ?? message.senderAddress)
                if blocked {
                    if let conversation {
                        send(.actOnMessage(.spam, message: message.id, conversation: conversation,
                                           advance: model === origin))
                    } else {
                        source.apply(.spam, to: .message(message.id))
                    }
                }
            } catch { navigation.senderBlockFailed = true }
        }
    }

    func closeSnoozePicker() { navigation.snoozeAsk = nil }

    func setPaneVisible(_ visible: Bool) { pane.setActive(visible) }

    func resizeReadingPane(visible: Bool) {
        guard pane.isActive != visible else { return }
        let composer = navigation.composer
        let refocus = composer?.hasFocus == true && composer?.format.isPresentingSheet != true
        if visible, let reader = navigation.reader, model.transferReader(reader.id, toPane: true) {
            reader.resumeAfterResize = reader.place
            pane.setActive(true, retaining: reader)
            navigation.reader = nil
            preparedReaders.removeAll()
            hostCommands.send(.reveal(reader.id, beyond: nil))
        } else if !visible, navigation.open == nil, let reader = pane.reader,
                  model.cursorWasChosen || composer?.host == reader.id,
                  composer == nil || composer?.host == reader.id,
                  model.transferReader(reader.id, toPane: false) {
            reader.resumeAfterResize = reader.place
            navigation.reader = reader
            navigation.pagerEpoch &+= 1
            pane.setActive(false)
            if model.rows.first(where: { $0.id == reader.id })?.isUnread == true {
                run([.markReadAfter(reader.id, delay: MailListModel.readDelay)])
            }
        } else {
            pane.setActive(visible)
        }
        if refocus { composer?.askForFocus() }
    }

    func noteConversationRead(_ id: MailConversationID) {
        send(.keptRead(id))
    }

    func noteConversationBeingRead(_ id: MailConversationID) {
        send(.reading(id))
    }

    func send(_ input: MailListInput) {
        if model.open != nil, composer != nil {
            switch input {
            case .close, .back, .step:
                guard prepareToLeaveComposer() else { return }
            default: break
            }
        }
        switch input {
        case .move, .jumpToOldest, .jumpToNewest, .page, .open, .openExternal, .openAndReply, .close, .back, .place, .step:
            navigation.advanceDraftRequest()
        default: break
        }
        if whatsAppReplyTarget.value != nil {
            switch input {
            case .move, .close, .place, .open, .back: whatsAppReplyTarget.send(nil)
            default: break
            }
        }
        switch input {
        case .act(let action, let explicit):
            guard allowsChanges, supportsAction(action) else { explainChangesUnavailable(); return }
            if let target = model.actionTarget(for: action, explicit: explicit) {
                if target.containsWhatsApp && !action.supportsWhatsApp { return }
                if !allowsTarget(target) {
                    present(MailToast(text: targetRestriction, action: nil, lasts: nil), {})
                    return
                }
            }
        case .actOnRow(let action, let row):
            guard !scope.isWriting, allowsChanges, supportsAction(action) else { explainChangesUnavailable(); return }
            let target = MailTarget.asShown([row])
            if target.containsWhatsApp && !action.supportsWhatsApp { return }
            guard allowsTarget(target) else {
                present(MailToast(text: targetRestriction, action: nil, lasts: nil), {})
                return
            }
        case .actOnMessage(let action, let message, _, _):
            guard allowsChanges, supportsAction(action) else { explainChangesUnavailable(); return }
            guard allowsTarget(.message(message)) else {
                present(MailToast(text: targetRestriction, action: nil, lasts: nil), {})
                return
            }
        case .open, .openExternal, .close, .place:
            pendingOpenRestore = nil
        case .openAndReply:
            pendingOpenRestore = nil
            guard allowsComposing else { explainComposingUnavailable(); return }
        case .readDelayElapsed(let id):
            guard allowsChanges, allowsTarget(.conversations([id])) else { return }
        default: break
        }
        scheduleIdle()
        run(model.handle(input))
    }

    func canPerform(_ action: MailAction, on id: MailConversationID? = nil) -> Bool {
        canPerform(action, target: model.actionTarget(for: action, explicit: id))
    }

    fileprivate func canPerform(_ action: MailAction, target: @autoclosure () -> MailTarget?) -> Bool {
        guard allowsChanges, supportsAction(action) else { return false }
        guard let target = target() else { return true }
        if target.containsWhatsApp, !action.supportsWhatsApp { return false }
        return allowsTarget(target)
    }

    func explainChangesUnavailable() {
        present(MailToast(text: "This Gmail action is still being integrated.", action: nil, lasts: nil), {})
    }

    func explainComposingUnavailable() {
        present(MailToast(text: "Connect an account with Email access to write a message.", action: nil, lasts: nil), {})
    }

    func open(_ id: MailConversationID) {
        if scope.isDrafts { openDraft(id); return }
        guard prepareToOpen(id) else { return }
        send(.open(id))
    }
    func select(_ id: MailConversationID) {
        if scope.isDrafts { openDraft(id); return }
        guard prepareToOpen(id) else { return }
        send(.place(id))
    }
    func close() {
        send(.close)
        if model.open == nil, !pane.isActive { send(.dropLeavingKept) }
    }
    func reanchorPager() {
        guard navigation.open != nil else { return }
        navigation.pagerEpoch &+= 1
    }
    func step(_ direction: MailDirection) { send(.step(direction)) }

    func reader(for id: MailConversationID) -> MailReaderModel {
        if let open = navigation.reader, open.id == id { return open }
        if let prepared = preparedReaders[id] { return prepared }
        let made = MailReaderModel(id: id, source: source, prepareOnly: true)
        preparedReaders[id] = made
        return made
    }

    @discardableResult
    func settle(on id: MailConversationID) -> Bool {
        guard navigation.composer == nil, let open = navigation.open, open != id else { return false }
        for direction in [MailDirection.older, .newer] where model.neighbourID(of: open, direction) == id {
            settlingBySwipe = true
            defer { settlingBySwipe = false }
            step(direction)
            return navigation.open == id
        }
        return false
    }

    func keepPreparedNeighbours() {
        guard let open = navigation.open else { preparedReaders.removeAll(); return }
        let wanted = Set([MailDirection.older, .newer]
            .compactMap { model.neighbourID(of: open, $0) }
            .filter { !$0.isWhatsApp })
        preparedReaders = preparedReaders.filter { wanted.contains($0.key) }
    }

    func act(_ action: MailAction, on id: MailConversationID? = nil) {
        guard !scope.isWriting else { return }
        send(.act(action, on: id))
    }

    func handle(_ key: MailKey, shift: Bool = false, isRepeat: Bool = false, typed: String? = nil) -> Bool {
        if let composer = navigation.composer {
            return typing(key, shift: shift, typed: typed, into: composer)
        }
        let isOpen = model.open != nil
        guard MailKeymap.command(for: key, shift: shift, isOpen: isOpen) != nil else { return false }
        guard let command = MailKeymap.command(for: key, shift: shift, isOpen: isOpen,
                                               isRepeat: isRepeat) else { return true }
        switch command {
        case .move(let direction): send(.move(direction))
        case .open:
            if scope.isDrafts, let cursor = model.cursor { openDraft(cursor) } else { send(.open(nil)) }
        case .close: send(.close)
        case .back: send(.back)
        case .act(let action): if !scope.isWriting { send(.act(action, on: nil)) }
        case .notDone: if !scope.isWriting { send(.act(MailAction.notDone(in: scope.place), on: nil)) }
        case .undo: undoTop()
        case .togglePane: togglePane()
        case .toggleDetails: toggleDetails()
        case .reply: reply(.reply)
        case .replyAll: reply(.replyAll)
        case .forward: reply(.forward)
        case .compose: compose()
        case .snooze: askToSnooze()
        }
        return true
    }

    func undoTop() {
        scheduleIdle()
        switch undoStack.beginUndo(now: clock()) {
        case .nothingToUndo:
            break
        case .reverse(var entry):
            if case .schedule(let draft, let at) = entry.kind {
                restoreSchedule(draft, at: at)
                return
            }
            if composer == nil { switchTo(entry.scope) }
            registeringUndo = true
            let answer = source.undo(entry.receipt)
            if answer.restoresMailOnly { entry.rowsBefore.removeAll { $0.id.isWhatsApp } }
            if answer.sequence != 0, answer.count != 0 {
                pendingUndos[answer] = entry
                if pendingUndos.count > MailUndoStack.depth,
                   let oldest = pendingUndos.keys.min(by: { $0.sequence < $1.sequence }) { pendingUndos[oldest] = nil }
            }
            let outcome = undoStack.outcome(reversing: entry, answer: answer)
            if case .discard(let draft) = entry.kind {
                if answer.count != nil || answer.sequence == 0 {
                    showToast(outcome.toast)
                    if case .undone = outcome, composer == nil { begin(.continuing(draft)) }
                }
            } else {
                showToast(outcome.toast)
                if case .undone = outcome, composer == nil { run(model.handle(.restore(entry, through: answer.sequence))) }
            }
            registeringUndo = false
            while !registeringUndo && !pendingEvents.isEmpty { received(pendingEvents.removeFirst()) }
        case .cancelSend(let entry):
            cancelSend(entry)
        case .alreadySent(let entry):
            showToast(undoStack.outcome(forAlreadySent: entry).toast)
            reverseDone(of: entry)
        }
    }

    func run(_ effects: [MailListEffect]) {
        queue.append(contentsOf: effects)
        guard !isDraining else { return }
        isDraining = true
        defer {
            isDraining = false
            while !registeringUndo && !pendingEvents.isEmpty { received(pendingEvents.removeFirst()) }
            noteOnScreen()
        }
        while !queue.isEmpty {
            carry(queue.removeFirst())
        }
    }

    private var lastOnScreen: [MailConversationID] = []
    private var lastScreenInputs: ScreenInputs?
    private struct ScreenInputs: Equatable {
        var viewport: MailViewport?, count: Int, first: MailConversationID?, last: MailConversationID?, direction: MailDirection
    }
    private func noteOnScreen() {
        guard isEntered else { return }
        let inputs = ScreenInputs(viewport: model.viewport, count: model.rows.count, first: model.rows.first?.id,
                                  last: model.rows.last?.id, direction: model.direction)
        guard inputs != lastScreenInputs else { return }
        lastScreenInputs = inputs
        let ids = model.screenRows()
        guard ids != lastOnScreen else { return }
        lastOnScreen = ids
        source.onScreen(ids)
    }

    private func carry(_ effect: MailListEffect) {
        switch effect {
        case .perform(let request):
            let receipt = source.apply(request.change, to: request.target)
            queue.append(contentsOf: model.handle(.performed(token: request.token, receipt)))
            clearNotificationsIfHandled(change: request.change, target: request.target)
        case .pushUndo(let entry):
            undoStack.push(entry, at: clock())
        case .toast(let toast):
            showToast(toast)
        case .open(let id, let start, _):
            if id.isWhatsApp {
                #if os(iOS)
                navigation.reader?.stopObserving()
                #endif
                navigation.reader = nil
                preparedReaders.removeAll()
                navigation.openWhatsApp = id
            } else {
                navigation.openWhatsApp = nil
                if navigation.open != id {
                    #if os(iOS)
                    if let leaving = navigation.reader {
                        leaving.stopObserving()
                        preparedReaders[leaving.id] = leaving
                    }
                    let reader = preparedReaders.removeValue(forKey: id) ?? MailReaderModel(id: id, source: source)
                    reader.startObserving()
                    if !settlingBySwipe { navigation.pagerEpoch &+= 1 }
                    navigation.reader = reader
                    keepPreparedNeighbours()
                    #else
                    navigation.reader = MailReaderModel(id: id, source: source)
                    #endif
                }
            }
            onConversationNotificationClear?(id.account, id.thread, nil)
            if let host = navigation.composer?.host, host != id { closeComposer() }
            if !id.isWhatsApp {
                switch start {
                case .reply?: if navigation.composer == nil { begin(.reply(id)) }
                case .forward?: if navigation.composer == nil { begin(.forward(id)) }
                case nil: break
                }
            }
        case .close:
            navigation.reader = nil
            navigation.openWhatsApp = nil
            preparedReaders.removeAll()
            closeComposer()
        case .reveal(let id, let beyond):
            hostCommands.send(.reveal(id, beyond: beyond))
        case .scrollToTop:
            hostCommands.send(.scrollToTop)
        case .markReadAfter(let id, let delay):
            guard !id.isWhatsApp, allowsChanges, allowsTarget(.conversations([id])) else { return }
            _ = timers.schedule(delay) { [weak self] in
                guard let self else { return }
                self.send(.readDelayElapsed(id))
            }
        case .settled(let entry):
            finishSendAndDone(entry)
        case .growTo(let limit), .moveWindow(_, let limit):
            guard isEntered else { break }
            let previous = observation
            let first = FirstReading()
            let next = source.observeList(model.windowScope, limit: limit) { [weak self] snapshot in
                previous?.cancel()
                self?.received(snapshot, answersRequest: first.take())
            }
            observation = MailObservation {
                previous?.cancel()
                next.cancel()
            }
        case .askGmail:
            guard isEntered else { break }
            source.askGmail(model.scope)
        case .restoreViewport(let viewport):
            hostCommands.send(.restore(viewport))
        case .leaveSearch:
            leaveSearch()
        case .scrollPage, .checkNow, .clearFilters:
            break
        }
    }

    private func clearNotificationsIfHandled(change: MailChange, target: MailTarget) {
        switch change {
        case .done, .trash, .spam, .read(true), .move, .snooze:
            break
        default:
            return
        }
        switch target {
        case .conversations(let ids):
            for id in ids { onConversationNotificationClear?(id.account, id.thread, nil) }
        case .reading(let readings):
            for reading in readings { onConversationNotificationClear?(reading.id.account, reading.id.thread, nil) }
        case .message(let msg):
            onConversationNotificationClear?(msg.account, nil, msg.message)
        case .scope:
            break
        }
    }

    func showToast(_ toast: MailToast) {
        let receipt: MailReceipt?
        switch toast.action {
        case .undo?, .undoDone?, .undoPrevious?: receipt = undoStack.top?.receipt
        default: receipt = nil
        }
        activeToastReceipt = receipt
        present(toast) { [weak self] in
            guard let self, let receipt, self.undoStack.top?.receipt == receipt else { return }
            self.undoTop()
        }
    }

    func scheduleIdle() {
        cancelIdle?()
        cancelIdle = timers.schedule(Self.idleAfter) { [weak self] in
            guard let self else { return }
            self.cancelIdle = nil
            self.run(self.model.handle(.idle))
        }
    }
}

struct MailRefreshReport: Equatable, Sendable {
    enum Part: String, Sendable { case done, failed, late, off }
    var mail: Part
    var whatsApp: Part
    var milliseconds: Int
    var journal: String { "mail=\(mail.rawValue) whatsapp=\(whatsApp.rawValue) ms=\(milliseconds)" }
}

@MainActor
private final class MailRefreshRun {
    private let started = ContinuousClock.now
    private var mail: MailRefreshReport.Part?
    private var whatsApp: MailRefreshReport.Part?
    private var waiter: CheckedContinuation<MailRefreshReport, Never>?
    private var timer: Task<Void, Never>?

    func start(cap: Duration, mail fetchMail: @escaping @MainActor @Sendable () async -> Bool,
               whatsApp fetchWhatsApp: (@MainActor @Sendable () async -> MailRefreshReport.Part)?) async -> MailRefreshReport {
        await withCheckedContinuation { continuation in
            waiter = continuation
            whatsApp = fetchWhatsApp == nil ? .off : nil
            timer = Task { @MainActor [weak self] in
                try? await Task.sleep(for: cap)
                guard !Task.isCancelled else { return }
                self?.finish()
            }
            Task { @MainActor in self.settle(mail: await fetchMail() ? .done : .failed) }
            if let fetchWhatsApp {
                Task { @MainActor in self.settle(whatsApp: await fetchWhatsApp()) }
            }
        }
    }

    private func settle(mail: MailRefreshReport.Part? = nil, whatsApp: MailRefreshReport.Part? = nil) {
        if let mail { self.mail = mail }
        if let whatsApp { self.whatsApp = whatsApp }
        if self.mail != nil, self.whatsApp != nil { finish() }
    }

    private func finish() {
        guard let waiter else { return }
        self.waiter = nil
        timer?.cancel()
        waiter.resume(returning: MailRefreshReport(mail: mail ?? .late, whatsApp: whatsApp ?? .late,
                                                   milliseconds: Int((ContinuousClock.now - started) / .milliseconds(1))))
    }
}

#endif
