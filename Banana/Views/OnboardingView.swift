import SwiftUI

struct OnboardingView: View {
    @EnvironmentObject private var onboarding: OnboardingStore
    @ObservedObject private var google = GoogleCalendarService.shared
    @ObservedObject private var writeBack = CalendarWriteBack.shared
    @ObservedObject private var smart = SmartScheduleStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var connecting = false
    @State private var problem: String?

    var body: some View {
        Group {
            switch onboarding.step {
            case .welcome: welcome
            case .modules: modules
            case .wake: dayQuestion(.wake)
            case .windDown: dayQuestion(.windDown)
            case .connect: connect
            case .calendars: calendars
            case .copies: copies
            case .done: done
            }
        }
        .transition(reduceMotion ? .opacity : .asymmetric(
            insertion: .move(edge: .trailing).combined(with: .opacity),
            removal: .move(edge: .leading).combined(with: .opacity)))
        .animation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.88), value: onboarding.step)
        .background(FirstRun.page, ignoresSafeAreaEdges: .all)
        .tint(FirstRun.ink)
        .task {
            #if DEBUG
            if let step = Self.routedStep { onboarding.step = step }
            #endif
            await onboarding.refresh()
            onboarding.step = OnboardingFlow.resume(onboarding.step, in: situation)
            if onboarding.step == .done { onboarding.settleEmail() }
        }
        .onChange(of: google.isConnected) { _, connected in
            if connected, onboarding.step == .connect, !connecting { writeBack.refreshCalendars() }
        }
        .onChange(of: onboarding.step, initial: true) { _, step in
            if let counted = Self.counted(step) { Telemetry.shared.record(.onboarding(counted, .shown)) }
            if step == .calendars { Task { await onboarding.loadCalendars() } }
            if step == .copies { Task { await onboarding.loadCopyPreview() } }
            if step == .done { onboarding.settleEmail() }
        }
    }

    private static func counted(_ step: OnboardingStep) -> Telemetry.Signal.Step? {
        switch step {
        case .welcome: .welcome
        case .modules, .copies: nil
        case .wake: .wake
        case .windDown: .winddown
        case .connect: .calendar
        case .calendars: .otherCalendar
        case .done: .done
        }
    }

    private var situation: OnboardingFlow.Situation {
        OnboardingFlow.Situation(accounts: accountEmails.count,
                                 copiesSettled: Self.isSample ? onboarding.copiesAnswer != nil : writeBack.questionSettled,
                                 ownsWritableCalendar: !onboarding.calendarLoad.canDefer
                                     && (Self.isSample || writeBack.writableCalendars.contains(where: \.isOwner)),
                                 offersModules: ModuleStore.shared.selectable.contains { $0 != .email })
    }

    private var welcome: some View {
        FirstRunPage(title: "Your day.\nA little lighter.", wordmark: true) {
            ArtCanvas(top: FirstRunArt.welcome.top, bottom: FirstRunArt.welcome.bottom) { art in
                WelcomeScene(art: art, mail: OnboardingStore.emailInBuild)
            }
        } actions: {
            Button("Build my day") { advance() }
                .buttonStyle(FirstRun.primary)
                .accessibilityIdentifier("onboarding.continue")
            #if DEBUG
            if DemoEntryButton.isEnabled {
                DemoEntryButton(plainTitle: "Explore an example")
                    .buttonStyle(.plain)
                    .font(FirstRun.bodyFont)
                    .foregroundStyle(FirstRun.ink)
            }
            #endif
            Text(Self.termsAttributedString)
                .font(.footnote)
                .foregroundStyle(FirstRun.secondaryInk)
                .tint(FirstRun.ink)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("onboarding.terms")
        }
    }

    private static var termsAttributedString: AttributedString {
        var text = (try? AttributedString(
            markdown: "By continuing you agree to the [Terms](\(Telemetry.termsURL.absoluteString)) and [Privacy Policy](\(Telemetry.privacyURL.absoluteString))."
        )) ?? AttributedString("By continuing you agree to the Terms and Privacy Policy.")
        for run in text.runs where run.link != nil {
            text[run.range].underlineStyle = .single
            text[run.range].foregroundColor = FirstRun.ink
        }
        return text
    }

    private var modules: some View {
        FirstRunPage(title: "What should Banana look after?", onBack: back, titlePoints: 34) {
            ModuleChooser(choice: $onboarding.modules)
        } actions: {
            Button("Continue") {
                ModuleStore.shared.set(onboarding.modules)
                advance()
            }
            .buttonStyle(FirstRun.primary)
            .accessibilityIdentifier("onboarding.continue")
        } corner: {
            ArtCanvas(top: FirstRunArt.modules.top, bottom: FirstRunArt.modules.bottom) { art in ModulesScene(art: art) }
        }
    }

    private enum DayEnd { case wake, windDown }

    private func dayQuestion(_ end: DayEnd) -> some View {
        let minutes: WritableKeyPath<DayAnchors, Int> = end == .wake ? \.wakeMinutes : \.windDownMinutes
        let range = end == .wake ? DayAnchors.wakeRange : DayAnchors.windDownRange
        return FirstRunPage(title: end == .wake ? "When do you wake up?" : "When do you wind down?", onBack: back) {
            TimeChooser(minutes: Binding(get: { onboarding.anchors[keyPath: minutes] },
                                         set: { onboarding.anchors[keyPath: minutes] = $0 }),
                        range: range, track: end == .wake ? FirstRun.yellow : FirstRun.lilacTrack,
                        id: end == .wake ? "onboarding.wake.time" : "onboarding.windDown.time")
            ArtCanvas(top: (end == .wake ? FirstRunArt.wake : FirstRunArt.windDown).top,
                      bottom: (end == .wake ? FirstRunArt.wake : FirstRunArt.windDown).bottom) { art in
                if end == .wake { SunriseScene(art: art) } else { MoonriseScene(art: art) }
            }
            Text(end == .wake ? "Adds a Wake routine to your plan." : "Adds a Wind down routine to your plan.")
                .font(FirstRun.bodyFont)
                .foregroundStyle(FirstRun.ink)
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
        } actions: {
            Button(end == .wake ? "That\u{2019}s my morning" : "That\u{2019}s my evening") {
                onboarding.applyAnchors()
                advance()
            }
            .buttonStyle(FirstRun.primary)
            .accessibilityIdentifier("onboarding.continue")
            Button("Skip") { skip() }
                .buttonStyle(FirstRun.quiet)
                .accessibilityIdentifier("onboarding.skip")
        }
    }

    private var connect: some View {
        let emails = accountEmails
        let withEmail = OnboardingStore.emailInBuild
        return FirstRunPage(title: withEmail ? "Bring in your calendar and email" : "Bring in your calendars", onBack: back) {
            ArtCanvas(top: FirstRunArt.connect.top, bottom: FirstRunArt.connect.bottom) { art in
                ConnectScene(art: art, mail: withEmail)
            }
            if !emails.isEmpty {
                AccountRows(emails: emails, adding: connecting) { Task { await addAccount() } }
            }
        } actions: {
            if let problem = problem ?? onboarding.connectProblem {
                ProblemLine(text: problem, id: "onboarding.calendar.problem")
            }
            if emails.isEmpty {
                GoogleButton(working: connecting, cornerRadius: FirstRun.buttonRadius) { Task { await connectGoogle() } }
                Button("Not now") { skip() }
                .buttonStyle(FirstRun.quiet)
                .accessibilityIdentifier("onboarding.notNow")
                #if os(macOS)
                permissionGuideButton
                #endif
            } else {
                Button("Continue") {
                    onboarding.settleEmail()
                    advanceFromConnect()
                }
                .buttonStyle(FirstRun.primary)
                .disabled(connecting)
                .accessibilityIdentifier("onboarding.continue")
            }
        }
    }

    private var calendarRows: [CalendarChoice] {
        CalendarChoices.rows(Self.isSample ? Self.sampleCalendars : google.calendars, settings: smart.settings)
    }

    private var calendars: some View {
        let rows = calendarRows
        return FirstRunPage(title: "What makes you busy?", onBack: back) {
            ArtCanvas(top: FirstRunArt.calendars.top, bottom: FirstRunArt.calendars.bottom) { art in
                let busy = rows.first(where: \.busy)
                let notBusy = rows.first(where: { $0.shown && !$0.busy })
                CalendarsScene(art: art,
                               busy: busy?.title ?? "Work",
                               busyColour: busy?.colorHex.map { calendarTint($0) } ?? FirstRun.lilac.dot,
                               notBusy: notBusy?.title,
                               notBusyColour: notBusy?.colorHex.map { calendarTint($0) } ?? FirstRun.coral.dot)
            }
            switch onboarding.calendarLoad {
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 120)
                    .accessibilityLabel("Loading calendars")
                    .accessibilityIdentifier("onboarding.calendars.loading")
            case .loaded:
                CalendarChoiceList(rows: rows) { change in
                    var settings = smart.settings
                    change(&settings)
                    smart.settings = settings
                }
            case .empty:
                VStack(spacing: DS.Space.xs) {
                    Text("No calendars found")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(FirstRun.ink)
                        .multilineTextAlignment(.center)
                    Text("This account has no visible calendars yet. You can continue and add calendars later.")
                        .font(.subheadline)
                        .foregroundStyle(FirstRun.secondaryInk)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(DS.Space.l)
                .frame(maxWidth: .infinity)
                .background(FirstRun.card, in: RoundedRectangle(cornerRadius: DS.Radius.panel, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: DS.Radius.panel, style: .continuous).strokeBorder(FirstRun.cardLine) }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("onboarding.calendars.empty")
            case .failed(let message):
                FirstRunFailureCard(
                    message: message,
                    problemID: "onboarding.calendars.problem",
                    retryID: "onboarding.calendars.retry"
                ) { Task { await onboarding.loadCalendars(force: true) } }
            }
        } actions: {
            Button("Continue") { advance() }
                .buttonStyle(FirstRun.primary)
                .disabled(!onboarding.calendarLoad.canContinue)
                .accessibilityIdentifier("onboarding.continue")
            if onboarding.calendarLoad.canDefer {
                Button("Set up calendars later") { skip() }
                    .buttonStyle(FirstRun.quiet)
                    .accessibilityIdentifier("onboarding.calendars.skip")
            }
        }
    }

    private var copies: some View {
        let shown: BusyCopyPreview? = switch onboarding.copies {
        case .ready(let preview, _), .applying(let preview): preview
        default: nil
        }
        let applying = { if case .applying = onboarding.copies { true } else { false } }()
        return FirstRunPage(title: "Copy busy time?", onBack: back) {
            ArtCanvas(top: FirstRunArt.copies.top, bottom: FirstRunArt.copies.bottom) { art in
                CopiesScene(art: art,
                            source: shown?.sources.first ?? "Personal",
                            destination: shown?.changing.first?.title ?? shown?.destinations.first?.title ?? "Work")
            }
            CopySummary(state: onboarding.copies) { Task { await onboarding.loadCopyPreview() } }
        } actions: {
            Button(Self.createTitle(shown)) {
                Task {
                    if await onboarding.turnOnCopies() {
                        Telemetry.shared.record(.onboarding(.otherCalendar, .continued))
                        advance()
                    }
                }
            }
            .buttonStyle(FirstRun.primary)
            .disabled(shown == nil || applying)
            .accessibilityIdentifier("onboarding.copies.create")
            Button("Keep viewing only") {
                onboarding.keepViewingOnly()
                advance()
            }
            .buttonStyle(FirstRun.quiet)
            .disabled(applying)
            .accessibilityIdentifier("onboarding.copies.keep")
        }
    }

    static func createTitle(_ preview: BusyCopyPreview?) -> String {
        guard let preview, preview.creates > 0 else { return "Turn on copies" }
        return preview.creates == 1 ? "Create 1 Busy event" : "Create \(preview.creates) Busy events"
    }

    private var done: some View {
        let receipt = OnboardingReceipt(
            choices: calendarRows,
            copies: onboarding.copiesAnswer ?? (writeBack.enabled ? .on(count: nil, to: []) : .off),
            accounts: accountEmails,
            email: onboarding.emailOutcome,
            calendarsDeferred: onboarding.calendarLoad.canDefer)
        return FirstRunPage(title: "Your day is ready") {
            ArtCanvas(top: FirstRunArt.done.top, bottom: FirstRunArt.done.bottom) { art in DoneScene(art: art) }
            ReceiptRows(receipt: receipt, copyProblem: writeBack.enabled ? writeBack.lastError : nil)
        } actions: {
            #if os(macOS)
            permissionGuideButton
            #endif
            Button("Open my day") { finish() }
                .buttonStyle(FirstRun.primary)
                .accessibilityIdentifier("onboarding.open")
            if receipt.email == .on {
                Button("Open Email") { finish(open: .mail) }
                    .buttonStyle(FirstRun.quiet)
                    .accessibilityIdentifier("onboarding.openEmail")
            }
        }
    }

    #if os(macOS)
    private var permissionGuideButton: some View {
        Button("Permissions") { MacPermissionGuide.shared.show(onboarding: onboarding) }
            .buttonStyle(FirstRun.quiet)
            .accessibilityIdentifier("onboarding.permissions")
    }
    #endif

    private var accountEmails: [String] {
        #if DEBUG
        if Self.isSample { return onboarding.sampleConnected ? ["noor@plan.example"] : [] }
        #endif
        return google.accounts.map(\.email)
    }

    @MainActor
    private func connectGoogle() async {
        guard !connecting else { return }
        connecting = true
        problem = nil
        let attempt = await onboarding.connectCalendarAndEmail()
        connecting = false
        if attempt == .connected { advanceFromConnect() }
    }

    @MainActor
    private func addAccount() async {
        guard !connecting else { return }
        connecting = true
        problem = nil
        await google.connect(request: EmailSetup.signInRequest(inBuild: OnboardingStore.emailInBuild))
        writeBack.refreshCalendars()
        connecting = false
        problem = google.lastError
    }

    private func advance() {
        if let counted = Self.counted(onboarding.step) { Telemetry.shared.record(.onboarding(counted, .continued)) }
        if let next = OnboardingFlow.next(after: onboarding.step, in: situation) {
            onboarding.step = next
        } else {
            finish()
        }
    }

    private func advanceFromConnect() {
        guard onboarding.isReturning else { return advance() }
        Telemetry.shared.record(.onboarding(.calendar, .continued))
        finish()
    }

    private func skip() {
        if let counted = Self.counted(onboarding.step) { Telemetry.shared.record(.onboarding(counted, .skipped)) }
        if let next = OnboardingFlow.next(after: onboarding.step, in: situation) {
            onboarding.step = next
        } else {
            finish()
        }
    }

    private func back() {
        if let previous = OnboardingFlow.previous(before: onboarding.step, in: situation) { onboarding.step = previous }
    }

    private func finish(open section: AppSection = .plan) {
        Telemetry.shared.record(.onboarding(.done, .shown))
        #if os(macOS)
        MacNavigator.shared.section = section
        #else
        ShellNavigation.shared.state.tab = section
        #endif
        onboarding.finish()
    }

    #if DEBUG
    static var routedStep: OnboardingStep? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "--onboarding-step"), index + 1 < arguments.count else { return nil }
        return OnboardingStep(rawValue: arguments[index + 1])
    }
    #endif

    static var isSample: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--onboarding-sample")
        #else
        false
        #endif
    }

    static let sampleCalendars: [GoogleCalendar] = [
        GoogleCalendar(accountEmail: "noor@plan.example", id: "noor@plan.example", summary: "Work", summaryOverride: nil,
                       backgroundColor: "#8E62DE", accessRole: "owner", primary: true, hidden: nil, deleted: nil),
        GoogleCalendar(accountEmail: "noor@plan.example", id: "personal@group.calendar.google.com", summary: "Personal",
                       summaryOverride: nil, backgroundColor: "#52B188", accessRole: "owner", primary: nil, hidden: nil,
                       deleted: nil, dataOwner: "noor@plan.example"),
        GoogleCalendar(accountEmail: "noor@plan.example", id: "family@group.calendar.google.com", summary: "Family",
                       summaryOverride: nil, backgroundColor: "#FD6F5B", accessRole: "writer", primary: nil, hidden: nil,
                       deleted: nil, dataOwner: "sam@plan.example"),
    ]
}

