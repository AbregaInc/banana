#if BANANA_MODULE_FOOD
import SwiftUI

struct WideNutritionView: View {
    var bodyPage: BodyPage? = nil
    @EnvironmentObject private var wellness: WellnessStore
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.colorScheme) private var colorScheme
    #if os(iOS)
    @Environment(\.bottomBarShell) private var bottomBarShell
    #endif
    @ObservedObject private var toasts = ToastCenter.shared
    @State private var selectedSupplementID: UUID?

    @ObservedObject private var shell = ShellNavigation.shared
    private var day: Date {
        get {
            let today = Calendar.current.startOfDay(for: Date())
            return shell.state.nutritionDay.map { min(Calendar.current.startOfDay(for: $0), today) } ?? today
        }
        nonmutating set {
            shell.state.nutritionDay = Calendar.current.isDateInToday(newValue) ? nil : newValue
        }
    }
    private var dayBinding: Binding<Date> { Binding(get: { day }, set: { day = $0 }) }
    @State private var scanning = false
    @State private var phrase = ""
    @State private var capture: Capture?
    @State private var editingMeal: MealEntry?
    @State private var hoveredMeal: UUID?
    @State private var editingSupplement: SupplementSchedule?
    @State private var addingSupplement = false
    @State private var hoveredSupplement: UUID?
    @ObservedObject private var hub = AnchoredTimingHub.shared
    @ObservedObject private var inbox = MealInboxStore.shared
    @State private var adding: Adding?
    @State private var reviewing: MealDayRequest?
    @State private var enteringByHand: MealInboxItem?
    @State private var dropTargeted = false
    @State private var showingMyFoods = false
    #if os(iOS)
    @State private var scanningGroceries = false
    #endif
    @State private var showingRecentMeals = false
    @State private var searching = false
    @State private var addingByHand = false

    private struct Adding: Identifiable {
        let id = UUID()
        let day: Date
        var images: [Data] = []
    }

    private struct Capture: Identifiable {
        let id = UUID()
        let phrase: String
    }

    private var calendar: Calendar { .current }
    private var isToday: Bool { calendar.isDateInToday(day) }
    private var mealIndex: NutritionDays.Index { wellness.mealIndex(hiding: toasts.hiddenIDs) }
    private var dayMeals: [MealEntry] { mealIndex.meals(on: day) }

    var body: some View {
        ScrollViewReader { proxy in
            page
                #if DEBUG
                .task {
                    guard EnergyBalance.Preview.requested() != nil else { return }
                    try? await Task.sleep(for: .milliseconds(600))
                    proxy.scrollTo(EnergyBalanceCard.title, anchor: .center)
                }
                .task {
                    guard ProcessInfo.processInfo.arguments.contains("--timing-suggestions") else { return }
                    try? await Task.sleep(for: .milliseconds(600))
                    proxy.scrollTo(Self.takenID, anchor: .top)
                }
                #endif
        }
    }

    private var page: some View {
        Group {
            #if os(macOS)
            if bodyPage == .taken {
                macTakenSplitView
            } else {
                macFoodSplitView
            }
            #else
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.xl) {
                    header
                    if bodyPage != .taken {
                        dayCard
                        if !inbox.items.isEmpty { backlog }
                        logField
                        meals
                        let index = mealIndex
                        EstimateLearningCard(meals: index.visible, key: .init(revision: wellness.mealRevision, hiddenIDs: index.hiddenIDs))
                    }
                    if bodyPage != .food { taken }
                }
                .frame(maxWidth: 720, alignment: .leading)
                .padding(.horizontal, DS.Space.xl)
                .padding(.vertical, DS.Space.l)
                .frame(maxWidth: .infinity)
            }
            #endif
        }
        .pageNavigationTitle(bodyPage == .taken ? "Taken" : "Food")
        #if os(macOS)
        .macToolbarLeading {
            let anchor = PlanPaging.anchorTitle(start: day, days: 1)
            MacPeriodPagingControls(
                days: 1,
                anchorPrimary: anchor.primary,
                anchorSecondary: anchor.secondary,
                fullRangeHelp: dayTitle,
                offset: isToday ? 0 : -1,
                canGoForward: !isToday,
                dateIdentifier: "nutrition.day",
                selectedDate: day,
                latestDate: Date(),
                onPickDate: { picked in
                    let today = calendar.startOfDay(for: Date())
                    day = min(calendar.startOfDay(for: picked), today)
                },
                step: stepDay,
                toCurrent: returnToToday
            )
        }
        .macToolbarActions {
            if bodyPage == .taken {
                MoreMenu {
                    Button("Add medication or supplement", systemImage: "plus") { addingSupplement = true }
                }
            }
        }
        #else
        .navigationBarTitleDisplayMode(.inline)
        .background(Color(uiColor: .systemGroupedBackground))
        .toolbar {
            ReviewToolbarItem(section: .nutrition)
            if bottomBarShell {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { capture = Capture(phrase: "") } label: { Label("Describe", systemImage: "text.bubble") }
                        Button { searching = true } label: { Label("Search", systemImage: "magnifyingglass") }
                        Button { scanning = true } label: { Label("Scan", systemImage: "barcode.viewfinder") }
                        Button { adding = Adding(day: day) } label: { Label("Photos", systemImage: "photo.on.rectangle.angled") }
                        Button { showingRecentMeals = true } label: { Label("Recent meals", systemImage: "clock.arrow.circlepath") }
                        Button { addingByHand = true } label: { Label("By hand", systemImage: "square.and.pencil") }
                        Divider()
                        Button { addingSupplement = true } label: { Label("Something you take", systemImage: "pills") }
                    } label: {
                        Image(systemName: "plus")
                            .foregroundStyle(.primary)
                    }
                    .tint(.primary)
                    .accessibilityLabel("Add")
                    .accessibilityIdentifier("nutrition.add")
                }
            }
            ToolbarItem(placement: .automatic) { MoreMenu() }
        }
        .bodySwitch(title: "Food")
        #endif
        .addMenu(identifier: "nutrition.add") {
            Button { showingRecentMeals = true } label: { Label("Recent meals", systemImage: "clock.arrow.circlepath") }
                .accessibilityIdentifier("wellness.recentMeals")
            Button { searching = true } label: { Label("Search", systemImage: "magnifyingglass") }
                .accessibilityIdentifier("nutrition.search")
            #if os(iOS)
            Button { scanning = true } label: { Label("Scan", systemImage: "barcode.viewfinder") }
                .accessibilityIdentifier("nutrition.scan")
            #endif
            Button { adding = Adding(day: day) } label: { Label("Photos", systemImage: "photo.on.rectangle.angled") }
                .accessibilityIdentifier("nutrition.addPhotos")
            Divider()
            Button { addingSupplement = true } label: { Label("Something you take", systemImage: "pills") }
                .accessibilityIdentifier("nutrition.addSupplement")
        }
        .onAdd(.recentMeal, .describeMeal, .searchFood, .scanFood, .mealPhotos, .mealByHand, .groceries, .supplement) { kind in
            switch kind {
            #if os(iOS)
            case .scanFood: scanning = true
            case .groceries: scanningGroceries = true
            #endif
            case .recentMeal: showingRecentMeals = true
            case .mealByHand: addingByHand = true
            case .describeMeal: capture = Capture(phrase: "")
            case .mealPhotos: adding = Adding(day: day)
            case .supplement: addingSupplement = true
            default: searching = true
            }
        }
        .dropDestination(for: DroppedMealImage.self) { images, _ in
            guard !images.isEmpty else { return false }
            adding = Adding(day: day, images: images.map(\.data))
            return true
        } isTargeted: { dropTargeted = $0 }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: DS.Radius.panel, style: .continuous)
                    .strokeBorder(DS.Palette.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .padding(DS.Space.s)
                    .allowsHitTesting(false)
            }
        }
        .sheet(isPresented: $showingRecentMeals) { RecentMealsView(day: day).environmentObject(wellness) }
        .sheet(isPresented: $addingByHand) {
            FoodTextCaptureView(byHandOn: day).environmentObject(wellness)
        }
        .sheet(isPresented: $searching) {
            FoodTextCaptureView(searchingOn: day)
                .environmentObject(wellness)
        }
        .sheet(isPresented: $scanning) {
            FoodTextCaptureView(scanningOn: day)
                .environmentObject(wellness)
        }
        .sheet(item: $capture) { capture in
            FoodTextCaptureView(initialPhrase: capture.phrase, parseOnOpen: !capture.phrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, day: day)
                .environmentObject(wellness)
        }
        .sheet(item: $adding) { adding in
            MealDumpView(day: adding.day, initialImages: adding.images)
                .environmentObject(settings)
        }
        .sheet(item: $reviewing) { request in
            MealDayReviewView(day: request.day).environmentObject(wellness)
        }
        .sheet(item: $enteringByHand) { item in
            FoodTextCaptureView(reviewing: item).environmentObject(wellness)
        }
        .sheet(item: $editingMeal) { meal in
            FoodTextCaptureView(editing: meal)
                .environmentObject(wellness)
        }
        .sheet(item: $editingSupplement) { supplement in
            MacSupplementEditor(supplement: supplement, onDelete: { SupplementActions.deferDelete(supplement, in: wellness) })
                .environmentObject(wellness)
        }
        .sheet(isPresented: $showingMyFoods) { MyFoodsView() }
        #if os(iOS)
        .fullScreenCover(isPresented: $scanningGroceries) { GroceryScanView() }
        #endif
        .sheet(isPresented: $addingSupplement) {
            MacSupplementEditor(supplement: nil, onDelete: nil)
                .environmentObject(wellness)
        }
    }

    private var dayTitle: String {
        day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }

    private func stepDay(_ delta: Int) { day = NutritionDays.step(day, by: delta) }
    private func returnToToday() { day = Calendar.current.startOfDay(for: Date()) }

    #if os(iOS)
    private var header: some View {
        DateLine(current: "Today", dates: dayTitle, isCurrent: isToday, canGoForward: !isToday,
                 titleIdentifier: "nutrition.day", step: stepDay, toCurrent: returnToToday)
    }
    #endif

    #if os(macOS)
    private var macFoodSplitView: some View {
        let total = mealIndex.total(on: day)
        return WorkspaceColumns {
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.l) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(day, format: .dateTime.month(.wide).year())
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            HStack(spacing: 4) {
                                Button { stepDay(-7) } label: {
                                    Image(systemName: "chevron.left")
                                        .font(.system(size: 11, weight: .semibold))
                                        .frame(width: 22, height: 22)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Previous week")
                                Button { stepDay(7) } label: {
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 11, weight: .semibold))
                                        .frame(width: 22, height: 22)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(isToday)
                                .accessibilityLabel("Next week")
                            }
                        }
                        NutritionWeekStrip(day: dayBinding, index: mealIndex)
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: DS.Space.s) {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(dayMeals.isEmpty ? "0" : "\(Int(total.calories.rounded()).formatted())")
                                .font(.system(size: 28, weight: .semibold).monospacedDigit())
                            Text("kcal")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                        }
                        VStack(spacing: 6) {
                            macMacroBar("Protein", grams: dayMeals.isEmpty ? 0 : total.proteinGrams, color: DS.Palette.Macro.protein)
                            macMacroBar("Carbs", grams: dayMeals.isEmpty ? 0 : total.carbohydrateGrams, color: DS.Palette.Macro.carbs)
                            macMacroBar("Fat", grams: dayMeals.isEmpty ? 0 : total.fatGrams, color: DS.Palette.Macro.fat)
                        }
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: DS.Space.s) {
                        HStack(spacing: 8) {
                            ZStack(alignment: .leading) {
                                if phrase.isEmpty {
                                    Text("Log a meal\u{2026}")
                                        .font(.system(size: 13))
                                        .foregroundStyle(Color.secondary.opacity(0.75))
                                        .allowsHitTesting(false)
                                }
                                TextField("", text: $phrase)
                                    .labelsHidden()
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 13))
                                    .onSubmit(log)
                                    .accessibilityLabel("What did you eat?")
                                    .accessibilityIdentifier("nutrition.phrase")
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.24 : 0.16), lineWidth: 0.75)
                            }
                            Button("Log", action: log)
                                .buttonStyle(.primarySmall)
                                .disabled(trimmedPhrase.isEmpty)
                        }
                        HStack(spacing: DS.Space.m) {
                            Button { showingRecentMeals = true } label: {
                                Label("Recent", systemImage: "clock.arrow.circlepath")
                                    .font(.system(size: 12))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Color(nsColor: .linkColor))
                            .accessibilityIdentifier("nutrition.recentMeals")
                            Button { showingMyFoods = true } label: {
                                Label("My foods", systemImage: "basket")
                                    .font(.system(size: 12))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Color(nsColor: .linkColor))
                            .accessibilityIdentifier("nutrition.myFoods")
                            Spacer()
                            Button { addingByHand = true } label: {
                                Label("Manual", systemImage: "plus")
                                    .font(.system(size: 12))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Color(nsColor: .linkColor))
                        }
                    }

                    if !dayMeals.isEmpty {
                        Divider()
                        macDayBreakdown
                    }
                }
                .padding(DS.Space.l)
            }
            .background(colorScheme == .dark ? Color.white.opacity(0.055) : Color.black.opacity(0.03))
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.l) {
                    Text(isToday ? "Today" : dayTitle)
                        .font(.system(size: 17, weight: .semibold))
                    if !inbox.items.isEmpty { backlog }
                    macMealsList
                    let index = mealIndex
                    EstimateLearningCard(meals: index.visible, key: .init(revision: wellness.mealRevision, hiddenIDs: index.hiddenIDs))
                }
                .padding(24)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor))
        }
    }

    private var macDayBreakdown: some View {
        let grouped = Dictionary(grouping: dayMeals) { DayPart.of($0.date) }
        let dayKcal = max(1, mealIndex.total(on: day).calories)
        return VStack(alignment: .leading, spacing: 8) {
            Text("By time of day")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
            ForEach(DayPart.allCases, id: \.self) { part in
                let partKcal = grouped[part].map { NutritionDays.total($0).calories } ?? 0
                let share = min(1, max(0, partKcal / dayKcal))
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(part.rawValue)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int(partKcal.rounded()).formatted()) kcal")
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.primary.opacity(0.08))
                            Capsule()
                                .fill(DS.Palette.accent)
                                .frame(width: geo.size.width * share)
                        }
                    }
                    .frame(height: 5)
                }
            }
        }
    }

    private func macMacroBar(_ title: String, grams: Double, color: Color) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(title)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
            Spacer()
            Text("\(Int(grams.rounded())) g")
                .font(.system(size: 12.5, weight: .medium).monospacedDigit())
        }
    }

    @ViewBuilder
    private var macMealsList: some View {
        let dayMeals = self.dayMeals
        if dayMeals.isEmpty {
            ContentUnavailableView {
                Label("No food logged", systemImage: "fork.knife")
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 48)
        } else {
            let grouped = Dictionary(grouping: dayMeals) { DayPart.of($0.date) }
            VStack(alignment: .leading, spacing: 20) {
                ForEach(DayPart.allCases, id: \.self) { part in
                    if let meals = grouped[part] {
                        VStack(alignment: .leading, spacing: 0) {
                            HStack {
                                Text(part.rawValue)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(NutritionText.kcal(NutritionDays.total(meals)))
                                    .font(.system(size: 12).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.bottom, 8)
                            Divider()
                            ForEach(Array(meals.enumerated()), id: \.element.id) { index, meal in
                                mealRow(meal)
                                if index + 1 < meals.count {
                                    Divider().padding(.leading, DS.Space.m + 58 + DS.Space.m)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private var macTakenSplitView: some View {
        let activeSupplement = schedule.first(where: { $0.id == selectedSupplementID }) ?? schedule.first
        return WorkspaceColumns {
            VStack(spacing: 0) {
                if schedule.isEmpty {
                    ContentUnavailableView("Nothing to take yet", systemImage: "pills")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    TimelineView(.everyMinute) { minute in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                ForEach(Array(schedule.enumerated()), id: \.element.id) { index, supplement in
                                    let isSelected = activeSupplement?.id == supplement.id
                                    let nextSelected = schedule.indices.contains(index + 1) && activeSupplement?.id == schedule[index + 1].id
                                    let status = wellness.supplementStatus(supplement.id, on: day)
                                    let isTaken = status == .taken
                                    let dueSince = Calendar.current.isDate(day, inSameDayAs: minute.date)
                                        ? ActionItems.dueSince(supplement, marked: status != nil, due: hub.dueDate(supplement, now: minute.date), now: minute.date)
                                        : nil
                                    HStack(spacing: 10) {
                                        Button {
                                            wellness.logSupplement(supplement.id, status: isTaken ? .skipped : .taken,
                                                                   at: NutritionDays.doseDate(for: supplement, on: day))
                                        } label: {
                                            if isTaken {
                                                Image(systemName: "checkmark.circle.fill")
                                                    .font(.system(size: 16))
                                                    .symbolRenderingMode(.palette)
                                                    .foregroundStyle(Color.white, DS.Palette.success)
                                            } else {
                                                Image(systemName: "circle")
                                                    .font(.system(size: 16))
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel(isTaken ? "Mark \(supplement.name) not taken" : "Mark \(supplement.name) taken")

                                        Button {
                                            selectedSupplementID = supplement.id
                                        } label: {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(supplement.name)
                                                    .font(.system(size: 13, weight: .medium))
                                                    .lineLimit(1)
                                                Text(doseLine(supplement, dueSince: dueSince, now: minute.date))
                                                    .font(.system(size: 11.5))
                                                    .foregroundStyle(dueSince != nil ? DS.Palette.warning : Color.secondary)
                                                    .lineLimit(1)
                                            }
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 8)
                                    .background(
                                        isSelected ? DS.Palette.accent.opacity(colorScheme == .dark ? 0.24 : 0.14) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    )
                                    .contextMenu {
                                        Button("Delete", role: .destructive) {
                                            SupplementActions.deferDelete(supplement, in: wellness)
                                        }
                                    }
                                    if index + 1 < schedule.count && !isSelected && !nextSelected {
                                        Divider().padding(.leading, 36).padding(.trailing, 10)
                                    }
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 10)
                        }
                    }
                }
                Divider()
                HStack {
                    Button {
                        addingSupplement = true
                    } label: {
                        Label("Add Item", systemImage: "plus")
                            .font(.system(size: 12.5, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color(nsColor: .linkColor))
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .background(colorScheme == .dark ? Color.white.opacity(0.055) : Color.black.opacity(0.03))
        } detail: {
            Group {
                if let activeSupplement {
                    MacSupplementEditor(
                        supplement: activeSupplement,
                        embedded: true,
                        onDelete: { SupplementActions.deferDelete(activeSupplement, in: wellness) }
                    )
                    .id(activeSupplement.id)
                } else {
                    ContentUnavailableView("Select a supplement", systemImage: "pills")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor))
        }
        .id(Self.takenID)
        .task { await AnchorSuggestionStore.shared.refreshIfStale(maxAge: 2 * 60) }
    }
    #endif

    private var dayCard: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            NutritionWeekStrip(day: dayBinding, index: mealIndex)
            Divider()
            totals
                .padding(.horizontal, DS.Space.s)
                .padding(.bottom, DS.Space.s)
        }
        .padding(DS.Space.xs)
        .dsCard()
    }

    private var totals: some View {
        let total = mealIndex.total(on: day)
        return NutritionSummary(label: isToday ? "So far today" : "Total", macros: dayMeals.isEmpty ? nil : total)
    }

    private var trimmedPhrase: String { phrase.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var logField: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            logInput
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DS.Space.s) { foodActions }
                VStack(alignment: .leading, spacing: DS.Space.s) { foodActions }
            }
        }
        .padding(DS.Space.m)
        .dsCard()
    }

    private var logInput: some View {
        HStack(spacing: DS.Space.m) {
            Image(systemName: "text.bubble")
                .foregroundStyle(DS.Palette.accent)
            #if os(macOS)
            ZStack(alignment: .leading) {
                if phrase.isEmpty {
                    Text("What did you eat? \u{201C}2 eggs, toast and a flat white\u{201D}")
                        .foregroundStyle(Color(nsColor: .placeholderTextColor))
                        .lineLimit(1)
                        .allowsHitTesting(false)
                }
                TextField("", text: $phrase)
                    .labelsHidden()
                    .textFieldStyle(.plain)
                    .onSubmit(log)
                    .accessibilityLabel("What did you eat?")
                    .accessibilityIdentifier("nutrition.phrase")
            }
            #else
            TextField("What did you eat? \u{201C}2 eggs, toast and a flat white\u{201D}", text: $phrase)
                .textFieldStyle(.plain)
                .onSubmit(log)
                .accessibilityIdentifier("nutrition.phrase")
            #endif
            Button("Log", action: log)
                .buttonStyle(.primarySmall)
                .disabled(trimmedPhrase.isEmpty)
        }
    }

    @ViewBuilder private var foodActions: some View {
        Button { showingRecentMeals = true } label: { Label("Recent meals", systemImage: "clock.arrow.circlepath") }
            .buttonStyle(.secondary)
            .accessibilityIdentifier("nutrition.recentMeals")
        Button { showingMyFoods = true } label: {
            Label("My foods", systemImage: "basket")
        }
        .buttonStyle(.secondary)
        .help("Packages you\u{2019}ve scanned")
        .accessibilityIdentifier("nutrition.myFoods")
    }

    private func log() {
        guard !trimmedPhrase.isEmpty else { return }
        capture = Capture(phrase: trimmedPhrase)
        phrase = ""
    }

    private var backlog: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            Text("To log").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, DS.Space.xs)
            MealBacklogPanel(onReviewDay: { reviewing = MealDayRequest(day: $0) },
                             onEnterByHand: { enteringByHand = $0 })
                .padding(DS.Space.m)
                .dsCard()
        }
    }

    @ViewBuilder private var meals: some View {
        let dayMeals = self.dayMeals
        if dayMeals.isEmpty {
            ContentUnavailableView {
                Label("No food logged", systemImage: "fork.knife")
            } description: {
                Text(isToday ? "Meals you log here or on your iPhone show up in both places."
                             : "Nothing was logged on this day.")
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, DS.Space.l)
        } else {
            let grouped = Dictionary(grouping: dayMeals) { DayPart.of($0.date) }
            VStack(alignment: .leading, spacing: DS.Space.l) {
                ForEach(DayPart.allCases, id: \.self) { part in
                    if let meals = grouped[part] { partSection(part, meals) }
                }
            }
        }
    }

    private func partSection(_ part: DayPart, _ meals: [MealEntry]) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack {
                Text(part.rawValue).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Text(NutritionText.kcal(NutritionDays.total(meals)))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, DS.Space.xs)
            VStack(spacing: 0) {
                ForEach(Array(meals.enumerated()), id: \.element.id) { index, meal in
                    if index > 0 { Divider().padding(.leading, DS.Space.m) }
                    mealRow(meal)
                }
            }
            .clipShape(cardShape)
            .dsCard()
        }
    }

    private func mealRow(_ meal: MealEntry) -> some View {
        MealRowLabel(meal: meal)
            .padding(.horizontal, DS.Space.m)
            .padding(.vertical, DS.Space.s + 2)
            .frame(minHeight: DS.Row.minHeight)
            .background(hoveredMeal == meal.id ? DS.Palette.selection : Color.clear)
            .contentShape(Rectangle())
            .onTapGesture { editingMeal = meal }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { editingMeal = meal }
        .onHover { hoveredMeal = $0 ? meal.id : (hoveredMeal == meal.id ? nil : hoveredMeal) }
        .contextMenu {
            Button("Edit\u{2026}") { editingMeal = meal }
            Divider()
            Button("Delete", role: .destructive) { delete(meal) }
        }
        .accessibilityIdentifier("nutrition.meal")
    }

    private func delete(_ meal: MealEntry) {
        let wellness = wellness
        Task {
            await ToastCenter.shared.deferRemoval(
                id: meal.id.uuidString,
                message: "Deleted \u{201C}\(NutritionText.mealTitle(meal))\u{201D}",
                failure: { "Couldn\u{2019}t delete: \($0)" }
            ) {
                wellness.deleteMeal(meal.id)
                return nil
            }
        }
    }

    private var schedule: [SupplementSchedule] {
        wellness.supplements.filter { !toasts.hiddenIDs.contains($0.id.uuidString) }
    }

    private var taken: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            if bodyPage == nil {
                Text("Taken")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, DS.Space.xs)
            }
            TakenTimingOffers()
            if schedule.isEmpty {
                Text("Nothing to take yet")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(DS.Space.m)
                    .dsCard()
            } else {
                timingClashes
                TimelineView(.everyMinute) { minute in
                    VStack(spacing: 0) {
                        ForEach(Array(schedule.enumerated()), id: \.element.id) { index, supplement in
                            #if os(macOS)
                            if index > 0 { Divider().padding(.leading, DS.Space.m + 24 + DS.Space.m) }
                            #else
                            if index > 0 { Divider().padding(.leading, DS.Space.m + DS.Row.minHeight + DS.Space.m) }
                            #endif
                            doseRow(supplement, now: minute.date)
                        }
                    }
                    .clipShape(cardShape)
                    .dsCard()
                }
            }
        }
        .id(Self.takenID)
        .task { await AnchorSuggestionStore.shared.refreshIfStale(maxAge: 2 * 60) }
    }

    private static let takenID = "nutrition.taken"

    @ViewBuilder private var timingClashes: some View {
        if Calendar.current.isDateInToday(day) {
            let intakes = wellness.todaysIntakes()
            let conflicts = SupplementInteractions.conflicts(among: intakes)
            if !conflicts.isEmpty {
                let suggestions = SupplementInteractions.suggestions(among: intakes)
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    Text("Timing")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(conflicts.enumerated()), id: \.element.id) { index, conflict in
                            if index > 0 { Divider() }
                            SupplementClashRow(conflict: conflict, fix: SupplementClashRow.fix(for: conflict, in: suggestions))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(DS.Space.m)
                        }
                    }
                    .dsCard()
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("nutrition.timing")
            }
        }
    }

    private func doseRow(_ supplement: SupplementSchedule, now: Date) -> some View {
        let status = wellness.supplementStatus(supplement.id, on: day)
        let isTaken = status == .taken
        let dueSince = Calendar.current.isDate(day, inSameDayAs: now)
            ? ActionItems.dueSince(supplement, marked: status != nil, due: hub.dueDate(supplement, now: now), now: now)
            : nil
        return SupplementDoseRow(
            title: supplement.name,
            subtitle: doseLine(supplement, dueSince: dueSince, now: now),
            status: status,
            isDue: dueSince != nil,
            toggleAccessibilityLabel: isTaken ? "Mark \(supplement.name) not taken" : "Mark \(supplement.name) taken",
            onToggle: {
                wellness.logSupplement(supplement.id, status: isTaken ? .skipped : .taken,
                                       at: NutritionDays.doseDate(for: supplement, on: day))
            },
            onEdit: { editingSupplement = supplement }
        )
        .padding(.horizontal, DS.Space.m)
        .padding(.vertical, DS.Space.s + 2)
        .frame(minHeight: DS.Row.minHeight)
        .background(hoveredSupplement == supplement.id ? DS.Palette.selection : Color.clear)
        .background(dueSince == nil ? Color.clear : DS.Palette.warning.opacity(DS.Tint.soft))
        .onHover { hoveredSupplement = $0 ? supplement.id : (hoveredSupplement == supplement.id ? nil : hoveredSupplement) }
        .contextMenu {
            Button("Edit\u{2026}") { editingSupplement = supplement }
            Divider()
            Button("Delete", role: .destructive) { SupplementActions.deferDelete(supplement, in: wellness) }
        }
    }

    private func doseLine(_ supplement: SupplementSchedule, dueSince: Date?, now: Date) -> String {
        [supplement.dose,
         dueSince.map { ActionItems.dueText(since: $0, now: now) } ?? scheduledTime(supplement),
         supplement.enabled ? "" : "reminder off"]
            .filter { !$0.isEmpty }
            .joined(separator: " \u{00B7} ")
    }

    private func scheduledTime(_ supplement: SupplementSchedule) -> String {
        AnchoredTimingHub.shared.timeText(supplement, on: day)
    }

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
    }

}

