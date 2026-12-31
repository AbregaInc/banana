import Combine
import SwiftUI
#if os(iOS)
import UIKit
#endif

struct ShellSearchHit: Identifiable, Equatable {
    enum Target: Equatable {
        case plan(start: Date, calendarID: String?, eventID: String?)
        #if !BANANA_PUBLIC
        case mail(MailConversationID)
        #endif
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        case whatsApp(account: String, chat: WhatsAppChat, message: String)
        #endif
        case note(UUID)
    }

    let id: String
    let title: String
    let detail: String
    let target: Target
}

struct CalendarSearchRequest: Identifiable, Equatable {
    let id = UUID()
    let query: String
}

@MainActor
final class ShellSearch: ObservableObject {
    static let shared = ShellSearch()

    @Published var text = "" {
        didSet {
            guard oldValue != text else { return }
            if let page { pageQuery.set(text, for: page.scope) }
            updateFieldMode()
            textChanged()
            #if !BANANA_PUBLIC
            if ShellPageSearch.leavesMailSearch(page: page, text: text) { leaveMailSearch() }
            #endif
        }
    }
    @Published private(set) var page: ShellPageSearch? { didSet { updateFieldMode() } }

    final class PageQuery: ObservableObject {
        @Published private(set) var words = ShellPageWords()

        fileprivate func set(_ text: String, for scope: String) {
            guard words[scope] != text else { return }
            words.set(text, for: scope)
        }
    }
    let pageQuery = PageQuery()

    private var sectionPage: ShellPageSearch?

    func show(page next: ShellPageSearch?) {
        sectionPage = next
        #if BANANA_PUBLIC
        present(page: next)
        #else
        present(page: ShellPageSearch.shown(section: next, mailSearchShowing: mailWords != nil))
        #endif
    }

    private func present(page next: ShellPageSearch?) {
        guard next != page else { return }
        let restored = pageQuery.words.text(on: next)
        if focused { focusRequests.send(false) }
        presented = false
        page = next
        text = restored
    }

    func setWords(_ words: String, for scope: String) {
        pageQuery.set(words, for: scope)
        if page?.scope == scope, text != words { text = words }
    }
    @Published var focused = false {
        didSet {
            if focused && !presented { presented = true }
            updateFieldMode()
        }
    }
    @Published private(set) var presented = false { didSet { updateFieldMode() } }

    final class FieldModeState: ObservableObject {
        @Published fileprivate(set) var mode: ShellFieldMode = .idle
    }
    let fieldMode = FieldModeState()

    private func updateFieldMode() {
        let mode = self.mode
        if fieldMode.mode != mode { fieldMode.mode = mode }
    }
    @Published private(set) var groups = ShellSearchGroups<ShellSearchHit>()
    @Published private(set) var answered: String?
    @Published private(set) var status = ShellSearchStatus()
    @Published private(set) var selection = ShellSearchSelection<String>()
    @Published var calendarSearchRequest: CalendarSearchRequest?

    private var currentSection: AppSection {
        #if os(macOS)
        MacNavigator.shared.section
        #else
        ShellNavigation.shared.state.tab.tabBarHome
        #endif
    }

    private var activeProviders: Set<ShellSearchProvider> {
        var providers: Set<ShellSearchProvider> = [.plan]
        #if BANANA_UNRELEASED
        if searchesEmail { providers.insert(.mail) }
        #endif
        #if BANANA_MODULE_NOTES
        if ModuleStore.shared.includes(.notes) { providers.insert(.notes) }
        #endif
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        if FeatureAccessStore.shared.whatsAppAvailable && searchSource.scope != .email && ModuleStore.shared.includes(.email) {
            providers.insert(.whatsApp)
        }
        #endif
        return providers
    }

    private func setProviderState(_ provider: ShellSearchProvider, _ state: ShellSearchProviderState) {
        guard status[provider] != state else { return }
        status[provider] = state
    }

    private func reconcileSelection() {
        var next = selection
        next.reconcile(with: orderedHits().map(\.id))
        if next != selection { selection = next }
    }

    func orderedHits(from section: AppSection? = nil) -> [ShellSearchHit] {
        guard answered != nil, answered == ShellSearchRules.query(text) else { return [] }
        return ShellSearchSelection<String>.orderedHits(in: groups, from: section ?? currentSection)
    }

    func moveSelection(_ direction: ShellSearchMoveDirection) -> Bool {
        guard mode == .results else { return false }
        let ids = orderedHits().map(\.id)
        var next = selection
        let handled = next.move(direction, in: ids)
        if next != selection { selection = next }
        return handled
    }

    func openSelectedHit() -> Bool {
        guard mode == .results else { return false }
        guard let hit = selection.selectedHit(in: orderedHits()) else { return false }
        open(hit)
        return true
    }

    let focusRequests = PassthroughSubject<Bool, Never>()

