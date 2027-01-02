#if os(iOS)
import Combine
import SwiftUI
import UIKit

@MainActor
final class ShellChrome {
    static let shared = ShellChrome()

    @MainActor
    final class Presence: ObservableObject {
        @Published var keyboardUp = false
        @Published var mailComposing = false
        @Published var mailChatOpen = false
    }

    @MainActor
    final class Switcher: ObservableObject {
        @Published var open = false
    }

    @MainActor
    final class PlayerState: ObservableObject {
        @Published var expanded = ShellPlayerPlacement.expanded(
            stored: UserDefaults.standard.object(forKey: ShellPlayerPlacement.expandedKey) as? Bool) {
            didSet { UserDefaults.standard.set(expanded, forKey: ShellPlayerPlacement.expandedKey) }
        }
    }

    @MainActor
    final class ComposerState: ObservableObject {
        @Published var boxOpen = false
        @Published var keyboardHeight: CGFloat = 0
        @Published var titleRowBottom: CGFloat?
    }

    @MainActor
    final class Metrics: ObservableObject {
        @Published var barHeight: CGFloat = 76
        @Published var skipNoticeHeight: CGFloat = 0
        @Published var footerHeight: CGFloat = 0
    }

    @MainActor
    final class SearchTuck: ObservableObject {
        @Published var owner: UUID?
    }

    let presence = Presence()
    let switcher = Switcher()
    let player = PlayerState()
    let composer = ComposerState()
    let metrics = Metrics()
    let searchTuck = SearchTuck()
    let fullPlayerRequests = PassthroughSubject<Void, Never>()

    var switcherOpen: Bool {
        get { switcher.open }
        set { if switcher.open != newValue { switcher.open = newValue } }
    }

    var playerExpanded: Bool {
        get { player.expanded }
        set { if player.expanded != newValue { player.expanded = newValue } }
    }

    var keyboardUp: Bool { presence.keyboardUp }
    var barHeight: CGFloat { metrics.barHeight }
    var skipNoticeHeight: CGFloat { metrics.skipNoticeHeight }
    var footerHeight: CGFloat { metrics.footerHeight }
    var keyboardHeight: CGFloat { composer.keyboardHeight }
    var mailComposing: Bool { presence.mailComposing }
    var mailBoxOpen: Bool { composer.boxOpen }
    var mailChatOpen: Bool { presence.mailChatOpen }
    var tuckedSearchOwner: UUID? { searchTuck.owner }
    var titleRowBottom: CGFloat? { composer.titleRowBottom }

    func setFooterHeight(_ height: CGFloat) {
        guard height.isFinite else { return }
        let height = max(0, height)
        if abs(metrics.footerHeight - height) >= 0.5 { metrics.footerHeight = height }
    }

    func setSkipNoticeHeight(_ height: CGFloat) {
        guard height.isFinite else { return }
        let height = max(0, height)
        if abs(metrics.skipNoticeHeight - height) >= 0.5 { metrics.skipNoticeHeight = height }
    }

    var allowsSearchTuck = false {
        didSet { if !allowsSearchTuck { revealMailSearch() } }
    }

    func setSearchTucked(_ tucked: Bool, owner: UUID) {
        guard tucked ? allowsSearchTuck : searchTuck.owner == owner else { return }
        let next = tucked ? owner : nil
        if next != searchTuck.owner { searchTuck.owner = next }
    }

    func revealMailSearch() {
        if searchTuck.owner != nil { searchTuck.owner = nil }
    }

    func setMailChat(open: Bool) {
        if presence.mailChatOpen != open { presence.mailChatOpen = open }
    }

    func setMailComposer(composing: Bool, boxOpen: Bool) {
        if presence.mailComposing != composing { presence.mailComposing = composing }
        if composer.boxOpen != boxOpen { composer.boxOpen = boxOpen }
    }

    private var observers: [NSObjectProtocol] = []

    private init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIResponder.keyboardWillShowNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if !ShellChrome.shared.presence.keyboardUp { ShellChrome.shared.presence.keyboardUp = true } }
        })
        observers.append(center.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if ShellChrome.shared.presence.keyboardUp { ShellChrome.shared.presence.keyboardUp = false } }
        })
        observers.append(center.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main) { note in
            let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue ?? .zero
            MainActor.assumeIsolated {
                let height = ShellChrome.windowHeight.map { max(0, $0 - end.minY) } ?? end.height
                if abs(ShellChrome.shared.composer.keyboardHeight - height) >= 1 { ShellChrome.shared.composer.keyboardHeight = height }
            }
        })
    }

    static var keyWindow: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first { $0.isKeyWindow }
    }
    static var windowHeight: CGFloat? { keyWindow?.bounds.height }

    var fullComposerHeight: CGFloat {
        guard let window = Self.keyWindow else { return 520 }
        return CGFloat(ShellComposerRoom.height(window: Double(window.bounds.height),
                                                topInset: Double(window.safeAreaInsets.top),
                                                titleRowBottom: composer.titleRowBottom.map(Double.init),
                                                keyboard: Double(composer.keyboardHeight),
                                                bottomInset: Double(window.safeAreaInsets.bottom),
                                                gap: Double(DS.Space.s)))
    }

    func setTitleRowBottom(_ bottom: CGFloat?) {
        let rounded = bottom.flatMap { $0.isFinite ? $0.rounded() : nil }
        if rounded != composer.titleRowBottom { composer.titleRowBottom = rounded }
    }

    private(set) var barShown = true

    func setBarShown(_ shown: Bool) {
        if barShown != shown { barShown = shown }
    }

    func setBarHeight(_ height: CGFloat) {
        let rounded = height.rounded()
        if abs(rounded - metrics.barHeight) >= 1 { metrics.barHeight = rounded }
    }
}

