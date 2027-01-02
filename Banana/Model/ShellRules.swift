import Foundation

enum ShellPage: String, CaseIterable, Identifiable, Sendable {
    case plan, mail, workouts, food, notes, library, review, settings
    var id: String { rawValue }

    var title: String {
        switch self {
        case .plan: "Plan"
        case .mail:
            #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
            FeatureAccessStore.network.allows("whatsapp") ? "Messages" : "Mail"
            #else
            "Mail"
            #endif
        case .workouts: "Workouts"
        case .food: "Food"
        case .notes: "Notes"
        case .library: "Library"
        case .review: "Review"
        case .settings: "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .plan: AppSection.plan.outlineSymbol
        case .mail:
            #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
            FeatureAccessStore.network.allows("whatsapp") ? "bubble.left.and.bubble.right" : AppSection.mail.outlineSymbol
            #else
            AppSection.mail.outlineSymbol
            #endif
        case .workouts: AppSection.workouts.outlineSymbol
        case .food: AppSection.nutrition.outlineSymbol
        case .notes: AppSection.notes.outlineSymbol
        case .library: AppSection.library.outlineSymbol
        case .review: AppSection.review.outlineSymbol
        case .settings: AppSection.settings.outlineSymbol
        }
    }

    static func rail(_ on: Modules, mac: Bool) -> [ShellPage] {
        mac ? listed(on).filter { $0 != .settings } : listed(on)
    }

    static func showing(_ section: AppSection) -> ShellPage? {
        switch section {
        case .plan: .plan
        case .mail: .mail
        case .workouts: .workouts
        case .nutrition: .food
        case .notes: .notes
        case .library: .library
        case .review, .sleep, .trends: .review
        case .settings: .settings
        default: nil
        }
    }

    struct Modules: Equatable, Sendable {
        var mail = false
        var workouts = false
        var food = false
        var notes = false
        var library = false
        var review = false
    }

    static func listed(_ on: Modules) -> [ShellPage] {
        var pages: [ShellPage] = [.plan]
        if on.mail { pages.append(.mail) }
        if on.workouts { pages.append(.workouts) }
        if on.food { pages.append(.food) }
        if on.notes { pages.append(.notes) }
        if on.library { pages.append(.library) }
        if on.review { pages.append(.review) }
        pages.append(.settings)
        return pages
    }

    static func shortcuts(_ pages: [ShellPage]) -> [ShellPage] {
        guard pages.contains(.plan) else { return [] }
        let secondary = pages.contains(.mail) ? Self.mail : pages.first { $0 != .plan && !$0.opensOver }
        return [secondary, .plan].compactMap { $0 }
    }

    static func switches(_ pages: [ShellPage]) -> Bool {
        pages.filter { !$0.opensOver }.count > 1
    }

    static func shortcutsShown(_ pages: [ShellPage]) -> [ShellPage] {
        switches(pages) ? shortcuts(pages) : []
    }

    static func sideBarSwitcherShown(bottomBar: Bool, verticalBar: Bool, pages: [ShellPage]) -> Bool {
        bottomBar && verticalBar && (switches(pages) || pages.contains(.settings))
    }

    var opensOver: Bool { self == .review || self == .settings }
}

enum ShellLayout: Equatable, Sendable {
    case bottomBar, rail

    static let railWidth: Double = 1_100

    static func of(width: Double) -> Self { width >= railWidth ? .rail : .bottomBar }

    static let railColumn: Double = 206
    static let macRailColumn: Double = 202
    static let macDetailsColumn: Double = 350
    static let inspectorColumn: Double = 340
    static let inspectorBounds = 320.0...420.0
}

enum WorkspacePanel: Equatable {
    case details, chat, availability

    static func afterSelectingEvent(current: Self?, explicitlyInspecting: Bool = false) -> Self {
        current == .chat && !explicitlyInspecting ? .chat : .details
    }

    static func afterLeavingPlan(current: Self?) -> Self? {
        current == .chat ? .chat : nil
    }
}

struct InspectorPresence: Equatable, Sendable {
    private(set) var restoredWithoutPanel = false
    private(set) var onScreen = false

    var shouldClose: Bool { restoredWithoutPanel && onScreen }

    func isPresented(panel: WorkspacePanel?) -> Bool { panel != nil || restoredWithoutPanel }

    mutating func systemSets(_ visible: Bool, panel: WorkspacePanel?) {
        restoredWithoutPanel = visible && panel == nil
    }

    mutating func measured(width: Double) {
        let shown = width > 1
        if onScreen != shown { onScreen = shown }
    }

