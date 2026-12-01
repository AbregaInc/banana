#if !BANANA_PUBLIC
import Foundation
import Combine

struct MailSenderBlockAsk {
    let message: MailMessageDisplay
    let sender: String
    var isDomain: Bool { sender.hasPrefix("@") }
    var label: String { isDomain ? String(sender.dropFirst()) : sender }
}

/// What the Mail screen is showing that is not the list's rows: the place, the conversation open
/// full width, and which of the optional columns he has asked for. The one thing `MailScreen`
/// observes. It changes when a conversation opens or closes, a place is chosen or a column is
/// toggled, and never when the cursor moves (MAIL-UX 3.11).
@MainActor
final class MailNavigation: ObservableObject {
    /// Dot-free, as every defaults key here is (the dotted-key render storm).
    static let paneKey = "mailShowsPane"
    static let detailsKey = "mailShowsDetails"

    @Published fileprivate(set) var reader: MailReaderModel?
    @Published fileprivate(set) var scope: MailScope
    /// Each ask for the conversation's Details ("…" › Details, a tap on a sender). The screen
    /// answers it by `MailArrangement.detailsPlacement`: the column, or a sheet.
    @Published fileprivate(set) var detailsAsks = 0
    /// Whether the last ask toggles (a menu's Details) or only opens (a tap on a sender).
    fileprivate(set) var detailsAskToggles = false
    /// The reading pane, when there is room for one.
    @Published fileprivate(set) var showsPane: Bool
    /// The details column, when there is a pane and room for both.
    @Published fileprivate(set) var showsDetails: Bool
    /// The composer he has open, if any. It is here so that what he is writing is still open when
    /// the iOS tree is rebuilt, and so that only a composer opening or closing changes what the
    /// screen observes: never a keystroke (that is the composer's own).
    @Published private(set) var composer: MailComposerModel?
    /// Where the composer's box is in the shells (`MailComposerDock`): docked above the keyboard,
    /// at full height, or folded into the bottom field. Nil with no composer open.
    @Published fileprivate(set) var dock: MailComposerDock?
    /// The snooze time picker, while it is open: a sheet on a phone, and on a Mac or an iPad when it
    /// was asked for by `H` or "Pick a date and time…" (the "…" menus list the times themselves).
    @Published fileprivate(set) var snoozeAsk: MailSnoozeAsk?
    @Published fileprivate(set) var senderBlockAsk: MailSenderBlockAsk?
    @Published fileprivate(set) var senderBlockFailed = false

    private let defaults: UserDefaults?

    /// `defaults` nil keeps the two toggles for this run only.
    init(scope: MailScope, defaults: UserDefaults?) {
        self.scope = scope
        self.defaults = defaults
        showsPane = defaults?.object(forKey: Self.paneKey) as? Bool ?? true
        // Closed until asked for (approved direction B, 6 Nov 2026): `]` or the pane's button.
        showsDetails = defaults?.object(forKey: Self.detailsKey) as? Bool ?? false
    }

    var open: MailConversationID? { reader?.id }

    /// The session's: it opens and closes composers and nothing else does.
    func setComposer(_ model: MailComposerModel?, full: Bool = false) {
        composer = model
        dock = model.map { _ in MailComposerDock(new: full) }
    }

    /// A toggle he made is kept; one a launch route asked for is not, or a screenshot would
    /// change what the next real launch shows.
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
}

/// The snooze picker, asked for: for which conversation, and whether straight to a date and time.
struct MailSnoozeAsk: Identifiable, Equatable {
    let id = UUID()
    /// The swiped or chosen conversation; nil is the one open, or under the cursor (T15).
    var target: MailConversationID?
    /// "Pick a date and time…": the calendar and clock first.
    var custom: Bool
    /// Snoozed already (it is in Snoozed): the picker offers Unsnooze as well.
    var isSnoozed: Bool
}

/// What the triage model asks the list host to do with its scroll position.
enum MailHostCommand: Equatable, Sendable {
    /// Show the row whole, and one more beyond it in `beyond` when there is one.
    case reveal(MailConversationID, beyond: MailDirection?)
    case scrollToTop
}

/// True once, for an observation's first value: the one that answers what it was started for.
@MainActor
private final class FirstReading {
    private var pending = true
    func take() -> Bool {
        defer { pending = false }
        return pending
    }
}

