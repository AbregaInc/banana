#if BANANA_MODULE_FOOD
#if os(iOS)
import PhotosUI
import SwiftUI
import UIKit
import UserNotifications

private enum BarcodeNoteKind {
    case success, notFound, networkError, rateLimited, unavailable

    var color: Color {
        switch self {
        case .success: return .secondary
        case .notFound: return DS.Palette.warning
        case .networkError: return DS.Palette.danger
        case .rateLimited: return DS.Palette.warning
        case .unavailable: return DS.Palette.danger
        }
    }

    var symbolName: String {
        switch self {
        case .success: return "checkmark.circle.fill"
        case .notFound: return "questionmark.circle.fill"
        case .networkError: return "wifi.exclamationmark"
        case .rateLimited: return "clock.badge.exclamationmark"
        case .unavailable: return "text.badge.xmark"
        }
    }
}

private func barcodeNoteLabel(_ text: String, kind: BarcodeNoteKind) -> some View {
    Label(text, systemImage: kind.symbolName)
        .font(.caption)
        .foregroundStyle(kind.color)
}

private func barcodeSourceCaption(_ product: BarcodeProduct) -> String {
    var seen = Set<ProductDataSource>()
    let sources = [product.nameSource, product.servingSource].compactMap { $0 }.filter { seen.insert($0).inserted }
        .filter { $0 != .bundledCatalog }
    return sources.isEmpty ? "Filled in from its barcode"
        : "Filled in from \(sources.map(\.displayName).joined(separator: " and "))"
}

struct WellnessView: View {
    @EnvironmentObject private var wellness: WellnessStore
    @ObservedObject private var shell = ShellNavigation.shared
    private var section: Section {
        get {
            shell.state.nutritionSection.flatMap(Section.init(rawValue:))
                ?? (ProcessInfo.processInfo.arguments.contains("--wellness-taken") ? .supplements : .nutrition)
        }
        nonmutating set { shell.state.nutritionSection = newValue.rawValue }
    }
    @State private var addingSupplement = false
    @ObservedObject private var badges = ActionBadges.shared
    @Environment(\.addOpensList) private var addOpensList
    @Environment(\.bottomBarShell) private var bottomBarShell

    private enum Section: String, CaseIterable { case nutrition = "Food", supplements = "Taken" }

    var body: some View {
        let _ = RenderStats.note("WellnessView")
        VStack(spacing: 0) {
            switch section {
            case .nutrition: NutritionView()
            case .supplements:
                SupplementsView(adding: $addingSupplement)
                    .addButton(identifier: "wellness.addSupplement") { addingSupplement = true }
            }
        }
        .background(Color(.systemGroupedBackground))
        .onAdd(.supplement) { _ in addingSupplement = true }
        .pageNavigationTitle("Food")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            SpaceSyncLaunch.sync(reason: "food refresh")
            if shell.state.nutritionSection == nil, ProcessInfo.processInfo.arguments.contains("--wellness-taken") {
                shell.state.nutritionSection = Section.supplements.rawValue
            }
        }
        .toolbar {
            ReviewToolbarItem(section: .nutrition)
            if bottomBarShell {
                ToolbarItem(placement: .topBarLeading) { BodyTitleMenu() }
            } else {
            ToolbarItem(placement: .principal) {
                if addOpensList {
                    BodySwitch()
                } else {
                    PageSwitch(label: "Food section", selection: Binding(get: { section }, set: { section = $0 }),
                               choices: Section.allCases) { item in
                        let count = item == .nutrition ? badges.counts.food : badges.counts.taken
                        return count > 0 ? "\(item.rawValue) · \(count)" : item.rawValue
                    }
                }
            }
            }
            ToolbarItem(placement: .automatic) { MoreMenu() }
        }
    }
}