    mutating func closeRestored() { restoredWithoutPanel = false }
}

enum ShellCalendarRules {
    static func includes(_ calendarID: String?, alsoOn: [String], in calendarIDs: Set<String>) -> Bool {
        guard let calendarID else { return true }
        return calendarIDs.contains(calendarID) || alsoOn.contains(where: calendarIDs.contains)
    }
}

enum PlanAttentionLine {
    static func shown(_ count: Int, limit: Int?) -> (chips: Int, more: Int) {
        guard let limit, count > limit else { return (count, 0) }
        let chips = max(0, limit - 1)
        return (chips, count - chips)
    }
}

struct PlanAttentionRoutineHandoff<Item> {
    private(set) var pending: Item?

    mutating func deferOpen(_ item: Item) {
        pending = item
    }

    mutating func take() -> Item? {
        let item = pending
        pending = nil
        return item
    }
}

struct PlanDayAgenda: Equatable, Sendable {
    var requested = false
    var hasRoom = false

    var visible: Bool { requested && hasRoom }

    static func fits(width: Double, day: Bool, occupied: Bool, accessibilityText: Bool) -> Bool {
        day && !occupied && !accessibilityText && width >= 800
    }
}

enum PlanPanelLayout: Equatable, Sendable {
    static let pinKey = "planSidebarPinned"

    case inline
    case tucked
    case sheet

    static func choose(width: Double, days: Int, rail: Double, inspector: Double, gutter: Double,
                       pinned: Bool, accessibilityText: Bool) -> Self {
        guard !accessibilityText else { return .sheet }
        let count = min(7, max(1, days))
        let minimum = max(425, Double(count) * PlanPaging.minimumDayWidth)
        let readable = count == 1 ? minimum : max(minimum, Double(count) * 144 + gutter)
        let beside = width - inspector
        guard beside >= minimum else { return .sheet }
        if rail == 0 || beside - rail >= readable { return .inline }
        if pinned || count == 1 { return .sheet }
        return .tucked
    }
}

enum ShellRailVisibility {
    static let key = "shellRailShown"

    static func macShown(preference: Bool?, pages: [ShellPage], hasCalendars: Bool) -> Bool {
        preference ?? (pages.count > 1 || hasCalendars)
    }

    struct MacToggleOutcome: Equatable, Sendable {
        let preference: Bool
        let closeDetails: Bool
    }

    static func macToggle(to shown: Bool, showsDetails: Bool, fitWithRail: PlanPanelLayout) -> MacToggleOutcome {
        if !shown {
            return MacToggleOutcome(preference: false, closeDetails: false)
        }
        return MacToggleOutcome(preference: true, closeDetails: showsDetails && fitWithRail == .tucked)
    }
}

enum MacSessionRestore {
    static let sectionKey = "macLastSection"
    static let bodyPageKey = "macLastBodyPage"
    static let planAnchorDayKey = "macPlanAnchorDay"

    static func restorableSection(from rawValue: String?) -> AppSection? {
        guard let rawValue,
              let section = AppSection(rawValue: rawValue) ?? AppSection(legacyRawValue: rawValue)
        else { return nil }
        switch section {
        case .plan, .mail, .workouts, .nutrition, .notes, .library, .review:
            return section
        case .sleep, .trends:
            return .review
        case .assistant, .routines, .settings:
            return nil
        }
    }

    static func encodedAnchorDay(offset: Int, visibleStart: Date, calendar: Calendar = .app) -> String {
        guard offset != 0 else { return "" }
        let comps = calendar.dateComponents([.year, .month, .day], from: visibleStart)
        guard let year = comps.year, let month = comps.month, let day = comps.day else { return "" }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    static func decodedAnchorDay(_ stored: String, today: Date = Date(), calendar: Calendar = .app) -> Date? {
        let parts = stored.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              let date = calendar.date(from: DateComponents(year: year, month: month, day: day))
        else { return nil }
        let distance = abs(calendar.dateComponents([.day], from: calendar.startOfDay(for: today), to: date).day ?? 0)
        return distance <= 365 ? date : nil
    }
}

struct MacWindowSnapshot: Codable, Equatable, Sendable {
    let frame: CGRect
    let normalFrame: CGRect?
    let displayUUID: String?
    let displayName: String?
    let screenVisibleFrame: CGRect
    let isZoomed: Bool
    let isFullScreen: Bool
}

struct MacDisplayDescriptor: Equatable, Sendable {
    let uuid: String?
    let name: String
    let frame: CGRect
    let visibleFrame: CGRect
}

struct MacWindowRestorePlan: Equatable, Sendable {
    let frame: CGRect
    let normalFrame: CGRect?
    let shouldEnterFullScreen: Bool
    let shouldZoom: Bool
}

enum MacWindowGeometry {
    static let snapshotKey = "macMainWindowSnapshotV1"
    static let minimumSize = CGSize(width: 680, height: 520)