private enum ShellMetrics {
    static let control: CGFloat = 52
    static let gutter: CGFloat = DS.Space.l
    static let spacing: CGFloat = 6
}

struct ShellSkipNoticeHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct ShellPlaybackChromeHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct ShellPlaybackChromeAnchor: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct ShellSkipNoticeHost: ViewModifier {
    func body(content: Content) -> some View {
        content.anchorPreference(key: ShellPlaybackChromeAnchor.self, value: .bounds) { $0 }
    }
}

struct ShellPlaybackNoticeOverlay: View {
    @ObservedObject private var switcher = ShellChrome.shared.switcher
    let anchor: Anchor<CGRect>?

    var body: some View {
        GeometryReader { proxy in
            if let anchor {
                let bar = proxy[anchor]
                Color.clear
                    .allowsHitTesting(false)
                    .preference(key: ShellPlaybackChromeHeight.self, value: bar.height)
                    .overlay(alignment: .top) {
                    #if BANANA_MODULE_PODCASTS
                    SkipNoticeBar()
                        .opacity(switcher.open ? 0 : 1)
                        .allowsHitTesting(!switcher.open)
                        .accessibilityHidden(switcher.open)
                        .frame(width: bar.width)
                        .background {
                            GeometryReader { notice in
                                Color.clear.preference(key: ShellSkipNoticeHeight.self, value: notice.size.height)
                            }
                        }
                        .alignmentGuide(.top) { $0[.bottom] }
                        .offset(x: bar.midX - proxy.size.width / 2, y: bar.minY - DS.Space.s)
                    #endif
                }
            }
        }
    }
}

struct ShellBarHost: View {
    let section: AppSection
    let pages: [ShellPage]
    let open: (ShellPage) -> Void
    let expandPlayer: () -> Void
    @ObservedObject private var presence = ShellChrome.shared.presence
    @ObservedObject private var field = ShellSearch.shared.fieldMode

    var body: some View {
        VStack(spacing: 0) {
            if ShellBarPresence.shows(keyboardUp: presence.keyboardUp, fieldInUse: field.mode.hidesSideButtons,
                                      mailComposing: section == .mail && presence.mailComposing,
                                      chatOpen: section == .mail && presence.mailChatOpen) {
                ShellBottomBar(section: section, pages: pages, open: open, expandPlayer: expandPlayer)
                    .modifier(ShellSkipNoticeHost())
                    .onAppear { ShellChrome.shared.setBarShown(true) }
                    .onDisappear { ShellChrome.shared.setBarShown(false) }
            }
        }
        .onChange(of: section, initial: true) { _, section in ShellSearch.shared.show(page: ShellPageSearch.of(section)) }
        .onDisappear { ShellSearch.shared.show(page: nil) }
    }
}

struct ShellBottomBar: View {
    let section: AppSection
    let pages: [ShellPage]
    let open: (ShellPage) -> Void
    let expandPlayer: () -> Void

