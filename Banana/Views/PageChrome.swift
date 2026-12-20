import SwiftUI

extension View {
    func pageNavigationTitle(_ title: String, presented: Bool = false) -> some View {
        #if os(iOS)
        modifier(PageNavigationTitle(title: title, presented: presented))
        #else
        navigationTitle(title)
        #endif
    }
}

#if os(iOS)
private struct PageNavigationTitle: ViewModifier {
    let title: String
    let presented: Bool
    @Environment(\.bottomBarShell) private var bottomBarShell
    @Environment(\.wideShell) private var wideShell
    @Environment(\.verticalBarShell) private var verticalBarShell

    func body(content: Content) -> some View {
        content
            .navigationTitle(presented ? title : "")
            .toolbarVisibility((bottomBarShell && !verticalBarShell) || wideShell ? .hidden : .automatic, for: .tabBar)
    }
}
#endif

struct PageSwitch<Choice: Hashable>: View {
    let label: String
    @Binding var selection: Choice
    let choices: [Choice]
    let title: (Choice) -> String

    var fills = false

    var widest: CGFloat = 204

    private var width: CGFloat? {
        if fills { return nil }
        #if os(macOS)
        return CGFloat(choices.count) * 75
        #else
        return min(CGFloat(choices.count) * 75, widest)
        #endif
    }

    var body: some View {
        Picker(label, selection: $selection) {
            ForEach(choices, id: \.self) { Text(title($0)).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: width)
    }
}

struct DateLine<Trailing: View>: View {
    let current: String
    let dates: String
    let isCurrent: Bool
    var canGoForward = true
    var loading = false
    var unit = "day"
    var home = "Today"
    var titleIdentifier = "dateLine.title"
    var titleValue: String?
    let step: (Int) -> Void
    let toCurrent: () -> Void
    @ViewBuilder var trailing: Trailing
    @Environment(\.dynamicTypeSize) private var textSize
    @ScaledMetric(relativeTo: .subheadline) private var accessibleHeight: CGFloat = 44
    #if os(macOS)
    @Environment(\.wideShell) private var wideShell
    #endif

    var body: some View {
        #if os(macOS)
        if wideShell {
            line
        } else {
            windowControls
        }
        #else
        line
        #endif
    }

    #if os(macOS)
    private var windowControls: some View {
        let words = DateLineWording.parts(current: current, dates: dates, isCurrent: isCurrent)
        return Color.clear
            .frame(height: 0)
            .navigationSubtitle(words.dates.flatMap { $0.isEmpty ? nil : "\(words.name) \u{00B7} \($0)" } ?? words.name)
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    HStack(spacing: DS.Space.s) {
                        Button { step(-1) } label: { Image(systemName: "chevron.left") }
                            .help("Previous \(unit)")
                            .accessibilityLabel("Previous \(unit)")
                        Button { step(1) } label: { Image(systemName: "chevron.right") }
                            .help("Next \(unit)")
                            .accessibilityLabel("Next \(unit)")
                            .disabled(!canGoForward)
                        Button(home) { toCurrent() }
                            .disabled(isCurrent)
                            .accessibilityLabel("Return to \(home.lowercased())")
                            .accessibilityIdentifier("dateLine.home")
                        trailing
                    }
                    .buttonStyle(.borderless)
                    .fixedSize()
                }
            }
            .accessibilityIdentifier(titleIdentifier)
            .accessibilityValue(titleValue ?? dates)
    }
    #endif

    private var line: some View {
        let words = DateLineWording.parts(current: current, dates: dates, isCurrent: isCurrent)
        return HStack(spacing: 4) {
            arrow("chevron.left", "Previous \(unit)") { step(-1) }

            HStack(spacing: 6) {
                periodLabel(name: words.name, dates: words.dates)
                if loading {
                    ProgressView().controlSize(.mini)
                }
            }
            .lineLimit(1)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(titleIdentifier)
            .accessibilityValue(titleValue ?? dates)
            .contentShape(Rectangle())
            .onTapGesture {
                if !isCurrent { toCurrent() }
            }

            Spacer(minLength: 0)
            if isCurrent {
                homeButton.hidden().accessibilityHidden(true)
            } else {
                homeButton.accessibilityIdentifier("dateLine.home")
            }
            trailing
            arrow("chevron.right", "Next \(unit)") { step(1) }
                .disabled(!canGoForward)
        }
        .padding(.horizontal, 8)
        .frame(minHeight: textSize.isAccessibilitySize ? max(44, accessibleHeight) : 44)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 24).onEnded { value in
            let horizontal = value.translation.width
            guard abs(horizontal) > abs(value.translation.height) * 1.4 else { return }
            let delta = DateLineWording.step(forSwipe: horizontal)
            if delta < 0 || canGoForward { step(delta) }
        })
    }

    @ViewBuilder
    private func periodLabel(name: String, dates: String?) -> some View {
        let title = Text(name)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
        if let dates {
            let date = Text(dates).font(.caption).foregroundStyle(.secondary)
            ViewThatFits(in: .horizontal) {
                if !textSize.isAccessibilitySize {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        title
                        date
                    }
                }
                VStack(alignment: .leading, spacing: 0) {
                    title
                    date
                }
            }
        } else {
            title
        }
    }

    private var homeButton: some View {
        Button(home) { toCurrent() }
            .font(.caption.weight(.semibold))
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityLabel("Return to \(home.lowercased())")
    }

    private func arrow(_ symbol: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.subheadline.weight(.semibold))
                .frame(width: 38, height: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(name)
        .help(name)
    }
}