    private static let nonPersistentFlags: Set<String> = [
        "--ui-audit",
        "--snapshot-app-store",
        "--snapshot-routine-editor",
        "--snapshot-workout-review",
        "--mac-window-size",
        "--calendar-rig",
        "--mail-key-driver",
        "--assistant-test",
        "--assistant-real-test",
        "-ApplePersistenceIgnoreState",
    ]

    static func capturesWindowState(arguments: [String]) -> Bool {
        !arguments.contains(where: { nonPersistentFlags.contains($0) })
    }

    static func isEffectivelyZoomed(
        frame: CGRect,
        visibleFrame: CGRect,
        reportedZoomed: Bool,
        tolerance: CGFloat = 4
    ) -> Bool {
        if reportedZoomed { return true }
        guard visibleFrame.width > 0, visibleFrame.height > 0 else { return false }
        return frameMatches(frame, visibleFrame, tolerance: tolerance)
    }

    static func frameMatches(_ lhs: CGRect, _ rhs: CGRect, tolerance: CGFloat = 4) -> Bool {
        abs(lhs.minX - rhs.minX) <= tolerance
            && abs(lhs.minY - rhs.minY) <= tolerance
            && abs(lhs.width - rhs.width) <= tolerance
            && abs(lhs.height - rhs.height) <= tolerance
    }

    static func targetDisplay(
        for snapshot: MacWindowSnapshot,
        displays: [MacDisplayDescriptor],
        fallbackIndex: Int = 0
    ) -> MacDisplayDescriptor? {
        guard !displays.isEmpty else { return nil }
        if let uuid = snapshot.displayUUID, !uuid.isEmpty,
           let exact = displays.first(where: { $0.uuid == uuid }) {
            return exact
        }
        if let name = snapshot.displayName, !name.isEmpty,
           let named = displays.first(where: { $0.name == name }) {
            return named
        }
        let center = CGPoint(x: snapshot.frame.midX, y: snapshot.frame.midY)
        if let containing = displays.first(where: { $0.frame.contains(center) }) {
            return containing
        }
        if let overlapping = displays.max(by: { lhs, rhs in
            intersectionArea(snapshot.frame, lhs.frame) < intersectionArea(snapshot.frame, rhs.frame)
        }), intersectionArea(snapshot.frame, overlapping.frame) > 0 {
            return overlapping
        }
        if displays.indices.contains(fallbackIndex) {
            return displays[fallbackIndex]
        }
        return displays.first
    }

    static func clamp(
        _ rect: CGRect,
        into visibleFrame: CGRect,
        minimumSize: CGSize = minimumSize
    ) -> CGRect {
        guard visibleFrame.width > 0, visibleFrame.height > 0 else { return rect }
        let minWidth = min(minimumSize.width, visibleFrame.width)
        let minHeight = min(minimumSize.height, visibleFrame.height)
        let width = min(max(rect.width, minWidth), visibleFrame.width)
        let height = min(max(rect.height, minHeight), visibleFrame.height)
        let maxX = visibleFrame.maxX - width
        let maxY = visibleFrame.maxY - height
        let x = min(max(rect.minX, visibleFrame.minX), maxX)
        let y = min(max(rect.minY, visibleFrame.minY), maxY)
        return CGRect(x: x.rounded(), y: y.rounded(), width: width.rounded(), height: height.rounded())
    }

    static func resolvedPlan(
        for snapshot: MacWindowSnapshot,
        displays: [MacDisplayDescriptor],
        fallbackDisplayIndex: Int = 0
    ) -> MacWindowRestorePlan? {
        guard let target = targetDisplay(for: snapshot, displays: displays, fallbackIndex: fallbackDisplayIndex) else {
            return nil
        }
        let resolvedNormal = map(snapshot.normalFrame ?? snapshot.frame,
                                 from: snapshot.screenVisibleFrame,
                                 to: target.visibleFrame)
        if snapshot.isFullScreen {
            return MacWindowRestorePlan(
                frame: resolvedNormal,
                normalFrame: resolvedNormal,
                shouldEnterFullScreen: true,
                shouldZoom: false
            )
        }
        if snapshot.isZoomed {
            return MacWindowRestorePlan(
                frame: target.visibleFrame,
                normalFrame: snapshot.normalFrame.map { map($0, from: snapshot.screenVisibleFrame, to: target.visibleFrame) },
                shouldEnterFullScreen: false,
                shouldZoom: true
            )
        }
        let resolvedFrame = map(snapshot.frame, from: snapshot.screenVisibleFrame, to: target.visibleFrame)
        return MacWindowRestorePlan(
            frame: resolvedFrame,
            normalFrame: nil,
            shouldEnterFullScreen: false,
            shouldZoom: false
        )
    }