enum FirstRun {
    static let artWidth: CGFloat = 1024
    static let margin: CGFloat = DS.Space.xxl + DS.Space.xs
    static let buttonRadius: CGFloat = DS.Radius.panel
    static let columnWidth: CGFloat = 560

    static let page = adaptive(light: DS.Palette.Brand.ivory, dark: rgb(0x17151F))
    static let ink = adaptive(light: DS.Palette.Brand.night, dark: rgb(0xF6F1E6))
    static let secondaryInk = adaptive(light: rgb(0x6C687A), dark: rgb(0xB5B0C0))
    static let card = adaptive(light: rgb(0xFFFDF8), dark: rgb(0x262330))
    static let cardLine = adaptive(light: rgb(0xE9E3D6), dark: rgb(0x3A3646))
    static let grid = adaptive(light: rgb(0xEFEAE0), dark: rgb(0x332F3E))
    static let yellow = DS.Palette.Brand.yellow

    static let lilac = (fill: rgb(0xEDE4FE), dot: rgb(0x8E62DE), text: adaptive(light: rgb(0x5B37C8), dark: rgb(0xC9B5FF)), block: rgb(0xB6A2E6))
    static let mint = (fill: rgb(0xE5F4E8), dot: rgb(0x52B188), text: adaptive(light: rgb(0x2E8A5E), dark: rgb(0x7DE0B0)), block: rgb(0x6FBF9D))
    static let coral = (fill: rgb(0xFFE5DE), dot: rgb(0xFD6F5B), text: adaptive(light: rgb(0xE5533F), dark: rgb(0xFFA092)), block: rgb(0xF97F6B))
    static let lilacShape = rgb(0xC9B8EC)
    static let lilacTrack = rgb(0xC3B1EA)
    static let busyGrey = rgb(0xDADADF)