extension DateLine where Trailing == EmptyView {
    init(current: String, dates: String, isCurrent: Bool, canGoForward: Bool = true, loading: Bool = false,
         unit: String = "day", home: String = "Today", titleIdentifier: String = "dateLine.title",
         titleValue: String? = nil, step: @escaping (Int) -> Void, toCurrent: @escaping () -> Void) {
        self.init(current: current, dates: dates, isCurrent: isCurrent, canGoForward: canGoForward,
                  loading: loading, unit: unit, home: home, titleIdentifier: titleIdentifier,
                  titleValue: titleValue, step: step, toCurrent: toCurrent) { EmptyView() }
    }
}

private struct AddButton<Items: View>: ViewModifier {
    let identifier: String
    let action: (() -> Void)?
    var ownItems = true
    @ViewBuilder let items: Items

    @Environment(\.addOpensList) private var phoneShell
    @Environment(\.bottomBarShell) private var bottomBarShell
    @Environment(\.wideShell) private var wideShell

    func body(content: Content) -> some View {
        if bottomBarShell || wideShell {
            content
        } else {
            classic(content)
        }
    }

    @ViewBuilder private func classic(_ content: Content) -> some View {
        #if os(macOS) && BANANA_AI
        content
        #elseif os(macOS)
        content.toolbar {
            if ownItems { ToolbarItem(placement: .primaryAction) { control } }
        }
        #elseif BANANA_AI
        content.toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { PageChrome.shared.showAssistant = true } label: { BananaAIIcon(placement: .topTrailing, size: 26) }
                    .accessibilityLabel("Ask Banana")
                    .accessibilityIdentifier("shell.ai")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Add", systemImage: "plus") { PageChrome.shared.showAdd = true }
                    .accessibilityIdentifier(identifier)
            }
        }
        #else
        content.toolbar {
            if phoneShell || !ownItems {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { PageChrome.shared.showAdd = true } label: { Image(systemName: "plus") }
                        .accessibilityLabel("Add")
                        .accessibilityIdentifier(identifier)
                }
            } else if ownItems {
                ToolbarItem(placement: .topBarTrailing) { control }
            }
        }
        #endif
    }

    @ViewBuilder private var control: some View {
        #if BANANA_AI
        Button { PageChrome.shared.showAdd = true } label: { Image(systemName: "plus") }
            .accessibilityLabel("Add")
            .accessibilityIdentifier(identifier)
        #else
        if let action {
            Button(action: action) { Image(systemName: "plus") }
                .accessibilityLabel("Add")
                .accessibilityIdentifier(identifier)
        } else {
            Menu { items } label: { Image(systemName: "plus") }
                .accessibilityLabel("Add")
                .accessibilityIdentifier(identifier)
        }
        #endif
    }
}

extension View {
    func addButton(identifier: String = "page.add", action: @escaping () -> Void) -> some View {
        modifier(AddButton(identifier: identifier, action: action) { EmptyView() })
    }

    func addMenu<Items: View>(identifier: String = "page.add", clearsList: Bool = true,
                              @ViewBuilder _ items: () -> Items) -> some View {
        modifier(AddButton(identifier: identifier, action: nil, items: items))
    }

    func addListButton(identifier: String) -> some View {
        modifier(AddButton(identifier: identifier, action: nil, ownItems: false) { EmptyView() })
    }
}