    @Published private(set) var recent: [String] = []
    private var pending: Task<Void, Never>?
    private var accountChanges: AnyCancellable?
    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    private var sourceChanges: AnyCancellable?

    private var searchingInbox: Bool {
        #if os(macOS)
        MacNavigator.shared.section == .mail
        #else
        ShellNavigation.shared.state.tab == .mail
        #endif
    }
    #endif

    #if BANANA_UNRELEASED
    private var searchSource: MessagesAccountSelection {
        #if BANANA_FEATURE_WHATSAPP
        if searchingInbox && FeatureAccessStore.shared.whatsAppAvailable {
            return MessagesInboxController.shared.selection
        }
        #endif
        return MessagesAccountSelection(.all)
    }
    #endif

    var searchesEmail: Bool {
        #if BANANA_UNRELEASED
        if searchSource.scope == .whatsApp { return false }
        #endif
        return ModuleStore.shared.includes(.email)
    }

    init() {
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        sourceChanges = MessagesInboxController.shared.$selection.removeDuplicates().dropFirst().sink { [weak self] _ in
            guard let self, searchingInbox, mode == .results else { return }
            whatsAppRequest = nil
            whatsAppCursor = nil
            whatsAppFailedMore = false
            stopMail()
            answered = nil
            if status != ShellSearchStatus() { status.reset() }
            if selection.selectedID != nil { selection.reset() }
            textChanged()
        }
        #endif
        #if !BANANA_PUBLIC
        mailSearchWatch = MailApplication.shared.$session
            .map { session -> AnyPublisher<MailScope?, Never> in
                guard let session else { return Just(nil).eraseToAnyPublisher() }
                return session.navigation.$scope.map(Optional.some).eraseToAnyPublisher()
            }
            .switchToLatest()
            .combineLatest(Self.sectionChanges)
            .map { scope, section -> String? in
                guard section == .mail, case .search(let expression)? = scope?.place else { return nil }
                return expression
            }
            .removeDuplicates()
            .sink { [weak self] in self?.showMailSearch($0) }
        #endif
        accountChanges = BananaAccount.shared.$account
            .map { $0?.id }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                guard let self else { return }
                recent.removeAll()
                mailSentences.removeAll()
                if mode != .idle { clear() }
            }
    }

    func submitSearch() {
        if openSelectedHit() { return }
        if mode == .page || mode == .filtered {
            #if !BANANA_PUBLIC
            if let words = ShellPageSearch.searchesMailAgain(page: page, text: text, showing: mailWords) { searchMail(again: words) }
            #endif
            focusRequests.send(false)
            return
        }
        guard let query = ShellSearchRules.query(text) else { return }
        rememberSearch()
        if answered != query {
            pending?.cancel()
            pending = Task { [weak self] in await self?.run(query) }
        }
        #if os(iOS)
        focusRequests.send(false)
        #endif
    }

    private func rememberSearch() {
        recent = ShellSearchRules.record(text, in: recent)
    }

    func restore(_ words: String) {
        text = words
        presented = true
        focusRequests.send(true)
    }

    private typealias PlanFound = ShellSearchRules.PlanFound<ShellSearchHit>
    #if !BANANA_PUBLIC
    private var mailObservation: MailObservation?
    #endif

    var mode: ShellFieldMode { .of(text: text, focused: focused, presented: presented, searchesPage: page != nil) }

    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    private var whatsAppCursor: String?
    private var whatsAppRequest: ShellSearchAttempt?
    private var whatsAppFailedMore = false

    func retryWhatsApp() {
        guard let query = ShellSearchRules.query(text), answered == query else { return }
        let retryMore = whatsAppFailedMore && whatsAppCursor != nil
        whatsAppFailedMore = false
        Task { await searchWhatsApp(query, more: retryMore) }
    }

    private func searchWhatsApp(_ query: String, more: Bool = false) async {
        guard !Task.isCancelled, answered == query, ShellSearchRules.query(text) == query else { return }
        let request = ShellSearchAttempt(query: query)
        whatsAppRequest = request
        whatsAppFailedMore = false
        setProviderState(.whatsApp, .loading)
        defer {
            if request.isCurrent(whatsAppRequest, answered: answered, text: text), status[.whatsApp].isLoading {
                whatsAppFailedMore = more
                setProviderState(.whatsApp, .failed("WhatsApp search failed"))
            }
        }
        guard FeatureAccessStore.shared.whatsAppAvailable, searchSource.scope != .email else {
            setProviderState(.whatsApp, .ready)
            return
        }
        #if os(iOS)
        let account = MobileWhatsApp.shared
        guard ModuleStore.shared.includes(.email) else {
            setProviderState(.whatsApp, .ready)
            return
        }
        account.startHubSync()
        if account.ownerAccount == nil {
            _ = try? await account.refreshStatus()
            guard !Task.isCancelled, request.isCurrent(whatsAppRequest, answered: answered, text: text) else { return }
        }
        guard let owner = account.ownerAccount, !owner.isEmpty else {
            setProviderState(.whatsApp, .ready)
            return
        }
        #else
        let account = MacWhatsAppAccount.shared
        guard ModuleStore.shared.includes(.email), let owner = account.accountID else {
            setProviderState(.whatsApp, .ready)
            return
        }
        #endif
        let cursor = more ? whatsAppCursor : nil
        guard !more || cursor != nil else {
            setProviderState(.whatsApp, .ready)
            return
        }
        if more { setMore(.whatsApp, false) }
        do {
            let rows: [WhatsAppText]
            let nextCursor: String?
            #if os(iOS)
            (rows, nextCursor) = try await account.searchMessages(
                query,
                limit: ShellSearchGroups<ShellSearchHit>.shownPerGroup,
                cursor: cursor
            )
            guard account.ownerAccount == owner else { return }
            #else
            account.resume()
            let data = try await account.read(.search(query, limit: ShellSearchGroups<ShellSearchHit>.shownPerGroup, cursor: cursor), account: owner)
            guard account.accountID == owner else { return }
            rows = try WhatsAppInbox.records(data)
            nextCursor = try WhatsAppInbox.cursor(data)
            #endif
            guard !Task.isCancelled, request.isCurrent(whatsAppRequest, answered: answered, text: text) else { return }
            let hits: [ShellSearchHit] = rows.compactMap { row in
                guard !row.DeletedForMe, !row.Revoked, !row.isProtocolOnly, row.PayloadKind != "viewOnce",
                      row.ChatJID.hasSuffix("@g.us") || row.ChatJID.hasSuffix("@lid") || row.ChatJID.hasSuffix("@s.whatsapp.net") else { return nil }
                let chat = WhatsAppChat(jid: row.ChatJID, name: row.ChatName ?? "", kind: row.ChatJID.hasSuffix("@g.us") ? "group" : "dm",
                                        last_message_ts: row.Timestamp ?? .distantPast, archived: false, unread: false)
                return ShellSearchHit(id: "whatsapp:" + owner + ":" + chat.id + ":" + row.id, title: account.names.title(chat),
                                      detail: String(row.body.prefix(180)), target: .whatsApp(account: owner, chat: chat, message: row.id))
            }
            let seen = more ? Set(groups.whatsApp.map(\.id)) : []
            groups.whatsApp = (more ? groups.whatsApp : []) + hits.filter { !seen.contains($0.id) }
            whatsAppCursor = nextCursor
            if whatsAppCursor != nil { setMore(.whatsApp, true) }
            setProviderState(.whatsApp, .ready)
            reconcileSelection()
        } catch {
            return
        }
    }

    #endif
    private func textChanged() {
        pending?.cancel()
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        whatsAppRequest = nil
        whatsAppCursor = nil
        whatsAppFailedMore = false
        #endif
        if selection.selectedID != nil { selection.reset() }
        guard !(mode == .page || mode == .filtered), let query = ShellSearchRules.query(text) else {
            stopMail()
            if !groups.isEmpty { groups = ShellSearchGroups() }
            answered = nil
            if status != ShellSearchStatus() { status.reset() }
            return
        }
        let ready = ContinuousClock.now + ShellSearchRules.settle
        pending = Task(priority: .userInitiated) { [weak self] in
            try? await Task.sleep(until: ready, tolerance: .milliseconds(1), clock: .continuous)
            guard !Task.isCancelled else { return }
            await self?.run(query)
        }
    }

    private var mailSentences: [String: String] = [:]

    #if !BANANA_PUBLIC
    private var mailWords: String?
    private var mailSearchWatch: AnyCancellable?

    private static var sectionChanges: AnyPublisher<AppSection, Never> {
        #if os(macOS)
        MacNavigator.shared.$section.removeDuplicates().eraseToAnyPublisher()
        #else
        ShellNavigation.shared.$state.map(\.tab).removeDuplicates().eraseToAnyPublisher()
        #endif
    }

    private func showMailSearch(_ expression: String?) {
        let words = expression.map { MailPlacesModel.searchWords($0, typed: mailSentences[$0]) }
        mailWords = words
        if let words { pageQuery.set(words, for: ShellPageSearch.mail.scope) }
        let next = ShellPageSearch.shown(section: sectionPage, mailSearchShowing: words != nil)
        if next == page, let words {
            if text != words { text = words }
        } else {
            present(page: next)
        }
    }

    private func leaveMailSearch() {
        DispatchQueue.main.async {
            MailApplication.shared.session?.leaveSearch()
        }
    }

    private func searchMail(again words: String) {
        guard let session = MailApplication.shared.session else { return }
        session.search(editedMailScope(session.scope, words: words), emailOnly: false)
    }

    func editedMailScope(_ scope: MailScope, words: String) -> MailScope {
        let expression = LiveFilterParser.parse(words, scope: "mail").searchExpression
        mailSentences = [expression: words]
        return scope.editingSearch(expression)
    }
    #endif

    func edit(mailSearch expression: String) {
        let filter = LiveFilter.fromSearchExpression(expression, scope: "mail")
        text = mailSentences[expression] ?? filter?.text ?? (expression.hasPrefix("banana-filter:") ? "" : expression)
        focusRequests.send(true)
    }

    func clear() {
        presented = false
        text = ""
        focusRequests.send(false)
        #if os(iOS)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
        if focused { focused = false }
    }

    private func run(_ query: String) async {
        let starting = ShellSearchStatus.starting(active: activeProviders)
        if status != starting { status = starting }
        var next = ShellSearchGroups<ShellSearchHit>()
        let shown = ShellSearchGroups<ShellSearchHit>.shownPerGroup
        let matches = await Self.searchPlanOccurrences(query, limit: shown + 1, now: Date())
        guard !Task.isCancelled, ShellSearchRules.query(text) == query else { return }
        let planFound = Self.plan(matches)
        next.plan = Array(planFound.prefix(shown).map(\.hit))
        if planFound.count > shown { next.more.insert(.plan) }
        if answered == query {
            next.mail = groups.mail
            if groups.more.contains(.mail) { next.more.insert(.mail) }
        }
        groups = next
        answered = query
        setProviderState(.plan, .ready)
        reconcileSelection()
        searchMail(query)
        let notes = await Self.notes(query, limit: shown + 1)
        guard !Task.isCancelled, answered == query, ShellSearchRules.query(text) == query else { return }
        let listed = Array(notes.prefix(shown))
        if groups.notes != listed { groups.notes = listed }
        setMore(.notes, notes.count > shown)
        setProviderState(.notes, .ready)
        reconcileSelection()
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        await searchWhatsApp(query)
        #endif
    }

    static func searchPlanOccurrences(_ query: String, limit: Int, now: Date = Date()) async -> [Occurrence] {
        let snapshot = await OccurrenceStore.shared.planSearchSnapshot()
        guard !Task.isCancelled else { return [] }
        let worker = Task.detached(priority: .userInitiated) {
            snapshot.select(query, limit: limit, now: now)
        }
        return await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
    }

    static func matchingPlanOccurrences(_ query: String, limit: Int, now: Date = Date()) -> [Occurrence] {
        OccurrenceStore.shared.currentPlanSearchSnapshot().select(query, limit: limit, now: now)
    }

    nonisolated static func selectPlanOccurrences(_ query: String, in occurrences: [Occurrence], limit: Int, now: Date) -> [Occurrence] {
        let wanted = ShellSearchRules.words(query)
        guard !wanted.isEmpty, limit > 0 else { return [] }
        let today = Calendar.current.startOfDay(for: now)
        var titles: [Occurrence] = [], details: [Occurrence] = []
        for item in occurrences {
            if Task.isCancelled { return [] }
            let remaining = wanted.filter { !ShellSearchRules.containsPrefix($0, in: item.title) }
            if remaining.isEmpty {
                titles.append(item)
            } else if let meeting = item.meeting, !meeting.isAvailabilityOnly {
                if remaining.allSatisfy({ word in
                    ShellSearchRules.containsPrefix(word, in: meeting.address ?? "") ||
                        ShellSearchRules.containsPrefix(word, in: meeting.searchDetails ?? "")
                }) {
                    details.append(item)
                }
            }
        }
        func ordered(_ matches: [Occurrence]) -> [Occurrence] {
            matches.sorted { lhs, rhs in
                if (lhs.start >= today) != (rhs.start >= today) { return lhs.start >= today }
                return lhs.start >= today ? lhs.start < rhs.start : lhs.start > rhs.start
            }
        }
        let first = Array(ordered(titles).prefix(limit))
        return first.count == limit ? first : first + ordered(details).prefix(limit - first.count)
    }

    private static func plan(_ matches: [Occurrence]) -> [PlanFound] {
        matches.map { occurrence in
            let route = occurrence.meeting?.eventID.flatMap(GoogleCalendarIDs.rawEventRoute(from:))
            let hit = ShellSearchHit(
                id: "plan:" + occurrence.id,
                title: occurrence.title,
                detail: when(start: occurrence.start, end: occurrence.resolvedEnd,
                             timed: occurrence.hasScheduledTime && occurrence.behavior != .allDay),
                target: .plan(start: occurrence.start, calendarID: route?.calendarID, eventID: route?.eventID))
            return PlanFound(start: occurrence.start,
                             key: route.map { ShellSearchRules.planKey(calendarID: $0.calendarID, eventID: $0.eventID) } ?? hit.id, hit: hit,
                             sameEvent: ShellSearchRules.sameEvent(start: occurrence.start, end: occurrence.resolvedEnd, title: occurrence.title),
                             source: route.map { GoogleBusyBlocks.sourceKey(calendarID: $0.calendarID, eventID: $0.eventID) })
        }
    }

    static let widerPages = 8

    static func widerPlanRequest(_ query: String, now: Date, excluded: Set<String>) -> CalendarSearchQuery {
        let filter = LiveFilterParser.parse(query, scope: "plan")
        let calendar = Calendar.current
        let interval = filter.interval(calendar: .app)
        return CalendarSearchQuery(
            text: filter.text,
            start: interval?.start ?? calendar.startOfDay(for: calendar.date(byAdding: .year, value: -1, to: now) ?? now),
            end: interval?.end ?? calendar.startOfDay(for: calendar.date(byAdding: .year, value: 1, to: now) ?? now),
            excludedCalendarIDs: excluded, filter: filter)
    }

    static func found(_ event: GoogleCalendarEvent) -> ShellSearchRules.PlanFound<ShellSearchHit> {
        let route = GoogleCalendarIDs.rawEventRoute(from: event.id)
        let key = route.map { ShellSearchRules.planKey(calendarID: $0.calendarID, eventID: $0.eventID) } ?? "google:" + event.id
        return PlanFound(start: event.start, key: key, hit: ShellSearchHit(
            id: "plan:" + key, title: event.title.isEmpty ? "(No title)" : event.title,
            detail: when(start: event.start, end: event.end, timed: !event.isAllDay),
            target: .plan(start: event.start, calendarID: route?.calendarID, eventID: route?.eventID)),
            sameEvent: ShellSearchRules.sameEvent(start: event.start, end: event.end, title: event.title),
            source: route.map { GoogleBusyBlocks.sourceKey(calendarID: $0.calendarID, eventID: $0.eventID) },
            copyOf: event.copyOf)
    }

    private static func when(start: Date, end: Date, timed: Bool) -> String {
        let calendar = Calendar.current
        let dayWords = calendar.isDateInToday(start) ? "today"
            : calendar.isDateInTomorrow(start) ? "tomorrow"
            : calendar.isDateInYesterday(start) ? "yesterday"
            : calendar.isDate(start, equalTo: Date(), toGranularity: .year)
                ? start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
                : start.formatted(.dateTime.month(.abbreviated).day().year())
        guard timed else { return dayWords }
        return TimeRangeText.compact(start, end) + " " + dayWords
    }

    private static func notes(_ query: String, limit: Int) async -> [ShellSearchHit] {
        #if BANANA_MODULE_NOTES
        guard ModuleStore.shared.includes(.notes) else { return [] }
        return await VoiceNoteStore.shared.searchResults(query, limit: limit)
            .map { note in
                ShellSearchHit(id: "note:\(note.id)", title: note.displayTitle,
                               detail: String((note.transcript ?? "").prefix(120)),
                               target: .note(note.id))
            }
        #else
        _ = (query, limit)
        return []
        #endif
    }

    private func searchMail(_ query: String) {
        #if BANANA_UNRELEASED
        guard searchesEmail else {
            stopMail()
            setProviderState(.mail, .ready)
            return
        }
        MailApplication.shared.start()
        guard let session = MailApplication.shared.session else {
            stopMail()
            setProviderState(.mail, .ready)
            return
        }
        let filter = LiveFilterParser.parse(query, scope: "mail")
        guard let scope = searchSource.localMailSearch(filter.searchExpression) else {
            stopMail()
            setProviderState(.mail, .ready)
            return
        }
        setProviderState(.mail, .loading)
        let shown = ShellSearchGroups<ShellSearchHit>.shownPerGroup
        let searched = filter.text
        let observation = session.source.observeList(scope, limit: shown + 1) {
            [weak self] snapshot in
            guard let self, self.answered == query else { return }
            self.show(mail: snapshot, searched: searched)
        }
        stopMail()
        mailObservation = observation
        #else
        setProviderState(.mail, .ready)
        #endif
    }

    #if BANANA_UNRELEASED
    func show(mail snapshot: MailListSnapshot, searched: String) {
        let shown = ShellSearchGroups<ShellSearchHit>.shownPerGroup
        setMore(.mail, snapshot.rows.count > shown || snapshot.hasMore)
        let hits = snapshot.rows.prefix(shown).map { row in
            ShellSearchHit(id: "mail:\(row.id)", title: row.subject.isEmpty ? "(No subject)" : row.subject,
                           detail: ShellSearchRules.mailDetail(subject: row.subject, snippet: row.snippet,
                                                               people: Self.people(row), date: Self.mailDate(row.date),
                                                               searched: searched),
                           target: .mail(row.id))
        }
        if groups.mail != hits { groups.mail = hits }
        setProviderState(.mail, .ready)
        reconcileSelection()
    }
    #endif

    private func setMore(_ group: ShellSearchGroups<ShellSearchHit>.Group, _ more: Bool) {
        if let next = groups.settingMore(group, more) { groups = next }
    }

    private func stopMail() {
        #if !BANANA_PUBLIC
        mailObservation?.cancel()
        mailObservation = nil
        #endif
    }

    #if !BANANA_PUBLIC
    private static func people(_ row: MailRow) -> String {
        row.people.prefix(2).map { $0.name ?? $0.address }.joined(separator: ", ")
    }

    private static func mailDate(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened)
            : Calendar.current.isDateInYesterday(date) ? "Yesterday"
            : date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }
    #endif

    func open(_ hit: ShellSearchHit) {
        let words = text
        rememberSearch()
        clear()
        let shell = ShellNavigation.shared
        switch hit.target {
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        case let .whatsApp(owner, chat, message):
            guard FeatureAccessStore.shared.whatsAppAvailable else { return }
            #if os(iOS)
            guard owner == MobileWhatsApp.shared.ownerAccount else { return }
            MobileWhatsApp.shared.destination = .chat(chat, message)
            #else
            let account = MacWhatsAppAccount.shared
            guard account.accountID == owner else { return }
            if MessagesInboxController.shared.accountScope == .email { MessagesInboxController.shared.accountScope = .all }
            account.selected = chat
            account.searchDestination = .init(account: owner, chat: chat.id, message: message)
            #endif
            Self.show(.mail)
            #if !BANANA_PUBLIC
            MailApplication.shared.start()
            MailApplication.shared.session?.send(.openExternal(.whatsApp(account: owner, chat: chat.id)))
            #endif
        #endif
        case .plan(let start, let calendarID, let eventID):
            Self.show(.plan)
            PlanOpenRequests.shared.pending = .init(calendarID: calendarID, eventID: eventID, start: start)
        case .note(let id):
            shell.state.notes = [id]
            Self.show(.notes)
        #if !BANANA_PUBLIC
        case .mail(let id):
            mailSentences = [LiveFilterParser.parse(words, scope: "mail").searchExpression: words]
            Self.show(.mail)
            ShellMailOpener.open(id, searchedFor: words)
        #endif
        }
    }

    #if !BANANA_PUBLIC
    func showMail(filter: MailFilter? = nil) {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        clear()
        Self.show(.mail)
        MailApplication.shared.start()
        let expression = LiveFilterParser.parse(words, scope: "mail").searchExpression
        mailSentences = [expression: words]
        let scope = MailScope(place: .search(expression), filters: filter.map { [$0] } ?? [])
        MailApplication.shared.session?.search(scope, emailOnly: ShellMailOpener.searchesEmailOnly)
    }
    #endif

    func showAll(_ group: ShellSearchGroups<ShellSearchHit>.Group) {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch group {
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        case .whatsApp:
            guard FeatureAccessStore.shared.whatsAppAvailable else { return }
            Task { await searchWhatsApp(words, more: true) }
        #endif
        case .plan:
            calendarSearchRequest = CalendarSearchRequest(query: words)
        case .mail:
            #if !BANANA_PUBLIC
            showMail()
            #else
            clear()
            #endif
        case .notes:
            clear()
            #if BANANA_MODULE_NOTES
            NotesView.search(words)
            #endif
            Self.show(.notes)
        }
    }

    static func show(_ section: AppSection) {
        #if os(macOS)
        MacNavigator.shared.section = section
        #else
        ShellNavigation.shared.state.tab = section
        #endif
    }

    func ask(submit: Bool) {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, ShellAssistant.isAvailable else { return }
        clear()
        ShellAssistant.ask(words, submit: submit)
    }
}