    static var primary: AppButtonStyle {
        AppButtonStyle(kind: .primary, size: .page, fill: ink, label: page, cornerRadius: buttonRadius)
    }
    static var quiet: QuietStyle { QuietStyle() }

    struct QuietStyle: PrimitiveButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            Button(role: configuration.role, action: configuration.trigger) {
                configuration.label.frame(maxWidth: .infinity, minHeight: DS.Row.minHeight)
            }
            .buttonStyle(.borderless)
            .font(.body)
            .foregroundStyle(FirstRun.ink)
        }
    }

    static let bodyFont = Font.body
    static func title(_ size: CGFloat) -> Font { .system(size: size, weight: .heavy).leading(.tight) }

    static func rgb(_ hex: UInt32) -> Color {
        Color(red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255)
    }

    static func adaptive(light: Color, dark: Color) -> Color {
        #if os(iOS)
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light) })
        #else
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(dark) : NSColor(light)
        })
        #endif
    }
}

struct FirstRunPage<Content: View, Actions: View, Corner: View>: View {
    let title: String
    var wordmark = false
    var onBack: (() -> Void)?
    var titleTrailingRoom: CGFloat = 0
    var cornerOverlap: CGFloat = 0
    var titlePoints: CGFloat = 42
    @ViewBuilder var content: Content
    @ViewBuilder var actions: Actions
    @ViewBuilder var corner: Corner
    @ScaledMetric(relativeTo: .largeTitle) private var titleScale: CGFloat = 1
    @Environment(\.horizontalSizeClass) private var widthClass

