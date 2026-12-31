#if BANANA_MODULE_FOOD
#if os(iOS) || os(macOS)
import SwiftUI
#if os(iOS)
import Combine
import UIKit
#endif

struct FoodTextCaptureView: View {
    @EnvironmentObject private var wellness: WellnessStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    private let editingMealID: UUID?
    private let reviewingInboxID: UUID?
    private let day: Date?
    private let photoIDs: [UUID]
    private let initialDirtySnapshot: FoodCaptureDirtySnapshot?

    @State private var showingRecentMeals = false
    @State private var phrase: String
    @State private var mealName: String
    @State private var reviewDay: Date?
    @State private var rows: [EditableFoodRow]
    @State private var thinking = false
    @State private var parseRoute: Intelligence.Route = .device
    @State private var confirmed: Bool
    @State private var hasParsed: Bool
    @State private var openRows: Set<UUID> = []
    @State private var nutrientRows: Set<UUID> = []
    @State private var parsedPhrase = ""
    @State private var parsedItems: [ResolvedFoodItem] = []
    @State private var usualNow: [UsualFoods.Food] = []
    @State private var confirmingDiscard = false
    @State private var eatenAt: Date?
    private var parseOnOpen = false
    @FocusState private var focus: Field?
    private struct ItemRequest: Identifiable {
        let id = UUID()
        var target: UUID?
    }

    @State private var scanRequest: ItemRequest?
    @State private var scanReplaced: [UUID: ScanReplacement] = [:]
    @State private var scanToastHost = UUID()
    @State private var scannedRow: UUID?
    @ObservedObject private var myFoods = MyFoodsStore.shared
    @State private var searchRequest: ItemRequest?
    private var startsWithSearch = false
    private var startsWithScan = false
    private var startsByHand = false
    private var embedded = false
    @Environment(\.workspaceChrome) private var workspaceChrome
    private var copyingMeal = false
    private var copyOperationID: UUID?
    @State private var copySaveError: String?
    @State private var savingCopy = false

    private struct ScanReplacement {
        var food: UUID
        var name: String
    }

    private enum Field: Hashable {
        case phrase, mealName
        case name(UUID), serving(UUID), amount(UUID)
        case calories(UUID), protein(UUID), carbs(UUID), fat(UUID)
    }

    init(initialPhrase: String = "", parseOnOpen: Bool = false, day: Date? = nil) {
        editingMealID = nil
        reviewingInboxID = nil
        self.day = day
        photoIDs = []
        initialDirtySnapshot = nil
        self.parseOnOpen = parseOnOpen && !initialPhrase.isEmpty
        _phrase = State(initialValue: initialPhrase.isEmpty ? Drafts.foodPhrase : initialPhrase)
        _mealName = State(initialValue: "")
        _rows = State(initialValue: [])
        _confirmed = State(initialValue: false)
        _hasParsed = State(initialValue: false)
    }

    init(searchingOn day: Date?) {
        editingMealID = nil
        reviewingInboxID = nil
        self.day = day
        photoIDs = []
        initialDirtySnapshot = nil
        startsWithSearch = true
        _phrase = State(initialValue: "")
        _mealName = State(initialValue: "")
        _rows = State(initialValue: [])
        _confirmed = State(initialValue: true)
        _hasParsed = State(initialValue: true)
        _searchRequest = State(initialValue: ItemRequest())
    }

    init(scanningOn day: Date?) {
        editingMealID = nil
        reviewingInboxID = nil
        self.day = day
        photoIDs = []
        initialDirtySnapshot = nil
        startsWithSearch = true
        startsWithScan = true
        _phrase = State(initialValue: "")
        _mealName = State(initialValue: "")
        _rows = State(initialValue: [])
        _confirmed = State(initialValue: true)
        _hasParsed = State(initialValue: true)
        _scanRequest = State(initialValue: ItemRequest())
    }

    init(byHandOn day: Date?) {
        editingMealID = nil
        reviewingInboxID = nil
        self.day = day
        photoIDs = []
        initialDirtySnapshot = nil
        startsWithSearch = true
        startsByHand = true
        _phrase = State(initialValue: "")
        _mealName = State(initialValue: "")
        _rows = State(initialValue: [])
        _confirmed = State(initialValue: true)
        _hasParsed = State(initialValue: true)
    }

    init(editing meal: MealEntry) {
        editingMealID = meal.id
        _eatenAt = State(initialValue: meal.date)
        reviewingInboxID = nil
        day = nil
        photoIDs = meal.photoIDs
        _phrase = State(initialValue: "")
        _mealName = State(initialValue: meal.name)
        let rows = meal.items.map { EditableFoodRow(saved: $0, provenance: .existing) }
        _rows = State(initialValue: rows)
        _openRows = State(initialValue: Self.firstToOpen(rows))
        _confirmed = State(initialValue: true)
        _hasParsed = State(initialValue: true)
        initialDirtySnapshot = FoodCaptureDirtySnapshot(mealName: meal.name, eatenAt: meal.date,
                                                        rows: rows.map(\.dirtySnapshot))
    }

    init(copying meal: MealEntry, on day: Date, operationID: UUID, embedded: Bool = false) {
        self.embedded = embedded
        _reviewDay = State(initialValue: MealLogTime.date(on: day, part: nil))
        copyingMeal = true
        copyOperationID = operationID
        editingMealID = nil
        reviewingInboxID = nil
        self.day = day
        photoIDs = []
        startsWithSearch = true
        _phrase = State(initialValue: "")
        _mealName = State(initialValue: meal.name)
        let rows = meal.items.map { EditableFoodRow(saved: $0, provenance: .existing) }
        _rows = State(initialValue: rows)
        _confirmed = State(initialValue: meal.isConfident)
        _hasParsed = State(initialValue: true)
        initialDirtySnapshot = FoodCaptureDirtySnapshot(mealName: meal.name, eatenAt: nil,
                                                        rows: rows.map(\.dirtySnapshot))
    }