enum ShellAssistant {
    static var isAvailable: Bool {
        #if BANANA_AI
        true
        #else
        false
        #endif
    }

    @MainActor static func open() {
        #if BANANA_AI
        #if os(iOS)
        if !PageChrome.shared.showAssistant { PageChrome.shared.showAssistant = true }
        #endif
        NotificationCenter.default.post(name: .shellOpenAssistant, object: nil)
        #endif
    }

    @MainActor static func ask(_ words: String, submit: Bool) {
        #if BANANA_AI
        PageChrome.shared.assistantSearch = words.isEmpty ? nil : words
        PageChrome.shared.agentPrefill = words.isEmpty ? nil : (words, submit)
        open()
        #endif
    }
}

extension Notification.Name {
    static let shellOpenAssistant = Notification.Name("banana.shell.open-assistant")
}

#if !BANANA_PUBLIC
@MainActor
enum ShellMailOpener {
    private static var waiting: AnyCancellable?

    static func open(_ id: MailConversationID, searchedFor words: String) {
        open(id, scope: MailScope(place: .search(LiveFilterParser.parse(words, scope: "mail").searchExpression), localSearchOnly: true))
    }

    static var searchesEmailOnly: Bool {
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        FeatureAccessStore.shared.whatsAppAvailable
        #else
        false
        #endif
    }