    @Environment(\.verticalSizeClass) private var heightClass

    private var roomy: Bool {
        #if os(macOS)
        true
        #else
        widthClass == .regular
        #endif
    }

    var body: some View {
        GeometryReader { window in
            if roomy { scrolling(window) } else { pinned(window) }
        }
        .background(FirstRun.page, ignoresSafeAreaEdges: .all)
    }

    private func scrolling(_ window: GeometryProxy) -> some View {
        let column = min(window.size.width, FirstRun.columnWidth)
        let bleed = max(0, (window.size.width - column) / 2)
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Spacer(minLength: 0)
                sections
                actionStack.padding(.top, DS.Space.xxl)
                Spacer(minLength: 0)
            }
            .environment(\.firstRunBleed, bleed)
            .environment(\.firstRunFullBleed, false)
            .frame(width: column)
            .padding(.bottom, DS.Space.s)
            .frame(maxWidth: .infinity, minHeight: window.size.height)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func pinned(_ window: GeometryProxy) -> some View {
        let smallest = FirstRunFit.artScales.last ?? 1
        return VStack(spacing: 0) {
            ViewThatFits(in: .vertical) {
                ForEach(FirstRunFit.artScales, id: \.self) { scale in
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        column(window, art: scale)
                        Spacer(minLength: DS.Space.xl)
                        Spacer(minLength: 0)
                        Spacer(minLength: 0)
                    }
                }
                ScrollView { column(window, art: smallest).padding(.bottom, DS.Space.l) }
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollClipDisabled()
            }
            actionStack
                .padding(.horizontal, FirstRun.margin)
                .padding(.top, DS.Space.s)
                .padding(.bottom, DS.Space.s)
                .background { FirstRun.page.ignoresSafeArea(.container, edges: [.bottom, .horizontal]) }
                .zIndex(1)
        }
    }

    private func column(_ window: GeometryProxy, art scale: CGFloat) -> some View {
        sections
            .environment(\.firstRunBleed, max(window.safeAreaInsets.leading, window.safeAreaInsets.trailing))
            .environment(\.firstRunFullBleed, true)
            .environment(\.firstRunArtFit, FirstRunFit.Art(scale: scale, width: window.size.width))
            .padding(.horizontal, FirstRun.margin)
            .frame(width: window.size.width)
    }

    private var sections: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            header
            if Corner.self != EmptyView.self, heightClass != .compact {
                VStack(spacing: 0) { corner }.padding(.top, -cornerOverlap)
            }
            VStack(alignment: .leading, spacing: DS.Space.l) { content }
        }
    }

    private var actionStack: some View {
        VStack(spacing: DS.Space.s) { actions }
            #if os(macOS)
            .frame(maxWidth: 340)
            .frame(maxWidth: .infinity)
            #else
            .frame(maxWidth: .infinity)
            #endif
    }

    private var header: some View {
        #if os(macOS)
        let centered = wordmark && onBack == nil
        #else
        let centered = false
        #endif
        return VStack(alignment: centered ? .center : .leading, spacing: wordmark ? DS.Space.m : DS.Space.s) {
            if let onBack {
                Button(action: onBack) {
                    Image(systemName: "chevron.backward")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(FirstRun.ink)
                        .frame(width: DS.Row.minHeight, height: DS.Row.minHeight, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back")
            } else if wordmark {
                Text(verbatim: "banana")
                    .font(.system(size: 26, weight: .heavy, design: .rounded))
                    .foregroundStyle(FirstRun.ink)
                    .padding(.top, DS.Space.s)
                    .accessibilityHidden(true)
            } else {
                Color.clear.frame(height: DS.Space.l)
            }
            Text(title)
                .font(FirstRun.title(titlePoints * titleScale))
                .tracking(-0.6)
                .foregroundStyle(FirstRun.ink)
                .multilineTextAlignment(centered ? .center : .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.trailing, centered ? 0 : titleTrailingRoom)
                .accessibilityAddTraits(.isHeader)
        }
        .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
    }
}

extension FirstRunPage where Corner == EmptyView {
    init(title: String, wordmark: Bool = false, onBack: (() -> Void)? = nil, titlePoints: CGFloat = 42,
         @ViewBuilder content: () -> Content, @ViewBuilder actions: () -> Actions) {
        self.init(title: title, wordmark: wordmark, onBack: onBack, titlePoints: titlePoints,
                  content: content, actions: actions, corner: { EmptyView() })
    }
}

private struct FirstRunArtFitKey: EnvironmentKey { static let defaultValue = FirstRunFit.Art(scale: 1, width: 0) }
private struct FirstRunBleedKey: EnvironmentKey { static let defaultValue: CGFloat = 0 }
private struct FirstRunFullBleedKey: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    var firstRunBleed: CGFloat {
        get { self[FirstRunBleedKey.self] }
        set { self[FirstRunBleedKey.self] = newValue }
    }
    var firstRunArtFit: FirstRunFit.Art {
        get { self[FirstRunArtFitKey.self] }
        set { self[FirstRunArtFitKey.self] = newValue }
    }
    var firstRunFullBleed: Bool {
        get { self[FirstRunFullBleedKey.self] }
        set { self[FirstRunFullBleedKey.self] = newValue }
    }
}

