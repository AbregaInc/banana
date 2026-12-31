import SwiftUI
import Charts

struct ReviewView: View {
    var from: AppSection = .plan
    var showsDoneButton = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.bottomBarShell) private var bottomBarShell
    @Environment(\.colorScheme) private var colorScheme
    #if BANANA_MODULE_WORKOUTS
    @EnvironmentObject private var fitness: FitnessStore
    @EnvironmentObject private var health: HealthKitStore
    #endif
    #if BANANA_MODULE_FOOD
    @EnvironmentObject private var wellness: WellnessStore
    #endif
    #if BANANA_MODULE_PODCASTS
    @EnvironmentObject private var history: ListenHistoryStore
    #endif
    @EnvironmentObject private var smart: SmartScheduleStore
    @AppStorage("reviewSpan") private var span: ReviewSpan = .week
    @State private var offset = 0
    @State private var selectedSubject: ReviewSubject?
    @State private var showingAnswer = false
    @ObservedObject private var modules = ModuleStore.shared

    private var period: RhythmPeriod { RhythmPeriod(granularity: span.granularity, offset: offset) }

    var body: some View {
        NavigationStack {
            #if os(macOS)
            macSplitView
                .pageNavigationTitle("Review", presented: showsDoneButton)
                #if BANANA_AI
                .sheet(isPresented: $showingAnswer) { AssistantView(showsDoneButton: true) }
                #endif
                .macToolbarLeading {
                    PageTitleMenu(title: "Review", identifier: "review.span") {
                        Picker("Span", selection: spanSelection) {
                            ForEach(ReviewSpan.allCases, id: \.self) { option in
                                Text(option.title).tag(option)
                            }
                        }
                        .pickerStyle(.inline)
                    }
                }
                .toolbar {
                    if showsDoneButton {
                        SheetClose { dismiss() }
                    }
                }
            #else
            List {
                #if BANANA_AI
                Section {
                    AgentAskRow { showingAnswer = true }
                        .listRowInsets(EdgeInsets(top: DS.Space.xs, leading: 0, bottom: DS.Space.xs, trailing: 0))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    AgentRecentQuestions { showingAnswer = true }
                }
                #endif
                Section {
                    ForEach(ReviewSubject.ordered(for: from, with: modules.effectiveChoice)) { subject in
                        NavigationLink(value: subject) { row(subject) }
                            .accessibilityIdentifier("review.\(subject.rawValue)")
                    }
                }
            }
            .shellBottomBarClearance()
            .readableColumn()
            .contentMargins(.top, DS.Space.s, for: .scrollContent)
            .safeAreaInset(edge: .top, spacing: 0) { dateLine }
            .pageNavigationTitle("Review", presented: true)
            #if BANANA_AI
            .sheet(isPresented: $showingAnswer) { AssistantView(showsDoneButton: true) }
            #endif
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !showsDoneButton {
                    ToolbarItem(placement: .topBarLeading) {
                        PageTitleText(title: "Review")
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
                ToolbarItem(placement: .principal) {
                    PageSwitch(label: "Span", selection: spanSelection, choices: ReviewSpan.allCases, title: \.title)
                        .accessibilityIdentifier("review.span")
                }
                if showsDoneButton {
                    SheetClose { dismiss() }
                }
            }
            .navigationDestination(for: ReviewSubject.self) { page($0) }
            #endif
        }
        .environment(\.bottomBarShell, showsDoneButton ? false : bottomBarShell)
    }

    #if os(macOS)
    private var macSplitView: some View {
        let subjects = ReviewSubject.ordered(for: from, with: modules.effectiveChoice)
        let activeSubject = subjects.first(where: { $0 == selectedSubject }) ?? subjects.first
        return WorkspaceColumns {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("Span", selection: spanSelection) {
                        ForEach(ReviewSpan.allCases, id: \.self) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("review.span")

                    HStack(spacing: 6) {
                        Button { offset -= 1 } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(.plain)
                        Text(offset == 0 || span == .week ? period.rangeLabel() : period.label())
                            .font(.system(size: 12.5, weight: .medium))
                            .frame(maxWidth: .infinity)
                        Button { offset = min(0, offset + 1) } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(.plain)
                        .disabled(!period.canGoForward)
                    }
                    .accessibilityIdentifier("review.period")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 12)

                Divider()

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(subjects) { subject in
                            let isSelected = activeSubject == subject
                            Button {
                                selectedSubject = subject
                            } label: {
                                HStack(spacing: 10) {
                                    IconTile(systemImage: subject.symbol, tint: tint(subject), style: .soft, size: 28)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(subject.title)
                                            .font(.system(size: 13, weight: .medium))
                                        Text(summary(subject))
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(
                                    isSelected
                                        ? DS.Palette.accent.opacity(colorScheme == .dark ? 0.24 : 0.14)
                                        : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("review.\(subject.rawValue)")
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 8)
                }

                #if BANANA_AI
                Divider()
                HStack {
                    Button {
                        showingAnswer = true
                    } label: {
                        Label("Ask Banana", systemImage: "sparkles")
                            .font(.system(size: 12.5, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color(nsColor: .linkColor))
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                #endif
            }
            .background(colorScheme == .dark ? Color.white.opacity(0.055) : Color.black.opacity(0.03))
        } detail: {
            Group {
                if let activeSubject {
                    NavigationStack {
                        subjectPage(activeSubject)
                    }
                    .id("\(activeSubject.rawValue)-\(span.rawValue)-\(offset)")
                } else {
                    ContentUnavailableView("No review modules enabled", systemImage: "chart.bar")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor))
        }
    }
    #endif

    private var spanSelection: Binding<ReviewSpan> {
        Binding(get: { span }, set: { span = $0; offset = 0 })
    }

    private var dateLine: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            if showsDoneButton {
                Text("Review")
                    .font(.title2.weight(.bold))
                    .padding(.horizontal, DS.Space.l)
                    .padding(.top, DS.Space.xs)
            }
            DateLine(current: "This \(span.rawValue)",
                     dates: offset == 0 || span == .week ? period.rangeLabel() : period.label(),
                     isCurrent: offset == 0, canGoForward: period.canGoForward, unit: span.rawValue,
                     home: "Now", titleIdentifier: "review.period",
                     step: { offset = min(0, offset + $0) }, toCurrent: { offset = 0 })
        }
        .frame(maxWidth: LayoutClass.readableWidth)
        .frame(maxWidth: .infinity)
        .background(DS.Palette.page)
    }

    private func row(_ subject: ReviewSubject) -> some View {
        HStack(spacing: DS.Space.m) {
            IconTile(systemImage: subject.symbol, tint: tint(subject), style: .soft)
            VStack(alignment: .leading, spacing: DS.Space.hair) {
                Text(subject.title).font(.body.weight(.medium))
                Text(summary(subject))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func tint(_ subject: ReviewSubject) -> Color {
        switch subject {
        case .fitness: DS.Palette.accent
        case .sleep: DS.Palette.Feature.wake
        case .food: DS.Palette.Feature.food
        case .listening: DS.Palette.Brand.purple
        }
    }

    private func summary(_ subject: ReviewSubject) -> String {
        let (start, end) = period.range()
        switch subject {
        #if BANANA_MODULE_WORKOUTS
        case .fitness:
            let workouts = WorkoutEntry.merge(summaries: fitness.summaries, health: health.workouts,
                                              hiddenHealthIDs: health.hiddenWorkoutIDs)
                .filter { $0.start >= start && $0.start < end }
            guard !workouts.isEmpty else { return "No workouts" }
            let minutes = workouts.reduce(0) { $0 + $1.duration } / 60
            return "\(workouts.count) \(workouts.count == 1 ? "workout" : "workouts") \u{00B7} \(ReviewMath.clock(minutes: minutes))"
        case .sleep:
            let nights = health.trends.nights.filter { $0.wake >= start && $0.wake < end }
            guard !nights.isEmpty else { return "No nights" }
            let average = nights.reduce(0) { $0 + $1.asleepMinutes } / Double(nights.count)
            return "\(ReviewMath.clock(minutes: average)) a night"
        #endif
        #if BANANA_MODULE_FOOD
        case .food:
            let days = ReviewMath.perDay(wellness.meals.map { ($0.date, $0.totals.calories) }, from: start, to: end)
            guard let average = ReviewMath.averageOfLoggedDays(days.map(\.value)) else { return "Nothing logged" }
            let logged = days.filter { $0.value > 0 }.count
            return "\(Int(average.rounded()).formatted()) kcal/day \u{00B7} \(logged) \(logged == 1 ? "day" : "days")"
        #endif
        #if BANANA_MODULE_PODCASTS
        case .listening:
            let events = history.events.filter { $0.date >= start && $0.date < end }
            guard !events.isEmpty else { return "Nothing played" }
            let minutes = events.reduce(0) { $0 + $1.duration } / 60
            let episodeCount = "\(events.count) \(events.count == 1 ? "episode" : "episodes")"
            guard minutes >= 1 else { return episodeCount }
            return "\(ReviewMath.clock(minutes: minutes)) \u{00B7} \(episodeCount)"
        #endif
        #if !(BANANA_MODULE_WORKOUTS && BANANA_MODULE_FOOD && BANANA_MODULE_PODCASTS)
        default: _ = (start, end); return ""
        #endif
        }
    }

    @ViewBuilder private func page(_ subject: ReviewSubject) -> some View {
        if modules.includes(subject.module) { subjectPage(subject) }
    }

    @ViewBuilder private func subjectPage(_ subject: ReviewSubject) -> some View {
        switch subject {
        #if BANANA_MODULE_WORKOUTS
        case .fitness: ReviewFitnessPage(period: period)
        case .sleep: SleepView()
        #endif
        #if BANANA_MODULE_FOOD
        case .food: ReviewFoodPage(period: period, onOpenDay: showsDoneButton ? { dismiss() } : nil)
        #endif
        #if BANANA_MODULE_PODCASTS
        case .listening:
            let range = period.range()
            ListenHistoryView(span: TrendSpan(start: range.start, end: range.end))
        #endif
        #if !(BANANA_MODULE_WORKOUTS && BANANA_MODULE_FOOD && BANANA_MODULE_PODCASTS)
        default: EmptyView()
        #endif
        }
    }
}

#if BANANA_MODULE_WORKOUTS
private struct ReviewFitnessPage: View {
    let period: RhythmPeriod
    @EnvironmentObject private var health: HealthKitStore

    var body: some View {
        let now = Date()
        let spans = MetricTrends.spans(for: period, calendar: .app, now: now)
        let trends = TrendsData.trends(health, current: spans.current, previous: spans.previous, now: now)
        let days = Calendar.app.dateComponents([.day], from: spans.current.start, to: spans.current.end).day ?? 7
        let window = TrendWindow(period.granularity)
        #if os(macOS)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Fitness")
                        .font(.system(size: 17, weight: .semibold))
                    Spacer()
                    Text(MetricTrends.comparisonLabel(for: period, calendar: .app, now: now))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                if trends.isEmpty {
                    ContentUnavailableView("No Health data yet", systemImage: "heart.text.square")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 48)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 250, maximum: 380), spacing: 12)], spacing: 12) {
                        ForEach(trends) { trend in
                            NavigationLink {
                                TrendDetailView(kind: trend.kind, window: window)
                            } label: {
                                TrendCard(trend: trend, daily: trend.kind.series(health.trends), window: days)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 10)
                                    .background(
                                        Color.primary.opacity(0.035),
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    )
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                                    }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    NavigationLink {
                        TrendsView(window: window)
                    } label: {
                        Label("All measures", systemImage: "chart.line.uptrend.xyaxis")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Color(nsColor: .linkColor))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 4)
                    .accessibilityIdentifier("review.fitness.all")
                }
            }
            .padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        #else
        List {
            if trends.isEmpty {
                ContentUnavailableView("No Health data yet", systemImage: "heart.text.square",
                                       description: Text("Measures appear once your iPhone has read Apple Health."))
            } else {
                Section {
                    ForEach(trends) { trend in
                        NavigationLink {
                            TrendDetailView(kind: trend.kind, window: window)
                        } label: {
                            TrendCard(trend: trend, daily: trend.kind.series(health.trends), window: days)
                        }
                    }
                    NavigationLink {
                        TrendsView(window: window)
                    } label: {
                        Label("All measures", systemImage: "chart.line.uptrend.xyaxis")
                    }
                    .accessibilityIdentifier("review.fitness.all")
                } header: {
                    Text(MetricTrends.comparisonLabel(for: period, calendar: .app, now: now))
                }
            }
        }
        .shellBottomBarClearance()
        .readableColumn()
        .navigationTitle("Fitness")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await health.refresh() }
        #endif
    }
}
#endif

