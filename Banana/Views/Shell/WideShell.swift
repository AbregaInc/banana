import Combine
import SwiftUI

@MainActor @Observable
final class PlanEditPreview {
    private var owner: UUID?
    private(set) var slot: CalendarEditSlot?
    private(set) var focus: CalendarGridFocus?

    func show(_ next: CalendarEditSlot?, from editor: UUID) {
        guard next != nil || owner == editor else { return }
        owner = next == nil ? nil : editor
        if next?.start != slot?.start || next?.eventID != slot?.eventID {
            focus = next.map { CalendarGridFocus(time: $0.start, itemID: $0.eventID) }
        }
        slot = next
    }
}

struct PlanRailPeek {
    let presented: Binding<Bool>
    let sidebar: @MainActor () -> AnyView
}

extension EnvironmentValues {
    @Entry var planRailPeek: PlanRailPeek?
    @Entry var planPanelOccupied = false
    @Entry var inspectedPlanID: String?
    @Entry var planEditPreview: PlanEditPreview?
    @Entry var planEditorPresented: Binding<Bool>?
    @Entry var showsWorkspaceChat = false
}

struct PlanGutterWidth: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct PlanPanelSizer: ViewModifier {
    let railShown: Bool
    let inspector: Double
    @Binding var layout: PlanPanelLayout
    @AppStorage(PlanPanelLayout.pinKey) private var pinned = false
    @AppStorage("planMode") private var mode: PlanMode = .day
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var width: CGFloat = 0
    @State private var gutter: CGFloat = 0
    @State private var editing = false
    @State private var editPreview = PlanEditPreview()
    #if os(macOS)
    @AppStorage("macWeekSpan") private var span: MacWeekSpan = .sevenDays
    private var weekDays: Int { span.rawValue }
    #else
    private var weekDays: Int { 7 }
    #endif

    func body(content: Content) -> some View {
        let fit = PlanPanelLayout.choose(
            width: Double(width), days: mode == .day ? 1 : weekDays,
            rail: railShown ? Double(ShellSidebar.width) : 0, inspector: inspector,
            gutter: Double(gutter), pinned: pinned, accessibilityText: typeSize.isAccessibilitySize)
        content
            .environment(\.planEditorPresented, $editing)
            .environment(\.planEditPreview, editPreview)
            .onPreferenceChange(PlanGutterWidth.self) { gutter = $0 }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .onChange(of: editing || width <= 0 ? nil : fit, initial: true) { _, next in
                if let next, next != layout { layout = next }
            }
    }
}

struct ShellBadgeMark: View {
    let count: Int

    var body: some View {
        if let text = ShellBadge.text(count) {
            Text(text)
                .font(.caption2.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .frame(minWidth: 18, minHeight: 18)
                .background(Color.red, in: Capsule())
                .fixedSize()
                .accessibilityHidden(true)
        }
    }
}

extension ShellCalendarScope {
    static let shared = ShellCalendarScope(
        calendars: GoogleCalendarService.shared.calendars,
        changes: GoogleCalendarService.shared.$calendars.dropFirst())

    static func visible(_ occurrences: [Occurrence], in calendarIDs: Set<String>?) -> [Occurrence] {
        guard let calendarIDs else { return occurrences }
        return occurrences.filter {
            ShellCalendarRules.includes($0.meeting?.calendarID, alsoOn: $0.meeting?.alsoOnCalendarIDs ?? [], in: calendarIDs)
        }
    }
}

struct ShellSidebar: View {
    let pages: [ShellPage]
    let current: ShellPage?
    let open: (ShellPage) -> Void
    var dismiss: () -> Void = {}
    var bodyPages: [BodyPage] = []
    var bodyCurrent: BodyPage? = nil
    var openBody: (BodyPage) -> Void = { _ in }
    var allowsPlanPin = false
    @AppStorage(PlanPanelLayout.pinKey) private var pinned = false
    @ObservedObject private var badges = ActionBadges.shared
    @SceneStorage("shell.sidebar.planExpanded") private var planExpanded = true
    private let scope = ShellCalendarScope.shared
    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    @ObservedObject private var featureAccess = FeatureAccessStore.shared
    #endif