private struct ProblemLine: View {
    let text: String
    let id: String
    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(DS.Palette.danger)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier(id)
    }
}

private struct TimeChooser: View {
    @Binding var minutes: Int
    let range: ClosedRange<Int>
    let track: Color
    let id: String
    @ScaledMetric(relativeTo: .largeTitle) private var clockSize: CGFloat = 80
    @ScaledMetric(relativeTo: .title2) private var periodSize: CGFloat = 24

    var body: some View {
        VStack(spacing: DS.Space.m) {
            clock
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(DayClock.label(minutes))
                .accessibilityIdentifier(id)
                .accessibilityAdjustableAction { direction in
                    let step = direction == .increment ? 15 : direction == .decrement ? -15 : 0
                    minutes = min(max(minutes + step, range.lowerBound), range.upperBound)
                }
            strip
        }
    }

    private var clock: some View {
        let parts = DayClock.parts(minutes)
        return HStack(alignment: .firstTextBaseline, spacing: DS.Space.xs) {
            Text(parts.time)
                .font(.system(size: clockSize, weight: .heavy, design: .rounded).monospacedDigit())
                .contentTransition(.numericText())
            if let period = parts.period {
                Text(period).font(.system(size: periodSize, weight: .semibold, design: .rounded))
            }
        }
        .foregroundStyle(FirstRun.ink)
        .animation(.snappy(duration: 0.2), value: minutes)
        .lineLimit(1)
        .minimumScaleFactor(0.6)
    }

    private var strip: some View {
        let ticks = TimeTicks.around(minutes, in: range)
        return ZStack {
            Capsule().fill(track).frame(height: 3).padding(.horizontal, -DS.Space.s)
            HStack(spacing: 0) {
                ForEach(ticks, id: \.self) { tick in
                    let chosen = tick == (minutes / TimeTicks.step) * TimeTicks.step
                    Button {
                        minutes = tick
                    } label: {
                        VStack(spacing: DS.Space.s) {
                            Circle()
                                .fill(chosen ? FirstRun.ink : track)
                                .frame(width: chosen ? 18 : 9, height: chosen ? 18 : 9)
                                .frame(height: 18)
                            Text(DayClock.parts(tick).time)
                                .font(chosen ? .callout.weight(.bold) : .callout)
                                .monospacedDigit()
                                .foregroundStyle(FirstRun.ink)
                        }
                        .frame(maxWidth: .infinity, minHeight: DS.Row.minHeight)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(DayClock.label(tick))
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                    .accessibilityIdentifier("onboarding.time.\(tick)")
                }
            }
            .alignmentGuide(VerticalAlignment.center) { $0[VerticalAlignment.top] + 9 }
        }
        .animation(.snappy(duration: 0.2), value: ticks)
    }
}

enum DayClock {
    static func date(_ minutes: Int) -> Date {
        Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date()
    }

