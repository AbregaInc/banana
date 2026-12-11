#if os(iOS)
import Combine
import SwiftUI
import UIKit

@MainActor
final class ShellChrome: ObservableObject {
    static let shared = ShellChrome()

    @Published var switcherOpen = false
    @Published var playerHidden = false
    @Published private(set) var keyboardUp = false
    @Published private(set) var barHeight: CGFloat = 76
    @Published private(set) var skipNoticeHeight: CGFloat = 0
    @Published private(set) var footerHeight: CGFloat = 0

    func setFooterHeight(_ height: CGFloat) {
        guard height.isFinite else { return }
        let height = max(0, height)
        if abs(footerHeight - height) >= 0.5 { footerHeight = height }
    }

    func setSkipNoticeHeight(_ height: CGFloat) {
        guard height.isFinite else { return }
        let height = max(0, height)
        if abs(skipNoticeHeight - height) >= 0.5 { skipNoticeHeight = height }
    }
    @Published private(set) var keyboardHeight: CGFloat = 0
    @Published private(set) var mailComposing = false
    @Published private(set) var mailBoxOpen = false

    func setMailComposer(composing: Bool, boxOpen: Bool) {
        if mailComposing != composing { mailComposing = composing }
        if mailBoxOpen != boxOpen { mailBoxOpen = boxOpen }
    }

    private var loadedEpisode: String?
    private var observers: [NSObjectProtocol] = []

    private init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIResponder.keyboardWillShowNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if !ShellChrome.shared.keyboardUp { ShellChrome.shared.keyboardUp = true } }
        })
        observers.append(center.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if ShellChrome.shared.keyboardUp { ShellChrome.shared.keyboardUp = false } }
        })
        observers.append(center.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main) { note in
            let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue ?? .zero
            MainActor.assumeIsolated {
                let height = ShellChrome.windowHeight.map { max(0, $0 - end.minY) } ?? end.height
                if abs(ShellChrome.shared.keyboardHeight - height) >= 1 { ShellChrome.shared.keyboardHeight = height }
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
        let top = window.safeAreaInsets.top + 52
        let bottom = keyboardHeight > 0 ? keyboardHeight : window.safeAreaInsets.bottom
        return max(240, window.bounds.height - top - bottom - DS.Space.s)
    }

    @Published private(set) var barShown = true

    func setBarShown(_ shown: Bool) {
        if barShown != shown { barShown = shown }
    }

    func setBarHeight(_ height: CGFloat) {
        let rounded = height.rounded()
        if abs(rounded - barHeight) >= 1 { barHeight = rounded }
    }

    func episodeChanged(_ id: String?) {
        let hidden = ShellPlayerPlacement.hiddenAfterLoad(previous: loadedEpisode, current: id, hidden: playerHidden)
        loadedEpisode = id
        if hidden != playerHidden { playerHidden = hidden }
    }
}

private enum ShellMetrics {
    static let control: CGFloat = 52
    static let gutter: CGFloat = DS.Space.l
    static let spacing: CGFloat = DS.Space.m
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
    @ObservedObject private var chrome = ShellChrome.shared
    @ObservedObject private var field = ShellSearch.shared.fieldMode

    var body: some View {
        if !chrome.keyboardUp || field.mode != .idle || (section == .mail && chrome.mailComposing) {
            ShellBottomBar(section: section, pages: pages, open: open, expandPlayer: expandPlayer)
                .modifier(ShellSkipNoticeHost())
                .onAppear { chrome.setBarShown(true) }
                .onDisappear { chrome.setBarShown(false) }
        }
    }
}

struct ShellBottomBar: View {
    let section: AppSection
    let pages: [ShellPage]
    let open: (ShellPage) -> Void
    let expandPlayer: () -> Void