    init(assistantItems: [ResolvedFoodItem], name: String, day: Date, operationID: UUID, embedded: Bool = false) {
        self.embedded = embedded
        let named = MealTextSplitter.split(name)
        _reviewDay = State(initialValue: MealLogTime.date(on: day, part: named.count == 1 ? named[0].part : nil))
        editingMealID = nil; reviewingInboxID = nil
        self.day = day; photoIDs = []
        copyingMeal = true; startsWithSearch = true; copyOperationID = operationID
        _phrase = State(initialValue: "")
        _mealName = State(initialValue: name)
        let rows = assistantItems.map { EditableFoodRow($0, provenance: .extracted) }
        _rows = State(initialValue: rows)
        _parsedItems = State(initialValue: assistantItems)
        _openRows = State(initialValue: Set(assistantItems.filter { !$0.isConfident }.map(\.id)))
        _confirmed = State(initialValue: false)
        _hasParsed = State(initialValue: true)
        initialDirtySnapshot = FoodCaptureDirtySnapshot(mealName: name, eatenAt: nil,
                                                        rows: rows.map(\.dirtySnapshot))
    }

    init(reviewing item: MealInboxItem, opening itemID: UUID? = nil) {
        editingMealID = nil
        reviewingInboxID = item.id
        day = nil
        photoIDs = item.photos.map(\.id)
        _phrase = State(initialValue: "")
        let mealName = item.proposal?.name ?? ""
        _mealName = State(initialValue: mealName)
        let rows = (item.proposal?.items ?? []).map { EditableFoodRow(saved: $0, provenance: .existing) }
        _rows = State(initialValue: rows)
        _openRows = State(initialValue: itemID.map { [$0] } ?? Self.firstToOpen(rows))
        _confirmed = State(initialValue: true)
        _hasParsed = State(initialValue: true)
        initialDirtySnapshot = FoodCaptureDirtySnapshot(mealName: mealName, eatenAt: nil,
                                                        rows: rows.map(\.dirtySnapshot))
    }

    private var isEditingExisting: Bool { editingMealID != nil || reviewingInboxID != nil }

    private var readsPhrase: Bool { !isEditingExisting && !startsWithSearch }

    #if os(iOS)
    @ToolbarContentBuilder private var keyboardControls: some ToolbarContent {
        ToolbarItemGroup(placement: .keyboard) {
            Button { focus = previousField() } label: { Image(systemName: "chevron.up") }
                .disabled(previousField() == nil)
            Button { focus = nextField() } label: { Image(systemName: "chevron.down") }
                .disabled(nextField() == nil)
            Spacer()
            Button("Done") { focus = nil }
                .accessibilityIdentifier("foodText.keyboard.done")
        }
    }
    #endif