private struct NutritionView: View {
    @EnvironmentObject private var wellness: WellnessStore
    private var captureMode: MealCaptureMode? {
        get {
            shell.state.nutritionCapture.flatMap(MealCaptureMode.init(rawValue:))
        }
        nonmutating set { shell.state.nutritionCapture = newValue?.rawValue }
    }
    @ObservedObject private var shell = ShellNavigation.shared
    @State private var showingRecentMeals = false
    @State private var searchingFood = ProcessInfo.processInfo.arguments.contains("--food-search")
    @State private var editingMeal: MealEntry?
    @ObservedObject private var toasts = ToastCenter.shared
    @ObservedObject private var inbox = MealInboxStore.shared
    @State private var adding: MealDayRequest?
    #if DEBUG
    @State private var previewPhotos: MealPhotoViewing?
    @State private var describePreview = false
    #endif
    @State private var reviewing: MealDayRequest?
    @State private var enteringByHand: MealInboxItem?
    @State private var showingMyFoods = false
    @State private var scanningGroceries = false
    @ObservedObject private var myFoods = MyFoodsStore.shared
    private var day: Date {
        get {
            let today = Calendar.current.startOfDay(for: Date())
            return shell.state.nutritionDay.map { min(Calendar.current.startOfDay(for: $0), today) } ?? today
        }
        nonmutating set {
            shell.state.nutritionDay = Calendar.current.isDateInToday(newValue) ? nil : newValue
        }
    }
    private var isToday: Bool { Calendar.current.isDateInToday(day) }
    private var mealIndex: NutritionDays.Index { wellness.mealIndex(hiding: toasts.hiddenIDs) }
    private var today: [MealEntry] { mealIndex.meals(on: day) }
    private var total: NutritionMacros { mealIndex.total(on: day) }