    @ObservedObject private var presence = ShellChrome.shared.presence
    @ObservedObject private var switcher = ShellChrome.shared.switcher
    @ObservedObject private var playerState = ShellChrome.shared.player
    @ObservedObject private var field = ShellSearch.shared.fieldMode
    #if BANANA_MODULE_PODCASTS
    @State private var episodeLoaded = WakeCoordinator.shared.player.currentEpisode != nil
    @State private var wakeMusicPlaying = WakeCoordinator.shared.music.wakePlaying != nil
    #endif
    @State private var mailBoxOpen = ShellChrome.shared.composer.boxOpen
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.verticalBarShell) private var verticalBar

    var body: some View {
        let _ = RenderStats.note("ShellBottomBar")
        let mode = field.mode
        let composing = section == .mail && presence.mailComposing
        #if BANANA_MODULE_PODCASTS
        let loaded = episodeLoaded
        #else
        let loaded = false
        #endif
        let allowsTuck = section == .mail && mode == .idle && !composing && !loaded
            && !presence.keyboardUp && !switcher.open && !presence.mailChatOpen
        let placement = ShellPlayerPlacement.of(loaded: loaded,
                                                expanded: playerState.expanded,
                                                fieldInUse: mode != .idle || composing)
        let shortcuts = composing ? [] : ShellPage.shortcuts(pages)
        let shownShortcuts = composing ? [] : ShellPage.shortcutsShown(pages)
        let remaining = pages.filter { !shortcuts.contains($0) }
        let switcherShown = !verticalBar && !mode.hidesSideButtons && !(composing && mailBoxOpen && widthClass != .regular)
        VStack(spacing: DS.Space.s) {
            #if BANANA_MODULE_PODCASTS
            if placement == .capsule {
                ShellPlayerCapsule(expand: expandPlayer)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if !loaded, wakeMusicPlaying, !mode.hidesSideButtons, !composing {
                MusicWakeBar()
                    .frame(height: ShellMetrics.control)
                    .glassEffect(.regular, in: .capsule)
            }
            #endif
            GlassEffectContainer(spacing: ShellMetrics.spacing) {
                HStack(alignment: .bottom, spacing: ShellMetrics.spacing) {
                    if switcherShown {
                        if switcher.open {
                            Color.clear
                                .frame(width: ShellMetrics.control, height: ShellMetrics.control)
                                .accessibilityHidden(true)
                        } else {
                            ShellSwitcherButton(
                                remaining: remaining,
                                selected: remaining.contains { $0 == ShellPage.showing(section) })
                        }
                    }
                    ShellFieldRow(section: section, search: ShellSearch.shared, showsChip: placement == .chip,
                                  allowsTuck: allowsTuck)
                    if switcherShown && !shownShortcuts.isEmpty {
                        ShellShortcutBar(section: section, shortcuts: shownShortcuts, open: open)
                    }
                }
            }
            .overlayPreferenceValue(ShellSwitcherAnchor.self) { anchor in
                ShellSwitcherBadgeOverlay(anchor: anchor, remaining: remaining, switcherOpen: switcher.open)
            }
            .overlayPreferenceValue(ShellShortcutAnchors.self) { anchors in
                ShellShortcutBadgesOverlay(anchors: anchors, shortcuts: shownShortcuts)
            }
        }
        .padding(.horizontal, ShellMetrics.gutter)
        .padding(.top, DS.Space.s)
        .padding(.bottom, DS.Space.xs)
        .opacity(switcher.open && UIDevice.current.userInterfaceIdiom == .pad ? 0 : 1)
        .allowsHitTesting(!(switcher.open && UIDevice.current.userInterfaceIdiom == .pad))
        .animation(.snappy(duration: 0.25), value: placement)
        .animation(.snappy(duration: 0.25), value: mode.hidesSideButtons)
        .animation(.snappy(duration: 0.25), value: switcherShown)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { ShellChrome.shared.setBarHeight($0) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shell.bar")
        .onChange(of: allowsTuck, initial: true) { _, allowed in
            ShellChrome.shared.allowsSearchTuck = allowed
        }
        .onReceive(ShellChrome.shared.composer.$boxOpen.removeDuplicates()) { open in
            if mailBoxOpen != open { mailBoxOpen = open }
        }
        #if BANANA_MODULE_PODCASTS
        .onReceive(WakeCoordinator.shared.player.$currentEpisode.map { $0 != nil }.removeDuplicates()) { hasEpisode in
            if episodeLoaded != hasEpisode { episodeLoaded = hasEpisode }
        }
        .onReceive(WakeCoordinator.shared.music.$wakePlaying.map { $0 != nil }.removeDuplicates()) { playing in
            if wakeMusicPlaying != playing { wakeMusicPlaying = playing }
        }
        #endif
        .onDisappear { ShellChrome.shared.allowsSearchTuck = false }
    }
}

private struct ShellSwitcherBadgeOverlay: View {
    let anchor: Anchor<CGRect>?
    let remaining: [ShellPage]
    let switcherOpen: Bool
    @ObservedObject private var badges = ActionBadges.shared

    var body: some View {
        let waiting = ShellBadge.total(remaining, badges.counts, mail: badges.mailInbox)
        GeometryReader { proxy in
            if let anchor, !switcherOpen {
                let circle = proxy[anchor]
                ShellBadgeMark(count: waiting)
                    .fixedSize()
                    .position(x: circle.maxX - 8, y: circle.minY + 8)
            }
        }
        .allowsHitTesting(false)
    }
}

private struct ShellSwitcherButton: View {
    let remaining: [ShellPage]
    let selected: Bool
    @ObservedObject private var switcher = ShellChrome.shared.switcher
    @ObservedObject private var badges = ActionBadges.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let waiting = ShellBadge.total(remaining, badges.counts, mail: badges.mailInbox)
        Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { switcher.open.toggle() }
        } label: {
            shellBarButtonLabel(symbol: switcher.open ? "xmark" : "square.grid.2x2", selected: selected)
                .padding(3)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .anchorPreference(key: ShellSwitcherAnchor.self, value: .bounds) { $0 }
        .accessibilityLabel(switcher.open ? "Close pages" : ["More", ShellBadge.spoken(waiting)].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("shell.switcher")
        .accessibilityValue(switcher.open ? "Open" : "Closed")
    }
}

private struct ShellShortcutAnchors: PreferenceKey {
    static var defaultValue: [ShellPage: Anchor<CGRect>] { [:] }
    static func reduce(value: inout [ShellPage: Anchor<CGRect>], nextValue: () -> [ShellPage: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct ShellShortcutBadgesOverlay: View {
    let anchors: [ShellPage: Anchor<CGRect>]
    let shortcuts: [ShellPage]
    @ObservedObject private var badges = ActionBadges.shared

    var body: some View {
        GeometryReader { proxy in
            ForEach(shortcuts) { page in
                if let anchor = anchors[page] {
                    let button = proxy[anchor]
                    ShellBadgeMark(count: ShellBadge.count(page, badges.counts, mail: badges.mailInbox))
                        .dynamicTypeSize(...DynamicTypeSize.xLarge)
                        .fixedSize()
                        .position(x: button.maxX - 9, y: button.minY + 2)
                }
            }
        }
        .allowsHitTesting(false)
    }
}

private struct ShellShortcutBar: View {
    let section: AppSection
    let shortcuts: [ShellPage]
    let open: (ShellPage) -> Void
    @ObservedObject private var badges = ActionBadges.shared
    @Environment(\.horizontalSizeClass) private var widthClass

    var body: some View {
        HStack(spacing: 3) {
            ForEach(shortcuts) { page in
                let selected = ShellPage.showing(section) == page
                let count = ShellBadge.count(page, badges.counts, mail: badges.mailInbox)
                Button {
                    ShellChrome.shared.switcherOpen = false
                    if !selected { open(page) }
                } label: {
                    shellBarButtonLabel(symbol: page.symbol, selected: selected, width: widthClass == .regular ? 64 : 52)
                }
                .buttonStyle(.plain)
                .anchorPreference(key: ShellShortcutAnchors.self, value: .bounds) { [page: $0] }
                .accessibilityLabel(page.title)
                .accessibilityValue(ShellBadge.spoken(count) ?? "")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("shell.page.\(page.rawValue)")
            }
        }
        .padding(3)
        .glassEffect(.regular, in: .capsule)
    }
}

private func shellBarButtonLabel(symbol: String, selected: Bool, width: CGFloat = 46) -> some View {
    Image(systemName: symbol)
        .font(.system(size: 21, weight: .medium))
        .symbolVariant(selected ? .fill : .none)
        .foregroundStyle(selected ? DS.Palette.link : Color.primary)
        .frame(width: width, height: 46)
        .background(selected ? DS.Palette.accent.opacity(0.13) : Color.clear, in: Capsule())
        .contentShape(Rectangle())
}

private struct ShellSwitcherAnchor: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

private struct ShellFieldRow: View {
    let section: AppSection
    @ObservedObject var search: ShellSearch
    let showsChip: Bool
    let allowsTuck: Bool
    @AppStorage(AppSettings.mailDefaultReplyAllKey) private var defaultReplyAll = true
    @Environment(\.verticalBarShell) private var verticalBar

    var body: some View {
        #if BANANA_UNRELEASED
        if section == .mail {
            MailComposerAware { (composing: MailComposing?) in
                if let composing {
                    ShellMailComposer(session: composing.session, model: composing.model, navigation: composing.session.navigation)
                } else {
                    MailReaderAware { reader in
                        if let reader {
                            replyField(reader)
                        } else {
                            ShellTuckableMailSearch(search: search, showsChip: showsChip, allowsTuck: allowsTuck)
                        }
                    }
                }
            }
        } else {
            ShellField(search: search, showsChip: showsChip)
        }
        #else
        ShellField(search: search, showsChip: showsChip)
        #endif
    }

    #if BANANA_UNRELEASED
    private struct ShellTuckableMailSearch: View {
        @ObservedObject var search: ShellSearch
        let showsChip: Bool
        let allowsTuck: Bool
        @ObservedObject private var searchTuck = ShellChrome.shared.searchTuck
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let tucked = allowsTuck && searchTuck.owner != nil
            ShellField(search: search, showsChip: showsChip)
                .opacity(tucked ? 0 : 1)
                .allowsHitTesting(!tucked)
                .accessibilityHidden(tucked)
                .overlay(alignment: .trailing) {
                    if tucked {
                        Button {
                            ShellChrome.shared.revealMailSearch()
                            search.focusRequests.send(true)
                        } label: {
                            Image(systemName: "magnifyingglass")
                                .font(.title3.weight(.medium))
                                .frame(width: ShellMetrics.control, height: ShellMetrics.control)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .accessibilityLabel("Search")
                        .accessibilityIdentifier("mail.search.compact")
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: tucked)
        }
    }

    @ViewBuilder private func replyField(_ session: MailSession) -> some View {
        let style: MailReplyStyle = defaultReplyAll ? .replyAll : .reply
        let symbol = defaultReplyAll ? "arrowshape.turn.up.left.2" : "arrowshape.turn.up.left"
        let spoken = defaultReplyAll
            ? MailReplyAudience.spoken(MailReplyAudience.answeringEveryone(in: session.navigation.reader?.conversation))
            : "Reply"
        HStack(spacing: 0) {
            Button { session.reply(style) } label: {
                HStack(spacing: DS.Space.s) {
                    Image(systemName: symbol).foregroundStyle(DS.Palette.quietText)
                    ViewThatFits(in: .horizontal) {
                        Text("Reply or ask").fixedSize()
                        Text("Reply").fixedSize()
                        Color.clear.frame(width: 0, height: 1)
                    }.foregroundStyle(DS.Palette.quietText)
                    Spacer(minLength: 0)
                }
                .padding(.leading, DS.Space.l)
                .padding(.trailing, showsChip ? DS.Space.s : DS.Space.l)
                .frame(maxWidth: .infinity, minHeight: ShellMetrics.control)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!session.allowsComposing)
            .accessibilityLabel(spoken)
            .accessibilityIdentifier("shell.reply")
            #if BANANA_MODULE_PODCASTS
            if showsChip { ShellPlayerChip().padding(.trailing, 4) }
            #endif
        }
        .glassEffect(.regular.interactive(), in: .capsule)
        if MailThreadSteps.place(bottomBar: true, bottomRowCarriesPages: !verticalBar) == .replyRow {
            MailThreadStepSlot(height: ShellMetrics.control)
        }
        if !verticalBar {
            Button { session.act(.done) } label: {
                Image(systemName: "checkmark")
                    .font(.title3.weight(.semibold))
                    .frame(width: ShellMetrics.control - 12, height: ShellMetrics.control - 12)
                    .contentShape(Circle())
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .tint(.primary)
            .disabled(!session.canPerform(.done))
            .accessibilityLabel("Archive")
            .accessibilityIdentifier("shell.archive")
        }
    }
    #endif
}

#if BANANA_UNRELEASED
struct MailComposing { let session: MailSession; let model: MailComposerModel }

struct MailComposerAware<Content: View>: View {
    @ObservedObject private var application = MailApplication.shared
    @ViewBuilder let content: (MailComposing?) -> Content

    var body: some View {
        if let session = application.session {
            Watching(navigation: session.navigation, session: session, content: content)
        } else {
            content(nil)
        }
    }

    private struct Watching: View {
        @ObservedObject var navigation: MailNavigation
        let session: MailSession
        let content: (MailComposing?) -> Content
        var body: some View { content(navigation.composer.map { MailComposing(session: session, model: $0) }) }
    }
}

private struct ShellMailComposer: View {
    let session: MailSession
    @ObservedObject var model: MailComposerModel
    @ObservedObject var navigation: MailNavigation
    @ObservedObject private var composer = ShellChrome.shared.composer

    var body: some View {
        let _ = composer.keyboardHeight
        let _ = composer.titleRowBottom
        let folded = navigation.dock?.isFolded ?? false
        Group {
            if folded {
                MailComposerFoldedField(session: session, model: model, height: ShellMetrics.control)
            } else {
                MailComposerBox(session: session, model: model, navigation: navigation,
                                fullHeight: ShellChrome.shared.fullComposerHeight)
            }
        }
        .onChange(of: folded, initial: true) { _, folded in ShellChrome.shared.setMailComposer(composing: true, boxOpen: !folded) }
        .onDisappear { ShellChrome.shared.setMailComposer(composing: false, boxOpen: false) }
    }
}

struct MailReaderAware<Content: View>: View {
    @ObservedObject private var application = MailApplication.shared
    @ViewBuilder let content: (MailSession?) -> Content

    var body: some View {
        if let session = application.session {
            Watching(navigation: session.navigation, session: session, content: content)
        } else {
            content(nil)
        }
    }

    private struct Watching: View {
        @ObservedObject var navigation: MailNavigation
        let session: MailSession
        let content: (MailSession?) -> Content
        var body: some View { content((navigation.reader == nil || navigation.reader?.id.isWhatsApp == true) ? nil : session) }
    }
}
#endif

struct ShellPageInteraction: ViewModifier {
    @State private var covered = false

    func body(content: Content) -> some View {
        content
            .allowsHitTesting(!covered)
            .accessibilityHidden(covered)
            .onReceive(ShellChrome.shared.switcher.$open.removeDuplicates()) { covered = $0 }
    }
}

struct ShellSidebarDrawer: View {
    let pages: [ShellPage]
    let current: ShellPage?
    let open: (ShellPage) -> Void
    let bodyPages: [BodyPage]
    let bodyCurrent: BodyPage?
    let openBody: (BodyPage) -> Void
    @ObservedObject private var switcher = ShellChrome.shared.switcher
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if switcher.open {
            ZStack(alignment: .leading) {
                Color.black.opacity(0.22)
                    .ignoresSafeArea(.container)
                    .onTapGesture(perform: close)
                    .accessibilityLabel("Close sidebar")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier("shell.switcher.dim")
                ShellSidebar(pages: pages, current: current, open: open, dismiss: close,
                             bodyPages: bodyPages, bodyCurrent: bodyCurrent, openBody: openBody)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.08), lineWidth: 0.5)
                    }
                    .clipShape(.rect(cornerRadius: 14))
                    .padding(DS.Space.s)
                    .transition(.move(edge: .leading))
            }
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityIdentifier("shell.switcher.pages")
        }
    }

    private func close() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { switcher.open = false }
    }
}

struct ShellSwitcherOverlay: View {
    let pages: [ShellPage]
    let current: ShellPage?
    let open: (ShellPage) -> Void
    @ObservedObject private var switcher = ShellChrome.shared.switcher
    @ObservedObject private var presence = ShellChrome.shared.presence
    @ObservedObject private var badges = ActionBadges.shared
    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    @ObservedObject private var featureAccess = FeatureAccessStore.shared
    #endif

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        let _ = featureAccess.whatsAppAvailable
        #endif
        if switcher.open {
            let pinned = presence.mailComposing ? [] : ShellPage.shortcuts(pages)
            ZStack(alignment: .bottomLeading) {
                Color.black.opacity(0.22)
                    .ignoresSafeArea()
                    .onTapGesture { close() }
                    .accessibilityHidden(true)
                let destinations = pages.reversed().filter { !pinned.contains($0) }
                VStack(alignment: .leading, spacing: DS.Space.m) {
                    ViewThatFits(in: .vertical) {
                        menu(destinations)
                        ScrollView { menu(destinations) }
                    }
                    .padding(ShellMetrics.spacing)
                    .frame(width: 214)
                    .background(.regularMaterial, in: .rect(cornerRadius: 24))
                    .overlay {
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.08), lineWidth: 0.5)
                    }
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.45 : 0.14), radius: 14, y: 4)

                    Button(action: close) {
                        Image(systemName: "xmark")
                            .font(.system(size: 21, weight: .medium))
                            .foregroundStyle(Color.primary)
                            .frame(width: 46, height: 46)
                            .padding(3)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel("Close pages")
                    .accessibilityIdentifier("shell.switcher")
                    .accessibilityValue("Open")
                }
                .padding(.leading, ShellMetrics.gutter)
                .padding(.bottom, DS.Space.xs)
                .zIndex(1)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("shell.switcher.pages")
            .accessibilityAction(.escape) { close() }
        }
    }

    private func menu(_ destinations: [ShellPage]) -> some View {
        VStack(spacing: 0) {
            ForEach(destinations) { page in
                let count = ShellBadge.count(page, badges.counts, mail: badges.mailInbox)
                Button {
                    close()
                    open(page)
                } label: {
                    HStack(spacing: DS.Space.m) {
                        Image(systemName: page.symbol)
                            .font(.title3.weight(.medium))
                            .foregroundStyle(page == current ? DS.Palette.link : Color.primary)
                            .frame(width: 26)
                        Text(page.title)
                            .font(.body.weight(page == current ? .semibold : .regular))
                            .foregroundStyle(Color.primary)
                        Spacer(minLength: 0)
                        ShellBadgeMark(count: count)
                    }
                    .padding(.horizontal, DS.Space.m)
                    .padding(.vertical, DS.Space.xs)
                    .frame(minHeight: 48)
                    .background(DS.Palette.accent.opacity(page == current ? 0.12 : 0), in: .rect(cornerRadius: 18))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(page.title)
                .accessibilityValue(ShellBadge.spoken(count) ?? "")
                .accessibilityAddTraits(page == current ? .isSelected : [])
                .accessibilityIdentifier("shell.page.\(page.rawValue)")
            }
        }
    }

    private func close() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { switcher.open = false }
    }
}