extension EnvironmentValues {
    @Entry var addOpensList = false
    @Entry var bottomBarShell = false
    @Entry var wideShell = false
    @Entry var verticalBarShell = false
    @Entry var shellPages: [ShellPage] = []
    @Entry var shellFieldInDetail = false
}

private struct ShellBottomBarClearance: ViewModifier {
    let extra: CGFloat
    #if os(iOS)
    @Environment(\.bottomBarShell) private var bottomBarShell
    @Environment(\.toastBottomInset) private var shellInset
    #endif

    func body(content: Content) -> some View {
        #if os(iOS)
        content.contentMargins(.bottom, bottomBarShell ? shellInset + extra : 0, for: .scrollContent)
        #else
        content
        #endif
    }
}

extension View {
    func shellBottomBarClearance(extra: CGFloat = DS.Space.l) -> some View {
        modifier(ShellBottomBarClearance(extra: extra))
    }
}

private struct AddHandler: ViewModifier {
    let kinds: Set<AddKind>
    let perform: (AddKind) -> Void
    @ObservedObject private var chrome = PageChrome.shared

    func body(content: Content) -> some View {
        content
            .onAppear(perform: take)
            .onChange(of: chrome.pendingAdd) { _, _ in take() }
    }

    private func take() {
        guard let kind = chrome.pendingAdd, kinds.contains(kind) else { return }
        chrome.pendingAdd = nil
        perform(kind)
    }
}

extension View {
    func onAdd(_ kinds: AddKind..., perform: @escaping (AddKind) -> Void) -> some View {
        modifier(AddHandler(kinds: Set(kinds), perform: perform))
    }
}

struct AddList: View {
    let current: AppSection
    let pick: (AddKind) -> Void
    @ObservedObject private var modules = ModuleStore.shared

