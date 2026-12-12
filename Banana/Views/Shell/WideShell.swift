import Combine
import SwiftUI

extension EnvironmentValues {
    @Entry var showsWorkspaceChat = false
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
                .background(Capsule().fill(Color.red))
                .fixedSize()
                .accessibilityHidden(true)
        }
    }
}

@MainActor @Observable
final class ShellCalendarScope {
    static let shared = ShellCalendarScope()

    struct Account: Equatable, Identifiable {
        let id: String
        let calendarIDs: Set<String>
    }

    private(set) var accounts: [Account] = []
    private(set) var selected: String?
    private(set) var calendarIDs: Set<String>?
    @ObservationIgnored private var observation: AnyCancellable?

    private init() {
        observation = GoogleCalendarService.shared.$calendars.sink { [weak self] calendars in
            guard let self else { return }
            let groups = Dictionary(grouping: calendars.filter { !$0.isDeleted && !$0.isHidden }) {
                $0.accountEmail.lowercased()
            }
            let next = groups.keys.filter { !$0.isEmpty }.sorted().map { account in
                Account(id: account, calendarIDs: Set(groups[account, default: []].map {
                    GoogleCalendarService.calendarInfoID($0.id)
                }))
            }
            if accounts != next { accounts = next }
            select(selected)
        }
    }

    func select(_ id: String?) {
        let account = accounts.first { $0.id == id }
        if selected != account?.id { selected = account?.id }
        if calendarIDs != account?.calendarIDs { calendarIDs = account?.calendarIDs }
    }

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
                    pageButton(page)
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
                    .foregroundStyle(DS.Palette.accent)
                    .frame(width: 18)
                Text(title)
                    .font(.subheadline.weight(selected ? .semibold : .regular))
                    .lineLimit(1)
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
    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    @ObservedObject private var mobileWhatsApp = MobileWhatsApp.shared
    #endif
    #endif