/// The clocks the session runs on, so a test sets them by hand.
struct MailTimers {
    /// Runs `work` after `delay` seconds; the closure returned cancels it.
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

/// The screen's loop around the triage model (MAIL-UX 3.11): it gives the model what the
/// source delivers and what the person does, and carries out what the model asks for, in order.
/// It decides nothing — where the cursor goes, what Undo restores and what the toast says are the
/// model's, the undo stack's and `MailToastText`'s.
///
/// It lives outside the view tree, held by the app, so the open conversation, the cursor and the
/// place are still there when the iOS tree is thrown away in the background and rebuilt, and when
/// the Mac's sidebar leaves Mail and comes back.
///
/// This is the slice's cut of the design's `MailSession`: three places (Inbox, Starred, Done) and
/// a model for each one visited, a plain-text composer (`MailSession+Compose.swift`), no selection,
/// no checking for mail. Each of those is an input the model already knows
/// and the session does not send yet.
@MainActor
final class MailSession {

    static let inbox = MailScope(place: .mailbox(.inbox))
    /// MAIL-UX 3.11: a list rests after three seconds without the person's hands.
    static let idleAfter: TimeInterval = 3

    let isSample: Bool
    let allowsChanges: Bool
    private let composingEnabled: Bool
    var allowsComposing: Bool { composingEnabled && source.canCompose }
    private let supportsAction: @MainActor (MailAction) -> Bool
    private let allowsTarget: @MainActor (MailTarget) -> Bool
    private let targetRestriction: String
    let source: MailSource
    /// The moment the screens draw dates against. The sample mail's clock is fixed so that
    /// "9:12 AM" and "Yesterday" never drift.
    let now: Date
    let navigation: MailNavigation
    let places: MailPlacesModel
    let pane: MailPaneModel
    var onConversationNotificationClear: ((_ account: String, _ thread: String?, _ message: String?) -> Void)?
    /// Scroll requests for the list host, which subscribes while it is on screen.
    let hostCommands = PassthroughSubject<MailHostCommand, Never>()

    /// Not `private(set)`: writing mail pushes its own entries (`MailSession+Compose.swift`).
    var undoStack = MailUndoStack()
    /// The place in front.
    private(set) var scope: MailScope

    /// Shows a toast. The second argument is what its button does.
    let present: @MainActor (MailToast, @escaping @MainActor () -> Void) -> Void
    let timers: MailTimers
    let clock: () -> Date
    /// How the screens name this device: "Mac", "iPhone", "iPad".
    let deviceName: String
    /// Send and Done, between the person pressing it and the model handing back the screen half
    /// of the undo entry (T38): what the composer is to finish it with.
    var pendingSend: PendingSend?
    /// A message he began and set aside; `C` goes back to it.
    var keptNewDraft: MailDraftID?
    /// Undoing a send waits for the source (T26): the one undo that does.
    var cancelling: Task<Void, Never>?
    private var paneSubscription: AnyCancellable?