    static func label(_ minutes: Int) -> String { date(minutes).formatted(date: .omitted, time: .shortened) }

    static func hour(_ hour: Int, withPeriod: Bool = false) -> String {
        let parts = parts(hour * 60)
        let time = parts.time.hasSuffix(":00") ? String(parts.time.dropLast(3)) : parts.time
        return withPeriod ? [time, parts.period].compactMap { $0 }.joined(separator: " ") : time
    }

    static func parts(_ minutes: Int) -> (time: String, period: String?) {
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.setLocalizedDateFormatFromTemplate("jmm")
        let full = formatter.string(from: date(minutes))
        let symbols = [formatter.amSymbol, formatter.pmSymbol].compactMap { $0 }
        for symbol in symbols where full.contains(symbol) {
            let time = full.replacingOccurrences(of: symbol, with: "").trimmingCharacters(in: .whitespaces.union(.init(charactersIn: "\u{202F}")))
            return (time, symbol)
        }
        return (full, nil)
    }
}

private struct ModuleChooser: View {
    @Binding var choice: ModuleChoice
    @ObservedObject private var availableModules = ModuleStore.shared

    private struct Row {
        let module: AppModule
        let title: String
    }

    private let rows = [
        Row(module: .workouts, title: "Track workouts and sleep"),
        Row(module: .food, title: "Log your meals"),
        Row(module: .notes, title: "Keep notes"),
        Row(module: .podcasts, title: "Listen to podcasts"),
    ]

    private var showsEmail: Bool {
        #if DEBUG
        if OnboardingView.isSample { return ProcessInfo.processInfo.arguments.contains("--onboarding-email-eligible") }
        #endif
        return OnboardingStore.emailInBuild && availableModules.emailAlwaysOn
    }