    var body: some View {
        List {
            ForEach(AddKind.groups(for: current, with: modules.effectiveChoice), id: \.section) { group in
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
        }
        .accessibilityIdentifier("page.add.list")
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

struct BodySwitch: View {
    var wide = false
    @ObservedObject private var shell = ShellNavigation.shared
    @ObservedObject private var badges = ActionBadges.shared
    @ObservedObject private var modules = ModuleStore.shared

    private var selection: Binding<BodyPage> {
        Binding(
            get: { BodyPage(section: shell.state.tab, nutritionSection: shell.state.nutritionSection, wide: wide) },
            set: { page in
                if !wide, let half = page.nutritionSection { shell.state.nutritionSection = half }
                shell.state.tab = page.section
            })
    }

    var body: some View {
        PageSwitch(label: "Body section", selection: selection, choices: BodyPage.choices(wide: wide, with: modules.effectiveChoice), title: { page in
            let count = wide ? 0 : page == .food ? badges.counts.food : page == .taken ? badges.counts.taken : 0
            return count > 0 ? "\(page.title(wide: wide)) · \(count)" : page.title(wide: wide)
        }, widest: 214)
        .accessibilityIdentifier("body.switch")
    }
}

private struct BodySwitchToolbar: ViewModifier {
    let wide: Bool
    @Environment(\.addOpensList) private var inTabBar
    @Environment(\.bottomBarShell) private var bottomBarShell
    @Environment(\.wideShell) private var wideShell
    @ObservedObject private var modules = ModuleStore.shared

    func body(content: Content) -> some View {
        #if os(iOS)
        content.toolbar {
            if bottomBarShell || wideShell {
                ToolbarItem(placement: .topBarLeading) { BodyTitleMenu(wide: wide) }
            } else if inTabBar, BodyPage.choices(wide: wide, with: modules.effectiveChoice).count > 1 {
                ToolbarItem(placement: .principal) { BodySwitch(wide: wide) }
            }
        }
        #else
        content
        #endif
    }
}

extension View {
    func bodySwitch(wide: Bool = false) -> some View { modifier(BodySwitchToolbar(wide: wide)) }
}

@MainActor
final class PageChrome: ObservableObject {
    static let shared = PageChrome()

    @Published var review: AppSection?
    var reviewFrom: AppSection = .plan
    @Published var showSettings = false
    @Published var showAdd = false
    var assistantSearch: String?
    var agentPrefill: (text: String, submit: Bool)?
    @Published var pendingAdd: AddKind?
    var pendingEventPhrase: String?

    func takeEventPhrase() -> String? {
        defer { pendingEventPhrase = nil }
        return pendingEventPhrase
    }
    var pickedAdd: AddKind?
    @Published var showRoutines = false
    @Published var workspacePanel: WorkspacePanel? {
        didSet {
            if oldValue == .chat && workspacePanel != .chat {
                assistantSearch = nil
                agentPrefill = nil
            }
        }
    }
    #if os(iOS)
    @Published private(set) var inspectedPlanEvent: CalendarEventSheet?

    func inspectPlanEvent(_ event: CalendarEventSheet) {
        inspectedPlanEvent = event
        workspacePanel = WorkspacePanel.afterSelectingEvent(current: workspacePanel)
    }
    #endif

    var showAssistant: Bool {
        get { workspacePanel == .chat }
        set {
            if newValue { workspacePanel = .chat }
            else if workspacePanel == .chat { workspacePanel = nil }
        }
    }

    var assistantDestination: AppSection?
}

struct ReviewToolbarItem: ToolbarContent {
    let section: AppSection
    @ObservedObject private var modules = ModuleStore.shared
    @Environment(\.bottomBarShell) private var bottomBarShell
    @Environment(\.wideShell) private var wideShell
    @Environment(\.shellFieldInDetail) private var fieldInDetail

    var body: some ToolbarContent {
        #if os(iOS)
        if wideShell {
            ToolbarItem(placement: .topBarLeading) { ShellRailToggle() }
            ToolbarSpacer(.fixed, placement: .topBarLeading)
        }
        if wideShell, !fieldInDetail {
            ToolbarItem(placement: .topBarTrailing) { ShellToolbarField() }
                .sharedBackgroundVisibility(.hidden)
        }
        ToolbarItem(placement: .topBarLeading) {
            if !bottomBarShell, !wideShell, !ReviewSubject.shown(with: modules.effectiveChoice).isEmpty {
                Button { PageChrome.shared.review = section } label: {
                    Image(systemName: "chart.bar.fill")
                }
                .accessibilityLabel("Review")
                .accessibilityIdentifier("page.review")
            }
        }
        #else
        ToolbarItemGroup(placement: .automatic) {}
        #endif
    }
}

struct SideBarReviewItem: ToolbarContent {
    let section: AppSection
    @ObservedObject private var modules = ModuleStore.shared

    var body: some ToolbarContent {
        #if os(iOS)
        let available = !ReviewSubject.shown(with: modules.effectiveChoice).isEmpty
        if SideBarControls.controls(on: .plan(reviewAvailable: available), verticalBar: true).contains(.review) {
            ToolbarItem(placement: .topBarTrailing) {
                Button { PageChrome.shared.review = section } label: {
                    Image(systemName: "chart.bar.fill")
                }
                .accessibilityLabel("Review")
                .accessibilityIdentifier("page.review")
            }
        }
        #else
        ToolbarItemGroup(placement: .automatic) {}
        #endif
    }
}

struct PageMenu<Items: View, MenuLabel: View>: View {
    @ViewBuilder var items: Items
    @ViewBuilder var label: MenuLabel

    var body: some View {
        Menu {
            items
            Divider()
            ShellSettingsMenuItem()
            ReportProblemMenuItem()
        } label: {
            label
        }
    }
}

struct ShellSettingsMenuItem: View {
    @Environment(\.verticalBarShell) private var verticalBarShell

    var body: some View {
        #if os(iOS)
        if ShellPage.settingsInPageMenus(verticalBar: verticalBarShell) {
            Button { PageChrome.shared.showSettings = true } label: {
                Label("Settings", systemImage: "gearshape")
            }
            .accessibilityIdentifier("page.more.settings")
        }
        #endif
    }
}

struct MoreMenu<Items: View>: View {
    var identifier = "page.more"
    var accessibilityName: LocalizedStringKey = "More"
    @ViewBuilder var items: Items
    @Environment(\.addOpensList) private var tabBarShell
    @Environment(\.bottomBarShell) private var bottomBarShell
    @Environment(\.wideShell) private var wideShell

    var body: some View {
        PageMenu {
            items
            #if os(iOS)
            if tabBarShell || wideShell || bottomBarShell {
                Divider()
                Button { PageChrome.shared.showRoutines = true } label: {
                    Label("Routines", systemImage: "repeat")
                }
                .accessibilityIdentifier("page.more.routines")
            }
            #else
            if wideShell {
                Divider()
                Button { MacNavigator.shared.section = .routines } label: {
                    Label("Routines", systemImage: "repeat")
                }
                .accessibilityIdentifier("page.more.routines")
            }
            #endif
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuIndicator(.hidden)
        .accessibilityLabel(Text(accessibilityName))
        .accessibilityIdentifier(identifier)
    }
}

extension MoreMenu where Items == EmptyView {
    init(identifier: String = "page.more") {
        self.init(identifier: identifier) { EmptyView() }
    }
}

struct PageTitleMenu<Items: View>: View {
    let title: String
    var subtitle: String? = nil
    var badge = 0
    var identifier = "page.title"
    var fills = false
    var labelWidth: CGFloat?
    var fitLabel = false
    var centersSubtitle = false
    @ViewBuilder var items: Items

    var body: some View {
        Menu { items } label: {
            PageTitleLabel(title: title, subtitle: subtitle, badge: badge, chevron: true, fitsWidth: fills || fitLabel,
                           centersSubtitle: centersSubtitle)
                .frame(maxWidth: fills ? .infinity : nil)
                .frame(width: labelWidth)
                .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .tint(.primary)
        .accessibilityLabel(badge > 0 ? "\(title), \(badge) waiting" : title)
        .accessibilityIdentifier(identifier)
    }
}

struct PageTitleText: View {
    let title: String
    var identifier = "page.title"

    var body: some View {
        PageTitleLabel(title: title, subtitle: nil, badge: 0, chevron: false)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(identifier)
    }
}

private struct PageTitleLabel: View {
    let title: String
    let subtitle: String?
    let badge: Int
    let chevron: Bool
    var fitsWidth = false
    var centersSubtitle = false
    @Environment(\.layoutClass) private var layoutClass

    var body: some View {
        HStack(spacing: DS.Space.s) {
            VStack(alignment: centersSubtitle ? .center : .leading, spacing: 0) {
                HStack(spacing: DS.Space.s) {
                    Text(title)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.primary)
                    if chevron {
                        Image(systemName: "chevron.down")
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(.secondary)
                    }
                }
                if let subtitle, layoutClass == .compact {
                    Text(subtitle)
                        .font(centersSubtitle ? .footnote : .caption)
                        .foregroundStyle(.secondary)
                        .minimumScaleFactor(fitsWidth ? 0.8 : 1)
                }
            }
            .lineLimit(1)
            if let subtitle, layoutClass == .regular {
                Text(subtitle).font(.title3).foregroundStyle(.secondary).lineLimit(1)
            }
            if badge > 0 {
                Text("\(badge)")
                    .font(.footnote.weight(.semibold).monospacedDigit())
                    .foregroundStyle(DS.Palette.accent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(DS.Palette.accent.opacity(DS.Tint.soft), in: Capsule())
            }
        }
        .padding(.horizontal, DS.Space.xs)
        .fixedSize(horizontal: !fitsWidth, vertical: true)
    }
}

extension View {
    func shellPageTitle(_ title: String) -> some View {
        modifier(ShellPageTitle(title: title))
    }
}

private struct ShellPageTitle: ViewModifier {
    let title: String
    @Environment(\.bottomBarShell) private var bottomBarShell
    @Environment(\.wideShell) private var wideShell

    func body(content: Content) -> some View {
        #if os(iOS)
        content.toolbar {
            if bottomBarShell || wideShell {
                ToolbarItem(placement: .topBarLeading) { PageTitleText(title: title) }
            }
        }
        #else
        content
        #endif
    }
}

struct BodyTitleMenu: View {
    var wide = false
    @ObservedObject private var shell = ShellNavigation.shared
    @ObservedObject private var badges = ActionBadges.shared
    @ObservedObject private var modules = ModuleStore.shared

    var body: some View {
        let current = BodyPage(section: shell.state.tab,
                               nutritionSection: shell.state.nutritionSection, wide: wide)
        let choices = BodyPage.choices(wide: wide, with: modules.effectiveChoice)
        let waiting = badges.counts.food + badges.counts.taken
        if choices.count > 1 {
            PageTitleMenu(title: current.title(wide: wide), badge: waiting, identifier: "body.title") {
                Picker("Body section", selection: Binding(
                    get: { current },
                    set: { page in
                        if !wide, let half = page.nutritionSection { shell.state.nutritionSection = half }
                        shell.state.tab = page.section
                    })) {
                    ForEach(choices, id: \.self) { page in
                        let count = page == .food ? badges.counts.food : page == .taken ? badges.counts.taken : 0
                        Text(count > 0 ? "\(page.title(wide: wide)) · \(count)" : page.title(wide: wide)).tag(page)
                    }
                }
                .pickerStyle(.inline)
            }
        } else {
            PageTitleText(title: current.title(wide: wide), identifier: "body.title")
        }
    }
}
