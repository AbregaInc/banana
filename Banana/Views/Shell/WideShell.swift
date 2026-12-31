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
    var layoutWithRail: Binding<PlanPanelLayout>? = nil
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
        let days = mode == .day ? 1 : weekDays
        let fit = PlanPanelLayout.choose(
            width: Double(width), days: days,
            rail: railShown ? Double(ShellSidebar.width) : 0, inspector: inspector,
            gutter: Double(gutter), pinned: pinned, accessibilityText: typeSize.isAccessibilitySize)
        let fitWithRail = PlanPanelLayout.choose(
            width: Double(width), days: days,
            rail: Double(ShellSidebar.width), inspector: inspector,
            gutter: Double(gutter), pinned: pinned, accessibilityText: typeSize.isAccessibilitySize)
        content
            .environment(\.planEditorPresented, $editing)
            .environment(\.planEditPreview, editPreview)
            .onPreferenceChange(PlanGutterWidth.self) { gutter = $0 }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .onChange(of: editing || width <= 0 ? nil : fit, initial: true) { _, next in
                if let next, next != layout { layout = next }
            }
            .onChange(of: editing || width <= 0 ? nil : fitWithRail, initial: true) { _, next in
                if let next, let layoutWithRail, next != layoutWithRail.wrappedValue {
                    layoutWithRail.wrappedValue = next
                }
            }
    }
}

struct ShellBadgeMark: View {
    let count: Int