struct ShellPageHeaderBounds: PreferenceKey {
    static let defaultValue: [AppSection: Anchor<CGRect>] = [:]
    static func reduce(value: inout [AppSection: Anchor<CGRect>],
                       nextValue: () -> [AppSection: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, next in next }
    }
}

struct ShellResultsOverlay: View {
    let section: AppSection
    var headerBottom: CGFloat? = nil
    private static let topRow: CGFloat = 54
    @ObservedObject private var field = ShellSearch.shared.fieldMode
    @ObservedObject private var metrics = ShellChrome.shared.metrics
    @ObservedObject private var page = PageChrome.shared

    var body: some View {
        if field.mode.showsResults && page.workspacePanel == nil {
            ShellSearchResults(search: ShellSearch.shared, section: section)
                .background(Color(uiColor: .systemBackground))
                .padding(.top, max(0, headerBottom ?? Self.topRow))
                .padding(.bottom, metrics.barHeight - DS.Space.s)
                .transition(.opacity)
        }
    }
}

#if BANANA_MODULE_PODCASTS
struct ShellPlayerCapsule: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    private var compactHeight: Bool { verticalSizeClass == .compact }
    let expand: () -> Void
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var library: PodcastLibrary

    var body: some View {
        let _ = RenderStats.note("ShellPlayerCapsule")
        if let episode = player.currentEpisode {
            let podcast = player.currentPodcastID.flatMap { library.podcast($0) }
            let large = dynamicTypeSize.isAccessibilitySize
            let stacked = large && !compactHeight
            let controls = stacked ? AnyLayout(VStackLayout(spacing: DS.Space.xs)) : AnyLayout(HStackLayout(spacing: DS.Space.m))
            let source = podcast?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let showsSource = !source.isEmpty && source != episode.title
            HStack(spacing: DS.Space.m) {
                Button(action: expand) {
                    HStack(spacing: DS.Space.m) {
                        if !large {
                            Artwork(url: podcast?.artworkURL, size: 40, fallbackSeed: podcast?.title)
                                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.chip, style: .continuous))
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(showsSource ? source : episode.title)
                                .font(.subheadline.weight(.semibold))
                            if showsSource {
                                Text(episode.title).font(.caption).foregroundStyle(.primary)
                            }
                        }
                        .lineLimit(compactHeight ? 1 : 2)
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showsSource ? "\(source), \(episode.title)" : episode.title)
                .accessibilityHint("Opens the player")
                .accessibilityIdentifier("shell.player.open")
                controls {
                    Button { player.togglePlayPause() } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title3)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                    .accessibilityIdentifier("shell.player.play")
                    Button {
                        withAnimation(.snappy(duration: 0.25)) { ShellChrome.shared.playerExpanded = false }
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.body.weight(.semibold))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Fold player")
                    .accessibilityIdentifier("shell.player.hide")
                }
            }
            .tint(.primary)
            .padding(.leading, large ? DS.Space.m : DS.Space.s)
            .padding(.trailing, DS.Space.xs)
            .padding(.vertical, DS.Space.s)
            .overlay(alignment: .bottom) {
                ShellPlaybackLine()
                    .padding(.horizontal, DS.Space.l)
                    .padding(.bottom, 3)
            }
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 24, style: .continuous))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("shell.player")
        }
    }
}
#endif