    private static func map(_ rect: CGRect, from sourceVisible: CGRect, to targetVisible: CGRect) -> CGRect {
        guard sourceVisible.width > 0, sourceVisible.height > 0 else {
            return clamp(rect, into: targetVisible)
        }
        if frameMatches(sourceVisible, targetVisible, tolerance: 2) {
            return clamp(rect, into: targetVisible)
        }
        let width = min(rect.width, targetVisible.width)
        let height = min(rect.height, targetVisible.height)
        let sourceSlackX = max(0, sourceVisible.width - rect.width)
        let sourceSlackY = max(0, sourceVisible.height - rect.height)
        let targetSlackX = max(0, targetVisible.width - width)
        let targetSlackY = max(0, targetVisible.height - height)
        let ratioX = sourceSlackX > 1 ? min(max((rect.minX - sourceVisible.minX) / sourceSlackX, 0), 1) : 0.5
        let ratioY = sourceSlackY > 1 ? min(max((rect.minY - sourceVisible.minY) / sourceSlackY, 0), 1) : 0.5
        let mapped = CGRect(
            x: targetVisible.minX + ratioX * targetSlackX,
            y: targetVisible.minY + ratioY * targetSlackY,
            width: width,
            height: height
        )
        return clamp(mapped, into: targetVisible)
    }

    private static func intersectionArea(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        let overlap = lhs.intersection(rhs)
        guard !overlap.isNull, !overlap.isEmpty else { return 0 }
        return overlap.width * overlap.height
    }
}

enum ShellFieldMode: Equatable, Sendable {
    case idle
    case add
    case results
    case page
    case filtered

    static func of(text: String, focused: Bool, presented: Bool = false, searchesPage: Bool = false) -> Self {
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard searchesPage, ShellSearchRules.creation(text) == nil else { return .results }
            return focused ? .page : .filtered
        }
        return focused || presented ? .add : .idle
    }

    var hidesSideButtons: Bool { self == .add || self == .results || self == .page }
    var showsResults: Bool { self == .add || self == .results }
    var asks: Bool { self == .results || self == .page || self == .filtered }
}

struct ShellPageSearch: Equatable, Sendable {
    let scope: String
    let prompt: String

    static let mail = Self(scope: "mail", prompt: "Search mail")

    static func of(_ section: AppSection) -> Self? {
        switch section {
        case .notes: Self(scope: "notes", prompt: "Search notes")
        case .workouts: Self(scope: "workouts", prompt: "Search workouts")
        default: nil
        }
    }

    static func shown(section page: Self?, mailSearchShowing: Bool) -> Self? {
        mailSearchShowing ? .mail : page
    }

    static func leavesMailSearch(page: Self?, text: String) -> Bool {
        page == .mail && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func searchesMailAgain(page: Self?, text: String, showing words: String?) -> String? {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard page == .mail, !typed.isEmpty, typed != words?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return typed
    }
}

struct ShellPageWords: Equatable, Sendable {
    private var saved: [String: String] = [:]

    subscript(scope: String) -> String { saved[scope] ?? "" }

    mutating func set(_ words: String, for scope: String) {
        saved[scope] = words.isEmpty ? nil : words
    }

    func text(on page: ShellPageSearch?) -> String {
        page.map { self[$0.scope] } ?? ""
    }
}

struct ShellSearchGroups<Item: Identifiable> {
    enum Group: String, CaseIterable, Sendable {
        case plan, mail, notes
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        case whatsApp
        #endif
    }

    var plan: [Item] = []
    var mail: [Item] = []
    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    var whatsApp: [Item] = []
    #endif
    var notes: [Item] = []

    static var shownPerGroup: Int { 5 }

    func items(_ group: Group) -> [Item] {
        switch group {
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        case .whatsApp: whatsApp
        #endif
        case .plan: plan
        case .mail: mail
        case .notes: notes
        }
    }