    #if os(macOS)
    static let width = CGFloat(ShellLayout.macRailColumn)
    private static let rowHeight: CGFloat = 30
    #else
    static let width = CGFloat(ShellLayout.railColumn)
    private static let rowHeight: CGFloat = 44
    #endif

    var body: some View {
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        let _ = featureAccess.whatsAppAvailable
        #endif
        ScrollView {
            VStack(spacing: 2) {
                ForEach(pages) { page in
                    if allowsPlanPin && current == .plan && page == .plan {
                        HStack(spacing: 0) {
                            pageButton(page)
                            Button { pinned.toggle() } label: {
                                Image(systemName: pinned ? "pin.fill" : "pin")
                                    .font(.subheadline)
                                    .foregroundStyle(pinned ? Color.primary : Color.secondary)
                                    .frame(width: Self.rowHeight, height: Self.rowHeight)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(pinned ? "Unpin sidebar" : "Pin sidebar")
                            .accessibilityHint("Keep the sidebar visible when opening event details")
                            .accessibilityIdentifier("plan.sidebar.pin")
                            .help(pinned ? "Unpin sidebar" : "Keep sidebar open with event details")
                        }
                    } else {
                        pageButton(page)
                    }
                }
                contextRows
            }
            .padding(.horizontal, DS.Space.s)
            .padding(.vertical, DS.Space.m)
        }
        .frame(width: Self.width)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shell.rail")
    }

    @ViewBuilder private var contextRows: some View {
        if current == .plan, !scope.accounts.isEmpty {
            Divider().padding(.vertical, DS.Space.s)
            Button {
                planExpanded.toggle()
            } label: {
                HStack {
                    Text("Calendars")
                    Spacer(minLength: 0)
                    Image(systemName: planExpanded ? "chevron.down" : "chevron.forward")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, DS.Space.s)
                .frame(minHeight: Self.rowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(planExpanded ? "Expanded" : "Collapsed")
            .accessibilityIdentifier("shell.expand.plan")
            if planExpanded { planAccounts }
        } else if current == .body, bodyPages.count > 1 {
            Divider().padding(.vertical, DS.Space.s)
            groupTitle("Body")
            ForEach(bodyPages, id: \.self) { bodyRow($0) }
        }
        #if BANANA_UNRELEASED
        if current == .mail {
            Divider().padding(.vertical, DS.Space.s)
            groupTitle("Mailboxes")
            ShellSidebarMail(active: true, open: { open(.mail) }, dismiss: dismiss)
        }
        #endif
    }

    private func groupTitle(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, DS.Space.s)
            .padding(.vertical, DS.Space.xs)
            .accessibilityAddTraits(.isHeader)
    }

    private func bodyRow(_ page: BodyPage) -> some View {
        let symbol: String
        let count: Int
        switch page {
        case .workouts: (symbol, count) = (AppSection.workouts.outlineSymbol, 0)
        case .food: (symbol, count) = (AppSection.nutrition.outlineSymbol, badges.counts.food)
        case .taken: (symbol, count) = ("pills", badges.counts.taken)
        }
        return Self.row(page.rawValue, symbol: symbol, selected: bodyCurrent == page, count: count, contextual: true) {
            openBody(page)
            dismiss()
        }
        .accessibilityIdentifier("shell.body.\(page.rawValue.lowercased())")
    }

    private var planAccounts: some View {
        VStack(spacing: 2) {
            calendarAccount(nil)
            ForEach(scope.accounts) { account in calendarAccount(account.id) }
        }
    }

    private func calendarAccount(_ account: String?) -> some View {
        Self.row(account ?? "All calendars", symbol: account == nil ? "calendar" : "person.crop.circle",
                 selected: current == .plan && scope.selected == account, contextual: true) {
            scope.select(account)
            open(.plan)
            dismiss()
        }
        .help(account ?? "All calendars")
        .accessibilityIdentifier(account == nil ? "shell.calendar.all" : "shell.calendar.account")
    }

    private func pageButton(_ page: ShellPage) -> some View {
        let selected = current == page
        let count = ShellBadge.count(page, badges.counts, mail: badges.mailInbox)
        return Self.row(page.title, symbol: page.symbol, selected: selected, count: count) {
            open(page)
            dismiss()
        }
        .accessibilityIdentifier("shell.page.\(page.rawValue)")
    }

    static func row(_ title: String, symbol: String, selected: Bool, count: Int = 0, contextual: Bool = false,
                    action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: DS.Space.s) {
                Image(systemName: symbol)
                    .font(.subheadline)
                    #if os(iOS)
                    .foregroundStyle(selected ? DS.Palette.accent : DS.Palette.quietText)
                    #else
                    .foregroundStyle(DS.Palette.accent)
                    #endif
                    .frame(width: 18)
                Text(title)
                    .font(.subheadline.weight(selected ? .semibold : .regular))
                    .lineLimit(contextual ? nil : 1)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                ShellBadgeMark(count: count)
            }
            .padding(.horizontal, DS.Space.s)
            .frame(minHeight: Self.rowHeight)
            .foregroundStyle(.primary)
            .background(DS.Palette.accent.opacity(selected ? DS.Tint.soft * (contextual ? 0.65 : 1) : 0),
                        in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(ShellBadge.spoken(count) ?? "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

#if BANANA_UNRELEASED
private struct ShellSidebarMail: View {
    let active: Bool
    let open: () -> Void
    let dismiss: () -> Void
    @ObservedObject private var application = MailApplication.shared

    var body: some View {
        if let session = application.session {
            ShellSidebarMailPlaces(session: session, navigation: session.navigation, active: active, open: open, dismiss: dismiss)
        } else if application.failed {
            Button("Retry Mail") { application.start() }
        } else {
            ProgressView().controlSize(.small).padding(DS.Space.s)
                .task { application.start() }
        }
    }
}

private struct ShellSidebarMailPlaces: View {
    let session: MailSession
    @ObservedObject var navigation: MailNavigation
    let active: Bool
    let open: () -> Void
    let dismiss: () -> Void
    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    @ObservedObject private var featureAccess = FeatureAccessStore.shared
    @ObservedObject private var controller = MessagesInboxController.shared
    #endif
    #if !os(macOS)
    @State private var accounts: [MailAccount] = []
    @State private var observation: MailObservation?
    #endif

    var body: some View {
        VStack(spacing: 2) {
            #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
            if featureAccess.whatsAppAvailable {
                #if os(macOS)
                MacMailSourceMenu(session: session, scope: navigation.scope)
                #else
                MessagesSourceMenu(session: session, navigation: navigation, open: open, dismiss: dismiss)
                #endif
                ForEach(controller.selection.folders, id: \.self) { folder in
                    let selected = MessagesFolder(navigation.scope, lane: controller.lane) == folder
                    ShellSidebar.row(folder.title(for: controller.accountScope), symbol: folder.symbol,
                                     selected: active && selected, contextual: true) {
                        session.showMessagesFolder(folder)
                        open()
                        dismiss()
                    }
                    .accessibilityIdentifier("shell.mail." + folder.identifier)
                }
            } else {
                mailFolders
            }
            #else
            mailFolders
            #endif
        }
        #if !os(macOS)
        .onAppear {
            observation = session.source.observeAccounts { new in
                let usable = new.filter { $0.state != .notConnected }
                if accounts != usable { accounts = usable }
            }
        }
        .onDisappear {
            observation?.cancel()
            observation = nil
        }
        #endif
    }

    #if !os(macOS)
    @ViewBuilder private var mobileAccountPicker: some View {
        if !accounts.isEmpty {
            Picker("Account", selection: Binding(
                get: { accounts.contains { $0.id == navigation.scope.account } ? navigation.scope.account : nil },
                set: { account in
                    show(navigation.scope.mailbox ?? .inbox, account: account)
                }
            )) {
                Text("All accounts").tag(nil as String?)
                ForEach(accounts) { account in
                    Text(account.shortName.isEmpty ? account.id : account.shortName).tag(Optional(account.id))
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("shell.mail.account")
        }
    }

    #endif

    @ViewBuilder private var mailFolders: some View {
        #if !os(macOS)
        mobileAccountPicker
        #endif
        ForEach(MailPlacesModel.all.filter { [.inbox, .starred, .snoozed, .sent, .drafts].contains($0.mailbox) }) { place in
            ShellSidebar.row(place.title, symbol: place.symbol, selected: active && navigation.scope.mailbox == place.mailbox, contextual: true) {
                show(place.mailbox, account: navigation.scope.account)
                dismiss()
            }
            .accessibilityIdentifier("shell.mail.\(place.mailbox.rawValue)")
        }
    }

    private func show(_ mailbox: MailMailbox, account: String?) {
        session.switchTo(MailScope(place: .mailbox(mailbox), account: account))
        open()
    }
}

#if os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
struct MessagesSourceMenu: View {
    let session: MailSession
    @ObservedObject var navigation: MailNavigation
    var open: () -> Void = {}
    var dismiss: () -> Void = {}
    @ObservedObject private var controller = MessagesInboxController.shared
    @ObservedObject private var mobileWhatsApp = MobileWhatsApp.shared
    @State private var accounts: [MailAccount] = []
    @State private var observation: MailObservation?

    private var mobileSourceTitle: String {
        controller.accountScope.title(email: controller.emailAccount.map(displayName(for:)))
    }

    private func displayName(for id: String) -> String {
        guard let name = accounts.first(where: { $0.id == id })?.shortName, !name.isEmpty else { return id }
        return name
    }

    var body: some View {
        Menu {
            MessagesAccountMenuItems(session: session, scope: navigation.scope, accounts: accounts, linked: mobileWhatsApp.isLinked) {
                open()
                dismiss()
            }
            if !mobileWhatsApp.directSessionLinked {
                Button {
                    mobileWhatsApp.setup = true
                    dismiss()
                } label: {
                    Label("Link WhatsApp", systemImage: "qrcode")
                }
            }
        } label: {
            HStack(spacing: DS.Space.s) {
                Image(systemName: controller.selection.symbol)
                    .font(.subheadline)
                    .foregroundStyle(DS.Palette.accent)
                    .frame(width: 18)
                Text(mobileSourceTitle)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, DS.Space.s)
            .frame(minHeight: 36)
            .contentShape(Rectangle())
        }
        .tint(.primary)
        .accessibilityLabel("Account")
        .accessibilityIdentifier("shell.mail.account")
        .onAppear {
            observation = session.source.observeAccounts { new in
                let usable = new.filter { $0.state != .notConnected }
                if accounts != usable { accounts = usable }
            }
        }
        .onDisappear {
            observation?.cancel()
            observation = nil
        }
    }
}
#endif
#endif

struct ShellRailToggle: View {
    @Environment(\.planRailPeek) private var peek
    #if os(macOS)
    @Binding var shown: Bool
    #else
    @AppStorage(ShellRailVisibility.key) private var shown = true
    #endif

    var body: some View {
        let visible = shown && peek == nil
        Button {
            if let peek { peek.presented.wrappedValue.toggle() }
            else { withAnimation(.snappy) { shown.toggle() } }
        } label: {
            Image(systemName: "sidebar.leading")
        }
        #if os(iOS)
        .keyboardShortcut("s", modifiers: [.control, .command])
        #endif
        .popover(isPresented: peek?.presented ?? .constant(false)) {
            if let peek {
                peek.sidebar()
                    .frame(width: ShellSidebar.width, height: 500)
            }
        }
        .help(visible ? "Hide Sidebar" : "Show Sidebar")
        .accessibilityLabel(visible ? "Hide sidebar" : "Show sidebar")
        .accessibilityIdentifier("shell.railToggle")
    }
}

#if os(iOS)
struct PadPlanDetailsButton: View {
    @ObservedObject private var chrome = PageChrome.shared

    var body: some View {
        let shown = chrome.workspacePanel == .details
        Button {
            chrome.workspacePanel = shown ? nil : .details
        } label: {
            Label("Details", systemImage: shown ? "info.circle.fill" : "info.circle")
        }
        .labelStyle(.iconOnly)
        .accessibilityLabel(shown ? "Hide details" : "Show details")
        .accessibilityIdentifier("shell.details")
    }
}

struct ShellToolbarField: View {
    var body: some View {
        ShellWideField(search: .shared)
            .frame(minWidth: 136, idealWidth: 320, maxWidth: 560)
    }
}
#endif

struct ShellWideField: View {
    @ObservedObject var search: ShellSearch
    var toggleChat: (() -> Void)? = nil
    var chatOpen = false

    var body: some View {
        #if os(iOS)
        ShellField(search: search, showsChip: false, toolbar: true)
        #else
        ShellField(search: search, toggleChat: toggleChat, chatOpen: chatOpen)
        #endif
    }
}

struct ShellField: View {
    @ObservedObject var search: ShellSearch
    var showsChip = false
    var toolbar = false
    var toggleChat: (() -> Void)? = nil
    var chatOpen = false
    @FocusState private var focused: Bool
    @Environment(\.showsWorkspaceChat) private var workspaceChat

    #if os(iOS)
    private var height: CGFloat { toolbar ? 44 : 52 }
    private let target: CGFloat = 44
    private var logoPlacement: BananaControlPlacement { toolbar ? .topTrailing : .bottomTrailing }
    private let logoSize: CGFloat = 30
    #else
    private let height: CGFloat = 36
    private let target: CGFloat = 30
    private let logoPlacement: BananaControlPlacement = .topTrailing
    private let logoSize: CGFloat = 22
    #endif

    private var prompt: String { search.page?.prompt ?? (ShellAssistant.isAvailable ? "Search or ask" : "Search") }
    private var hasQuery: Bool { search.mode.asks }
    private var isChatOpen: Bool { chatOpen || workspaceChat }

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    .foregroundStyle(Color.primary.opacity(0.6))
                    .accessibilityHidden(true)
                TextField(prompt, text: $search.text, prompt: Text(""))
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .accessibilityLabel(prompt)
                    .accessibilityIdentifier("shell.field")
                    .overlay(alignment: .leading) {
                        if search.text.isEmpty {
                            ViewThatFits(in: .horizontal) {
                                Text(prompt).fixedSize()
                                Text("Search").fixedSize()
                                Color.clear.frame(width: 0, height: 1)
                            }
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        }
                    }
                    .onSubmit { search.submitSearch() }
                    .onKeyPress(.downArrow) {
                        search.moveSelection(.down) ? .handled : .ignored
                    }
                    .onKeyPress(.upArrow) {
                        search.moveSelection(.up) ? .handled : .ignored
                    }
                    #if os(macOS)
                    .onExitCommand { search.clear() }
                    #else
                    .onKeyPress(.escape) {
                        guard search.mode != .idle else { return .ignored }
                        search.clear()
                        return .handled
                    }
                    #endif
            }
            .padding(.leading, 12)
            .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { focused = true }
            if search.mode != .idle {
                Button { search.clear() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Color.primary.opacity(0.6))
                        .frame(width: target, height: target)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(search.text.isEmpty ? "Close search" : "Clear")
                .accessibilityIdentifier("shell.field.clear")
            }
            #if os(iOS) && BANANA_MODULE_PODCASTS
            if showsChip {
                ShellPlayerChip().padding(.trailing, 2)
            }
            #endif
            if ShellAssistant.isAvailable {
                if search.mode.hidesSideButtons {
                    ShellDesktopLinkIndicator(font: .footnote, trailingPadding: 4, triggersProbe: true)
                }
                assistantButton
            }
        }
        .padding(.trailing, 4)
        .frame(minHeight: height)
        #if os(macOS)
        .background(Color.primary.opacity(0.05), in: Capsule())
        #endif
        .glassEffect(.regular, in: .capsule)
        .onAppear { if search.focused { focused = true } }
        .onChange(of: focused) { _, now in
            if search.focused != now { search.focused = now }
            #if os(iOS)
            if now { ShellChrome.shared.switcherOpen = false }
            #endif
        }
        .onReceive(search.focusRequests) { focused = $0 }
    }

    private var assistantButton: some View {
        let label = hasQuery ? "Ask Banana" : isChatOpen ? "Hide chat" : "Ask Banana"
        return Button {
            if hasQuery {
                search.ask(submit: true)
            } else {
                if search.mode != .idle { search.clear() }
                #if os(iOS)
                ShellChrome.shared.switcherOpen = false
                if isChatOpen { PageChrome.shared.showAssistant = false }
                else { ShellAssistant.open() }
                #else
                if let toggleChat { toggleChat() } else { ShellAssistant.open() }
                #endif
            }
        } label: {
            Group {
                if hasQuery {
                    Image(systemName: "arrow.up")
                        .font(.system(size: target * 0.42, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: target - 6, height: target - 6)
                        .background(DS.Palette.accent, in: Circle())
                } else {
                    BananaAIIcon(placement: focused ? .trailing : logoPlacement, size: logoSize)
                        .frame(width: target - 4, height: target - 4)
                        .background(DS.Palette.accent.opacity(isChatOpen ? 0.15 : 0), in: Circle())
                }
            }
            .frame(width: target, height: target)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(hasQuery ? "shell.ask" : "shell.ai")
        .help(label)
        .keyboardShortcut(hasQuery ? KeyboardShortcut(.return, modifiers: .command) : nil)
    }
}

extension View {
    func shellDetailToolbar() -> some View {
        modifier(ShellDetailToolbar())
    }
}

private struct ShellDetailToolbar: ViewModifier {
    @Environment(\.wideShell) private var wideShell

    func body(content: Content) -> some View {
        #if os(iOS)
        content.toolbar {
            if wideShell {
                ToolbarItem(placement: .topBarTrailing) { ShellToolbarField() }
                    .sharedBackgroundVisibility(.hidden)
            }
        }
        #else
        content
        #endif
    }
}

struct ShellWideResults: View {
    let section: AppSection
    #if os(macOS)
    let railShown: Bool
    #endif
    @ObservedObject private var field = ShellSearch.shared.fieldMode

    var body: some View {
        if field.mode.showsResults {
            ZStack(alignment: .top) {
                Color.black.opacity(0.0001)
                    .onTapGesture { ShellSearch.shared.clear() }
                    .accessibilityHidden(true)
                ShellSearchResults(search: ShellSearch.shared, section: section, fitsContent: true)
                    .frame(maxWidth: 510)
                    .background(DS.Palette.page, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
                    .clipShape(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
                    .shadow(color: .black.opacity(0.18), radius: 18, y: 8)
                    #if os(iOS)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 70)
                    #else
                    .padding(.trailing, railShown ? ShellLayout.macRailColumn : 0)
                    #endif
                    .padding(.top, DS.Space.s)
                    .padding(.horizontal, DS.Space.l)
            }
        }
    }
}