    var body: some View {
        let _ = RenderStats.note("NutritionView")
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                DateLine(current: "Today", dates: day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()),
                         isCurrent: isToday, canGoForward: !isToday, titleIdentifier: "nutrition.day",
                         step: { day = NutritionDays.step(day, by: $0) },
                         toCurrent: { day = Calendar.current.startOfDay(for: Date()) })
                list
            }
            .addMenu(identifier: "wellness.add") {
                Button { showingRecentMeals = true } label: { Label("Recent meals", systemImage: "clock.arrow.circlepath") }
                    .accessibilityIdentifier("wellness.recentMeals")
                Button { captureMode = .text } label: { Label("Describe", systemImage: "text.bubble") }
                    .accessibilityIdentifier("wellness.textMeal")
                Button { searchingFood = true } label: { Label("Search", systemImage: "magnifyingglass") }
                    .accessibilityIdentifier("wellness.searchFood")
                Button { captureMode = .barcode } label: { Label("Scan", systemImage: "barcode.viewfinder") }
                    .accessibilityIdentifier("wellness.barcodeMeal")
                Button { adding = MealDayRequest(day: day) } label: { Label("Photos", systemImage: "photo.on.rectangle.angled") }
                    .accessibilityIdentifier("wellness.photoMeal")
                Button { captureMode = .manual } label: { Label("By hand", systemImage: "square.and.pencil") }
                    .accessibilityIdentifier("wellness.manualMeal")
                Button { scanningGroceries = true } label: { Label("Groceries", systemImage: "cart") }
                    .accessibilityIdentifier("add.groceries")
            }
            .onAdd(.recentMeal, .describeMeal, .searchFood, .scanFood, .mealPhotos, .mealByHand, .groceries) { kind in
                switch kind {
                case .recentMeal: showingRecentMeals = true
                case .describeMeal: captureMode = .text
                case .searchFood: searchingFood = true
                case .scanFood: captureMode = .barcode
                case .groceries: scanningGroceries = true
                case .mealPhotos: adding = MealDayRequest(day: day)
                default: captureMode = .manual
                }
            }
                #if DEBUG
                .task {
                    guard EnergyBalance.Preview.requested() != nil else { return }
                    try? await Task.sleep(for: .milliseconds(600))
                    proxy.scrollTo(EnergyBalanceCard.title, anchor: .center)
                }
                #endif
        }
    }

    @ViewBuilder private var list: some View {
        let index = mealIndex
        let dayMeals = today
        List {
            Section {
                VStack(alignment: .leading, spacing: DS.Space.m) {
                    NutritionWeekStrip(day: Binding(get: { day }, set: { day = $0 }), index: index)
                    Divider()
                    daySummary
                    Button { showingRecentMeals = true } label: {
                        Label("Recent meals", systemImage: "clock.arrow.circlepath")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("nutrition.recentMeals")
                }
                .padding(.vertical, DS.Space.xs)
            }

            if !inbox.items.isEmpty {
                Section {
                    MealBacklogPanel(onReviewDay: { reviewing = MealDayRequest(day: $0) },
                                     onEnterByHand: { enteringByHand = $0 }, inList: true)
                } header: {
                    Text("To log")
                }
            }

            if dayMeals.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label("No food logged", systemImage: "fork.knife")
                    } actions: {
                        Button("Log food") { captureMode = .text }
                            .buttonStyle(.primary)
                            .accessibilityIdentifier("wellness.empty.log")
                    }
                }
            } else {
                ForEach(DayPart.allCases, id: \.self) { part in
                    let meals = dayMeals.filter { DayPart.of($0.date) == part }.sorted { $0.date < $1.date }
                    if !meals.isEmpty {
                        Section {
                            ForEach(meals) { meal in mealRow(meal) }
                        } header: {
                            HStack {
                                Text(part.rawValue)
                                Spacer()
                                Text(NutritionText.kcal(meals.reduce(.init()) { $0 + $1.totals }))
                                    .monospacedDigit()
                            }
                        }
                    }
                }
            }

            Section {
                Button { showingMyFoods = true } label: {
                    HStack {
                        logRow("My foods", "basket")
                        Spacer()
                        if !myFoods.foods.isEmpty {
                            Text("\(myFoods.foods.count)").foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                }
                .accessibilityIdentifier("wellness.myFoods")
            }

            EstimateLearningSection(meals: index.visible, key: .init(revision: wellness.mealRevision, hiddenIDs: index.hiddenIDs))

            MealPhotoScanSettingsSection()
        }
        .contentMargins(.top, DS.Space.s, for: .scrollContent)
        .shellBottomBarClearance()
        .sheet(item: Binding(get: { captureMode }, set: { captureMode = $0 })) { mode in
            switch mode {
            case .text: FoodTextCaptureView(day: day)
            case .barcode: FoodTextCaptureView(scanningOn: day)
            case .manual: FoodTextCaptureView(byHandOn: day)
            }
        }
        .sheet(isPresented: $showingRecentMeals) { RecentMealsView(day: day) }
        .sheet(isPresented: $searchingFood) { FoodTextCaptureView(searchingOn: day) }
        .sheet(item: $adding) { request in MealDumpView(day: request.day) }
        .sheet(item: $reviewing) { request in MealDayReviewView(day: request.day) }
        .sheet(item: $enteringByHand) { item in FoodTextCaptureView(reviewing: item) }
        .sheet(item: $editingMeal) { meal in
            FoodTextCaptureView(editing: meal)
        }
        .sheet(isPresented: $showingMyFoods) { MyFoodsView() }
        .fullScreenCover(isPresented: $scanningGroceries) { GroceryScanView() }
        #if DEBUG
        .fullScreenCover(item: $previewPhotos) { MealPhotoViewer(ids: $0.ids, start: $0.start) }
        .sheet(isPresented: $describePreview) { FoodTextCaptureView(day: day) }
        #endif
        .onAppear {
            let args = ProcessInfo.processInfo.arguments
            #if DEBUG
            if args.contains("--meal-review") {
                reviewing = MealDayRequest(day: Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date())
            }
            if args.contains("--meal-dump") { adding = MealDayRequest(day: day) }
            if args.contains("--scan-correct-preview") {
                ToastCenter.window = .seconds(30)
                editingMeal = MyFoodsStore.shared.injectPreview()
            }
            if args.contains("--my-foods") {
                ToastCenter.window = .seconds(30)
                MyFoodsStore.shared.injectPreview()
                showingMyFoods = true
            }
            if args.contains("--meal-amount-editor") {
                editingMeal = MealEntry(date: Date(), items: [MealInboxStore.previewCucumber], source: .photo,
                                        name: "Cucumber wrapped seaweed")
            }
            if args.contains("--meal-amount-scanned") {
                let nori = MyFood(
                    name: "Sushi Nori Roasted Seaweed", barcode: "0087703011274",
                    per100g: NutritionMacros(calories: 416.67, proteinGrams: 41.67, carbohydrateGrams: 41.67, fatGrams: 0),
                    servingLabel: "100 g", servingGrams: 100, packageGrams: 72, servingStated: false, source: .barcode)
                editingMeal = MealEntry(date: Date(), items: [ScanCorrection.item(food: nori, grams: 0),
                                                              MealInboxStore.previewCucumber],
                                        source: .photo, name: "Cucumber wrapped seaweed")
            }
            if args.contains("--meal-photo-viewer"), let ids = today.first?.photoIDs, !ids.isEmpty {
                previewPhotos = MealPhotoViewing(ids: ids, start: 0)
            }
            #endif
        }
        #if DEBUG
        .task {
            guard ProcessInfo.processInfo.arguments.contains("--describe-preview") else { return }
            for _ in 0..<30 where today.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
            wellness.injectWeekPreview()
            wellness.injectPreviewMeals((1...3).map { offset in
                MealEntry(id: UUID(uuidString: String(format: "BA9A9A00-0000-4000-8000-%012d", 900 + offset))!,
                          date: Date().addingTimeInterval(-Double(offset) * 86_400), items: [
                    MealItem(name: "Greek yogurt", serving: "1 cup", macros: .init(calories: 160, proteinGrams: 18,
                             carbohydrateGrams: 9, fatGrams: 4), grams: 245),
                    MealItem(name: "Blueberries", serving: "\u{00BD} cup", macros: .init(calories: 42, proteinGrams: 1,
                             carbohydrateGrams: 11, fatGrams: 0), grams: 74),
                ], source: .text)
            })
            describePreview = true
        }
        .task {
            guard ProcessInfo.processInfo.arguments.contains("--meal-editor-preview") else { return }
            #if PI_DEVELOPMENT
            if ProcessInfo.processInfo.arguments.contains("--dense-meal") {
                editingMeal = Self.sharedLunch
                return
            }
            #endif
            var sample: MealEntry? { today.first { $0.id == WellnessStore.previewMealID } }
            for _ in 0..<30 where sample == nil { try? await Task.sleep(for: .milliseconds(100)) }
            editingMeal = sample ?? today.first
        }
        #endif
    }

    private func mealTitle(_ meal: MealEntry) -> String { NutritionText.mealTitle(meal) }

    #if DEBUG && PI_DEVELOPMENT
    private static var sharedLunch: MealEntry {
        let ingredients: [(String, Double, Double, Double, Double, Double)] = [
            ("Roast chicken with lemon and cracked pepper", 120, 198, 37, 0, 4),
            ("Brown rice", 140, 156, 4, 32, 1),
            ("Sweet potato", 80, 72, 1, 16, 0),
            ("Roasted chickpeas", 45, 74, 4, 12, 1),
            ("Baby spinach", 30, 7, 1, 1, 0),
            ("Cucumber", 60, 9, 0, 2, 0),
            ("Cherry tomatoes", 80, 14, 1, 3, 0),
            ("Avocado", 50, 80, 1, 4, 7),
            ("Red onion", 15, 6, 0, 1, 0),
            ("Feta", 25, 66, 4, 1, 5),
            ("Toasted pumpkin seeds", 10, 56, 3, 1, 5),
            ("Mint", 5, 2, 0, 0, 0),
            ("Lemon juice", 15, 3, 0, 1, 0),
            ("Extra virgin olive oil", 10, 88, 0, 0, 10),
            ("Greek yogurt", 75, 45, 8, 3, 0),
            ("Blueberries", 60, 34, 0, 9, 0)
        ]
        let items = ingredients.map { row in
            MealItem(name: row.0, serving: "\(Int(row.1)) g", macros: .init(calories: row.2,
                proteinGrams: row.3, carbohydrateGrams: row.4, fatGrams: row.5), grams: row.1)
        }
        return MealEntry(date: Date(), items: items, source: .manual, name: "Lunch bowl")
    }
    #endif

    private var daySummary: some View {
        NutritionSummary(label: isToday ? "So far today" : "Total", macros: today.isEmpty ? nil : total, size: .tile)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("nutrition.dayTotal")
    }

    private func logRow(_ title: String, _ symbol: String) -> some View {
        Label {
            Text(title).foregroundStyle(.primary)
        } icon: {
            Image(systemName: symbol).foregroundStyle(DS.Palette.accent)
        }
    }

    private func mealRow(_ meal: MealEntry) -> some View {
        MealRowLabel(meal: meal)
            .onTapGesture { editingMeal = meal }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { editingMeal = meal }
            .accessibilityIdentifier("nutrition.meal")
        .swipeActions { Button("Delete", role: .destructive) { delete(meal) } }
        .contextMenu {
            Button("Edit", systemImage: "pencil") { editingMeal = meal }
            Button("Delete", systemImage: "trash", role: .destructive) { delete(meal) }
        }
    }

    private func delete(_ meal: MealEntry) {
        let wellness = wellness
        Task {
            await ToastCenter.shared.deferRemoval(
                id: meal.id.uuidString,
                message: "Deleted \u{201C}\(mealTitle(meal))\u{201D}",
                failure: { "Couldn\u{2019}t delete: \($0)" }
            ) {
                wellness.deleteMeal(meal.id)
                return nil
            }
        }
    }

}