    /// One model for each place he has visited, kept with its cursor marks.
    private var lists: [MailScope: (model: MailListModel, marks: MailRowMarks)] = [:]
    /// The most rows one list window holds (`MailPaging`): `MailTuning.listCap`, smaller in a test.
    let windowRows: Int
    private var observation: MailObservation?
    private var eventObservation: MailObservation?
    private var pendingEvents: [MailEvent] = []
    private var registeringUndo = false
    private var pendingUndos: [MailReceipt: MailUndoEntry] = [:]
    /// Only sends initiated in this session announce completion; bounded like the undo history.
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
            // Reading is the pane's, and is not an undo step: the receipt is of no use to anyone.
            _ = source?.apply(.read(true), to: target)
        }
        eventObservation = source.observeEvents { [weak self] event in self?.received(event) }
        pane.follow(model)
        // A reply is written in the conversation it answers: when the pane moves to another one,
        // the composer is left, and its draft kept.
        paneSubscription = pane.$reader.dropFirst().sink { [weak self] reader in
            self?.paneShows(reader?.id)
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

    // MARK: Entering and leaving

    /// The place is on screen. The first value its observation delivers is the answer to this
    /// entry, and is marked so (MAIL-UX 3.11).
    func enter(screen: UUID? = nil) {
        guard visibleScreens.insert(screen ?? defaultScreen).inserted, visibleScreens.count == 1 else { return }
        // A push or a shell search can construct this session without presenting Mail.
        if !hasActivated {
            hasActivated = true
            source.activate()
        }
        source.setVisible(true)
        begin()
    }

    /// Mail is off screen. The list's observation is let go; the models, the cursors, the place
    /// and the open conversation stay.
    func leave(screen: UUID? = nil) {
        guard visibleScreens.remove(screen ?? defaultScreen) != nil, visibleScreens.isEmpty else { return }
        end()
        source.setVisible(false)
    }

    private func begin() {
        send(.enter)
        answersEntry = true
        let first = FirstReading()
        // The window, which may have slid; its first value also answers a request left out
        // when the place was left.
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
    private var pendingPushOpen: MailConversationID?

    /// A live list can deliver its saved first page asynchronously after the screen appears.
    func restoreOpen(_ id: MailConversationID) {
        guard navigation.open == nil else { return }
        if model.rows.contains(where: { $0.id == id }) {
            send(.open(id))
        } else if answersEntry {
            pendingOpenRestore = id
        }
    }

    /// Opens a conversation from a push notification, showing its reader even before list rows land.
    func openFromPush(_ id: MailConversationID) {
        leaveNewMessage()
        if scope.isWriting || scope.place != .mailbox(.inbox) {
            show(.inbox)
        }
        onConversationNotificationClear?(id.account, id.thread, nil)
        if model.rows.contains(where: { $0.id == id }) {
            pendingPushOpen = nil
            send(.open(id))
        } else {
            pendingPushOpen = id
            if navigation.open != id {
                navigation.reader = MailReaderModel(id: id, source: source)
                closeComposer()
            }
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
        if let pushID = pendingPushOpen, snapshot.rows.contains(where: { $0.id == pushID }) {
            pendingPushOpen = nil
            if navigation.open == pushID || navigation.open == nil {
                send(.open(pushID))
            }
        }
    }

    private func received(_ event: MailEvent) {
        // A source may report failure during apply(). Finish installing its receipt/undo
        // entry before consuming that event, without deferring normal input to another task.
        if isDraining || registeringUndo { pendingEvents.append(event); return }
        switch event {
        case .applied(let receipt, let count):
            if pendingUndos.removeValue(forKey: receipt) != nil {
                if count == 0 { showToast(MailToastText.cannotBeUndone) }
                return
            }
            undoStack.setCount(count, for: receipt)
            if count == 0, activeToastReceipt == receipt {
                activeToastReceipt = nil
                dismissToast()
            }
        case .notSaved(let receipt, let problem):
            let failedDrafts = pendingDeliveryReceipts.filter { $0.value == receipt }.map(\.key)
            for draft in failedDrafts { pendingDeliveryRetries.removeValue(forKey: draft) }
            pendingDeliveryReceipts = pendingDeliveryReceipts.filter { $0.value != receipt }
            if let original = pendingUndos.removeValue(forKey: receipt) {
                undoStack.restoreFailedUndo(original)
                showToast(MailToastText.notSaved(on: deviceName, problem: problem))
                return
            }
            // An immediate Undo of this action has nothing to reverse if the action
            // itself never saved. Its eventual no-op must not replace the save error.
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
            // A background send must not replace a more recent action's Undo.
            if activeToastReceipt == receipt {
                showToast(MailToast(text: canUndoDone ? "Sent and Done" : "Sent", action: canUndoDone ? .undoDone : nil))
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
                    // Restore only after delivery, behind any newer actions. A retry has no hold.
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
                // Repair retained lists without navigating away from the new place.
                run([effect])
            }
        }
    }

    // MARK: Places and columns

    /// A place chosen in the control column or the header's menu. The place left lets its
    /// observation go and keeps its model; the one chosen is entered, and its cursor is where
    /// he left it. A conversation open over the old place is closed first.
    func show(_ place: MailMailbox) {
        switchTo(MailScope(place: .mailbox(place)))
    }

    func switchTo(_ target: MailScope) {
        guard target != scope else { return }
        pendingOpenRestore = nil
        closeComposer()
        if model.open != nil { run(model.handle(.close)) }
        if isEntered { end() }
        // A search's model and rows go with it; a mailbox keeps its model, cursor and window.
        if scope.before != nil { lists.removeValue(forKey: scope) }
        else if case .search = scope.place { lists.removeValue(forKey: scope) }
        scope = target
        navigation.scope = target
        pane.follow(model)
        if isEntered { begin() }
    }

    func retrySearch() {
        guard case .search = scope.place, isEntered else { return }
        end(); begin()
    }

    /// Retry on the list's last row, after a failure to load more.
    func retryPaging() { send(.retryPaging) }

    func togglePane() { navigation.setPane(!navigation.showsPane) }
    func toggleDetails() { navigation.setDetails(!navigation.showsDetails) }
    /// "…" › Details (`toggles`) and a tap on a sender: the screen decides where they open.
    func askForDetails(toggles: Bool) {
        navigation.detailsAskToggles = toggles
        navigation.detailsAsks &+= 1
    }

    // MARK: The composer's box (direction A)

    /// A gesture, a button or the keyboard moved the box. What the dock says to do is done here:
    /// the caret back in the body, or the box put away with the draft kept.
    func dock(_ event: MailComposerDock.Event) {
        guard var dock = navigation.dock, let composer else { return }
        let effect = dock.handle(event)
        if navigation.dock != dock { navigation.dock = dock }
        switch effect {
        case .none: break
        case .focusBody: composer.askForFocus(.body)
        case .keepFocus: composer.askForFocus()
        case .putAway: closeComposer()
        }
    }

    // MARK: Snooze (MAIL-ENGINE 8, MAIL-UX 6.5)

    /// `H`, a swipe, "…" › Snooze…, "Pick a date and time…": the picker opens over the screen.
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

    /// A time was chosen: the conversation leaves the inbox until then, with the toast and its Undo.
    func snooze(until: Date, on id: MailConversationID? = nil) {
        navigation.snoozeAsk = nil
        act(.snooze(until: until, ifNoReply: false), on: id)
    }

    /// Back to the inbox now, and the snooze is over.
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
                        // A stale card no longer belongs to the current reader; retain its exact target.
                        source.apply(.spam, to: .message(message.id))
                    }
                }
            } catch { navigation.senderBlockFailed = true }
        }
    }

    func closeSnoozePicker() { navigation.snoozeAsk = nil }

    /// Whether a reading pane is on screen. The view says so when its arrangement changes.
    func setPaneVisible(_ visible: Bool) { pane.setActive(visible) }

    // MARK: The person

    /// The person's own input. Every one of them starts the three seconds again.
    func send(_ input: MailListInput) {
        switch input {
        case .act(let action, let explicit):
            guard allowsChanges, supportsAction(action) else { explainChangesUnavailable(); return }
            if let target = model.actionTarget(for: action, explicit: explicit), !allowsTarget(target) {
                present(MailToast(text: targetRestriction, action: nil, lasts: nil), {})
                return
            }
        case .actOnMessage(let action, let message, _, _):
            guard allowsChanges, supportsAction(action) else { explainChangesUnavailable(); return }
            guard allowsTarget(.message(message)) else {
                present(MailToast(text: targetRestriction, action: nil, lasts: nil), {})
                return
            }
        case .open, .close, .place:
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
        guard allowsChanges, supportsAction(action) else { return false }
        guard let target = model.actionTarget(for: action, explicit: id) else { return true }
        return allowsTarget(target)
    }

    func explainChangesUnavailable() {
        present(MailToast(text: "This Gmail action is still being integrated.", action: nil, lasts: nil), {})
    }

    func explainComposingUnavailable() {
        present(MailToast(text: "Connect an account with Email access to write a message.", action: nil, lasts: nil), {})
    }

    /// A tap or click on a row, with no pane to show it in: the cursor goes there and the
    /// conversation opens full width.
    func open(_ id: MailConversationID) {
        leaveNewMessage()
        // A draft in Drafts is opened to be written, not read.
        if scope.isDrafts { openDraft(id); return }
        send(.open(id))
    }
    /// A tap or click on a row, with a pane: the cursor goes there and the pane follows.
    func select(_ id: MailConversationID) {
        leaveNewMessage()
        if scope.isDrafts { openDraft(id); return }
        send(.place(id))
    }
    func close() { send(.close) }
    func step(_ direction: MailDirection) { send(.step(direction)) }

    /// A swipe, or a button of the open conversation: one action on one conversation.
    func act(_ action: MailAction, on id: MailConversationID? = nil) {
        // Drafts and Scheduled hold messages of his own: Done and star mean nothing there.
        guard !scope.isWriting else { return }
        send(.act(action, on: id))
    }

    /// A key from the Mac. True when Mail took it, so the monitor does not pass it on. A key
    /// Mail knows and is being held down is taken and does nothing: it must not reach a
    /// responder that would beep at it.
    ///
    /// `typed` is what the key writes, case and all, for a key that is typing: Mail's own `MailKey`
    /// is the unshifted letter.
    func handle(_ key: MailKey, shift: Bool = false, isRepeat: Bool = false, typed: String? = nil) -> Bool {
        // With a composer open every key that reaches Mail is typing, never a command (K12).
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

    /// `Z`, and the toast's Undo: the newest thing on the stack (T26). An entry made in another
    /// place shows that place first, as the model's undo expects.
    func undoTop() {
        scheduleIdle()
        switch undoStack.beginUndo(now: clock()) {
        case .nothingToUndo:
            break
        case .reverse(let entry):
            // A schedule's undo is a send again, which the source is not asked to reverse.
            if case .schedule(let draft, let at) = entry.kind {
                restoreSchedule(draft, at: at)
                return
            }
            switchTo(entry.scope)
            registeringUndo = true
            let answer = source.undo(entry.receipt)
            if answer.sequence != 0, answer.count != 0 {
                pendingUndos[answer] = entry
                if pendingUndos.count > MailUndoStack.depth,
                   let oldest = pendingUndos.keys.min(by: { $0.sequence < $1.sequence }) { pendingUndos[oldest] = nil }
            }
            let outcome = undoStack.outcome(reversing: entry, answer: answer)
            showToast(outcome.toast)
            if case .undone = outcome {
                if case .discard(let draft) = entry.kind {
                    // A discarded draft is back, and he is writing it again.
                    begin(.continuing(draft))
                } else {
                    run(model.handle(.restore(entry, through: answer.sequence)))
                }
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

    // MARK: Carrying out what the model asks

    /// The model's effects, in order. An effect's own answer (a receipt) is more effects, and goes
    /// to the back of the line: nothing is handled inside the model's own call.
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
    /// Tells the source which rows are on screen and next, when that changed (a new snapshot, a
    /// scroll that moved the first row). The source debounces and does its reading off this thread.
    private func noteOnScreen() {
        guard isEntered else { return }
        // Most drains (a key, a cursor move) change none of this: skip the walk of the rows.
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
            if navigation.open != id { navigation.reader = MailReaderModel(id: id, source: source) }
            onConversationNotificationClear?(id.account, id.thread, nil)
            // A composer is written in one conversation: another one opening leaves it.
            if let host = navigation.composer?.host, host != id { closeComposer() }
            switch start {
            case .reply?: if navigation.composer == nil { begin(.reply(id)) }
            case .forward?: if navigation.composer == nil { begin(.forward(id)) }
            case nil: break
            }
        case .close:
            navigation.reader = nil
            closeComposer()
        case .reveal(let id, let beyond):
            hostCommands.send(.reveal(id, beyond: beyond))
        case .scrollToTop:
            hostCommands.send(.scrollToTop)
        case .markReadAfter(let id, let delay):
            guard allowsChanges, allowsTarget(.conversations([id])) else { return }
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
            // A slid window is observed at its new boundary; the model drops readings of the old.
            let next = source.observeList(model.windowScope, limit: limit) { [weak self] snapshot in
                // Keep live updates until the replacement's first reading, as the source
                // contract requires. Growing is not a new entry: retain cursor and viewport.
                previous?.cancel()
                self?.received(snapshot, answersRequest: first.take())
            }
            observation = MailObservation {
                // Leaving before that first reading must also cancel the old subscription.
                previous?.cancel()
                next.cancel()
            }
        case .askGmail:
            guard isEntered else { break }
            source.askGmail(model.scope)
        case .scrollPage, .restoreViewport, .checkNow, .leaveSearch, .clearFilters:
            // Paging, a saved scroll position, checking for mail and leaving a
            // search belong to screens this slice does not have.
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

#endif