#if BANANA_MODULE_PODCASTS
private struct ShellPlaybackLine: View {
    @EnvironmentObject private var clock: PlaybackClock

    var body: some View {
        let _ = RenderStats.note("ShellPlaybackLine")
        ProgressView(value: fraction)
            .progressViewStyle(.linear)
            .tint(DS.Palette.accent)
            .scaleEffect(x: 1, y: 0.6, anchor: .center)
            .accessibilityHidden(true)
    }

    private var fraction: Double {
        guard clock.duration > 0, clock.time.isFinite else { return 0 }
        return min(1, max(0, clock.time / clock.duration))
    }
}
#endif

#if BANANA_MODULE_PODCASTS
struct ShellPlayerChip: View {
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var library: PodcastLibrary
    @State private var drag: CGFloat = 0

    var body: some View {
        let podcast = player.currentPodcastID.flatMap { library.podcast($0) }
        HStack(spacing: 0) {
            Button(action: expand) {
                Artwork(url: podcast?.artworkURL, size: 32, fallbackSeed: podcast?.title)
                    .clipShape(RoundedRectangle(cornerRadius: DS.Radius.chip, style: .continuous))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Player, \([podcast?.title, player.currentEpisode?.title].compactMap { $0 }.joined(separator: ", "))")
            .accessibilityHint("Shows the mini player")
            .accessibilityAction(named: "Open player", openPlayer)
            .accessibilityAction(named: "Stop playback") { player.stop() }
            .accessibilityIdentifier("shell.player.chip")
            Button { player.togglePlayPause() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.body)
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    .frame(width: 40, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            .accessibilityIdentifier("shell.player.chip.play")
        }
        .tint(.primary)
        .foregroundStyle(.primary)
        .padding(.leading, 2)
        .padding(.trailing, 4)
        .background(Color.primary.opacity(0.07), in: Capsule())
        .offset(x: drag)
        .opacity(1 - min(0.7, abs(drag) / 80))
        .simultaneousGesture(DragGesture(minimumDistance: 8)
            .onChanged { drag = min(0, $0.translation.width) }
            .onEnded { value in
                if value.translation.width < -44 || value.predictedEndTranslation.width < -90 {
                    player.stop()
                }
                withAnimation(.snappy) { drag = 0 }
            })
        .contextMenu {
            Button("Show Mini Player", systemImage: "rectangle.expand.vertical", action: expand)
            Button("Open Player", systemImage: "arrow.up.left.and.arrow.down.right", action: openPlayer)
            Button("Stop Playback", systemImage: "stop.fill", role: .destructive) { player.stop() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shell.player.folded")
    }

    private func expand() {
        withAnimation(.snappy(duration: 0.25)) { ShellChrome.shared.playerExpanded = true }
    }

    private func openPlayer() {
        ShellChrome.shared.fullPlayerRequests.send()
    }
}
#endif

extension View {
    func shellPage(bottomBar: Bool) -> some View {
        modifier(ShellPageModifier(bottomBar: bottomBar))
    }
}

extension ToolbarContent {
    @ToolbarContentBuilder func horizontalBarOnly() -> some ToolbarContent {
        if #available(iOS 27.1, *) {
            axisBehavior(.horizontalOnly)
        } else {
            self
        }
    }

    @ToolbarContentBuilder func verticalBarPreferred() -> some ToolbarContent {
        if #available(iOS 27.1, *) {
            axisBehavior(.verticalPreferred)
        } else {
            self
        }
    }
}

struct SideBarEdgeShape: Shape {
    func path(in rect: CGRect) -> Path {
        Path(SideBarEdge.clip(rect))
    }
}

struct SideBarEdgeClip: ViewModifier {
    @Environment(\.verticalBarShell) private var verticalBar
    func body(content: Content) -> some View {
        if verticalBar {
            content.clipShape(SideBarEdgeShape())
        } else {
            content
        }
    }
}

extension View {
    @ViewBuilder func sideBarOverflowMenu<Items: View>(@ViewBuilder _ items: () -> Items) -> some View {
        if #available(iOS 27.0, *) {
            toolbarOverflowMenu {
                items()
                Divider()
                ReportProblemMenuItem()
            }
        } else {
            self
        }
    }
}

struct VerticalBarShellReader: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content.modifier(VerticalBarEdgeReader())
        } else {
            content
        }
    }
}