    private var everything: Bool {
        rows.filter { availableModules.selectable.contains($0.module) }.allSatisfy { choice.includes($0.module) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            line(title: "Plan your day", symbol: AppSection.plan.symbol,
                 colour: DS.Palette.Brand.yellow, glyph: DS.Palette.Brand.ink, on: true, fixed: true)
                .accessibilityElement(children: .combine)
                .accessibilityValue("Always on")
                .accessibilityIdentifier("onboarding.plan")
            if showsEmail {
                line(title: "Answer your email", symbol: AppModule.email.symbol,
                     colour: AppModule.email.tint, on: true, fixed: true)
                    .accessibilityElement(children: .combine)
                    .accessibilityValue("Always on")
                    .accessibilityIdentifier("onboarding.email")
            }
            ForEach(rows.filter { availableModules.selectable.contains($0.module) }, id: \.module) { row in
                let on = choice.includes(row.module)
                Button {
                    choice = choice.setting(row.module, on: !on)
                } label: {
                    line(title: row.module.statusLabel.map { "\(row.title) · \($0)" } ?? row.title,
                         symbol: row.module.symbol, colour: row.module.tint, on: on)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
                .disabled(!row.module.isAvailable)
                .accessibilityIdentifier("onboarding.module.\(row.module.rawValue)")
            }
            Button {
                choice = everything ? .planOnly : .everything
            } label: {
                line(title: "Everything", symbol: "infinity",
                     colour: FirstRun.ink, glyph: FirstRun.page, on: everything)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(everything ? .isSelected : [])
            .accessibilityIdentifier("onboarding.module.everything")
        }
    }

    private func line(title: String, symbol: String, colour: Color, glyph: Color? = nil,
                      on: Bool, fixed: Bool = false) -> some View {
        HStack(spacing: DS.Space.l) {
            IconTile(systemImage: symbol, tint: colour, size: DS.Row.glyphTile, glyph: glyph)
            let name = Text(title)
                .font(.title3)
                .foregroundStyle(FirstRun.ink)
                .fixedSize(horizontal: false, vertical: true)
            if fixed {
                let state = Text("Always on")
                    .font(.subheadline)
                    .foregroundStyle(FirstRun.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: DS.Space.s) {
                        name.fixedSize()
                        Spacer(minLength: 0)
                        state.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: DS.Space.xs) {
                        name
                        state
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                name
                Spacer(minLength: 0)
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.title)
                    .foregroundStyle(FirstRun.ink)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }
}

private struct AccountRows: View {
    let emails: [String]
    let adding: Bool
    let add: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(emails, id: \.self) { email in
                HStack(spacing: DS.Space.m) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(DS.Palette.success)
                        .accessibilityHidden(true)
                    Text(email)
                        .font(.body)
                        .foregroundStyle(FirstRun.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: DS.Row.minHeight)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(email), connected")
                Divider()
            }
            Button(action: add) {
                HStack(spacing: DS.Space.m) {
                    if adding { ProgressView().controlSize(.small) } else {
                        Image(systemName: "plus.circle").font(.title3).accessibilityHidden(true)
                    }
                    Text("Add another account").font(.body)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(FirstRun.ink)
                .frame(minHeight: DS.Row.minHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(adding)
            .accessibilityIdentifier("onboarding.other.add")
        }
    }
}

private struct CalendarChoiceList: View {
    let rows: [CalendarChoice]
    let change: ((inout SmartScheduleSettings) -> Void) -> Void
    @ScaledMetric(relativeTo: .body) private var column: CGFloat = 64
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize { stacked } else { table }
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { row in
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    name(row)
                    Toggle("Show", isOn: shown(row)).accessibilityIdentifier("onboarding.show.\(row.title)")
                    Toggle("Busy", isOn: busy(row)).accessibilityIdentifier("onboarding.busy.\(row.title)")
                }
                .font(.body)
                .foregroundStyle(FirstRun.ink)
                .tint(FirstRun.ink)
                .padding(.vertical, DS.Space.s)
                Divider()
            }
        }
    }

    private func name(_ row: CalendarChoice) -> some View {
        HStack(spacing: DS.Space.m) {
            Circle()
                .fill(row.colorHex.map { calendarTint($0) } ?? FirstRun.secondaryInk)
                .frame(width: 16, height: 16)
                .accessibilityHidden(true)
            Text(row.title)
                .font(.body)
                .foregroundStyle(FirstRun.ink)
                .lineLimit(2)
                .layoutPriority(1)
            if !row.isOwner {
                Text("Shared")
                    .font(.caption)
                    .foregroundStyle(FirstRun.secondaryInk)
                    .fixedSize()
                    .padding(.horizontal, DS.Space.s - 2)
                    .padding(.vertical, DS.Space.hair)
                    .background(Color.primary.opacity(DS.Tint.subtle), in: RoundedRectangle(cornerRadius: DS.Radius.chip))
            }
        }
    }

    private func shown(_ row: CalendarChoice) -> Binding<Bool> {
        Binding(get: { row.shown }, set: { on in change { CalendarChoices.setShown(on, for: row, in: &$0) } })
    }

    private func busy(_ row: CalendarChoice) -> Binding<Bool> {
        Binding(get: { row.busy }, set: { on in change { CalendarChoices.setBusy(on, for: row, in: &$0) } })
    }

    private var table: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                Text("Show").frame(width: column)
                Text("Busy").frame(width: column)
            }
            .font(.subheadline)
            .foregroundStyle(FirstRun.secondaryInk)
            .padding(.bottom, DS.Space.xs)
            .accessibilityHidden(true)
            Divider()
            ForEach(rows) { row in
                HStack(spacing: DS.Space.m) {
                    Circle()
                        .fill(row.colorHex.map { calendarTint($0) } ?? FirstRun.secondaryInk)
                        .frame(width: 16, height: 16)
                        .accessibilityHidden(true)
                    Text(row.title)
                        .font(.body)
                        .foregroundStyle(FirstRun.ink)
                        .lineLimit(1)
                        .layoutPriority(1)
                    if !row.isOwner {
                        Text("Shared")
                            .font(.caption)
                            .foregroundStyle(FirstRun.secondaryInk)
                            .fixedSize()
                            .padding(.horizontal, DS.Space.s - 2)
                            .padding(.vertical, DS.Space.hair)
                            .background(Color.primary.opacity(DS.Tint.subtle), in: RoundedRectangle(cornerRadius: DS.Radius.chip))
                    }
                    Spacer(minLength: DS.Space.s)
                    Toggle("Show \(row.title)", isOn: Binding(
                        get: { row.shown },
                        set: { on in change { CalendarChoices.setShown(on, for: row, in: &$0) } }))
                        .labelsHidden()
                        .frame(width: column)
                        .accessibilityIdentifier("onboarding.show.\(row.title)")
                    Toggle("\(row.title) makes you busy", isOn: Binding(
                        get: { row.busy },
                        set: { on in change { CalendarChoices.setBusy(on, for: row, in: &$0) } }))
                        .labelsHidden()
                        .frame(width: column)
                        .accessibilityIdentifier("onboarding.busy.\(row.title)")
                }
                .tint(FirstRun.ink)
                .frame(minHeight: 52)
                Divider()
            }
        }
    }
}

private struct FirstRunFailureCard: View {
    let message: String
    let problemID: String
    let retryID: String
    let retry: () -> Void

    var body: some View {
        VStack(spacing: DS.Space.s) {
            Text(message)
                .font(.body)
                .foregroundStyle(DS.Palette.danger)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(problemID)
            Button("Retry", action: retry)
                .buttonStyle(AppButtonStyle(kind: .secondary))
                .accessibilityIdentifier(retryID)
        }
        .padding(DS.Space.l)
        .frame(maxWidth: .infinity)
        .background(FirstRun.card, in: RoundedRectangle(cornerRadius: DS.Radius.panel, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: DS.Radius.panel, style: .continuous).strokeBorder(FirstRun.cardLine) }
        .accessibilityElement(children: .contain)
    }
}

private struct CopySummary: View {
    let state: OnboardingStore.CopiesState
    let retry: () -> Void

    var body: some View {
        switch state {
        case .failed(let message):
            FirstRunFailureCard(
                message: message,
                problemID: "onboarding.copies.problem",
                retryID: "onboarding.copies.retry",
                retry: retry
            )
            .accessibilityIdentifier("onboarding.copies.summary")
        case .idle, .loading, .ready, .applying:
            VStack(spacing: DS.Space.xs) {
                switch state {
                case .idle, .loading:
                    ProgressView().frame(minHeight: 56)
                        .accessibilityLabel("Working out what would be copied")
                case .ready(let preview, let updated):
                    numbers(preview, updated: updated)
                case .applying(let preview):
                    numbers(preview, updated: false)
                case .failed:
                    EmptyView()
                }
            }
            .padding(DS.Space.l)
            .frame(maxWidth: .infinity)
            .background(FirstRun.card, in: RoundedRectangle(cornerRadius: DS.Radius.panel, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: DS.Radius.panel, style: .continuous).strokeBorder(FirstRun.cardLine) }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("onboarding.copies.summary")
        }
    }