    var body: some View {
        if let text = ShellBadge.text(count) {
            #if os(macOS)
            Text(text)
                .font(.caption.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize()
                .accessibilityHidden(true)
            #else
            Text(text)
                .font(.caption2.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .frame(minWidth: 18, minHeight: 18)
                .background(Color(red: 0.78, green: 0.14, blue: 0.17), in: Capsule())
                .fixedSize()
                .accessibilityHidden(true)
            #endif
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
    @Environment(\.colorScheme) private var colorScheme
    private let scope = ShellCalendarScope.shared
    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    @ObservedObject private var featureAccess = FeatureAccessStore.shared
    #endif

    #if os(macOS)
    static let width = CGFloat(ShellLayout.macRailColumn)
    private static let rowHeight: CGFloat = 28
    #else
    static let width = CGFloat(ShellLayout.railColumn)
    private static let rowHeight: CGFloat = 44
    #endif

    private var hasContextualSelection: Bool {
        if current == .plan, !scope.accounts.isEmpty { return true }
        if current == .food, bodyPages.count > 1 { return true }
        #if BANANA_UNRELEASED
        if current == .mail { return true }
        #endif
        return false
    }

    var body: some View {
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        let _ = featureAccess.whatsAppAvailable
        #endif
        ScrollView {
            VStack(spacing: 2) {
                #if os(macOS)
                if pages.count == 2 || pages.count == 3 {
                    MacWorkspaceSwitcher(
                        pages: pages,
                        current: current,
                        badges: badges,
                        allowsPlanPin: allowsPlanPin,
                        pinned: $pinned,
                        open: { page in open(page); dismiss() }
                    )
                } else {
                    ForEach(pages) { page in
                        pageButton(page, muteSelection: hasContextualSelection)
                    }
                }
                #else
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
                #endif
                contextRows
            }
            #if os(macOS)
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
            #else
            .padding(.horizontal, DS.Space.s)
            .padding(.vertical, DS.Space.m)
            #endif
        }
        .frame(width: Self.width)
        #if os(macOS)
        .background(sidebarSurface.ignoresSafeArea(.container, edges: .top))
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shell.rail")
    }

    #if os(macOS)
    private var sidebarSurface: Color {
        colorScheme == .dark ? Color(white: 0.105) : Color(white: 0.955)
    }
    #endif

    @ViewBuilder private var contextRows: some View {
        if current == .plan, !scope.accounts.isEmpty {
            sectionSpacer
            Button {
                withAnimation(.snappy(duration: 0.18)) { planExpanded.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Text("Calendars")
                    Spacer(minLength: 0)
                    Image(systemName: planExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, DS.Space.s)
                .frame(minHeight: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(planExpanded ? "Expanded" : "Collapsed")
            .accessibilityIdentifier("shell.expand.plan")
            if planExpanded { planAccounts }
        } else if current == .food, bodyPages.count > 1 {
            sectionSpacer
            groupTitle("Food")
            ForEach(bodyPages, id: \.self) { bodyRow($0) }
        }
        #if BANANA_UNRELEASED
        if current == .mail {
            sectionSpacer
            #if !os(macOS)
            groupTitle("Mailboxes")
            #endif
            ShellSidebarMail(active: true, open: { open(.mail) }, dismiss: dismiss)
        }
        #endif
    }

    @ViewBuilder private var sectionSpacer: some View {
        #if os(macOS)
        Spacer().frame(height: 14)
        #else
        Divider().padding(.vertical, DS.Space.s)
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
            Self.row("All calendars", symbol: "square.grid.2x2",
                     selected: current == .plan && scope.selected == nil, contextual: true) {
                scope.select(nil)
                open(.plan)
                dismiss()
            }
            .help("All calendars")
            .accessibilityIdentifier("shell.calendar.all")

            ForEach(scope.accounts) { account in
                ShellSidebarRow(
                    title: account.id,
                    selected: current == .plan && scope.selected == account.id,
                    count: 0,
                    contextual: true,
                    rowHeight: Self.rowHeight,
                    leading: {
                        Circle()
                            .fill(Self.calendarAccountColor(for: account, colorScheme: colorScheme))
                            .overlay {
                                Circle()
                                    .strokeBorder(
                                        colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.16),
                                        lineWidth: 0.5
                                    )
                            }
                            .frame(width: 8, height: 8)
                            .frame(width: 18)
                    },
                    action: {
                        scope.select(account.id)
                        open(.plan)
                        dismiss()
                    }
                )
                .help(account.id)
                .accessibilityIdentifier("shell.calendar.account")
            }
        }
    }

    private static func calendarAccountColor(for account: ShellCalendarScope.Account, colorScheme: ColorScheme) -> Color {
        if let hex = account.colorHexes.first, let parsed = Self.parseHexColor(hex, colorScheme: colorScheme) {
            return parsed
        }
        let palette: [Color] = [.blue, .green, .orange, .purple, .pink, .teal, .indigo]
        let hash = account.id.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
        return palette[abs(hash) % palette.count]
    }

    private static func parseHexColor(_ raw: String, colorScheme: ColorScheme) -> Color? {
        let hex = raw.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard hex.count == 6, let value = UInt64(hex, radix: 16) else { return nil }
        let r = CGFloat((value >> 16) & 0xFF) / 255
        let g = CGFloat((value >> 8) & 0xFF) / 255
        let b = CGFloat(value & 0xFF) / 255
        #if os(macOS)
        if colorScheme == .light,
           let srgb = NSColor(srgbRed: r, green: g, blue: b, alpha: 1).usingColorSpace(.sRGB) {
            var h: CGFloat = 0, s: CGFloat = 0, br: CGFloat = 0, a: CGFloat = 0
            srgb.getHue(&h, saturation: &s, brightness: &br, alpha: &a)
            let adapted = NSColor(
                hue: h,
                saturation: min(1, max(s, 0.58)),
                brightness: min(br, 0.72),
                alpha: 1
            )
            return Color(nsColor: adapted)
        }
        #endif
        return Color(red: Double(r), green: Double(g), blue: Double(b))
    }

    private func pageButton(_ page: ShellPage, muteSelection: Bool = false) -> some View {
        let selected = current == page
        let count = ShellBadge.count(page, badges.counts, mail: badges.mailInbox)
        return Self.row(page.title, symbol: page.symbol, selected: selected && !muteSelection, count: count) {
            open(page)
            dismiss()
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("shell.page.\(page.rawValue)")
    }

    static func row(_ title: String, symbol: String, selected: Bool, count: Int = 0, contextual: Bool = false,
                    action: @escaping () -> Void) -> some View {
        ShellSidebarRow(
            title: title,
            selected: selected,
            count: count,
            contextual: contextual,
            rowHeight: Self.rowHeight,
            leading: {
                Image(systemName: symbol)
                    .font(.subheadline)
                    .foregroundStyle(Self.rowIconColor(selected: selected))
                    .frame(width: 18)
            },
            action: action
        )
    }

    private static func rowIconColor(selected: Bool) -> Color {
        #if os(macOS)
        return selected ? Color(nsColor: .linkColor) : Color.secondary
        #else
        return selected ? DS.Palette.link : DS.Palette.quietText
        #endif
    }
}

private struct ShellSidebarRow<Leading: View>: View {
    let title: String
    let selected: Bool
    let count: Int
    let contextual: Bool
    let rowHeight: CGFloat
    @ViewBuilder let leading: () -> Leading
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Space.s) {
                leading()
                Text(title)
                    #if os(macOS)
                    .font(.subheadline)
                    .lineLimit(1)
                    #else
                    .font(.subheadline.weight(selected ? .semibold : .regular))
                    .lineLimit(contextual ? nil : 1)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                    #endif
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                ShellBadgeMark(count: count)
            }
            .padding(.horizontal, DS.Space.s)
            .frame(minHeight: rowHeight)
            .foregroundStyle(.primary)
            .background(rowBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .onHover { hovering = $0 }
        #endif
        .accessibilityLabel(title)
        .accessibilityValue(ShellBadge.spoken(count) ?? "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var rowBackground: Color {
        #if os(macOS)
        if selected {
            return colorScheme == .dark ? Color.white.opacity(0.12) : Color.primary.opacity(0.085)
        }
        return hovering ? Color.primary.opacity(0.045) : .clear
        #else
        return DS.Palette.accent.opacity(selected ? DS.Tint.soft * (contextual ? 0.65 : 1) : 0)
        #endif
    }
}

#if os(macOS)
private struct MacWorkspaceSwitcher: View {
    let pages: [ShellPage]
    let current: ShellPage?
    @ObservedObject var badges: ActionBadges
    let allowsPlanPin: Bool
    @Binding var pinned: Bool
    let open: (ShellPage) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredPage: ShellPage?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(pages) { page in
                let selected = current == page
                let count = ShellBadge.count(page, badges.counts, mail: badges.mailInbox)
                Button {
                    open(page)
                } label: {
                    HStack(spacing: 5) {
                        Text(page.title)
                            .font(.footnote.weight(selected ? .semibold : .medium))
                            .lineLimit(1)
                        if let countText = ShellBadge.text(count) {
                            Text(countText)
                                .font(.system(size: 10, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(
                                    Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08),
                                    in: Capsule()
                                )
                        }
                    }
                    .foregroundStyle(selected ? .primary : .secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 26)
                    .background(segmentBackground(selected: selected, hovering: hoveredPage == page),
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay {
                        if selected {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08), lineWidth: 1)
                                .allowsHitTesting(false)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { isHover in
                    hoveredPage = isHover ? page : (hoveredPage == page ? nil : hoveredPage)
                }
                .accessibilityLabel(page.title)
                .accessibilityValue(ShellBadge.spoken(count) ?? "")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("shell.page.\(page.rawValue)")
                .contextMenu {
                    if allowsPlanPin && page == .plan {
                        Button {
                            pinned.toggle()
                        } label: {
                            Label(pinned ? "Unpin Sidebar" : "Keep Sidebar Open with Details",
                                  systemImage: pinned ? "pin.slash" : "pin")
                        }
                    }
                }
            }
        }
        .padding(2)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func segmentBackground(selected: Bool, hovering: Bool) -> Color {
        if selected {
            return colorScheme == .dark ? Color.white.opacity(0.14) : Color(nsColor: .controlBackgroundColor)
        }
        return hovering ? Color.primary.opacity(0.04) : .clear
    }
}
#endif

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
    @ObservedObject private var badges = ActionBadges.shared
    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    @ObservedObject private var featureAccess = FeatureAccessStore.shared
    @ObservedObject private var controller = MessagesInboxController.shared
    #endif
    #if os(macOS)
    @SceneStorage("shell.sidebar.mailMoreExpanded") private var moreExpanded = false
    #else
    @State private var accounts: [MailAccount] = []
    @State private var observation: MailObservation?
    #endif

    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    private static let primaryMessageFolders: [MessagesFolder] = [
        .mailbox(.inbox), .secondary, .mailbox(.starred), .mailbox(.drafts), .mailbox(.sent),
    ]
    #endif

    var body: some View {
        VStack(spacing: 2) {
            #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
            if featureAccess.whatsAppAvailable {
                #if os(macOS)
                MacMailSourceMenu(session: session, scope: navigation.scope)
                    .padding(.bottom, 10)
                let allFolders = controller.selection.folders
                let primary = Self.primaryMessageFolders.filter { allFolders.contains($0) }
                let secondary = allFolders.filter { !primary.contains($0) }
                let currentFolder = MessagesFolder(navigation.scope, lane: controller.lane)
                let showMore = moreExpanded || currentFolder.map { secondary.contains($0) } == true
                ForEach(primary, id: \.self) { folder in
                    messagesFolderRow(folder, selected: active && currentFolder == folder)
                }
                if !secondary.isEmpty {
                    Spacer().frame(height: 12)
                    Button {
                        withAnimation(.snappy(duration: 0.18)) { moreExpanded.toggle() }
                    } label: {
                        HStack(spacing: 4) {
                            Text("More")
                            Spacer(minLength: 0)
                            Image(systemName: showMore ? "chevron.down" : "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, DS.Space.s)
                        .frame(minHeight: 24)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(showMore ? "Expanded" : "Collapsed")
                    .accessibilityIdentifier("shell.mail.more")
                    if showMore {
                        ForEach(secondary, id: \.self) { folder in
                            messagesFolderRow(folder, selected: active && currentFolder == folder)
                        }
                    }
                }
                #else
                MessagesSourceMenu(session: session, navigation: navigation, open: open, dismiss: dismiss)
                ForEach(controller.selection.folders, id: \.self) { folder in
                    let selected = MessagesFolder(navigation.scope, lane: controller.lane) == folder
                    messagesFolderRow(folder, selected: active && selected)
                }
                #endif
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

    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    private func messagesFolderRow(_ folder: MessagesFolder, selected: Bool) -> some View {
        let count = folder == .mailbox(.inbox) ? badges.mailInbox : 0
        return ShellSidebar.row(folder.title(for: controller.accountScope), symbol: folder.symbol,
                                selected: selected, count: count, contextual: true) {
            session.showMessagesFolder(folder)
            open()
            dismiss()
        }
        .accessibilityIdentifier("shell.mail." + folder.identifier)
    }
    #endif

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
        let button = Button {
            if let peek { peek.presented.wrappedValue.toggle() }
            else { withAnimation(.snappy) { shown.toggle() } }
        } label: {
            Image(systemName: "sidebar.leading")
        }
        #if os(iOS)
        .keyboardShortcut("s", modifiers: [.control, .command])
        #endif
        .help(visible ? "Hide Sidebar" : "Show Sidebar")
        .accessibilityLabel(visible ? "Hide sidebar" : "Show sidebar")
        .accessibilityIdentifier("shell.railToggle")

        if let peek {
            button.popover(isPresented: peek.presented) {
                peek.sidebar()
                    .frame(width: ShellSidebar.width, height: 500)
            }
        } else {
            button
        }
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