struct VerticalBarAware<Content: View>: View {
    @ViewBuilder let content: (Bool) -> Content

    var body: some View {
        if #available(iOS 27.1, *) {
            EdgeReader(content: content)
        } else {
            content(false)
        }
    }

    @available(iOS 27.1, *)
    private struct EdgeReader: View {
        @Environment(\.toolbarVerticalEdge) private var edge
        let content: (Bool) -> Content
        var body: some View { content(edge != nil) }
    }
}

@available(iOS 27.1, *)
private struct VerticalBarEdgeReader: ViewModifier {
    @Environment(\.toolbarVerticalEdge) private var edge
    func body(content: Content) -> some View {
        content.environment(\.verticalBarShell, edge != nil)
    }
}

private struct ShellPageModifier: ViewModifier {
    let bottomBar: Bool
    @Environment(\.verticalBarShell) private var verticalBar
    @Environment(\.shellPages) private var pages
    func body(content: Content) -> some View {
        let switcher = ShellPage.sideBarSwitcherShown(bottomBar: bottomBar, verticalBar: verticalBar, pages: pages)
        content
            .environment(\.bottomBarShell, bottomBar)
            .environment(\.wideShell, !bottomBar)
            .scrollEdgeEffectStyle(bottomBar ? .soft : .automatic, for: .bottom)
            .modifier(ShellToastInsetProvider())
            .toolbarVisibility(switcher ? .automatic : .hidden, for: .tabBar)
            .background { TabBarHider(shows: switcher) }
    }
}