private enum MealCaptureMode: String, Identifiable {
    case text, barcode, manual
    var id: String { rawValue }
}

struct CameraPicker: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    @Binding var image: UIImage?
    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let controller = UIImagePickerController(); controller.sourceType = .camera; controller.delegate = context.coordinator; return controller
    }
    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}
    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        var parent: CameraPicker
        init(parent: CameraPicker) { self.parent = parent }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey : Any]) {
            parent.image = info[.originalImage] as? UIImage; parent.dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}

private struct SupplementsView: View {
    @EnvironmentObject private var wellness: WellnessStore
    @ObservedObject private var hub = AnchoredTimingHub.shared
    @State private var now = Date()
    @State private var editing: SupplementSchedule?
    @ObservedObject private var toasts = ToastCenter.shared
    @Binding var adding: Bool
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
    private var isToday: Bool { Calendar.current.isDateInToday(day) }

    var body: some View {
        VStack(spacing: 0) {
            DateLine(current: "Today", dates: day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()),
                     isCurrent: isToday, canGoForward: !isToday, titleIdentifier: "taken.day",
                     step: { day = NutritionDays.step(day, by: $0) },
                     toCurrent: { day = Calendar.current.startOfDay(for: Date()) })
            doses
        }
    }

    private var doses: some View {
        List {
            if isToday { TakenTimingOffers(inList: true) }
            if schedule.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label("Nothing scheduled", systemImage: "pills")
                    } actions: {
                        Button("Add something you take") { adding = true }
                            .buttonStyle(.primary)
                            .accessibilityIdentifier("taken.empty.add")
                    }
                }
            } else {
                if isToday { timingSection }
                ForEach(SupplementSchedule.Kind.allCases, id: \.self) { kind in
                    let items = schedule.filter { $0.kind == kind }
                    if !items.isEmpty { section(kind, items) }
                }
            }
        }
        .shellBottomBarClearance()
        .sheet(isPresented: $adding) { SupplementEditor(supplement: nil) }
        .onAppear {
            if ProcessInfo.processInfo.arguments.contains("--supplement-editor-preview") { adding = true }
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--supplement-anchored-preview") {
                editing = SupplementSchedule(name: "Creatine", dose: "5 g", hour: 20,
                                             anchor: TimingAnchor(moment: .workout, minutes: 15))
            }
            #endif
        }
        .sheet(item: $editing) { SupplementEditor(supplement: $0) }
        .task { await AnchorSuggestionStore.shared.refreshIfStale(maxAge: 2 * 60) }
        .task {
            while !Task.isCancelled {
                now = Date()
                let next = 60 - Calendar.current.component(.second, from: now)
                try? await Task.sleep(for: .seconds(next))
            }
        }
    }

    private var schedule: [SupplementSchedule] {
        wellness.supplements.filter { !toasts.hiddenIDs.contains($0.id.uuidString) }
    }

    private func delete(_ supplement: SupplementSchedule) {
        let wellness = wellness
        Task {
            await ToastCenter.shared.deferRemoval(
                id: supplement.id.uuidString,
                message: "Deleted \u{201C}\(supplement.name)\u{201D}",
                failure: { "Couldn\u{2019}t delete: \($0)" }
            ) {
                wellness.deleteSupplement(supplement.id)
                return nil
            }
        }
    }

    private func section(_ kind: SupplementSchedule.Kind, _ items: [SupplementSchedule]) -> some View {
        Section {
            ForEach(items) { supplement in
                row(supplement, now: now)
            }
        } header: {
            Text(kind.plural)
        }
    }

    private func row(_ supplement: SupplementSchedule, now: Date) -> some View {
        let status = wellness.supplementStatus(supplement.id, on: isToday ? now : day)
        let dueSince = isToday ? ActionItems.dueSince(supplement, marked: status != nil,
                                                      due: hub.dueDate(supplement, now: now), now: now) : nil
        let when = dueSince.map { ActionItems.dueText(since: $0, now: now) } ?? hub.timeText(supplement, now: now)
        return HStack(spacing: DS.Space.m) {
            Button {
                wellness.logSupplement(supplement.id, status: status == .taken ? .skipped : .taken,
                                       at: NutritionDays.doseDate(for: supplement, on: day))
            } label: {
                Image(systemName: status == .taken ? "checkmark.circle.fill" : "circle").font(.title2).foregroundStyle(status == .taken ? DS.Palette.success : .secondary)
            }.iconButton().accessibilityLabel(status == .taken ? "Mark not taken" : "Mark taken")
            Button { editing = supplement } label: {
                HStack {
                    VStack(alignment: .leading) {
                        Text(supplement.name)
                        Text([supplement.dose, when].filter { !$0.isEmpty }.joined(separator: " \u{00B7} "))
                            .font(.caption.weight(dueSince == nil ? .regular : .semibold))
                            .foregroundStyle(dueSince == nil ? Color.secondary : DS.Palette.warning)
                    }
                    Spacer()
                    if status == .skipped {
                        Text("Skipped").font(.caption).foregroundStyle(.secondary)
                    }
                    RowChevron()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("taken.edit")
        }
        .listRowBackground(dueSince == nil ? nil : DS.Palette.warning.opacity(DS.Tint.soft))
        .accessibilityElement(children: .contain)
        .accessibilityValue(dueSince == nil ? "" : "Due")
        .accessibilityIdentifier(dueSince == nil ? "taken.row" : "taken.row.due")
        .swipeActions { Button("Delete", role: .destructive) { delete(supplement) } }
        .contextMenu {
            Button("Edit", systemImage: "pencil") { editing = supplement }
            Button("Delete", systemImage: "trash", role: .destructive) { delete(supplement) }
        }
    }

    @ViewBuilder
    private var timingSection: some View {
        let intakes = wellness.todaysIntakes()
        let conflicts = SupplementInteractions.conflicts(among: intakes)
        if !conflicts.isEmpty {
            let suggestions = SupplementInteractions.suggestions(among: intakes)
            Section {
                ForEach(conflicts) { conflict in
                    SupplementClashRow(conflict: conflict, fix: SupplementClashRow.fix(for: conflict, in: suggestions))
                        .padding(.vertical, DS.Space.xs)
                }
            } header: {
                Text("Timing")
            }
        }
    }

    private func time(_ item: SupplementSchedule) -> String {
        Calendar.current.date(from: .init(hour: item.safeHour, minute: item.safeMinute))?.formatted(date: .omitted, time: .shortened) ?? ""
    }
}

private enum SupplementFieldOrigin: Equatable {
    case typed
    case barcode
    case labelPhoto(confidence: Double)

    var isConfident: Bool {
        if case .labelPhoto(let confidence) = self { return confidence >= 0.9 }
        return true
    }

    var caption: String? {
        guard case .labelPhoto = self, !isConfident else { return nil }
        return "Check this against the bottle"
    }
}

private struct SupplementEditor: View {
    @EnvironmentObject private var wellness: WellnessStore
    @Environment(\.dismiss) private var dismiss
    let existingID: UUID
    @State private var name: String
    @State private var kind: SupplementSchedule.Kind
    @State private var dose: String
    @State private var time: Date
    @State private var enabled: Bool
    @State private var note: String
    @State private var ingredients: [String]
    @State private var anchor: TimingAnchor?
    @State private var nameOrigin: SupplementFieldOrigin = .typed
    @State private var doseOrigin: SupplementFieldOrigin = .typed
    @State private var showBarcodeScanner = false
    @State private var lookingUpBarcode = false
    @State private var barcodeNote = ""
    @State private var barcodeNoteKind: BarcodeNoteKind = .success
    @State private var showCatalogSearch = false
    @State private var showLabelCamera = false
    @State private var labelImage: UIImage?
    @State private var analyzingLabel = false
    @State private var labelNote = ""
    @State private var labelNoteKind: BarcodeNoteKind = .success
    @State private var errorMessage: String?
    @State private var lookupTask: Task<Void, Never>?

    private let isNew: Bool

    init(supplement: SupplementSchedule?) {
        existingID = supplement?.id ?? UUID()
        isNew = supplement == nil
        _name = State(initialValue: supplement?.name ?? "")
        _kind = State(initialValue: supplement?.kind ?? .supplement)
        _dose = State(initialValue: supplement?.dose ?? "")
        _time = State(initialValue: Calendar.current.date(from: .init(hour: supplement?.safeHour ?? 8, minute: supplement?.safeMinute ?? 0)) ?? Date())
        _enabled = State(initialValue: supplement?.enabled ?? true)
        _note = State(initialValue: supplement?.note ?? "")
        _ingredients = State(initialValue: supplement?.ingredients ?? [])
        _anchor = State(initialValue: supplement?.anchor)
    }

    var body: some View {
        NavigationStack {
            Form {
                if isNew { fillIn }
                Section {
                    Picker("Kind", selection: $kind) {
                        ForEach(SupplementSchedule.Kind.allCases, id: \.self) { kind in
                            Text(kind.label).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .accessibilityIdentifier("wellness.supplementKind")
                }
                Section {
                    fieldRow(title: "Name", prompt: "Vitamin D3", text: $name, origin: nameOrigin)
                    fieldRow(title: "Dose", prompt: "1 capsule", text: $dose, origin: doseOrigin)
                }
                Section("When") {
                    TimingFields(anchor: $anchor, time: $time,
                                 others: AnchoredTimingHub.otherMoments(excluding: existingID, supplements: wellness.supplements))
                    Toggle("Reminder", isOn: $enabled)
                }
                NotesField(title: "Note (optional)", text: $note)
                if !isNew { fillIn }
            }
            .editingFormStyle()
            .navigationTitle(isNew ? "Add" : "Edit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                SheetCancel { lookupTask?.cancel(); dismiss() }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.sheetConfirm().disabled(name.trimmingCharacters(in: .whitespaces).isEmpty) }
            }
            .onDisappear { lookupTask?.cancel() }
            .sheet(isPresented: $showBarcodeScanner) {
                BarcodeScannerView(
                    onScan: { barcode in
                        showBarcodeScanner = false
                        lookupTask = Task { await lookupBarcode(barcode) }
                    },
                    onError: { message in
                        showBarcodeScanner = false
                        errorMessage = message
                    })
                .ignoresSafeArea()
            }
            .sheet(isPresented: $showCatalogSearch) {
                SupplementCatalogSearchView { entry in
                    name = entry.displayName
                    nameOrigin = .barcode
                    if !entry.dose.isEmpty { dose = entry.dose; doseOrigin = .barcode }
                    if !entry.ingredients.isEmpty { ingredients = entry.ingredients }
                    barcodeNoteKind = .success
                    barcodeNote = "Filled in from NIH\u{2019}s label database"
                }
            }
            .sheet(isPresented: $showLabelCamera) { CameraPicker(image: $labelImage) }
            .onChange(of: labelImage) { old, new in
                guard old == nil, let new else { return }
                lookupTask = Task { await analyzeLabel(new) }
            }
            .alert("Couldn’t fill this in", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(errorMessage ?? "") }
        }
    }

    private var fillIn: some View {
        Section("Fill in") {
            Button { Task { await beginBarcodeScan() } } label: {
                Label("Scan barcode", systemImage: "barcode.viewfinder")
            }
            .accessibilityIdentifier("wellness.scanSupplementBarcode")
            .disabled(lookingUpBarcode)
            Button { showCatalogSearch = true } label: {
                Label("Search by name", systemImage: "magnifyingglass")
            }
            .accessibilityIdentifier("wellness.searchSupplementCatalog")
            Button { Task { await beginLabelPhoto() } } label: {
                Label("Photograph label", systemImage: "camera.viewfinder")
            }
            .accessibilityIdentifier("wellness.photographSupplementLabel")
            .disabled(analyzingLabel || !UIImagePickerController.isSourceTypeAvailable(.camera))
            if lookingUpBarcode { HStack { ProgressView(); Text("Looking it up\u{2026}") } }
            if analyzingLabel { HStack { ProgressView(); Text("Reading the label\u{2026}") } }
            if !barcodeNote.isEmpty { barcodeNoteLabel(barcodeNote, kind: barcodeNoteKind) }
            if !labelNote.isEmpty { barcodeNoteLabel(labelNote, kind: labelNoteKind) }
        }
    }

    private func fieldRow(title: String, prompt: String, text: Binding<String>, origin: SupplementFieldOrigin) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            LabeledContent(title) {
                TextField(title, text: text, prompt: Text(prompt))
                    .multilineTextAlignment(.trailing)
            }
            if let caption = origin.caption {
                Label(caption, systemImage: origin.isConfident ? "checkmark.seal" : "exclamationmark.triangle")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(origin.isConfident ? DS.Palette.success : DS.Palette.warning)
            }
        }
        .padding(.vertical, origin.caption == nil ? 0 : DS.Space.xs)
        .listRowBackground(origin.isConfident ? nil : DS.Palette.warning.opacity(DS.Tint.soft))
    }

    @MainActor private func beginBarcodeScan() async {
        guard await requestBarcodeCameraAccess() else {
            errorMessage = "Camera access is off. Allow it in Settings."
            return
        }
        showBarcodeScanner = true
    }

    @MainActor private func beginLabelPhoto() async {
        guard await requestBarcodeCameraAccess() else {
            errorMessage = "Camera access is off. Allow it in Settings."
            return
        }
        labelImage = nil
        showLabelCamera = true
    }

    @MainActor private func lookupBarcode(_ barcode: String) async {
        lookingUpBarcode = true; barcodeNote = ""; barcodeNoteKind = .success
        defer { lookingUpBarcode = false }
        do {
            let outcome = try await BarcodeProductLookup.lookup(barcode)
            guard !Task.isCancelled else { return }
            switch outcome {
            case .foundLocally(let product), .foundOnline(let product):
                fill(from: product, sourceNote: barcodeSourceCaption(product))
            case .notFound:
                barcodeNoteKind = .notFound
                barcodeNote = "No database has this barcode. Photograph the label instead."
            case .networkError:
                barcodeNoteKind = .networkError
                barcodeNote = "Couldn\u{2019}t reach the databases. Try again."
            case .rateLimited:
                barcodeNoteKind = .rateLimited
                barcodeNote = "Lookups are paused for now. Photograph the label instead."
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor private func fill(from product: BarcodeProduct, sourceNote: String) {
        name = product.name
        nameOrigin = .barcode
        if product.serving != "100 g" && product.serving != "1 serving" {
            dose = product.serving
            doseOrigin = .barcode
        }
        if let found = product.ingredients, !found.isEmpty { ingredients = found }
        barcodeNote = sourceNote
    }

    @MainActor private func analyzeLabel(_ image: UIImage) async {
        analyzingLabel = true; labelNote = ""; labelNoteKind = .success
        defer { analyzingLabel = false }
        switch await SupplementLabelExtractor.extract(from: image) {
        case .record(let record):
            guard record.name != nil || record.dose != nil else {
                labelNoteKind = .notFound
                labelNote = "Couldn\u{2019}t read a name or dose. Try closer, on the Supplement Facts."
                return
            }
            if let nameField = record.name {
                name = nameField.value
                nameOrigin = .labelPhoto(confidence: nameField.confidence)
            }
            if let doseField = record.dose {
                dose = doseField.value
                doseOrigin = .labelPhoto(confidence: doseField.confidence)
            }
            labelNoteKind = .success
            labelNote = "Filled in from the label"
        case .noText:
            labelNoteKind = .notFound
            labelNote = "Couldn\u{2019}t read any text. Try closer, in good light."
        case .permanentlyUnavailable:
            labelNoteKind = .unavailable
            labelNote = "Too much text at once. Photograph just the Supplement Facts."
        }
    }

    private func save() {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: time)
        wellness.upsertSupplement(.init(id: existingID, name: name, kind: kind, dose: dose, hour: parts.hour ?? 8, minute: parts.minute ?? 0, enabled: enabled, note: note, ingredients: ingredients, anchor: anchor))
        if enabled { UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in } }
        dismiss()
    }
}

#endif
#endif