struct MacSupplementEditor: View {
    @EnvironmentObject private var wellness: WellnessStore
    @Environment(\.dismiss) private var dismiss
    var embedded = false
    let onDelete: (() -> Void)?

    @State private var draft: SupplementEditorDraft
    private let initialDraft: SupplementEditorDraft
    @State private var confirmingDiscard = false
    @FocusState private var nameFocused: Bool
    @State private var searching = false
    @State private var filledNote = ""

    init(supplement: SupplementSchedule?, embedded: Bool = false, onDelete: (() -> Void)?) {
        self.embedded = embedded
        self.onDelete = onDelete
        let initial = SupplementEditorDraft(supplement: supplement)
        _draft = State(initialValue: initial)
        initialDraft = initial
    }

    private var hasUnsavedChanges: Bool {
        draft != initialDraft
    }

    var body: some View {
        #if os(macOS)
        macBody
        #else
        iosBody
        #endif
    }

    #if os(macOS)
    private var macBody: some View {
        VStack(spacing: 0) {
            if embedded {
                HStack(alignment: .center) {
                    Text(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? draft.kind.label : draft.name)
                        .font(.system(size: 16, weight: .semibold))
                        .lineLimit(1)
                    Spacer()
                    if let onDelete, !draft.isNew {
                        Button(role: .destructive) {
                            onDelete()
                        } label: {
                            Label("Delete", systemImage: "trash")
                                .font(.system(size: 12.5))
                        }
                        .buttonStyle(.secondarySmall)
                    }
                }
                .padding(.horizontal, 24)
                .frame(height: 52)
                Divider()
            } else {
                HStack {
                    Text(draft.isNew ? "New \(draft.kind.label)" : "Edit \(draft.kind.label)")
                        .font(.system(size: 15, weight: .semibold))
                    Spacer()
                }
                .padding(.horizontal, DS.Space.xl)
                .frame(height: 48)
                Divider()
            }
            Form {
                Section {
                    Picker("Type", selection: $draft.kind) {
                        ForEach(SupplementSchedule.Kind.allCases, id: \.self) { kind in
                            Text(kind.label).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("wellness.supplementKind")
                    LabeledContent("Name") {
                        ZStack(alignment: .leading) {
                            TextField("", text: $draft.name)
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                                .multilineTextAlignment(.leading)
                                .focused($nameFocused)
                                .accessibilityLabel("Name")
                            if draft.name.isEmpty {
                                Text("Vitamin D3")
                                    .foregroundStyle(Color.secondary.opacity(0.62))
                                    .padding(.leading, 8)
                                    .allowsHitTesting(false)
                            }
                        }
                        .frame(width: 240)
                    }
                    LabeledContent("Dose") {
                        ZStack(alignment: .leading) {
                            TextField("", text: $draft.dose)
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                                .multilineTextAlignment(.leading)
                                .accessibilityLabel("Dose")
                            if draft.dose.isEmpty {
                                Text("1 capsule")
                                    .foregroundStyle(Color.secondary.opacity(0.62))
                                    .padding(.leading, 8)
                                    .allowsHitTesting(false)
                            }
                        }
                        .frame(width: 240)
                    }
                    Button { searching = true } label: {
                        Label("Look up by name\u{2026}", systemImage: "magnifyingglass")
                            .foregroundStyle(Color(nsColor: .linkColor))
                    }
                    .buttonStyle(.plain)
                    if !filledNote.isEmpty {
                        Label(filledNote, systemImage: "checkmark.seal")
                            .font(.caption)
                            .foregroundStyle(DS.Palette.success)
                    }
                }
                SupplementWhenSection(
                    anchor: $draft.anchor,
                    time: $draft.time,
                    enabled: $draft.enabled,
                    others: AnchoredTimingHub.otherMoments(excluding: draft.existingID, supplements: wellness.supplements)
                )
                Section("Notes") {
                    NotesField(title: "Notes", text: $draft.note, hasSectionTitle: true)
                }
            }
            .editingFormStyle()
            if !embedded {
                MacSheetFooter {
                    if let onDelete, !draft.isNew {
                        Button("Delete", role: .destructive) {
                            dismiss()
                            onDelete()
                        }
                        .buttonStyle(.secondary)
                    }
                } trailing: {
                    Button("Cancel") {
                        if hasUnsavedChanges { confirmingDiscard = true } else { dismiss() }
                    }
                    .buttonStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("sheet.cancel")
                    Button("Save") { save() }
                        .buttonStyle(.primary)
                        .disabled(!draft.canSave)
                        .keyboardShortcut(.return, modifiers: .command)
                }
            }
        }
        .background(embedded ? Color(nsColor: .textBackgroundColor) : Color(nsColor: .windowBackgroundColor))
        .frame(width: embedded ? nil : 480, height: embedded ? nil : 615)
        .onAppear { if draft.isNew { nameFocused = true } }
        .onChange(of: draft) { _, updated in
            guard embedded, updated.canSave else { return }
            wellness.upsertSupplement(updated.makeSchedule())
        }
        .unsavedDraftGuard(hasUnsavedChanges: !embedded && hasUnsavedChanges, isConfirmingDiscard: $confirmingDiscard) { dismiss() }
        .sheet(isPresented: $searching) {
            SupplementCatalogSearchView { entry in
                draft.applyCatalogEntry(entry)
                filledNote = "Filled in from NIH\u{2019}s label database"
            }
        }
    }
    #else
    private var iosBody: some View {
        NavigationStack {
            Form {
                SupplementKindSection(kind: $draft.kind)
                Section {
                    TextField("Name", text: $draft.name, prompt: Text("Vitamin D3"))
                        .focused($nameFocused)
                    TextField("Dose", text: $draft.dose, prompt: Text("1 capsule"))
                    Button { searching = true } label: {
                        Label("Look up by name\u{2026}", systemImage: "magnifyingglass")
                    }
                    if !filledNote.isEmpty {
                        Label(filledNote, systemImage: "checkmark.seal")
                            .font(.caption)
                            .foregroundStyle(DS.Palette.success)
                    }
                }
                SupplementWhenSection(
                    anchor: $draft.anchor,
                    time: $draft.time,
                    enabled: $draft.enabled,
                    others: AnchoredTimingHub.otherMoments(excluding: draft.existingID, supplements: wellness.supplements)
                )
                Section("Notes") {
                    NotesField(title: "Notes", text: $draft.note, hasSectionTitle: true)
                }
                if let onDelete, !draft.isNew {
                    Section {
                        Button("Delete", role: .destructive) {
                            dismiss()
                            onDelete()
                        }
                    }
                }
            }
            .editingFormStyle()
            .navigationTitle(draft.isNew ? "New \(draft.kind.label.lowercased())" : "Edit \(draft.kind.label.lowercased())")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                SheetCancel {
                    if hasUnsavedChanges { confirmingDiscard = true } else { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .sheetConfirm()
                        .disabled(!draft.canSave)
                }
            }
        }
        .onAppear { if draft.isNew { nameFocused = true } }
        .unsavedDraftGuard(hasUnsavedChanges: hasUnsavedChanges, isConfirmingDiscard: $confirmingDiscard) { dismiss() }
        .sheet(isPresented: $searching) {
            SupplementCatalogSearchView { entry in
                draft.applyCatalogEntry(entry)
                filledNote = "Filled in from NIH\u{2019}s label database"
            }
        }
    }
    #endif

    private func save() {
        wellness.upsertSupplement(draft.makeSchedule())
        if !embedded { dismiss() }
    }
}
#endif