#if BANANA_MODULE_FOOD
private struct ReviewFoodPage: View {
    let period: RhythmPeriod
    var onOpenDay: (() -> Void)?
    @EnvironmentObject private var wellness: WellnessStore
    @ObservedObject private var shell = ShellNavigation.shared

    var body: some View {
        let (start, end) = period.range()
        let days = ReviewMath.perDay(wellness.meals.map { ($0.date, $0.totals.calories) }, from: start, to: end)
            .filter { $0.day <= Date() }
        let average = ReviewMath.averageOfLoggedDays(days.map(\.value))
        let bars = period.granularity == .year ? ReviewMath.monthlyAverages(days) : days
        List {
            if average == nil {
                ContentUnavailableView("Nothing logged", systemImage: "fork.knife",
                                       description: Text("Meals you log in Food show up here."))
            } else {
                Section {
                    Chart(bars, id: \.day) { day in
                        BarMark(x: .value("Day", day.day, unit: period.granularity == .year ? .month : .day),
                                y: .value("Calories", day.value))
                            .foregroundStyle(DS.Palette.accent)
                    }
                    .frame(height: 160)
                    .padding(.vertical, DS.Space.s)
                    .accessibilityIdentifier("review.food.chart")
                    if let average {
                        LabeledContent("Average per logged day", value: "\(Int(average.rounded()).formatted()) kcal")
                    }
                    LabeledContent("Days logged", value: "\(days.filter { $0.value > 0 }.count) of \(days.count)")
                }
                if period.granularity != .year {
                    Section("Days") {
                        ForEach(days.reversed(), id: \.day) { day in
                            Button { open(day.day) } label: {
                                LabeledContent {
                                    if day.value > 0 {
                                        Text("\(Int(day.value.rounded()).formatted()) kcal").foregroundStyle(.primary)
                                    } else {
                                        Text("Not logged").foregroundStyle(.secondary)
                                    }
                                } label: {
                                    Text(day.day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                                }
                            }
                            .tint(.primary)
                        }
                    }
                }
                EnergyBalanceReport(meals: wellness.meals) { balance in
                    Section {
                        EnergyBalanceCard(balance: balance)
                    } header: {
                        Text(EnergyBalanceCard.title)
                    }
                }
            }
        }
        .shellBottomBarClearance()
        .readableColumn()
        .navigationTitle("Food")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func open(_ day: Date) {
        shell.state.nutritionDay = Calendar.current.isDateInToday(day) ? nil : day
        #if os(macOS)
        MacNavigator.shared.section = .nutrition
        #else
        shell.state.tab = .nutrition
        #endif
        onOpenDay?()
    }
}
#endif