    @ObservedObject private var chrome = ShellChrome.shared
    @ObservedObject private var field = ShellSearch.shared.fieldMode
    @ObservedObject private var badges = ActionBadges.shared
    #if BANANA_MODULE_PODCASTS
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var music: MusicController
    #endif
    @Environment(\.horizontalSizeClass) private var widthClass

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let _ = RenderStats.note("ShellBottomBar")
        let mode = field.mode
        let composing = section == .mail && chrome.mailComposing
        #if BANANA_MODULE_PODCASTS
        let loaded = player.currentEpisode != nil
        #else
        let loaded = false
        #endif
        let placement = ShellPlayerPlacement.of(loaded: loaded,
                                                hidden: chrome.playerHidden,
                                                fieldInUse: mode.hidesSideButtons || composing)
        let switcherShown = !mode.hidesSideButtons && !(composing && chrome.mailBoxOpen && widthClass != .regular)
        VStack(spacing: DS.Space.s) {
            #if BANANA_MODULE_PODCASTS
            if placement == .capsule {
                ShellPlayerCapsule(expand: expandPlayer)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if player.currentEpisode == nil, music.wakePlaying != nil, !mode.hidesSideButtons, !composing {
                MusicWakeBar()
                    .frame(height: ShellMetrics.control)
                    .glassEffect(.regular, in: .capsule)
            }
            #endif
            GlassEffectContainer(spacing: ShellMetrics.spacing) {
                HStack(alignment: .bottom, spacing: ShellMetrics.spacing) {
                    if switcherShown {
                        switcherButton
                    }
                    ShellFieldRow(section: section, search: ShellSearch.shared, showsChip: placement == .chip)
                    if !mode.hidesSideButtons, !composing, ShellAssistant.isAvailable {
                        let shape = BananaIconTile.shape(for: ShellMetrics.control)
                        Button {
                            chrome.switcherOpen = false
                            ShellAssistant.open()
                        } label: {
                            BananaAIIcon(placement: .bottomTrailing, size: 28)
                                .frame(width: ShellMetrics.control, height: ShellMetrics.control)
                                .contentShape(shape)
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: shape)
                        .accessibilityLabel("Ask Banana")
                        .accessibilityIdentifier("shell.ai")
                    }
                }
            }
            .overlayPreferenceValue(ShellSwitcherAnchor.self) { anchor in
                GeometryReader { proxy in
                    if let anchor, !chrome.switcherOpen {
                        let circle = proxy[anchor]
                        ShellBadgeMark(count: ShellBadge.total(pages, badges.counts, mail: badges.mailInbox))
                            .fixedSize()
                            .position(x: circle.maxX - 8, y: circle.minY + 8)
                    }
                }
                .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, ShellMetrics.gutter)
        .padding(.top, DS.Space.s)
        .padding(.bottom, DS.Space.xs)
        .animation(.snappy(duration: 0.25), value: placement)
        .animation(.snappy(duration: 0.25), value: mode.hidesSideButtons)
        .animation(.snappy(duration: 0.25), value: switcherShown)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { chrome.setBarHeight($0) }
        #if BANANA_MODULE_PODCASTS
        .onChange(of: player.currentEpisode?.id, initial: true) { _, id in chrome.episodeChanged(id.map { "\($0)" }) }
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shell.bar")
    }

    private var switcherButton: some View {
        let waiting = chrome.switcherOpen ? 0 : ShellBadge.total(pages, badges.counts, mail: badges.mailInbox)
        let closedIcon = UIDevice.current.userInterfaceIdiom == .pad ? "sidebar.leading" : "circle.grid.3x3.fill"
        return roundButton(label: chrome.switcherOpen ? "Close pages"
                               : ["Pages", ShellBadge.spoken(waiting)].compactMap { $0 }.joined(separator: ", "),
                           identifier: "shell.switcher") {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { chrome.switcherOpen.toggle() }
        } glyph: {
            Image(systemName: chrome.switcherOpen ? "xmark" : closedIcon)
        }
        .anchorPreference(key: ShellSwitcherAnchor.self, value: .bounds) { $0 }
        .accessibilityValue(chrome.switcherOpen ? "Open" : "Closed")
    }

    private func roundButton(label: String, identifier: String, action: @escaping () -> Void,
                             @ViewBuilder glyph: () -> some View) -> some View {
        Button(action: action) {
            glyph()
                .font(.title3.weight(.semibold))
                .frame(width: ShellMetrics.control - 12, height: ShellMetrics.control - 12)
                .contentShape(Circle())
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .tint(DS.Palette.accent)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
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
                            ShellField(search: search, showsChip: showsChip)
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
    @ViewBuilder private func replyField(_ session: MailSession) -> some View {
        Button { session.reply(.replyAll) } label: {
            HStack(spacing: DS.Space.s) {
                #if BANANA_MODULE_PODCASTS
                if showsChip { ShellPlayerChip() }
                #endif
                Image(systemName: "arrowshape.turn.up.left").foregroundStyle(.secondary)
                Text("Reply or ask").foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DS.Space.l)
            .frame(maxWidth: .infinity, minHeight: ShellMetrics.control)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .disabled(!session.allowsComposing)
        .accessibilityLabel("Reply")
        .accessibilityIdentifier("shell.reply")
        Button { session.act(.done) } label: {
            Image(systemName: "checkmark")
                .font(.title3.weight(.semibold))
                .frame(width: ShellMetrics.control - 12, height: ShellMetrics.control - 12)
                .contentShape(Circle())
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .tint(DS.Palette.accent)
        .disabled(!session.canPerform(.done))
        .accessibilityLabel("Archive")
        .accessibilityIdentifier("shell.archive")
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
    @ObservedObject private var chrome = ShellChrome.shared

    var body: some View {
        let folded = navigation.dock?.isFolded ?? false
        Group {
            if folded {
                MailComposerFoldedField(session: session, model: model, height: ShellMetrics.control)
            } else {
                MailComposerBox(session: session, model: model, navigation: navigation,
                                fullHeight: chrome.fullComposerHeight)
            }
        }
        .onChange(of: folded, initial: true) { _, folded in chrome.setMailComposer(composing: true, boxOpen: !folded) }
        .onDisappear { chrome.setMailComposer(composing: false, boxOpen: false) }
        .onChange(of: chrome.keyboardUp) { wasUp, isUp in
            guard wasUp, !isUp else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))
                if !chrome.keyboardUp, !model.awaitingFocus, !model.hasFocus, !model.format.isPresentingSheet { session.dock(.keyboardHidden) }
            }
        }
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

struct ShellField: View {
    @ObservedObject var search: ShellSearch
    var showsChip = false
    var prompt = ShellWideField.prompt
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: DS.Space.s) {
            #if BANANA_MODULE_PODCASTS
            if showsChip { ShellPlayerChip() }
            #endif
            Image(systemName: "magnifyingglass")
                .font(.body.weight(.medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(prompt, text: $search.text)
                .focused($focused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .accessibilityIdentifier("shell.field")
            if search.mode != .idle {
                Button { search.clear() } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(search.text.isEmpty ? "Close search" : "Clear")
                .accessibilityIdentifier("shell.field.clear")
            }
        }
        .padding(.leading, showsChip ? DS.Space.xs : DS.Space.l)
        .padding(.trailing, DS.Space.m)
        .frame(maxWidth: .infinity, minHeight: ShellMetrics.control)
        .contentShape(Capsule())
        .onTapGesture { focused = true }
        .glassEffect(.regular.interactive(), in: .capsule)
        .onChange(of: search.text) { _, _ in search.textChanged() }
        .onChange(of: focused) { _, now in
            if search.focused != now { search.focused = now }
            if now { ShellChrome.shared.switcherOpen = false }
        }
        .onReceive(search.focusRequests) { focused = $0 }
    }
}

struct ShellSidebarDrawer: View {
    let pages: [ShellPage]
    let current: ShellPage?
    let open: (ShellPage) -> Void
    let bodyPages: [BodyPage]
    let bodyCurrent: BodyPage?
    let openBody: (BodyPage) -> Void
    @ObservedObject private var chrome = ShellChrome.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if chrome.switcherOpen {
            ZStack(alignment: .leading) {
                Color.black.opacity(0.22)
                    .ignoresSafeArea(.container)
                    .onTapGesture(perform: close)
                    .accessibilityLabel("Close sidebar")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier("shell.switcher.dim")
                ShellSidebar(pages: pages, current: current, open: open, dismiss: close,
                             bodyPages: bodyPages, bodyCurrent: bodyCurrent, openBody: openBody)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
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
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { chrome.switcherOpen = false }
    }
}

struct ShellSwitcherOverlay: View {
    let pages: [ShellPage]
    let current: ShellPage?
    let open: (ShellPage) -> Void
    @ObservedObject private var chrome = ShellChrome.shared
    @ObservedObject private var badges = ActionBadges.shared
    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    @ObservedObject private var featureAccess = FeatureAccessStore.shared
    #endif

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        let _ = featureAccess.whatsAppAvailable
        #endif
        if chrome.switcherOpen {
            ZStack(alignment: .bottomLeading) {
                Color.black.opacity(0.22)
                    .ignoresSafeArea()
                    .onTapGesture { close() }
                    .accessibilityLabel("Close pages")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier("shell.switcher.dim")
                VStack(alignment: .leading, spacing: DS.Space.m) {
                    ForEach(pages.reversed()) { page in
                        Button {
                            close()
                            open(page)
                        } label: {
                            HStack(spacing: DS.Space.m) {
                                Image(systemName: page.symbol)
                                    .font(.title3.weight(.medium))
                                    .foregroundStyle(page == current ? DS.Palette.accent : Color.primary)
                                    .frame(width: ShellMetrics.control, height: ShellMetrics.control)
                                    .glassEffect(page == current ? .regular.tint(DS.Palette.accent.opacity(0.25)).interactive()
                                                                 : .regular.interactive(), in: .circle)
                                    .overlay(alignment: .topTrailing) {
                                        ShellBadgeMark(count: ShellBadge.count(page, badges.counts, mail: badges.mailInbox)).offset(x: 4, y: -4)
                                    }
                                Text(page.title)
                                    .font(.body.weight(page == current ? .semibold : .regular))
                                    .foregroundStyle(page == current ? DS.Palette.accent : Color.primary)
                                    .padding(.horizontal, DS.Space.m)
                                    .padding(.vertical, DS.Space.xs + 2)
                                    .glassEffect(.regular, in: .capsule)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(page.title)
                        .accessibilityValue(ShellBadge.spoken(ShellBadge.count(page, badges.counts, mail: badges.mailInbox)) ?? "")
                        .accessibilityAddTraits(page == current ? .isSelected : [])
                        .accessibilityIdentifier("shell.page.\(page.rawValue)")
                    }
                }
                .padding(.leading, ShellMetrics.gutter)
                .padding(.bottom, chrome.barHeight + DS.Space.s)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("shell.switcher.pages")
        }
    }

    private func close() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { chrome.switcherOpen = false }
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
    @ObservedObject private var chrome = ShellChrome.shared

    var body: some View {
        if field.mode != .idle {
            ShellSearchResults(search: ShellSearch.shared, section: section)
                .background(Color(.systemBackground))
                .padding(.top, max(0, headerBottom ?? Self.topRow))
                .padding(.bottom, chrome.barHeight - DS.Space.s)
                .transition(.opacity)
        }
    }
}

#if BANANA_MODULE_PODCASTS
struct ShellPlayerCapsule: View {
    let expand: () -> Void
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var library: PodcastLibrary

    var body: some View {
        let _ = RenderStats.note("ShellPlayerCapsule")
        if let episode = player.currentEpisode {
            let podcast = player.currentPodcastID.flatMap { library.podcast($0) }
            HStack(spacing: DS.Space.m) {
                Button(action: expand) {
                    HStack(spacing: DS.Space.m) {
                        Artwork(url: podcast?.artworkURL, size: 40, fallbackSeed: podcast?.title)
                            .clipShape(RoundedRectangle(cornerRadius: DS.Radius.chip, style: .continuous))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(podcast?.title ?? episode.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text(episode.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(podcast?.title ?? ""), \(episode.title)")
                .accessibilityHint("Opens the player")
                .accessibilityIdentifier("shell.player.open")
                Button { player.togglePlayPause() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                .accessibilityIdentifier("shell.player.play")
                Button {
                    withAnimation(.snappy(duration: 0.25)) { ShellChrome.shared.playerHidden = true }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.body.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Hide player")
                .accessibilityIdentifier("shell.player.hide")
            }
            .tint(.primary)
            .padding(.leading, DS.Space.s)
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
        ZStack {
            Artwork(url: podcast?.artworkURL, size: 34, fallbackSeed: podcast?.title)
                .clipShape(Circle())
            ShellPlaybackRing()
        }
        .frame(width: 42, height: 42)
        .offset(x: drag)
        .opacity(1 - min(0.7, abs(drag) / 80))
        .contentShape(Circle())
        .onTapGesture {
            withAnimation(.snappy(duration: 0.25)) { ShellChrome.shared.playerHidden = false }
        }
        .gesture(DragGesture(minimumDistance: 8)
            .onChanged { drag = min(0, $0.translation.width) }
            .onEnded { value in
                if value.translation.width < -44 || value.predictedEndTranslation.width < -90 {
                    player.stop()
                }
                withAnimation(.snappy) { drag = 0 }
            })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Player, \(player.currentEpisode?.title ?? "")")
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Shows the player")
        .accessibilityAction(named: "Stop playback") { player.stop() }
        .accessibilityIdentifier("shell.player.chip")
    }
}
#endif

#if BANANA_MODULE_PODCASTS
private struct ShellPlaybackRing: View {
    @EnvironmentObject private var clock: PlaybackClock

    var body: some View {
        let fraction = clock.duration > 0 && clock.time.isFinite ? min(1, max(0, clock.time / clock.duration)) : 0
        ZStack {
            Circle().stroke(Color.secondary.opacity(0.25), lineWidth: 3)
            Circle().trim(from: 0, to: fraction)
                .stroke(DS.Palette.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 40, height: 40)
        .accessibilityHidden(true)
    }
}
#endif

extension View {
    func shellPage(bottomBar: Bool) -> some View {
        modifier(ShellPageModifier(bottomBar: bottomBar))
    }
}

private struct ShellPageModifier: ViewModifier {
    let bottomBar: Bool
    func body(content: Content) -> some View {
        content
            .environment(\.bottomBarShell, bottomBar)
            .environment(\.wideShell, !bottomBar)
            .scrollEdgeEffectHidden(bottomBar, for: .bottom)
            .modifier(ShellToastInsetProvider())
            .toolbarVisibility(.hidden, for: .tabBar)
            .background(TabBarHider())
    }
}

private struct TabBarHider: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) { controller.hide() }

    final class Controller: UIViewController {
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
            if !tabs.isTabBarHidden { tabs.setTabBarHidden(true, animated: false) }
            if !tabs.sidebar.isHidden { tabs.sidebar.isHidden = true }
        }
    }
}
private struct ShellToastInsetProvider: ViewModifier {
    @ObservedObject private var chrome = ShellChrome.shared

    func body(content: Content) -> some View {
        content.environment(\.toastBottomInset, CGFloat(ShellToastInset.bottom(
            footerHeight: Double(chrome.footerHeight), noticeHeight: Double(chrome.skipNoticeHeight))))
    }
}

#endif