private struct TabBarHider: UIViewControllerRepresentable {
    let shows: Bool
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.shows = shows
        controller.hide()
    }

    final class Controller: UIViewController {
        var shows = false
        override func loadView() {
            view = UIView(frame: .zero)
            view.isUserInteractionEnabled = false
        }
        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            hide()
        }
        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            hide()
        }
        override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
            super.viewWillTransition(to: size, with: coordinator)
            coordinator.animate(alongsideTransition: { _ in self.hide() }, completion: { _ in self.hide() })
        }
        override func traitCollectionDidChange(_ previous: UITraitCollection?) {
            super.traitCollectionDidChange(previous)
            hide()
        }
        func hide() {
            guard let tabs = tabBarController else { return }
            if tabs.isTabBarHidden == shows { tabs.setTabBarHidden(!shows, animated: false) }
            if !tabs.sidebar.isHidden { tabs.sidebar.isHidden = true }
        }
    }
}
private struct ShellToastInsetProvider: ViewModifier {
    @ObservedObject private var switcher = ShellChrome.shared.switcher
    @ObservedObject private var metrics = ShellChrome.shared.metrics

    func body(content: Content) -> some View {
        content
            .environment(\.toastObscured, switcher.open)
            .environment(\.toastBottomInset, CGFloat(ShellToastInset.bottom(
                footerHeight: Double(metrics.footerHeight), noticeHeight: Double(metrics.skipNoticeHeight))))
    }
}

#endif