    var body: some View {
        VStack(spacing: 2) {
            #if !os(macOS)
            #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
            if featureAccess.whatsAppAvailable {
                mobileSourceMenu
            } else {
                mobileAccountPicker
            }
            #else
            mobileAccountPicker
            #endif
            #endif
            ForEach(MailPlacesModel.all.filter { availableMailboxes.contains($0.mailbox) }) { place in
                ShellSidebar.row(place.title, symbol: place.symbol, selected: active && isSelected(place.mailbox), contextual: true) {
                    show(place.mailbox, account: navigation.scope.account)
                    dismiss()
                }
                .accessibilityIdentifier("shell.mail.\(place.mailbox.rawValue)")
            }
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

    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    private var mobileSourceTitle: String {
        controller.accountScope.title(email: controller.emailAccount.map(displayName(for:)))
    }

    private var mobileSourceSymbol: String {
        switch controller.accountScope {
        case .all: "tray.2"
        case .email: controller.emailAccount == nil ? "envelope" : "person.crop.circle"
        case .whatsApp: "bubble.left.and.bubble.right"
        }
    }

    private func displayName(for id: String) -> String {
        guard let name = accounts.first(where: { $0.id == id })?.shortName, !name.isEmpty else { return id }
        return name
    }

    private var mobileSourceMenu: some View {
        Menu {
            Button {
                controller.accountScope = .all
                controller.emailAccount = nil
                switchScope(compatibleWith: [.inbox, .starred, .snoozed, .sent, .drafts])
            } label: {
                Label("All accounts", systemImage: controller.accountScope == .all ? "checkmark" : "tray.2")
            }
            Divider()
            Button {
                controller.accountScope = .email
                controller.emailAccount = nil
                switchScope(compatibleWith: [.inbox, .starred, .snoozed, .sent, .drafts])
            } label: {
                Label("All Mail", systemImage: controller.accountScope == .email && controller.emailAccount == nil ? "checkmark" : "envelope")
            }
            ForEach(accounts) { account in
                let selected = controller.accountScope == .email && controller.emailAccount?.lowercased() == account.id.lowercased()
                Button {
                    controller.accountScope = .email
                    controller.emailAccount = account.id
                    switchScope(compatibleWith: [.inbox, .starred, .snoozed, .sent, .drafts])
                } label: {
                    Label(displayName(for: account.id), systemImage: selected ? "checkmark" : "person.crop.circle")
                }
            }
            Divider()
            if mobileWhatsApp.isLinked {
                Button {
                    controller.accountScope = .whatsApp
                    controller.emailAccount = nil
                    switchScope(compatibleWith: [.inbox, .snoozed, .drafts])
                } label: {
                    Label("WhatsApp", systemImage: controller.accountScope == .whatsApp ? "checkmark" : "bubble.left.and.bubble.right")
                }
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
                Image(systemName: mobileSourceSymbol)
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
    }

    private func switchScope(compatibleWith allowed: [MailMailbox]) {
        let current = navigation.scope.mailbox ?? .inbox
        let mailbox = allowed.contains(current) ? current : .inbox
        let filters = mailbox == .inbox ? navigation.scope.filters : []
        session.switchTo(MailScope(place: .mailbox(mailbox), filters: filters, account: nil))
        open()
        dismiss()
    }
    #endif
    #endif

    private func isSelected(_ mailbox: MailMailbox) -> Bool {
        navigation.scope.mailbox == mailbox
    }

    private var availableMailboxes: [MailMailbox] {
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        if featureAccess.whatsAppAvailable, controller.accountScope == .whatsApp { return [.inbox, .snoozed, .drafts] }
        #endif
        return [.inbox, .starred, .snoozed, .sent, .drafts]
    }

    private func show(_ mailbox: MailMailbox, account: String?) {
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        if featureAccess.whatsAppAvailable,
           mailbox != .inbox && mailbox != .snoozed && mailbox != .drafts && controller.accountScope == .whatsApp {
            controller.accountScope = .email
        }
        #endif
        session.switchTo(MailScope(place: .mailbox(mailbox), account: account))
        open()
    }
}
#endif

struct ShellRailToggle: View {
    @AppStorage(ShellRailVisibility.key) private var shown = true

    var body: some View {
        Button { withAnimation(.snappy) { shown.toggle() } } label: {
            Image(systemName: "sidebar.leading")
        }
        #if os(iOS)
        .keyboardShortcut("s", modifiers: [.control, .command])
        #endif
        .help(shown ? "Hide Sidebar" : "Show Sidebar")
        .accessibilityLabel(shown ? "Hide sidebar" : "Show sidebar")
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
    #else
    private let height: CGFloat = 36
    private let target: CGFloat = 30
    #endif

    private var prompt: String { ShellAssistant.isAvailable ? "Search or ask" : "Search" }
    private var hasQuery: Bool { search.mode == .results }
    private var isChatOpen: Bool { chatOpen || workspaceChat }

    var body: some View {
        HStack(spacing: 0) {
            #if os(iOS) && BANANA_MODULE_PODCASTS
            if showsChip {
                ShellPlayerChip().padding(.leading, 5)
            }
            #endif
            HStack(spacing: 6) {
                if !showsChip {
                    Image(systemName: "magnifyingglass")
                        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                        .foregroundStyle(Color.primary.opacity(0.6))
                        .accessibilityHidden(true)
                }
                TextField(prompt, text: $search.text, prompt: Text(""))
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("shell.field")
                    .overlay(alignment: .leading) {
                        if search.text.isEmpty {
                            ViewThatFits(in: .horizontal) {
                                Text(prompt).font(.footnote).fixedSize()
                                Text("Search").font(.subheadline).fixedSize()
                                if showsChip {
                                    Image(systemName: "magnifyingglass").font(.body).fixedSize()
                                }
                                Color.clear.frame(width: 0, height: 1)
                            }
                            .foregroundStyle(.secondary)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        }
                    }
                    .onSubmit { search.submitSearch() }
                    #if os(macOS)
                    .onExitCommand { search.clear() }
                    #endif
            }
            .padding(.leading, showsChip ? 5 : 12)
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
            if ShellAssistant.isAvailable {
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
                        .overlay(alignment: .topTrailing) {
                            Image(systemName: "sparkle")
                                .font(.system(size: target * 0.23))
                                .foregroundStyle(.white)
                                .padding(target * 0.11)
                        }
                } else {
                    Image(systemName: "sparkles")
                        .font(.system(size: target * 0.54, weight: .medium))
                        .foregroundStyle(DS.Palette.accent)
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
    @AppStorage(ShellRailVisibility.key) private var railShown = true
    #endif
    @ObservedObject private var field = ShellSearch.shared.fieldMode

    var body: some View {
        if field.mode != .idle {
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