    @ViewBuilder private func numbers(_ preview: BusyCopyPreview, updated: Bool) -> some View {
        headline(preview)
        Text(detail(preview))
            .font(.subheadline)
            .foregroundStyle(FirstRun.secondaryInk)
            .multilineTextAlignment(.center)
        if updated {
            Text("Updated")
                .font(.caption.weight(.semibold))
                .foregroundStyle(DS.Palette.Brand.night)
                .padding(.horizontal, DS.Space.s)
                .padding(.vertical, DS.Space.hair)
                .background(FirstRun.yellow, in: Capsule())
                .accessibilityIdentifier("onboarding.copies.updated")
        }
    }

    private func headline(_ preview: BusyCopyPreview) -> some View {
        let names = preview.changing.map(\.title)
        let text = preview.creates == 0
            ? "Nothing to copy yet"
            : "\(preview.creates) Busy event\(preview.creates == 1 ? "" : "s") on \(OnboardingReceipt.line(names))"
        return Text(text)
            .font(.title3.weight(.bold))
            .foregroundStyle(FirstRun.ink)
            .multilineTextAlignment(.center)
    }

    private func detail(_ preview: BusyCopyPreview) -> String {
        var parts = ["From \(OnboardingReceipt.line(preview.sources))"]
        if let start = preview.start, let end = preview.end {
            parts.append((start..<max(end, start)).formatted(.interval.month(.abbreviated).day()))
        }
        if preview.updates > 0 { parts.append("\(preview.updates) updated") }
        if preview.removals > 0 { parts.append("\(preview.removals) removed") }
        return parts.joined(separator: " \u{00B7} ")
    }
}

private struct ReceiptRows: View {
    let receipt: OnboardingReceipt
    let copyProblem: String?

    var body: some View {
        VStack(spacing: 0) {
            row("Calendar", receipt.calendarLine)
            Divider()
            if let email = receipt.emailLine {
                row("Email", email)
                Divider()
            }
            row("Shown", receipt.shownLine)
            Divider()
            row("Busy", receipt.busyLine)
            Divider()
            row("Copies", receipt.copiesLine)
            if let copyProblem {
                HStack(alignment: .firstTextBaseline) {
                    Text(copyProblem)
                        .font(.footnote)
                        .foregroundStyle(DS.Palette.danger)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: DS.Space.s)
                    Button("Retry") { OccurrenceStore.shared.requestRecompute(reason: "first run copy retry") }
                        .buttonStyle(AppButtonStyle(kind: .secondary, size: .small))
                        .accessibilityIdentifier("onboarding.copies.retry")
                }
                .padding(.vertical, DS.Space.s)
            }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.l) {
            Text(label).foregroundStyle(FirstRun.secondaryInk)
            Spacer(minLength: DS.Space.s)
            Text(value)
                .foregroundStyle(FirstRun.ink)
                .multilineTextAlignment(.trailing)
        }
        .font(.body)
        .frame(minHeight: 50)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("onboarding.receipt.\(label.lowercased())")
    }
}

struct CalendarPrimer: View {
    var body: some View {
        DayPreview()
        Text("Start with your calendar")
            .font(.title.bold())
            .pageTitle()
            .accessibilityAddTraits(.isHeader)
        ReasonCard(reasons: [
            Reason(symbol: "calendar.day.timeline.left", text: "Your meetings on one timeline",
                   tint: DS.Palette.Brand.blue),
            Reason(symbol: "calendar.badge.plus", text: "Changes here save to Google",
                   tint: DS.Palette.Brand.green),
            Reason(symbol: "arrow.triangle.2.circlepath", text: "Sync through Banana Cloud",
                   tint: DS.Palette.Brand.purple),
        ])
    }
}

private struct DayPreview: View {
    private struct Entry: Identifiable {
        let id = UUID()
        let hour: String
        let title: String
        let time: String
        let tint: Color
        var tall = false
    }

    private let entries = [
        Entry(hour: "9", title: "Team standup", time: "9\u{2013}9:30 AM", tint: DS.Palette.Brand.blue),
        Entry(hour: "10", title: "Design review", time: "10\u{2013}11:30 AM", tint: DS.Palette.Brand.purple, tall: true),
        Entry(hour: "12", title: "Lunch with Sam", time: "12:30\u{2013}1:15 PM", tint: DS.Palette.Brand.green),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(spacing: DS.Space.s) {
                Image(systemName: "circle")
                    .foregroundStyle(DS.Palette.task)
                Text("Send the proposal")
                    .font(.footnote.weight(.medium))
                Text("due today")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.leading, 30 + DS.Space.s)
            ForEach(entries) { entry in
                HStack(alignment: .top, spacing: DS.Space.s) {
                    Text(entry.hour)
                        .font(.caption2.weight(.medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 30, alignment: .trailing)
                    HStack(spacing: 0) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(entry.title).font(.footnote.weight(.semibold))
                            Text(entry.time).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, DS.Space.s)
                        .padding(.vertical, DS.Space.xs + 2)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: entry.tall ? 50 : 38, alignment: .top)
                    .background(entry.tint.opacity(DS.Event.fill))
                    .clipShape(RoundedRectangle(cornerRadius: DS.Radius.block, style: .continuous))
                }
            }
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsCard()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("A sample day: a reminder due today, Team standup at 9, Design review at 10, Lunch with Sam at 12:30.")
    }
}