    static func open(_ id: MailConversationID, scope: MailScope) {
        MailApplication.shared.start()
        guard let session = MailApplication.shared.session else { return }
        session.search(scope, emailOnly: searchesEmailOnly)
        if session.feed.shown.rows.contains(where: { $0.id == id }) { session.open(id); return }
        waiting = session.feed.$shown
            .first { $0.rows.contains { $0.id == id } }
            .timeout(.seconds(5), scheduler: DispatchQueue.main)
            .receive(on: DispatchQueue.main)
            .sink { _ in waiting = nil } receiveValue: { _ in
                session.open(id)
                waiting = nil
            }
    }
}
#endif

struct ShellSearchResults: View {
    @ObservedObject var search: ShellSearch
    let section: AppSection
    @ObservedObject private var modules = ModuleStore.shared
    @State private var showsAddKinds = false
    var fitsContent = false
    @State private var contentHeight: CGFloat?

    var body: some View {
        let _ = RenderStats.note("ShellSearchResults")
        let mode = search.mode
        let draft = mode == .results ? ShellSearchRules.creation(search.text) : nil
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                List {
                    switch mode {
                    case .idle, .page, .filtered:
                        EmptyView()
                    case .add:
                        addRows
                    case .results:
                        resultRows(draft: draft)
                    }
                }
                .listStyle(.plain)
                .scrollDismissesKeyboard(.immediately)
                .accessibilityIdentifier(search.mode == .add ? "page.add.list" : "shell.results")
                .onScrollGeometryChange(for: CGFloat?.self) { geometry in
                    fitsContent ? min(520, max(84, ceil(geometry.contentSize.height))) : nil
                } action: { _, height in
                    guard let height else {
                        if contentHeight != nil { contentHeight = nil }
                        return
                    }
                    if let current = contentHeight, abs(current - height) < 2 { return }
                    contentHeight = height
                }
                .frame(maxHeight: fitsContent ? contentHeight ?? 520 : nil)
                .onChange(of: search.selection.selectedID) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
        }
        .onChange(of: search.mode) { _, mode in
            if mode != .add { showsAddKinds = false }
        }
        .sheet(item: $search.calendarSearchRequest) { request in
            CalendarSearchSheet(text: request.query)
        }
    }

    @ViewBuilder private var addRows: some View {
        if showsAddKinds {
            ForEach(AddKind.groups(for: section, with: modules.effectiveChoice), id: \.section) { group in
                Section(group.section == .nutrition ? "Food" : group.section.title) {
                    ForEach(group.kinds) { kind in
                        Button { pick(kind) } label: {
                            Label(kind.title, systemImage: kind.symbol)
                        }
                        .tint(.primary)
                        .accessibilityIdentifier(kind.identifier)
                    }
                }
            }
        } else {
            if !search.recent.isEmpty {
                Section("Recent searches") {
                    ForEach(search.recent, id: \.self) { words in
                        Button { search.restore(words) } label: {
                            Label(words, systemImage: "clock").lineLimit(1)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("shell.recent")
                    }
                }
            }
            Button { showsAddKinds = true } label: {
                HStack {
                    Label("Add", systemImage: "plus")
                    Spacer()
                    RowChevron()
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("shell.add")
        }
    }

    @ViewBuilder private func resultRows(draft: ShellSearchRules.Creation?) -> some View {
        if let draft {
            if case .event(let phrase) = draft {
                actionRow(draft.title, symbol: "calendar.badge.plus") { pick(.event, phrase: phrase) }
            } else if ShellAssistant.isAvailable {
                actionRow(draft.title) { search.ask(submit: true) }
            }
        }
        let query = ShellSearchRules.query(search.text)
        let currentAnswer = search.answered != nil && search.answered == query
        if query == nil && draft == nil {
            Text("Keep typing…").foregroundStyle(.secondary)
        }
        let groups = currentAnswer ? search.groups : ShellSearchGroups<ShellSearchHit>()
        let providers: Set<ShellSearchGroups<ShellSearchHit>.Group> = currentAnswer
            ? (search.searchesEmail ? [.plan, .mail] : [.plan]) : []
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        let whatsAppError = currentAnswer ? search.status.failureMessage(for: .whatsApp) : nil
        let offered = whatsAppError != nil ? providers.union([.whatsApp]) : providers
        #else
        let offered = providers
        #endif
        if query != nil, search.status.showsLoading(hasResults: !groups.isEmpty) {
            HStack(spacing: DS.Space.s) {
                ProgressView().controlSize(.small)
                Text("Searching…")
                    .foregroundStyle(DS.Palette.quietText)
            }
            .listRowSeparator(.hidden)
            .accessibilityIdentifier("shell.results.loading")
        }
        if currentAnswer, search.status.showsEmpty(hasResults: !groups.isEmpty) {
            Text("No matches on this device")
                .foregroundStyle(DS.Palette.quietText)
                .listRowSeparator(.hidden)
                .accessibilityIdentifier("shell.results.none")
        }
        ForEach(groups.ordered(from: section, including: offered), id: \.self) { group in
            Section {
                #if !BANANA_PUBLIC
                if group == .mail && search.focused {
                    MailSearchFilters(editing: true) { filter in
                        search.showMail(filter: filter)
                    }
                    .listRowSeparator(.hidden)
                }
                #endif
                ForEach(groups.items(group)) { hit in
                    let selected = search.selection.selectedID == hit.id
                    Button { search.open(hit) } label: { row(hit, group: group, selected: selected) }
                        .buttonStyle(.plain)
                        .id(hit.id)
                        .accessibilityIdentifier("shell.hit.\(group.rawValue)")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                }
                #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
                if group == .whatsApp, let whatsAppError {
                    whatsAppErrorRow(whatsAppError)
                } else if groups.more.contains(group) || providers.contains(group) {
                    moreButton(group)
                }
                #else
                if groups.more.contains(group) || providers.contains(group) {
                    moreButton(group)
                }
                #endif
            } header: {
                Text(title(group))
            }
        }
    }

    private func moreButton(_ group: ShellSearchGroups<ShellSearchHit>.Group) -> some View {
        Button { search.showAll(group) } label: {
            HStack {
                Text(moreLabel(group)).foregroundStyle(DS.Palette.accent)
                Spacer(minLength: 0)
                RowChevron()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("shell.more.\(group.rawValue)")
    }

    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    private func whatsAppErrorRow(_ message: String) -> some View {
        HStack(spacing: DS.Space.m) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(DS.Palette.warning)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Button("Retry") { search.retryWhatsApp() }
                .buttonStyle(.borderless)
                .foregroundStyle(DS.Palette.accent)
                .accessibilityIdentifier("shell.retry.whatsApp")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shell.error.whatsApp")
    }
    #endif

    private func actionRow(_ title: String, symbol: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: DS.Space.m) {
                if let symbol { Image(systemName: symbol).foregroundStyle(DS.Palette.accent) }
                else { BananaAIIcon(placement: .leading) }
                Text(title).foregroundStyle(DS.Palette.accent)
                Spacer(minLength: 0)
                if symbol == nil {
                    ShellDesktopLinkIndicator(font: .subheadline, triggersProbe: true, accessibilityHidden: true)
                }
                RowChevron()
            }
            .font(.body.weight(.semibold))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(symbol == nil ? "shell.draft.assistant" : "shell.draft.event")
    }

    private func row(_ hit: ShellSearchHit, group: ShellSearchGroups<ShellSearchHit>.Group, selected: Bool) -> some View {
        HStack(spacing: DS.Space.m) {
            IconTile(systemImage: symbol(group), tint: tint(group), style: .soft)
            VStack(alignment: .leading, spacing: DS.Space.hair) {
                Text(hit.title).font(.body.weight(.semibold)).lineLimit(1)
                if !hit.detail.isEmpty {
                    Text(hit.detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(group == .plan ? 2 : 1)
                }
            }
            Spacer(minLength: 0)
            RowChevron()
        }
        .padding(.horizontal, DS.Space.xs)
        .padding(.vertical, DS.Space.hair)
        .background(selected ? DS.Palette.selection : .clear,
                    in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
        .contentShape(Rectangle())
    }

    private func moreLabel(_ group: ShellSearchGroups<ShellSearchHit>.Group) -> String {
        switch group {
        case .plan: "Search Google Calendar"
        case .mail: "Search all Mail"
        case .notes: "Show all in Notes"
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        case .whatsApp: "More WhatsApp messages"
        #endif
        }
    }

    private func title(_ group: ShellSearchGroups<ShellSearchHit>.Group) -> String {
        switch group {
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        case .whatsApp: "WhatsApp"
        #endif
        case .plan: "Plan"
        case .mail: "Mail"
        case .notes: "Notes"
        }
    }

    private func symbol(_ group: ShellSearchGroups<ShellSearchHit>.Group) -> String {
        switch group {
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        case .whatsApp: "bubble.left.and.bubble.right"
        #endif
        case .plan: "calendar"
        case .mail: "envelope"
        case .notes: "doc.text"
        }
    }

    private func tint(_ group: ShellSearchGroups<ShellSearchHit>.Group) -> Color {
        switch group {
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        case .whatsApp: DS.Palette.success
        #endif
        case .plan: .secondary
        case .mail: DS.Palette.info
        case .notes: DS.Palette.warning
        }
    }

    private func pick(_ kind: AddKind, phrase: String? = nil) {
        search.clear()
        if let half = kind.nutritionSection { ShellNavigation.shared.state.nutritionSection = half }
        #if os(macOS)
        if kind == .supplement {
            MacNavigator.shared.openBody(.taken)
        } else {
            ShellSearch.show(kind.section)
        }
        #else
        ShellSearch.show(kind.section)
        #endif
        PageChrome.shared.pendingEventPhrase = phrase
        PageChrome.shared.pendingAdd = kind
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            if PageChrome.shared.pendingAdd == kind {
                PageChrome.shared.pendingAdd = nil
                PageChrome.shared.pendingEventPhrase = nil
            }
        }
    }
}