    var nonEmpty: [Group] { Group.allCases.filter { !items($0).isEmpty } }
    var isEmpty: Bool { nonEmpty.isEmpty }

    var more: Set<Group> = []

    func settingMore(_ group: Group, _ shown: Bool) -> Self? {
        guard more.contains(group) != shown else { return nil }
        var next = self
        if shown { next.more.insert(group) } else { next.more.remove(group) }
        return next
    }

    func ordered(from section: AppSection, including offered: Set<Group> = []) -> [Group] {
        let groups = Group.allCases.filter { offered.contains($0) || more.contains($0) || !items($0).isEmpty }
        guard let first = Group.of(section), groups.contains(first) else { return groups }
        return [first] + groups.filter { $0 != first }
    }
}

extension ShellSearchGroups.Group {
    static func of(_ section: AppSection) -> Self? {
        switch section {
        case .plan: .plan
        case .mail: .mail
        case .notes: .notes
        default: nil
        }
    }
}

struct ShellSearchAttempt: Equatable, Sendable {
    private let id = UUID()
    let query: String

    func isCurrent(_ active: Self?, answered: String?, text: String) -> Bool {
        active == self && answered == query && ShellSearchRules.query(text) == query
    }
}

enum ShellSearchProvider: String, CaseIterable, Hashable, Sendable {
    case plan, mail, notes, whatsApp
}

enum ShellSearchProviderState: Equatable, Sendable {
    case idle
    case loading
    case ready
    case failed(String)

    var isLoading: Bool { self == .loading }
    var isReady: Bool { self == .ready }
    var errorMessage: String? {
        if case .failed(let message) = self { return message }
        return nil
    }
    var isFailed: Bool { errorMessage != nil }
}

struct ShellSearchStatus: Equatable, Sendable {
    private var states: [ShellSearchProvider: ShellSearchProviderState] = [:]

    subscript(_ provider: ShellSearchProvider) -> ShellSearchProviderState {
        get { states[provider] ?? .idle }
        set {
            if newValue == .idle {
                states.removeValue(forKey: provider)
            } else {
                states[provider] = newValue
            }
        }
    }

    static func starting(active providers: Set<ShellSearchProvider>) -> Self {
        var status = Self()
        for provider in providers {
            status[provider] = .loading
        }
        return status
    }

    mutating func set(_ provider: ShellSearchProvider, to state: ShellSearchProviderState) {
        self[provider] = state
    }

    mutating func reset() {
        states.removeAll()
    }

    var isLoading: Bool {
        states.values.contains(.loading)
    }

    var hasFailure: Bool {
        states.values.contains(where: \.isFailed)
    }

    var isSettled: Bool {
        !states.isEmpty && !isLoading
    }

    func showsLoading(hasResults: Bool) -> Bool {
        isLoading && !hasResults
    }

    func showsEmpty(hasResults: Bool) -> Bool {
        isSettled && !hasResults && !hasFailure
    }

    func failureMessage(for provider: ShellSearchProvider) -> String? {
        self[provider].errorMessage
    }
}

enum ShellSearchMoveDirection: Equatable, Sendable {
    case up, down
}

struct ShellSearchSelection<ID: Hashable & Sendable>: Equatable, Sendable {
    private(set) var selectedID: ID?

    init(selectedID: ID? = nil) {
        self.selectedID = selectedID
    }

    static func orderedHits<Item: Identifiable>(
        in groups: ShellSearchGroups<Item>,
        from section: AppSection
    ) -> [Item] where Item.ID == ID {
        groups.ordered(from: section).flatMap { groups.items($0) }
    }

    func selectedIndex(in ids: [ID]) -> Int? {
        guard let selectedID else { return nil }
        return ids.firstIndex(of: selectedID)
    }

    func selectedHit<Item: Identifiable>(in hits: [Item]) -> Item? where Item.ID == ID {
        guard let selectedID else { return nil }
        return hits.first { $0.id == selectedID }
    }

    mutating func move(_ direction: ShellSearchMoveDirection, in ids: [ID]) -> Bool {
        guard !ids.isEmpty else {
            selectedID = nil
            return false
        }
        switch direction {
        case .down:
            if let current = selectedIndex(in: ids) {
                selectedID = ids[min(current + 1, ids.count - 1)]
            } else {
                selectedID = ids[0]
            }
            return true
        case .up:
            guard let current = selectedIndex(in: ids) else { return false }
            selectedID = current == 0 ? nil : ids[current - 1]
            return true
        }
    }