    var body: some View {
        Group {
            if embedded {
                VStack(alignment: .leading, spacing: 16) {
                    InlineEditorSections { editorFields }
                    if workspaceChrome != .sheetToolbar {
                        Button(approvesOnSave ? "Approve and save" : "Save meal") { approveAndSave() }
                            .buttonStyle(.borderedProminent)
                            .disabled(approvesOnSave ? !canApprove : !canSave)
                            .accessibilityIdentifier("assistant.workspace.saveMeal")
                    }
                }
                .toolbar {
                    #if os(iOS)
                    keyboardControls
                    #endif
                    if workspaceChrome == .sheetToolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Save") { approveAndSave() }
                                .sheetConfirm()
                                .disabled(approvesOnSave ? !canApprove : !canSave)
                                .accessibilityIdentifier("assistant.workspace.saveMeal")
                        }
                    }
                }
            } else {
                #if os(macOS)
                VStack(spacing: 0) {
                    MacSheetHeader(
                        reviewingInboxID != nil ? "Check Meal" : isEditingExisting ? "Edit Meal"
                            : startsWithSearch ? "New Meal" : "Describe Meal"
                    )
                    ScrollViewReader { proxy in
                        Form { editorFields }
                            .onChange(of: scannedRow) { _, id in
                                guard let id else { return }
                                withAnimation { proxy.scrollTo(id, anchor: .top) }
                                scannedRow = nil
                            }
                    }
                    .editingFormStyle()
                    MacSheetFooter {
                        if let mealID = editingMealID {
                            Button("Delete", role: .destructive) {
                                deleteEditedMeal(mealID)
                            }
                            .buttonStyle(.secondary)
                        }
                    } trailing: {
                        Button("Cancel") { requestCancel() }
                            .buttonStyle(.secondary)
                            .keyboardShortcut(.cancelAction)
                            .accessibilityIdentifier("sheet.cancel")
                        if FoodCaptureToolbar.showsToolbarEstimate(readsPhrase: readsPhrase, hasParsed: hasParsed) {
                            Button("Estimate") { Task { await parse() } }
                                .buttonStyle(.primary)
                                .disabled(!canParse)
                                .keyboardShortcut(.return, modifiers: .command)
                                .accessibilityIdentifier("foodText.parse")
                        } else {
                            Button("Save") { save() }
                                .buttonStyle(.primary)
                                .disabled(!canSave || (isEditingExisting && !hasUnsavedChanges))
                                .keyboardShortcut(.return, modifiers: .command)
                        }
                    }
                }
                .background(Color(nsColor: .windowBackgroundColor))
                .frame(minWidth: 500, idealWidth: 520, maxWidth: .infinity,
                       minHeight: 520, idealHeight: 700, maxHeight: .infinity)
                .unsavedDraftGuard(hasUnsavedChanges: hasUnsavedChanges, isConfirmingDiscard: $confirmingDiscard) {
                    discardAndDismiss()
                }
                #else
                NavigationStack {
                    ScrollViewReader { proxy in
                        Form { editorFields }
                            .onChange(of: focus) { _, target in
                                if case let .name(id) = target { proxy.scrollTo(id, anchor: .top) }
                            }
                            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                                if case let .name(id) = focus { proxy.scrollTo(id, anchor: .top) }
                            }
                            .onChange(of: scannedRow) { _, id in
                                guard let id else { return }
                                withAnimation { proxy.scrollTo(id, anchor: .top) }
                                scannedRow = nil
                            }
                    }
                    .editingFormStyle()
                    .navigationTitle(reviewingInboxID != nil ? "Check meal" : isEditingExisting ? "Edit meal"
                                     : startsWithSearch ? "New meal" : "Describe meal")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        keyboardControls
                        SheetCancel { requestCancel() }
                        ToolbarItem(placement: .confirmationAction) {
                            if FoodCaptureToolbar.showsToolbarEstimate(readsPhrase: readsPhrase, hasParsed: hasParsed) {
                                Button("Estimate") { Task { await parse() } }
                                    .sheetConfirm()
                                    .disabled(!canParse)
                                    .accessibilityIdentifier("foodText.parse")
                            } else {
                                Button("Save") { save() }
                                    .sheetConfirm()
                                    .disabled(!canSave || (isEditingExisting && !hasUnsavedChanges))
                            }
                        }
                    }
                }
                .ipadPageSheet()
                .unsavedDraftGuard(hasUnsavedChanges: hasUnsavedChanges, isConfirmingDiscard: $confirmingDiscard) {
                    discardAndDismiss()
                }
                #endif
            }
        }
        .task {
            if readsPhrase {
                usualNow = UsualFoods.foods(at: logDate, meals: wellness.meals, myFoods: MyFoodsStore.shared.foods)
            }
            guard parseOnOpen, !hasParsed else { return }
            await parse()
        }
        .toastHost(hostID: scanToastHost)
        .alert("Couldn’t save meal", isPresented: Binding(get: { copySaveError != nil }, set: { if !$0 { copySaveError = nil } })) {
            Button("OK") { copySaveError = nil }
        } message: { Text(copySaveError ?? "") }
        .onAppear { if startsByHand && rows.isEmpty { addBlankRow() } }
        .sheet(isPresented: $showingRecentMeals) {
            RecentMealsView(day: day ?? Date(), onLogged: { dismiss() }).environmentObject(wellness)
        }
        .sheet(item: $searchRequest, onDismiss: {
            if !embedded && startsWithSearch && rows.isEmpty { dismiss() }
        }) { request in
            let target = rows.first { $0.id == request.target }
            FoodSearchView(initialQuery: target?.name ?? "", replacingGrams: target?.grams,
                           onPick: { applySearch($0, replacing: request.target) },
                           onManual: target == nil ? { addBlankRow() } : nil)
                .environmentObject(wellness)
        }
        .sheet(item: $scanRequest, onDismiss: {
            if !embedded && startsWithScan && rows.isEmpty { dismiss() }
        }) { request in
            ScanCorrectionSheet(items: rows.map { .init(id: $0.id, name: $0.name, grams: $0.grams) },
                                photos: photoIDs.prefix(2).compactMap { MealPhotoStore.shared.image($0) },
                                target: request.target,
                                onApply: applyScan)
        }
    }

    @ViewBuilder private var editorFields: some View {
        if readsPhrase { phraseSection }
        if !embedded && !isEditingExisting && !hasParsed {
            Section {
                Button { showingRecentMeals = true } label: {
                    HStack(spacing: DS.Space.s) {
                        Label("Recent meals", systemImage: "clock.arrow.circlepath")
                            .foregroundStyle(.primary)
                        Spacer(minLength: 0)
                        RowChevron()
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier("capture.recentMeals")
            }
        }
        if hasParsed {
            nameSection
            mealSummarySection
            itemSections
            if (readsPhrase || copyingMeal) && !approvesOnSave { confirmSection }
        }
    }

    private var phraseSection: some View {
        Section {
            TextField("Meal description", text: Binding(get: { phrase }, set: {
                phrase = $0
                if editingMealID == nil { Drafts.foodPhrase = $0 }
            }), prompt: Text("What did you eat?"), axis: .vertical)
                .labelsHidden()
                .lineLimit(3...6)
                .submitLabel(.done)
                .focused($focus, equals: .phrase)
                .onSubmit { if canParse { Task { await parse() } } }
                .accessibilityIdentifier("foodText.phrase")
            usualRow
            if !embedded {
                TimeField("Time", selection: Binding(get: { logDate }, set: { eatenAt = $0 }))
                    .accessibilityIdentifier("foodText.time")
            }
            if FoodCaptureToolbar.showsInlineEstimate(embedded: embedded, hasParsed: hasParsed, phraseChanged: phraseChanged) {
                Button {
                    Task { await parse() }
                } label: {
                    Label {
                        Text(hasParsed ? "Estimate again" : "Estimate").foregroundStyle(.primary)
                    } icon: {
                        BananaAIIcon(placement: estimateIconPlacement, size: DS.Row.iconTile)
                    }
                }
                .disabled(!canParse)
                .accessibilityIdentifier("foodText.parse")
            }
            if thinking {
                HStack { ProgressView(); Text(Intelligence.progressNote(for: parseRoute)) }
            }
        }
    }

    private var estimateIconPlacement: BananaControlPlacement {
        if thinking { return .top }
        return focus == .phrase ? .bottom : .leading
    }

    @ViewBuilder private var usualRow: some View {
        let inMeal = Set(rows.map { MyFoods.key($0.name) })
        let offered = usualNow.filter {
            !inMeal.contains($0.key) && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.prefix(8)
        if !offered.isEmpty {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                Text("Suggested").font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                WrappingLayout(spacing: DS.Space.s, lineSpacing: DS.Space.s, fitsWidth: true) {
                    ForEach(Array(offered), id: \.key) { food in
                        Button { addUsual(food) } label: {
                            HStack(spacing: DS.Space.xs) {
                                Image(systemName: "plus")
                                    .font(.caption.weight(.semibold))
                                Text(food.name)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(.primary)
                            .padding(.horizontal, DS.Space.m)
                            .frame(minHeight: 36)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                            .overlay {
                                Capsule().strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("foodText.usual")
                    }
                }
            }
            .padding(.vertical, DS.Space.xs)
            .accessibilityElement(children: .contain)
        }
    }

    private func addUsual(_ food: UsualFoods.Food) {
        let item = food.item
        let row = ResolvedFoodItem(id: item.id, name: item.name, serving: item.serving, macros: item.macros,
                                   confidence: 1, source: .saved, grams: item.grams, reference: item.reference)
        rows.append(EditableFoodRow(row, provenance: .usual))
        parsedItems.append(row)
        hasParsed = true
    }

    private var nameSection: some View {
        Section {
            LabeledContent("Name") {
                #if os(macOS)
                TextField("Name", text: $mealName, prompt: Text("Optional"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.leading)
                    .focused($focus, equals: .mealName)
                    .accessibilityLabel("Name")
                    .accessibilityIdentifier("foodText.mealName")
                    .frame(width: 210)
                #else
                TextField("Name", text: $mealName, prompt: Text("Optional"))
                    .multilineTextAlignment(.trailing)
                    .focused($focus, equals: .mealName)
                    .accessibilityIdentifier("foodText.mealName")
                #endif
            }
            if editingMealID != nil {
                #if os(macOS)
                MomentField("Ate at", selection: Binding(get: { eatenAt ?? Date() }, set: { eatenAt = $0 }), upTo: Date())
                    .accessibilityIdentifier("foodText.eatenAt")
                #else
                DatePicker("Ate at", selection: Binding(get: { eatenAt ?? Date() }, set: { eatenAt = $0 }), in: ...Date(), displayedComponents: [.date, .hourAndMinute])
                    .accessibilityIdentifier("foodText.eatenAt")
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                #endif
            } else if embedded {
                #if os(macOS)
                if approvesOnSave {
                    MomentField("Eaten", selection: Binding(get: { reviewDay ?? day ?? Date() }, set: { reviewDay = $0 }))
                        .accessibilityIdentifier("foodText.day")
                } else {
                    DateField("Eaten", selection: Binding(get: { reviewDay ?? day ?? Date() }, set: { reviewDay = $0 }))
                        .accessibilityIdentifier("foodText.day")
                }
                #else
                DatePicker("Eaten", selection: Binding(get: { reviewDay ?? day ?? Date() }, set: { reviewDay = $0 }),
                           displayedComponents: approvesOnSave ? [.date, .hourAndMinute] : .date)
                    .accessibilityIdentifier("foodText.day")
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                #endif
            }
        }
    }

    private var mealSummarySection: some View {
        Section {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                #if os(macOS)
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.m) {
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text("\(Int(mealTotals.calories.rounded()))")
                            .font(.title3.weight(.semibold))
                            .monospacedDigit()
                        Text("kcal")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: DS.Space.s)
                    HStack(spacing: DS.Space.m) {
                        macMacroPill("P", grams: mealTotals.proteinGrams, color: DS.Palette.Macro.protein)
                        macMacroPill("C", grams: mealTotals.carbohydrateGrams, color: DS.Palette.Macro.carbs)
                        macMacroPill("F", grams: mealTotals.fatGrams, color: DS.Palette.Macro.fat)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("foodText.total")
                #else
                NutritionSummary(macros: mealTotals, size: .tile)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("foodText.total")
                #endif
                if let saveBlockReason {
                    Label(saveBlockReason, systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, DS.Space.hair)
        }
    }

    #if os(macOS)
    private func macMacroPill(_ label: String, grams: Double, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text("\(label) \(Int(grams.rounded())) g")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private func deleteEditedMeal(_ id: UUID) {
        let wellness = wellness
        let title = mealName.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = title.isEmpty ? (rows.first?.name.isEmpty == false ? rows.first!.name : "meal") : title
        dismiss()
        Task {
            await ToastCenter.shared.deferRemoval(
                id: id.uuidString,
                message: "Deleted \u{201C}\(label)\u{201D}",
                failure: { "Couldn\u{2019}t delete: \($0)" }
            ) {
                wellness.deleteMeal(id)
                return nil
            }
        }
    }
    #endif

    @ViewBuilder
    private var itemSections: some View {
        #if os(macOS)
        if rows.isEmpty {
            Section("0 items") {
                macAddItemButtons
            }
        } else {
            ForEach(Array($rows.enumerated()), id: \.element.id) { index, $row in
                Section {
                    itemRow($row)
                } header: {
                    if index == 0 {
                        Text(rows.count == 1 ? "1 item" : "\(rows.count) items")
                    }
                }
            }
            Section {
                macAddItemButtons
            }
        }
        #else
        ForEach(Array($rows.enumerated()), id: \.element.id) { index, $row in
            Section {
                itemRow($row)
            } header: {
                if index == 0 {
                    Text(rows.count == 1 ? "1 item" : "\(rows.count) items")
                        .foregroundStyle(DS.Palette.quietText)
                }
            }
        }
        Section {
            let addBadge = DS.FilledControl(DS.Palette.link)
            Button {
                focus = nil
                searchRequest = ItemRequest()
            } label: {
                Label {
                    Text("Add item").foregroundStyle(DS.Palette.link)
                } icon: {
                    Image(systemName: "plus.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(addBadge.foreground, addBadge.background)
                }
            }
            .tint(DS.Palette.link)
            .accessibilityIdentifier("foodText.addItem")
            Button {
                focus = nil
                scanRequest = ItemRequest()
            } label: {
                Label {
                    Text("Scan package").foregroundStyle(DS.Palette.link)
                } icon: {
                    Image(systemName: "barcode.viewfinder")
                        .foregroundStyle(DS.Palette.link)
                }
            }
            .tint(DS.Palette.link)
            .accessibilityIdentifier("foodText.scan")
        }
        #endif
    }

    #if os(macOS)
    @ViewBuilder
    private var macAddItemButtons: some View {
        HStack(spacing: DS.Space.l) {
            Button {
                focus = nil
                searchRequest = ItemRequest()
            } label: {
                Label("Add item", systemImage: "plus")
                    .foregroundStyle(Color(nsColor: .linkColor))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("foodText.addItem")
            Spacer(minLength: DS.Space.s)
        }
    }
    #endif

    private var confirmSection: some View {
        Section {
            Toggle("I reviewed this", isOn: $confirmed)
                .accessibilityIdentifier("foodText.confirmed")
        }
    }

    private func itemRow(_ row: Binding<EditableFoodRow>) -> some View {
        let id = row.wrappedValue.id
        return Group {
            if openRows.contains(id) {
                editor(row)
                    #if os(iOS)
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 10, trailing: 16))
                    #endif
            } else {
                HStack {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) { _ = openRows.insert(id) }
                    } label: {
                        collapsedLine(row.wrappedValue)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens this item for editing")
                    if embedded {
                        Button(role: .destructive) {
                            rows.removeAll { $0.id == id }
                        } label: {
                            Image(systemName: "trash")
                                .frame(minWidth: DS.Row.minHeight, minHeight: DS.Row.minHeight)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(row.wrappedValue.name)")
                        .accessibilityIdentifier("foodText.remove.\(id)")
                    }
                }
                .padding(.vertical, DS.Space.hair)
            }
        }
    }

    private func collapsedLine(_ row: EditableFoodRow) -> some View {
        HStack(spacing: DS.Space.m) {
            VStack(alignment: .leading, spacing: DS.Space.hair) {
                Text(row.name.isEmpty ? "New item" : row.name)
                    .foregroundStyle(row.name.isEmpty ? .secondary : .primary)
                if row.needsAmount {
                    Text("How much? Its package doesn\u{2019}t say").font(.caption).foregroundStyle(DS.Palette.warning)
                } else if PortionScaling.isImplausible(row.macros) {
                    Text("Check the portion \u{2014} over 2,000 kcal").font(.caption).foregroundStyle(DS.Palette.warning)
                } else if let reason = row.guessReason {
                    Text("\(Text(reason).foregroundStyle(DS.Palette.warning).fontWeight(.semibold)) \u{00B7} \(row.macroLine)")
                        .font(.caption).foregroundStyle(DS.Palette.quietText)
                } else {
                    Text(row.macroLine).font(.caption).foregroundStyle(DS.Palette.quietText)
                }
            }
            Spacer(minLength: DS.Space.s)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text("\(Int(row.macros.calories.rounded()))")
                    .font(.body.weight(.semibold)).monospacedDigit()
                Text("kcal").font(.caption2).foregroundStyle(DS.Palette.quietText)
            }
            Image(systemName: "chevron.down")
                .font(.caption.weight(.semibold))
                .foregroundStyle(DS.Palette.quietText)
        }
        #if os(macOS)
        .padding(.vertical, 2)
        #else
        .frame(minHeight: DS.Row.minHeight)
        #endif
        .contentShape(.rect)
    }

    @ViewBuilder
    private func editor(_ row: Binding<EditableFoodRow>) -> some View {
        let id = row.wrappedValue.id
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: DS.Space.s) {
                TextField("New item", text: row.name, axis: .vertical)
                    .font(.body.weight(.semibold))
                    .textFieldStyle(.plain)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .submitLabel(.done)
                    .focused($focus, equals: .name(id))
                    .onSubmit { focus = nil }
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #else
                    .labelsHidden()
                    #endif
                    .accessibilityLabel("Food name")
                    .accessibilityIdentifier("foodText.name")
                if let reason = row.wrappedValue.guessReason, !row.wrappedValue.needsAmount {
                    Text(reason)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(colorScheme == .dark ? DS.Palette.warning : Color(red: 0.58, green: 0.34, blue: 0.0))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(DS.Palette.warning.opacity(0.14), in: Capsule())
                        .fixedSize()
                }
                itemMenu(id, name: row.wrappedValue.name)
                Button {
                    withAnimation(.snappy(duration: 0.2)) { _ = openRows.remove(id) }
                } label: {
                    Image(systemName: "chevron.up")
                        #if os(macOS)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 24, alignment: .trailing)
                        #else
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(DS.Palette.quietText)
                        .frame(width: 14, height: 32, alignment: .trailing)
                        #endif
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Collapse item")
                .accessibilityValue(row.wrappedValue.name)
                .accessibilityIdentifier("foodText.collapse")
            }
            #if os(iOS)
            .frame(minHeight: 36)
            #endif
            Divider()
            amountBlock(row)
            Divider()
            nutritionField("Calories", value: vouching(row, \.calories), suffix: "kcal", field: .calories(id))
                #if os(macOS)
                .padding(.vertical, 2)
                #else
                .frame(minHeight: 36)
                #endif
            if PortionScaling.isImplausible(row.wrappedValue.macros) {
                Label("Over 2,000 kcal for one item \u{2014} check the portion.", systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(DS.Palette.warning)
            }
            Divider()
            nutrientFields(row)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(row.wrappedValue.name)
        .accessibilityIdentifier("foodText.editor")
    }

    private func nutrientFields(_ row: Binding<EditableFoodRow>) -> some View {
        let id = row.wrappedValue.id
        let expanded = nutrientRows.contains(id)
        let macros = row.wrappedValue.macros
        return VStack(alignment: .leading, spacing: DS.Space.s) {
            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    if expanded { nutrientRows.remove(id) } else { nutrientRows.insert(id) }
                }
            } label: {
                HStack {
                    if expanded {
                        Text("Macros").font(.subheadline.weight(.medium))
                    } else {
                        #if os(macOS)
                        HStack(spacing: DS.Space.m) {
                            Text("Protein \(macros.proteinGrams.formatted(.number.precision(.fractionLength(0...1)))) g")
                            Text("Carbs \(macros.carbohydrateGrams.formatted(.number.precision(.fractionLength(0...1)))) g")
                            Text("Fat \(macros.fatGrams.formatted(.number.precision(.fractionLength(0...1)))) g")
                        }
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        #else
                        WrappingLayout(spacing: DS.Space.l, lineSpacing: DS.Space.s, fitsWidth: true) {
                            nutrient("Protein", grams: macros.proteinGrams)
                            nutrient("Carbs", grams: macros.carbohydrateGrams)
                            nutrient("Fat", grams: macros.fatGrams)
                        }
                        #endif
                    }
                    Spacer(minLength: 0)
                    #if os(macOS)
                    HStack(spacing: 4) {
                        Text(expanded ? "Done" : "Edit")
                            .font(.callout)
                            .foregroundStyle(Color(nsColor: .linkColor))
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color(nsColor: .linkColor))
                            .accessibilityHidden(true)
                    }
                    #else
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.footnote.weight(.semibold)).foregroundStyle(DS.Palette.quietText)
                        .accessibilityHidden(true)
                    #endif
                }
                #if os(macOS)
                .padding(.vertical, 2)
                #else
                .frame(minHeight: DS.Row.minHeight)
                #endif
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(expanded ? "Hides nutrient fields" : "Edit nutrients")
            .accessibilityIdentifier("foodText.nutrients")
            if expanded {
                nutritionField("Protein", value: vouching(row, \.proteinGrams), suffix: "g", field: .protein(id))
                nutritionField("Carbs", value: vouching(row, \.carbohydrateGrams), suffix: "g", field: .carbs(id))
                nutritionField("Fat", value: vouching(row, \.fatGrams), suffix: "g", field: .fat(id))
            }
        }
    }

    private func nutrient(_ title: String, grams: Double) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.hair) {
            Text(title).font(.caption).foregroundStyle(DS.Palette.quietText)
            Text("\(grams.formatted(.number.precision(.fractionLength(0...1)))) g")
                .font(.subheadline.monospacedDigit())
        }
    }

    @ViewBuilder private func amountBlock(_ row: Binding<EditableFoodRow>) -> some View {
        if row.wrappedValue.isWeighed {
            amountControl(row)
            if row.wrappedValue.needsAmount {
                Text("Its package doesn\u{2019}t say a serving. How many grams did you have?")
                    .font(.caption)
                    .foregroundStyle(DS.Palette.warning)
                    .accessibilityIdentifier("foodText.needsAmount")
            } else if let detail = FoodSearch.portionDetail(row.wrappedValue.amount, saved: row.wrappedValue.serving) {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(row.wrappedValue.isConfident ? Color.secondary : DS.Palette.warning)
                    .accessibilityIdentifier("foodText.servingText")
            }
        } else {
            amountControl(row)
                #if os(macOS)
                .padding(.vertical, 2)
                #endif
            Divider()
            LabeledContent("Serving") {
                #if os(macOS)
                TextField("Serving", text: row.serving, prompt: Text("1 cup"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.leading)
                    .frame(width: 140)
                    .focused($focus, equals: .serving(row.wrappedValue.id))
                #else
                TextField("Serving", text: row.serving, prompt: Text("1 cup"))
                    .multilineTextAlignment(.trailing)
                    .focused($focus, equals: .serving(row.wrappedValue.id))
                #endif
            }
            #if os(macOS)
            .padding(.vertical, 2)
            #else
            .frame(minHeight: 36)
            #endif
        }
    }

    private static func firstToOpen(_ rows: [EditableFoodRow]) -> Set<UUID> {
        guard let row = rows.first(where: \.needsAmount) ?? rows.first(where: { !$0.isConfident }) else { return [] }
        return [row.id]
    }

    private func itemMenu(_ id: UUID, name: String) -> some View {
        Menu {
            Button {
                focus = nil
                searchRequest = ItemRequest(target: id)
            } label: {
                Label("Replace by searching", systemImage: "magnifyingglass")
            }
            .accessibilityIdentifier("foodText.searchItem")
            #if os(iOS)
            Button {
                focus = nil
                scanRequest = ItemRequest(target: id)
            } label: {
                Label("Replace by scanning", systemImage: "barcode.viewfinder")
            }
            .accessibilityIdentifier("foodText.scanItem")
            #endif
            Divider()
            Button(role: .destructive) {
                openRows.remove(id)
                rows.removeAll { $0.id == id }
            } label: {
                Label("Delete item", systemImage: "trash")
            }
            .accessibilityIdentifier("foodText.deleteItem")
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 16))
                .foregroundStyle(DS.Palette.quietText)
                #if os(iOS)
                .frame(width: 24, height: 32)
                #else
                .frame(minWidth: 28, minHeight: 28)
                #endif
                .contentShape(Rectangle())
        }
        #if os(macOS)
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        #else
        .menuStyle(.borderlessButton)
        .buttonStyle(.borderless)
        .tint(.secondary)
        #endif
        .fixedSize()
        .accessibilityLabel("Item actions")
        .accessibilityValue(name)
        .accessibilityIdentifier("foodText.itemMenu")
    }

    private func vouching(_ row: Binding<EditableFoodRow>, _ key: WritableKeyPath<NutritionMacros, Double>) -> Binding<Double> {
        Binding(get: { row.wrappedValue.macros[keyPath: key] },
                set: { row.wrappedValue.macros[keyPath: key] = $0; row.wrappedValue.vouch() })
    }

    private func amountControl(_ row: Binding<EditableFoodRow>) -> some View {
        FoodAmountControl(amount: Binding(get: { row.wrappedValue.amount },
                                          set: { row.wrappedValue.setAmount($0); row.wrappedValue.vouch() }),
                          units: row.wrappedValue.units,
                          serving: row.wrappedValue.baseServing,
                          focus: $focus, field: .amount(row.wrappedValue.id), title: "Portion")
    }

    private func applySearch(_ item: MealItem, replacing target: UUID?) {
        let row = EditableFoodRow(saved: item, provenance: .searched)
        if let id = target, let index = rows.firstIndex(where: { $0.id == id }) {
            openRows.remove(id)
            rows[index] = row
        } else {
            rows.append(row)
        }
        hasParsed = true
        scannedRow = row.id
    }

    private func addBlankRow() {
        let fresh = EditableFoodRow()
        rows.append(fresh)
        openRows.insert(fresh.id)
        focus = .name(fresh.id)
    }

    private func applyScan(_ result: ScanCorrectionResult) {
        let before = rows
        let beforeOpen = openRows
        let beforeReplaced = scanReplaced
        let row = EditableFoodRow(saved: result.item, provenance: .scanned)
        let message: String
        if let id = result.replacing, let index = rows.firstIndex(where: { $0.id == id }) {
            let old = rows[index].name
            rows[index] = row
            scanReplaced[row.id] = ScanReplacement(food: result.food.id, name: scanReplaced[row.id]?.name ?? old)
            message = "\(old) \u{2192} \(result.food.name)"
        } else {
            rows.append(row)
            message = "Added \(result.food.name)"
        }
        openRows.insert(row.id)
        if row.needsAmount { focus = .amount(row.id) }
        scannedRow = row.id
        Task {
            await ToastCenter.shared.offerUndo(message, hostID: scanToastHost) { @MainActor in
                rows = before
                openRows = beforeOpen
                scanReplaced = beforeReplaced
                return nil
            }
        }
    }

    private func closeScanToast() {
        guard let toast = ToastCenter.shared.toast, toast.hostID == scanToastHost else { return }
        ToastCenter.shared.dismiss(ifMatching: toast.id)
    }

    private func nutritionField(_ title: String, value: Binding<Double>, suffix: String, field: Field) -> some View {
        #if os(macOS)
        HStack(spacing: 6) {
            Text(title)
            Spacer(minLength: DS.Space.s)
            TextField("0", value: value, format: .number.precision(.fractionLength(suffix == "kcal" ? 0...0 : 0...1)))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .font(.body.monospacedDigit())
                .multilineTextAlignment(.trailing)
                .frame(width: 72)
                .focused($focus, equals: field)
                .accessibilityLabel(title)
            Text(suffix)
                .foregroundStyle(.secondary)
        }
        #else
        HStack {
            Text(title)
            Spacer()
            TextField("0", value: value, format: .number.precision(.fractionLength(suffix == "kcal" ? 0...0 : 0...1)))
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing).frame(width: 90)
                .focused($focus, equals: field)
                .accessibilityLabel(title)
            Text(suffix).foregroundStyle(DS.Palette.quietText).frame(minWidth: 32, alignment: .leading)
        }
        #endif
    }

    private var focusOrder: [Field] {
        var order: [Field] = isEditingExisting ? [.mealName] : [.phrase, .mealName]
        for row in rows where openRows.contains(row.id) {
            order.append(.name(row.id))
            order.append(.calories(row.id))
            if !row.isWeighed { order.append(.serving(row.id)) }
            order.append(.amount(row.id))
            if nutrientRows.contains(row.id) {
                order += [.protein(row.id), .carbs(row.id), .fat(row.id)]
            }
        }
        return order
    }

    private func nextField() -> Field? {
        let order = focusOrder
        guard let focus, let index = order.firstIndex(of: focus), index + 1 < order.count else { return nil }
        return order[index + 1]
    }

    private func previousField() -> Field? {
        let order = focusOrder
        guard let focus, let index = order.firstIndex(of: focus), index > 0 else { return nil }
        return order[index - 1]
    }

    private var liveItems: [MealItem] {
        rows.map { $0.resolved().asMealItem() }
    }

    private var mealTotals: NutritionMacros {
        liveItems.reduce(.init()) { $0 + $1.macros.sanitized }
    }

    private var trimmedPhrase: String { phrase.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var phraseChanged: Bool { trimmedPhrase != parsedPhrase.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var canParse: Bool {
        !trimmedPhrase.isEmpty && !thinking && (!hasParsed || phraseChanged)
    }

    private var hasUnsavedChanges: Bool {
        if let initialDirtySnapshot {
            let current = FoodCaptureDirtySnapshot(mealName: mealName, eatenAt: eatenAt,
                                                   rows: rows.map(\.dirtySnapshot))
            return FoodCaptureDirtyState.hasUnsavedChangesForExistingMeal(current: current,
                                                                          initial: initialDirtySnapshot)
        }
        return FoodCaptureDirtyState.hasUnsavedChangesForNewMeal(phrase: phrase, mealName: mealName,
                                                                 eatenAt: eatenAt,
                                                                 rows: rows.map(\.dirtySnapshot))
    }

    private func requestCancel() {
        if hasUnsavedChanges {
            confirmingDiscard = true
        } else {
            closeScanToast()
            dismiss()
        }
    }

    private func discardAndDismiss() {
        if !isEditingExisting { Drafts.foodPhrase = "" }
        closeScanToast()
        dismiss()
    }

    private var hasNamedRow: Bool {
        rows.contains { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private var rowNeedingAmount: EditableFoodRow? { rows.first(where: \.needsAmount) }

    private var canSave: Bool {
        canApprove && confirmed
    }

    private var canApprove: Bool {
        hasParsed && !thinking && !savingCopy && hasNamedRow && rowNeedingAmount == nil
    }

    private var approvesOnSave: Bool { embedded && copyOperationID != nil }

    private var saveBlockReason: String? {
        guard hasParsed, !thinking, !savingCopy, !canSave else { return nil }
        if !hasNamedRow { return "Give at least one item a name to save." }
        if let row = rowNeedingAmount { return "Say how much \(row.name) you had to save." }
        if !confirmed && !approvesOnSave { return "Check the numbers, then turn on “I reviewed this” to save." }
        return nil
    }

    @MainActor private func parse() async {
        thinking = true
        focus = nil
        parseRoute = Intelligence.route(.knowledge, given: Intelligence.current)
        let resolved = await FoodTextExtractor.extract(phrase, learned: wellness.learnedLookup(),
                                                       myFoods: MyFoodsStore.shared.foods)
        let before = FoodCaptureParseSnapshot(rows: rows, parsedItems: parsedItems, openRows: openRows,
                                              parsedPhrase: parsedPhrase, confirmed: confirmed, hasParsed: hasParsed)
        let shouldOfferUndo = before.hasParsed || !before.rows.isEmpty
        let merged = FoodCaptureMerge.merge(
            existing: rows,
            existingParsedItems: parsedItems,
            existingOpenRows: openRows,
            newExtracted: resolved.map { EditableFoodRow($0, provenance: .extracted) },
            newResolvedItems: resolved,
            id: \.id,
            provenance: \.provenance,
            isEdited: \.wasEditedForPreservation
        )
        rows = merged.rows
        parsedItems = merged.parsedItems
        openRows = merged.openRows
        parsedPhrase = phrase
        hasParsed = true
        confirmed = false
        thinking = false
        if shouldOfferUndo {
            Task {
                await ToastCenter.shared.offerUndo("Updated estimate", hostID: scanToastHost) { @MainActor in
                    rows = before.rows
                    parsedItems = before.parsedItems
                    openRows = before.openRows
                    parsedPhrase = before.parsedPhrase
                    confirmed = before.confirmed
                    hasParsed = before.hasParsed
                    return nil
                }
            }
        }
    }

    private var logDate: Date {
        if approvesOnSave, let reviewDay { return reviewDay }
        if readsPhrase, let eatenAt { return eatenAt }
        guard let day = reviewDay ?? day else { return Date() }
        let pieces = MealTextSplitter.split(phrase)
        return MealLogTime.date(on: day, part: pieces.count == 1 ? pieces[0].part : nil)
    }

    private func approveAndSave() {
        if approvesOnSave { confirmed = true }
        save()
    }

    private func save() {
        let validRows = rows.filter { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !validRows.isEmpty else { return }
        if let copyOperationID {
            guard !savingCopy else { return }
            let meal = MealEntry(id: copyOperationID, date: logDate, items: validRows.map { $0.resolved().asMealItem() },
                                 source: .manual, name: mealName)
            savingCopy = true
            Task {
                defer { savingCopy = false }
                do {
                    let saved = try await wellness.addAssistantMeal(meal)
                    MealLoggedToast.offer(saved, in: wellness)
                    closeScanToast()
                    if !embedded { dismiss() }
                } catch { copySaveError = error.localizedDescription }
            }
            return
        }

        for row in validRows where row.wasEditedFromProposal && !row.isMyFood {
            wellness.recordEdit(name: row.name, macros: row.macros, serving: row.serving, grams: row.grams)
        }
        for row in validRows {
            if let replaced = scanReplaced[row.id] { myFoods.note(replaced.food, standsFor: replaced.name) }
        }

        let items = validRows.map { $0.resolved().asMealItem() }
        if let reviewingInboxID {
            MealInboxStore.shared.editProposal(reviewingInboxID, items: items.map(MealEntry.sanitizedItem),
                                               name: mealName.trimmingCharacters(in: .whitespacesAndNewlines))
        } else if let editingMealID {
            wellness.updateMeal(id: editingMealID, items: items, name: mealName, date: eatenAt)
        } else {
            let meal = startsWithSearch
                ? MealEntry(date: logDate, items: items, source: .manual, name: mealName)
                : MealEntry(date: logDate, items: items, note: phrase, source: .text, name: mealName,
                            estimate: FoodTextExtractor.estimate(parsedItems))
            wellness.addMeal(meal)
            MealLoggedToast.offer(meal, in: wellness)
            Drafts.foodPhrase = ""
        }
        closeScanToast()
        dismiss()
    }
}

private struct EditableFoodRow: Identifiable {
    let id: UUID
    private let original: ResolvedFoodItem
    var name: String
    var serving: String
    var macros: NutritionMacros
    var confidence: Double
    var source: ResolvedFoodItem.Source
    let baseMacros: NutritionMacros
    let baseServing: String
    var grams: Double?
    let baseGrams: Double?
    let reference: FoodReference?
    let portions: [FoodPortion]
    var amount: FoodSearch.Amount
    var provenance: FoodRowProvenance

    @MainActor init(_ given: ResolvedFoodItem, provenance: FoodRowProvenance = .extracted) {
        let resolved = CatalogFoodLink.link(given)
        id = resolved.id
        original = resolved
        name = resolved.name
        serving = resolved.serving
        macros = resolved.macros
        confidence = resolved.confidence
        source = resolved.source
        baseMacros = resolved.macros
        baseServing = resolved.serving
        grams = resolved.grams
        baseGrams = resolved.grams
        reference = resolved.reference
        portions = Self.portions(of: resolved.reference)
        amount = Self.amount(of: resolved.asMealItem(), portions: portions)
        self.provenance = provenance
    }

    var isWeighed: Bool { reference != nil || (baseGrams ?? 0) > 0 }
    var needsAmount: Bool { reference != nil && (grams ?? 0) <= 0 }
    var units: [FoodSearch.Amount.Unit] { FoodSearch.units(portions: portions, weighable: isWeighed) }

    mutating func setAmount(_ newAmount: FoodSearch.Amount) {
        let current = MealItem(name: name, serving: serving, macros: macros, grams: grams, reference: reference)
        let base = MealItem(name: name, serving: baseServing, macros: baseMacros, grams: baseGrams, reference: reference)
        let updated = FoodSearch.item(current, at: newAmount, base: base)
        amount = newAmount
        macros = updated.macros
        serving = updated.serving
        grams = updated.grams
    }

    private static var portionCache: [String: [FoodPortion]] = [:]

    @MainActor private static func myFood(_ reference: FoodReference?) -> MyFood? {
        guard let id = reference?.id, id.hasPrefix(MyFoods.referencePrefix),
              let uuid = UUID(uuidString: String(id.dropFirst(MyFoods.referencePrefix.count))) else { return nil }
        return MyFoodsStore.shared.food(uuid)
    }

    @MainActor private static func amount(of item: MealItem, portions: [FoodPortion]) -> FoodSearch.Amount {
        if let food = myFood(item.reference), let grams = item.grams, grams > 0 {
            return ScanCorrection.amount(grams: grams, of: food)
        }
        return FoodSearch.amount(of: item, portions: portions)
    }

    @MainActor private static func portions(of reference: FoodReference?) -> [FoodPortion] {
        if let food = myFood(reference) { return MyFoods.measures(food) }
        guard let id = reference?.id, !id.hasPrefix(MyFoods.referencePrefix) else { return [] }
        if let known = portionCache[id] { return known }
        let found = FoodDatabase.food(id: id)?.portions ?? []
        portionCache[id] = found
        return found
    }

    @MainActor init() {
        self.init(.init(name: "", serving: "1 serving", macros: .init(), confidence: 0, source: .manual),
                  provenance: .manual)
    }

    @MainActor init(saved item: MealItem, provenance: FoodRowProvenance = .existing) {
        id = item.id
        name = item.name
        serving = item.serving
        macros = item.macros
        let savedConfidence = item.confidence ?? 1.0
        confidence = savedConfidence
        source = savedConfidence >= 0.9 ? .saved : item.reference != nil ? .database : .aiEstimate
        baseMacros = item.macros
        baseServing = item.serving
        grams = item.grams
        baseGrams = item.grams
        reference = item.reference
        portions = Self.portions(of: item.reference)
        amount = Self.amount(of: item, portions: portions)
        self.provenance = provenance
        original = .init(id: id, name: name, serving: serving, macros: macros, confidence: savedConfidence, source: source,
                         grams: item.grams, reference: item.reference)
    }

    var isConfident: Bool { confidence >= 0.9 }
    var badgeText: String { resolved().badgeText }

    var guessReason: String? {
        guard !isConfident else { return nil }
        switch source {
        case .database: return "Amount estimated"
        case .aiEstimate: return "Estimated"
        case .manual: return name.isEmpty ? nil : "Check numbers"
        default: return "Check this"
        }
    }

    mutating func vouch() { confidence = max(confidence, 1) }
    var isMyFood: Bool { reference?.id.hasPrefix(MyFoods.referencePrefix) == true }

    var macroLine: String {
        let serving = serving.trimmingCharacters(in: .whitespacesAndNewlines)
        let macros = NutritionText.macroLine(macros)
        return serving.isEmpty ? macros : "\(serving) \u{00B7} \(macros)"
    }

    var wasEditedFromProposal: Bool {
        guard source == .catalog || source == .aiEstimate || source == .saved || source == .database else { return false }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedServing = serving.trimmingCharacters(in: .whitespacesAndNewlines)
        return macros.sanitized != original.macros.sanitized
            || trimmedName != original.name || trimmedServing != original.serving
    }

    var wasEditedForPreservation: Bool {
        if wasEditedFromProposal { return true }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedServing = serving.trimmingCharacters(in: .whitespacesAndNewlines)
        return macros.sanitized != original.macros.sanitized
            || trimmedName != original.name.trimmingCharacters(in: .whitespacesAndNewlines)
            || trimmedServing != original.serving.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var dirtySnapshot: FoodCaptureRowSnapshot {
        FoodCaptureRowSnapshot(
            id: id,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            serving: serving.trimmingCharacters(in: .whitespacesAndNewlines),
            macros: macros.sanitized,
            grams: grams,
            provenance: provenance
        )
    }

    func resolved() -> ResolvedFoodItem {
        .init(id: id, name: name.trimmingCharacters(in: .whitespacesAndNewlines),
              serving: serving.trimmingCharacters(in: .whitespacesAndNewlines),
              macros: macros, confidence: confidence, source: source, grams: grams, reference: reference)
    }
}
#endif
#endif