    mutating func reconcile(with ids: [ID]) {
        guard let selectedID else { return }
        if !ids.contains(selectedID) {
            self.selectedID = nil
        }
    }

    mutating func reset() {
        selectedID = nil
    }
}

enum ShellSearchRules {
    static func query(_ text: String) -> String? {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return words.count >= 2 ? words : nil
    }

    enum Creation {
        case event(String), reminder, note

        var title: String {
            switch self {
            case .event: "Draft event"
            case .reminder: "Draft reminder"
            case .note: "Draft note"
            }
        }
    }

    static func creation(_ text: String) -> Creation? {
        guard let command = text.range(of: #"^\s*(add|create|schedule|remind)\s+"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        let verb = text[command].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let subject = String(text[command.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        let terms = words(subject)
        guard !terms.isEmpty, !subject.hasSuffix("?") else { return nil }
        if verb == "remind" { return terms.count > 2 && terms[0] == "me" ? .reminder : nil }
        if let kind = subject.range(of: #"^(?:(?:a|an|new)\s+)*(?:calendar\s+)?(event|reminder|note)\b\s*"#, options: [.regularExpression, .caseInsensitive]) {
            let phrase = String(subject[kind.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !phrase.isEmpty else { return nil }
            switch words(String(subject[kind])).last {
            case "event": return .event(phrase)
            case "reminder": return .reminder
            case "note": return .note
            default: return nil
            }
        }
        let timingWords: Set = ["today", "tomorrow", "at", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]
        guard terms.count > 1, terms.contains(where: timingWords.contains), !terms.contains("to") else { return nil }
        return .event(subject)
    }

    static func isDirectAsk(_ text: String) -> Bool {
        guard let query = query(text) else { return false }
        if query.hasSuffix("?") { return true }
        let terms = words(query)
        let prefix = terms.prefix(2).joined(separator: " ")
        return ["can you", "could you", "please find", "show me", "find me",
                "move my", "schedule a", "remind me", "when is", "when are",
                "what is", "what are", "how many", "where is", "where are"].contains(prefix)
    }

    static func record(_ text: String, in recent: [String]) -> [String] {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, words.count <= 128 else { return recent }
        return [words] + recent.filter { $0.caseInsensitiveCompare(words) != .orderedSame }.prefix(2)
    }

    static let settle: Duration = .milliseconds(24)

    static func titleMatches(_ title: String, query: String) -> Bool {
        let wanted = words(query)
        guard !wanted.isEmpty else { return false }
        return wanted.allSatisfy { containsPrefix($0, in: title) }
    }

    static func containsPrefix(_ word: String, in text: String) -> Bool {
        let bytes = text.utf8
        guard bytes.allSatisfy({ $0 < 128 }) else {
            return words(text).contains { $0.hasPrefix(word) }
        }
        var boundary = true
        for index in bytes.indices {
            let byte = bytes[index]
            let letter = byte | 32
            let isWord = (97...122).contains(letter) || (48...57).contains(byte)
            if boundary && isWord {
                var cursor = index
                var matched = true
                for expected in word.utf8 {
                    guard cursor != bytes.endIndex else { matched = false; break }
                    let actual = bytes[cursor]
                    let folded = (65...90).contains(actual) ? actual | 32 : actual
                    if folded != expected { matched = false; break }
                    bytes.formIndex(after: &cursor)
                }
                if matched { return true }
            }
            boundary = !isWord
        }
        return false
    }

    static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    struct PlanFound<Hit: Equatable>: Equatable {
        let start: Date
        let key: String
        let hit: Hit
        var sameEvent: String? = nil
        var source: String? = nil
        var copyOf: Set<String> = []
    }

    static func planKey(calendarID: String, eventID: String) -> String { calendarID + "\u{0}" + eventID }

    static func sameEvent(start: Date, end: Date, title: String) -> String {
        let folded = title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .lowercased().filter { $0.isLetter || $0.isNumber }
        return "\(Int(start.timeIntervalSince1970))-\(Int(end.timeIntervalSince1970))-\(folded)"
    }

    static func joinPlan<Hit>(_ found: [PlanFound<Hit>], adding more: [PlanFound<Hit>], now: Date,
                              calendar: Calendar = .current) -> [PlanFound<Hit>] {
        var joined: [PlanFound<Hit>] = []
        var keys = Set<String>(), same = Set<String>()
        for item in found + more {
            guard keys.insert(item.key).inserted else { continue }
            if let identity = item.sameEvent, !same.insert(identity).inserted { continue }
            joined.append(item)
        }
        let originals = Set(joined.compactMap(\.source))
        joined.removeAll { !$0.copyOf.isEmpty && !$0.copyOf.isDisjoint(with: originals) }
        let today = calendar.startOfDay(for: now)
        joined.sort { lhs, rhs in
            if (lhs.start >= today) != (rhs.start >= today) { return lhs.start >= today }
            return lhs.start >= today ? lhs.start < rhs.start : lhs.start > rhs.start
        }
        return joined
    }

    static func mailDetail(subject: String, snippet: String, people: String, date: String, searched: String) -> String {
        let wanted = words(searched)
        let explains = { (text: String) in wanted.contains { containsPrefix($0, in: text) } }
        guard !wanted.isEmpty, !wanted.allSatisfy({ containsPrefix($0, in: subject) }), explains(snippet) else {
            return people + " · " + date
        }
        return people + " · " + snippet.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum ShellPlayerPlacement: Equatable, Sendable {
    case none, capsule, chip

    static let expandedKey = "shellPlayerExpanded"

    static func of(loaded: Bool, expanded: Bool, fieldInUse: Bool) -> Self {
        guard loaded, !fieldInUse else { return .none }
        return expanded ? .capsule : .chip
    }

    static func expanded(stored: Bool?) -> Bool {
        stored ?? false
    }
}

enum PlanTopRow {
    static func stepLabels(days: Int) -> (previous: String, next: String) {
        switch days {
        case 1: ("Previous day", "Next day")
        case 7: ("Previous week", "Next week")
        default: ("Previous \(days) days", "Next \(days) days")
        }
    }
}

enum PlanPaging {
    enum Shell: Equatable, Sendable { case classic, bottomBar, wide }

    static func shell(bottomBar: Bool, wide: Bool) -> Shell {
        wide ? .wide : bottomBar ? .bottomBar : .classic
    }

    static let minimumDayWidth: Double = 100

    static func visibleDays(in width: Double, dayMode: Bool) -> Int {
        dayMode ? 1 : width >= 7 * minimumDayWidth ? 7 : width >= 520 ? 5 : 3
    }

    static func visibleStart(first: Int?, selected: Int, days: Int, revealingSelection: Bool) -> Int {
        let count = min(7, max(1, days))
        let selection = min(6, max(0, selected))
        let start = min(7 - count, max(0, first ?? selection))
        guard revealingSelection else { return start }
        if selection < start { return selection }
        if selection >= start + count { return selection - count + 1 }
        return start
    }

    static func dates(week: Date, first: Int, days: Int, calendar: Calendar = .current,
                      locale: Locale = .current) -> String {
        let offset = visibleStart(first: first, selected: first, days: days, revealingSelection: false)
        let start = calendar.date(byAdding: .day, value: offset, to: week) ?? week
        return dates(start: start, days: days, calendar: calendar, locale: locale)
    }

    static func drawsDateLine(_ shell: Shell) -> Bool {
        shell == .classic
    }

    static func help(_ text: String, key: String) -> String {
        #if os(macOS)
        "\(text) (\(key))"
        #else
        text
        #endif
    }

    enum TodayCue: Equatable, Sendable {
        case current, back, forward
    }

    struct AnchorTitle: Equatable, Sendable {
        let primary: String
        let secondary: String?

        var accessible: String {
            guard let secondary, !secondary.isEmpty else { return primary }
            return "\(primary) \(secondary)"
        }
    }

    static func todayCue(offset: Int) -> TodayCue {
        offset == 0 ? .current : offset > 0 ? .back : .forward
    }

    static func anchorTitle(start: Date, days: Int, reference: Date = Date(),
                            calendar: Calendar = .current, locale: Locale = .current) -> AnchorTitle {
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        guard days > 1, let last = calendar.date(byAdding: .day, value: days - 1, to: start) else {
            let primary = start.formatted(style.weekday(.abbreviated).month(.abbreviated).day())
            let sameYear = calendar.component(.year, from: start) == calendar.component(.year, from: reference)
            return AnchorTitle(primary: primary, secondary: sameYear ? nil : start.formatted(style.year()))
        }
        let sameYear = calendar.component(.year, from: start) == calendar.component(.year, from: last)
        let sameMonth = sameYear && calendar.component(.month, from: start) == calendar.component(.month, from: last)
        if sameMonth {
            return AnchorTitle(primary: start.formatted(style.month(.wide)), secondary: start.formatted(style.year()))
        }
        return AnchorTitle(
            primary: "\(start.formatted(style.month(.abbreviated))) \u{2013} \(last.formatted(style.month(.abbreviated)))",
            secondary: last.formatted(style.year())
        )
    }

    static func dates(start: Date, days: Int, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        guard days > 1, let last = calendar.date(byAdding: .day, value: days - 1, to: start) else {
            return start.formatted(style.weekday(.abbreviated).month(.abbreviated).day())
        }
        let sameYear = calendar.component(.year, from: start) == calendar.component(.year, from: last)
        let sameMonth = sameYear && calendar.component(.month, from: start) == calendar.component(.month, from: last)
        if sameMonth {
            return "\(start.formatted(style.month(.abbreviated).day()))\u{2013}\(last.formatted(style.day()))"
        }
        if sameYear {
            return "\(start.formatted(style.month(.abbreviated).day()))\u{2013}\(last.formatted(style.month(.abbreviated).day()))"
        }
        let full = style.year().month(.abbreviated).day()
        return "\(start.formatted(full))\u{2013}\(last.formatted(full))"
    }
}

enum ShellBadge {
    static func count(_ page: ShellPage, _ counts: ActionItems.Counts, mail: Int = 0) -> Int {
        switch page {
        case .plan: counts.plan
        case .food: counts.nutrition
        case .mail: mail
        case .workouts, .notes, .library, .review, .settings: 0
        }
    }

    static func total(_ pages: [ShellPage], _ counts: ActionItems.Counts, mail: Int = 0) -> Int {
        pages.reduce(0) { $0 + count($1, counts, mail: mail) }
    }

    static func text(_ count: Int) -> String? {
        count <= 0 ? nil : count > 99 ? "99+" : "\(count)"
    }

    static func spoken(_ count: Int) -> String? {
        count <= 0 ? nil : count == 1 ? "1 needs attention" : "\(count) need attention"
    }
}

enum ShellToastInset {
    static func bottom(footerHeight: Double, noticeHeight: Double = 0) -> Double {
        max(0, footerHeight) + (noticeHeight > 0 ? noticeHeight + 8 : 0)
    }
}

enum SideBarEdge {
    static func clip(_ bounds: CGRect) -> CGRect {
        CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height + bounds.height)
    }
}

enum ShellComposerRoom {
    static let topRow: Double = 52

    static func height(window: Double, topInset: Double, titleRowBottom: Double? = nil, keyboard: Double,
                       bottomInset: Double, gap: Double) -> Double {
        let covered = keyboard > 0 ? keyboard : max(0, bottomInset)
        let top = max(max(0, topInset) + topRow, titleRowBottom ?? 0)
        return max(0, window - top - covered - max(0, gap))
    }
}

enum MailKeyFocus {
    static func takes(inFront: Bool, typing: Bool, hardwareKeyboard: Bool) -> Bool {
        inFront && !typing && hardwareKeyboard
    }
}

enum SideBarControls {
    enum Control: Equatable, Sendable { case back, compose, archive, reply, options, review }
    enum Screen: Equatable, Sendable { case plan(reviewAvailable: Bool), mailList, mailReader, chat }

    static func mailScreen(readerOpen: Bool, chatOpen: Bool) -> Screen {
        chatOpen ? .chat : readerOpen ? .mailReader : .mailList
    }

    static func controls(on screen: Screen, verticalBar: Bool) -> [Control] {
        guard verticalBar else { return [] }
        switch screen {
        case .plan(let reviewAvailable): return reviewAvailable ? [.options, .review] : [.options]
        case .mailList: return [.compose, .options]
        case .mailReader: return [.back, .archive, .reply, .options]
        case .chat: return [.back, .options]
        }
    }

    static func titleRowInBar(verticalBar: Bool, accessibilityText: Bool) -> Bool {
        verticalBar && !accessibilityText
    }

    enum Role: Equatable, Sendable, CaseIterable { case back, dismiss, main, other }
    enum Place: Equatable, Sendable { case sideBar, topRow }

    static func place(of role: Role) -> Place {
        role == .main ? .topRow : .sideBar
    }
}

enum MacUpdateMoment {
    static let quiet: TimeInterval = 120
    static let recheck: TimeInterval = 30

    static func installsNow(sinceInput: TimeInterval, playing: Bool) -> Bool {
        !playing && sinceInput >= quiet
    }
}

enum ShellBarPresence {
    static func shows(keyboardUp: Bool, fieldInUse: Bool, mailComposing: Bool, chatOpen: Bool) -> Bool {
        !chatOpen && (!keyboardUp || fieldInUse || mailComposing)
    }
}
