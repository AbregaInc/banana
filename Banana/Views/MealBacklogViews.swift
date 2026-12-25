#if BANANA_MODULE_FOOD
#if os(iOS) || os(macOS)
import ImageIO
import PhotosUI
import SwiftUI

struct MealDayRequest: Identifiable {
    let day: Date
    var id: Date { day }
}

enum MealInboxText {
    static func when(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(date, inSameDayAs: now) { return "Today \(time)" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday \(time)"
        }
        return "\(date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())) \u{00B7} \(time)"
    }

    static func meals(_ count: Int) -> String { count == 1 ? "1 meal" : "\(count) meals" }
}

struct MealPhotoThumb: View {
    let id: UUID
    var size: CGFloat = 56
    @ObservedObject private var photos = MealPhotoStore.shared

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
        Group {
            if let image = photos.thumbnail(id) {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else {
                Rectangle().fill(Color.primary.opacity(DS.Tint.subtle))
                    .overlay { Image(systemName: "photo").foregroundStyle(.tertiary) }
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .accessibilityHidden(true)
    }
}

struct MealPhotoStrip: View {
    let ids: [UUID]
    var size: CGFloat = 56
    var limit = 3

    var body: some View {
        HStack(spacing: DS.Space.xs) {
            ForEach(Array(ids.prefix(limit).enumerated()), id: \.element) { offset, id in
                MealPhotoThumb(id: id, size: size).opensMealPhotos(ids, at: offset)
            }
            if ids.count > limit {
                Text("+\(ids.count - limit)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .opensMealPhotos(ids, at: limit)
            }
        }
    }
}

struct MealInboxRow: View {
    let item: MealInboxItem
    var onEnterByHand: (MealInboxItem) -> Void

    @ObservedObject private var inbox = MealInboxStore.shared
    @ObservedObject private var processor = MealBacklogProcessor.shared
    @State private var note = ""

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.m) {
            if item.hasPhotos {
                MealPhotoStrip(ids: item.photos.map(\.id), size: 56, limit: 1)
            } else {
                Image(systemName: "text.bubble")
                    .font(.title3)
                    .foregroundStyle(DS.Palette.accent)
                    .frame(width: 56, height: 56)
                    .background(DS.Palette.accent.opacity(DS.Tint.subtle),
                                in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
            }
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                    Text(MealInboxText.when(item.eatenAt)).font(.subheadline.weight(.semibold))
                    if item.photos.count > 1 {
                        Text("\(item.photos.count) photos").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if item.state != .proposed {
                        Menu { actions } label: { Image(systemName: "ellipsis.circle") }
                            .menuStyle(.borderlessButton)
                            .buttonStyle(.borderless)
                            .fixedSize()
                            .accessibilityLabel("More")
                            .accessibilityIdentifier("mealInbox.more")
                    }
                }
                state
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, DS.Space.xs)
        #if os(macOS)
        .contextMenu { if item.state != .proposed { actions } }
        #endif
        .swipeActions(edge: .trailing) {
            if item.state != .proposed {
                Button("Not a meal", systemImage: "trash", role: .destructive) { DeleteUndo.notAMeal(item.id, in: inbox) }
            }
        }
    }

    @ViewBuilder private var actions: some View {
        switch item.state {
        case .awaitingNote:
            Button("Use photo only", systemImage: "photo") { inbox.usePhotoOnly(item.id) }
                .accessibilityIdentifier("mealInbox.photoOnly")
            Button("Enter by hand", systemImage: "square.and.pencil") { onEnterByHand(item) }
        case .ready:
            Button("Enter by hand", systemImage: "square.and.pencil") { onEnterByHand(item) }
                .accessibilityIdentifier("mealInbox.waiting.byHand")
        case .failed:
            Button("Try again", systemImage: "arrow.clockwise") { inbox.retry(item.id) }
            Button("Enter by hand", systemImage: "square.and.pencil") { onEnterByHand(item) }
        case .proposed:
            EmptyView()
        }
        Divider()
        Button("Not a meal", systemImage: "trash", role: .destructive) { DeleteUndo.notAMeal(item.id, in: inbox) }
    }

    @ViewBuilder private var state: some View {
        switch item.state {
        case .awaitingNote: asking
        case .ready: estimating
        case .proposed: proposed
        case .failed: failed
        }
    }

    private var trimmed: String { note.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var asking: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            TextField("Meal description", text: $note, prompt: Text("What was this?"), axis: .vertical)
                .labelsHidden()
                .lineLimit(1...3)
                #if os(macOS)
                .textFieldStyle(.roundedBorder)
                #else
                .textFieldStyle(.plain)
                #endif
                .submitLabel(.done)
                .onSubmit(submit)
                .accessibilityIdentifier("mealInbox.note")
            if !trimmed.isEmpty {
                Button("Add", action: submit)
                    .buttonStyle(.primarySmall)
                    .accessibilityIdentifier("mealInbox.add")
            }
        }
        .task(id: item.id) {
            guard item.hasPhotos, let words = await processor.suggestedWords(for: item), trimmed.isEmpty else { return }
            note = words
        }
    }

    private func submit() {
        guard !trimmed.isEmpty else { return }
        inbox.answer(item.id, note: trimmed)
        note = ""
    }

    @ViewBuilder private var estimating: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            estimatingLine
            if item.hasPhotos || !item.trimmedNote.isEmpty { MealWordsButton(item: item) }
        }
        .font(.callout)
    }

    private var estimatingLine: some View {
        HStack(spacing: DS.Space.s) {
            ProgressView().controlSize(.small)
            Text("Estimating\u{2026}").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var proposed: some View {
        if let proposal = item.proposal {
            Text("\(proposal.name) \u{00B7} \(NutritionText.kcal(proposal.totals))")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var failed: some View {
        let gaveUp = MealAutoRetry.isSpent(item.id)
        return VStack(alignment: .leading, spacing: DS.Space.xs) {
            if gaveUp {
                Label("Couldn\u{2019}t estimate", systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(DS.Palette.warning)
            } else {
                estimatingLine.font(.callout)
            }
            if item.hasPhotos || !item.trimmedNote.isEmpty { MealWordsButton(item: item) }
        }
    }
}

@MainActor
enum MealAutoRetry {
    private static var attempts: [UUID: Int] = [:]
    private static let delays: [Duration] = [.seconds(20), .seconds(60), .seconds(180)]

    static func nextDelay(_ id: UUID) -> Duration? {
        let done = attempts[id, default: 0]
        return done < delays.count ? delays[done] : nil
    }

    static func count(_ id: UUID) { attempts[id, default: 0] += 1 }

    static func isSpent(_ id: UUID) -> Bool { nextDelay(id) == nil }

    static func run(_ id: UUID, in inbox: MealInboxStore) async {
        guard let delay = nextDelay(id) else { return }
        try? await Task.sleep(for: delay)
        guard !Task.isCancelled, inbox.item(id)?.state == .failed else { return }
        count(id)
        inbox.retry(id)
    }
}

struct MealBacklogPanel: View {
    var onReviewDay: (Date) -> Void
    var onEnterByHand: (MealInboxItem) -> Void
    @ObservedObject private var inbox = MealInboxStore.shared

    var inList = false

    var body: some View {
        if inList {
            rows
        } else {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                rows
            }
        }
    }

    @ViewBuilder private var rows: some View {
        ForEach(MealBacklogDays.days(inbox.items), id: \.self) { day in
            let items = MealBacklogDays.items(inbox.items, on: day)
            dayRow(day, items)
                .background {
                    ForEach(items.filter { $0.state == .failed }) { item in
                        Color.clear.task(id: item.id) { await MealAutoRetry.run(item.id, in: inbox) }
                    }
                }
        }
    }

    @MainActor static func summary(_ items: [MealInboxItem]) -> String {
        let ready = items.filter { $0.state == .proposed }
        let toFinish = items.filter { $0.state == .awaitingNote || ($0.state == .failed && MealAutoRetry.isSpent($0.id)) }
        let estimating = items.count - ready.count - toFinish.count
        var parts: [String] = []
        if !ready.isEmpty {
            let total = ready.compactMap(\.proposal).reduce(NutritionMacros()) { $0 + $1.totals }
            parts.append("\(ready.count) ready \u{00B7} about \(NutritionText.kcal(total))")
        }
        if !toFinish.isEmpty { parts.append("\(toFinish.count) to finish") }
        if estimating > 0 { parts.append("\(estimating) estimating") }
        return parts.joined(separator: " \u{00B7} ")
    }

    private func dayRow(_ day: Date, _ items: [MealInboxItem]) -> some View {
        let photos = items.flatMap { $0.photos.map(\.id) }
        let ready = items.contains { $0.state == .proposed }
        return Button { onReviewDay(day) } label: {
            HStack(spacing: DS.Space.m) {
                if photos.isEmpty {
                    IconTile(systemImage: "text.bubble", size: 40)
                } else {
                    MealPhotoStrip(ids: photos, size: 40, limit: 3)
                }
                VStack(alignment: .leading, spacing: DS.Space.hair) {
                    Text(NutritionDays.title(for: day))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(Self.summary(items))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                if ready {
                    Text("Review").font(.subheadline.weight(.semibold)).foregroundStyle(DS.Palette.accent)
                }
                RowChevron()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("mealInbox.reviewDay")
    }
}

struct MealDayReviewView: View {
    let day: Date
    @EnvironmentObject private var wellness: WellnessStore
    @ObservedObject private var inbox = MealInboxStore.shared
    @Environment(\.dismiss) private var dismiss
    private struct CheckRequest: Identifiable {
        let id = UUID()
        var item: MealInboxItem
        var food: UUID?
    }

    @State private var checking: CheckRequest?
    private struct ScanRequest: Identifiable {
        let id = UUID()
        var item: MealInboxItem
        var target: UUID?
    }

    @State private var scanRequest: ScanRequest?
    private var questions: [PortionQuestion.Question] {
        PortionQuestion.questions(proposed, portions: { FoodDatabase.food(id: $0)?.portions ?? [] })
    }

    private var items: [MealInboxItem] { MealBacklogDays.items(inbox.items, on: day) }
    private var proposed: [MealInboxItem] { items.filter { $0.state == .proposed } }

    var body: some View {
        NavigationStack {
            let questions = self.questions
            List {
                summary
                ForEach(proposed) { item in
                    Section { card(item, questions: questions) }
                }
                let rest = items.filter { $0.state != .proposed }
                if !rest.isEmpty {
                    Section("To finish") {
                        ForEach(rest) { MealInboxRow(item: $0, onEnterByHand: { checking = CheckRequest(item: $0) }) }
                    }
                }
            }
            .navigationTitle(NutritionDays.title(for: day))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #else
            .frame(minWidth: 520, idealWidth: 580, minHeight: 560, idealHeight: 680)
            #endif
            .toolbar {
                SheetCancel { dismiss() }
                ToolbarItem(placement: .confirmationAction) {
                    Button(proposed.isEmpty ? "Log" : "Log \(MealInboxText.meals(proposed.count))") {
                        inbox.log(proposed.map(\.id), into: wellness)
                        if items.isEmpty { dismiss() }
                    }
                    .sheetConfirm()
                    .disabled(proposed.isEmpty)
                    .accessibilityIdentifier("mealReview.logAll")
                }
            }
            .sheet(item: $checking) { request in
                FoodTextCaptureView(reviewing: request.item, opening: request.food).environmentObject(wellness)
            }
            .sheet(item: $scanRequest) { request in
                let item = request.item
                ScanCorrectionSheet(items: (item.proposal?.items ?? []).map { .init(id: $0.id, name: $0.name, grams: $0.grams) },
                                    photos: item.photos.prefix(2).compactMap { MealPhotoStore.shared.image($0.id) },
                                    target: request.target,
                                    onApply: { applyScan($0, to: item.id) })
            }
            .onChange(of: items.isEmpty) { _, empty in if empty { dismiss() } }
            .toastHost()
        }
    }

    private func applyScan(_ result: ScanCorrectionResult, to id: UUID) {
        guard let proposal = inbox.item(id)?.proposal else { return }
        let before = proposal.items
        let foods = MyFoodsStore.shared
        let foodBefore = foods.food(result.food.id)
        var items = proposal.items
        let message: String
        if let replacing = result.replacing, let index = items.firstIndex(where: { $0.id == replacing }) {
            let old = items[index].name
            items[index] = result.item
            foods.note(result.food.id, standsFor: old)
            message = "\(old) \u{2192} \(result.food.name)"
        } else {
            items.append(result.item)
            message = "Added \(result.food.name)"
        }
        inbox.editProposal(id, items: items.map(MealEntry.sanitizedItem), name: proposal.name)
        if (result.item.grams ?? 0) <= 0 {
            checking = inbox.item(id).map { CheckRequest(item: $0, food: result.item.id) }
        }
        Task {
            await ToastCenter.shared.offerUndo(message) { @MainActor in
                inbox.editProposal(id, items: before, name: proposal.name)
                if let foodBefore { foods.restore(foodBefore) }
                return nil
            }
        }
    }

    private var summary: some View {
        let logged = NutritionDays.total(NutritionDays.meals(wellness.meals, on: day))
        let adding = proposed.compactMap(\.proposal).reduce(NutritionMacros()) { $0 + $1.totals }
        return Section {
            StatValue(label: "Total", value: (logged.calories + adding.calories).rounded()
                        .formatted(.number.precision(.fractionLength(0))), unit: "kcal",
                      footnote: logged.calories > 0 ? "\(NutritionText.kcal(logged)) already logged" : nil, size: .hero)
        }
    }

    @ViewBuilder private func foodActions(_ food: MealItem, in item: MealInboxItem) -> some View {
        #if os(iOS)
        Menu {
            foodMenu(food, in: item)
        } label: {
            foodRow(food).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("mealReview.food")
        #else
        foodRow(food)
            .contentShape(Rectangle())
            .contextMenu { foodMenu(food, in: item) }
            .accessibilityIdentifier("mealReview.food")
        #endif
    }

    @ViewBuilder private func foodMenu(_ food: MealItem, in item: MealInboxItem) -> some View {
        Button("Scan its package", systemImage: "barcode.viewfinder") {
            scanRequest = ScanRequest(item: item, target: food.id)
        }
        if (item.proposal?.items.count ?? 0) > 1 {
            Button("Take it out", systemImage: "minus.circle", role: .destructive) { remove(food, from: item.id) }
        }
    }

    private func remove(_ food: MealItem, from id: UUID) {
        guard let proposal = inbox.item(id)?.proposal else { return }
        let before = proposal.items
        inbox.editProposal(id, items: before.filter { $0.id != food.id }, name: proposal.name)
        Task {
            await ToastCenter.shared.offerUndo("Took out \(food.name)") { @MainActor in
                inbox.editProposal(id, items: before, name: proposal.name)
                return nil
            }
        }
    }

    private func foodRow(_ food: MealItem) -> some View {
        let estimated = food.reference == nil && (food.confidence ?? 1) < 0.9
        return HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            Text(food.name).lineLimit(1)
            Group {
                if estimated {
                    Text("\(food.serving) \u{00B7} \(Text("Estimated").foregroundStyle(DS.Palette.warning))")
                } else {
                    Text(food.serving)
                }
            }
            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: DS.Space.s)
            Text(NutritionText.kcal(food.macros)).monospacedDigit()
        }
        .font(.callout)
    }

    private func portionQuestion(_ question: PortionQuestion.Question) -> some View {
        WrappingLayout(spacing: DS.Space.s, lineSpacing: DS.Space.xs) {
            Text("How much?").font(.caption).foregroundStyle(.secondary)
            ForEach(question.choices, id: \.self) { choice in
                Button(choice.label) {
                    inbox.answerPortion(question.mealID, itemID: question.itemID, grams: choice.grams,
                                        serving: choice.label)
                }
                .buttonStyle(.secondarySmall)
                .accessibilityIdentifier("mealReview.portion")
            }
            Button("Other\u{2026}") {
                checking = inbox.items.first { $0.id == question.mealID }
                    .map { CheckRequest(item: $0, food: question.itemID) }
            }
            .buttonStyle(.inline)
            .accessibilityLabel("Another amount")
            .accessibilityIdentifier("mealReview.portionOther")
        }
    }

    @ViewBuilder private func card(_ item: MealInboxItem, questions: [PortionQuestion.Question]) -> some View {
        if let proposal = item.proposal {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                HStack(alignment: .top, spacing: DS.Space.m) {
                    if item.hasPhotos { MealPhotoStrip(ids: item.photos.map(\.id), size: 64, limit: 2) }
                    VStack(alignment: .leading, spacing: DS.Space.hair) {
                        Text(proposal.name).font(.headline)
                        Text("\(NutritionText.kcal(proposal.totals)) \u{00B7} \(NutritionText.macroLine(proposal.totals))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        if let measured = MealPhotoDepth.caption(item.photos.compactMap(\.depth)) {
                            Text(measured).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                .accessibilityIdentifier("mealReview.measured")
                        }
                        if !item.trimmedNote.isEmpty || item.hasPhotos { MealWordsButton(item: item) }
                    }
                }
                ForEach(proposal.items) { food in
                    foodActions(food, in: item)
                    if let question = questions.first(where: { $0.itemID == food.id }) {
                        portionQuestion(question)
                    }
                }
                ForEach(proposal.warnings, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(DS.Palette.warning)
                }
                if proposal.repeatOf != nil {
                    Button("Not the same") { inbox.notTheSame(item.id) }
                        .buttonStyle(.inline)
                        .accessibilityIdentifier("mealReview.notSame")
                }
                HStack {
                    TimeField("Time", selection: Binding(get: { item.eatenAt }, set: { inbox.setEatenAt(item.id, $0) }))
                        .labelsHidden()
                    Spacer()
                    Menu {
                        Button("Edit", systemImage: "pencil") { checking = CheckRequest(item: item) }
                            .accessibilityIdentifier("mealReview.edit")
                        Button("Scan package", systemImage: "barcode.viewfinder") { scanRequest = ScanRequest(item: item) }
                            .accessibilityIdentifier("mealReview.scan")
                        Button("Estimate again") { inbox.retry(item.id) }
                        Button("Not a meal", role: .destructive) { DeleteUndo.notAMeal(item.id, in: inbox) }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .buttonStyle(.borderless)
                    .fixedSize()
                    .accessibilityLabel("Meal actions")
                    .accessibilityIdentifier("mealReview.more")
                }
            }
            .padding(.vertical, DS.Space.xs)
        }
    }
}

struct MealDumpView: View {
    let day: Date
    var initialImages: [Data] = []

    @Environment(\.dismiss) private var dismiss
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var picked: [PhotosPickerItem: UUID] = [:]
    @State private var photos: [Picked] = []
    @State private var notes: [UUID: String] = [:]
    @State private var words = ""
    @State private var lookedUp: Set<UUID> = []
    @State private var reading = 0
    @State private var confirmingDiscard = false
    #if os(iOS)
    @State private var showCamera = false
    @State private var cameraImage: UIImage?
    #endif

    struct Picked: Identifiable {
        let id: UUID
        let jpeg: Data
        let takenAt: Date?
        let thumbnail: CGImage?
        var depth: PhotoDepth?
        var carriesDepth = false
    }

    private var groups: [[Picked]] { MealPhotoGrouping.group(photos, takenAt: \.takenAt) }
    private var pieces: [MealTextSplitter.Piece] { MealTextSplitter.split(words) }
    private var dayWords: String {
        Calendar.current.isDateInToday(day) ? "today" : "on \(NutritionDays.title(for: day))"
    }
    private var hasUnsavedChanges: Bool {
        SheetDraftDirtyState.mealDumpHasUnsavedChanges(
            photoCount: photos.count,
            notes: Array(notes.values),
            words: words,
            readingCount: reading
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    PhotosPicker(selection: $pickerItems, matching: .images, preferredItemEncoding: .current,
                                 photoLibrary: .shared()) {
                        WellnessTileLabel("Choose photos", systemImage: "photo.on.rectangle.angled")
                    }
                    .accessibilityIdentifier("mealDump.pick")
                    #if os(iOS)
                    Button { showCamera = true } label: { WellnessTileLabel("Take photo", systemImage: "camera.fill") }
                        .disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))
                    #endif
                    if reading > 0 {
                        HStack(spacing: DS.Space.s) { ProgressView(); Text("Reading \(reading) photo\(reading == 1 ? "" : "s")\u{2026}") }
                    }
                }

                ForEach(groups, id: \.first?.id) { group in
                    if let key = group.first?.id { groupSection(group, key: key) }
                }

                Section {
                    TextField("Additional food", text: $words, prompt: Text("Anything else you ate?"), axis: .vertical)
                        .labelsHidden()
                        .lineLimit(2...8)
                        .accessibilityIdentifier("mealDump.words")
                } footer: {
                    if !pieces.isEmpty {
                        Text(pieces.map { "\($0.part?.title ?? "Meal"): \($0.text)" }.joined(separator: "\n"))
                    }
                }
            }
            .editingFormStyle()
            .navigationTitle("Add photos & notes")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #else
            .frame(minWidth: 480, idealWidth: 540, minHeight: 520, idealHeight: 640)
            #endif
            .toolbar {
                SheetCancel {
                    if hasUnsavedChanges { confirmingDiscard = true } else { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add", action: add)
                        .sheetConfirm()
                        .disabled((photos.isEmpty && pieces.isEmpty) || reading > 0)
                        .accessibilityIdentifier("mealDump.add")
                }
            }
            .onChange(of: pickerItems) { _, items in Task { await load(items) } }
            .task(id: groups.map { $0.map(\.id) }) { await suggest() }
            .task { await loadDropped() }
            #if os(iOS)
            .sheet(isPresented: $showCamera) {
                if MealDepthCamera.isAvailable {
                    MealDepthCameraView { data, source in addCameraPhoto(data, depthSource: source) }
                } else {
                    CameraPicker(image: $cameraImage).ignoresSafeArea()
                }
            }
            .onChange(of: cameraImage) { _, image in
                guard let image, let data = image.jpegData(compressionQuality: 0.9) else { return }
                cameraImage = nil
                addCameraPhoto(data)
            }
            #endif
        }
        .unsavedDraftGuard(hasUnsavedChanges: hasUnsavedChanges, isConfirmingDiscard: $confirmingDiscard) {
            dismiss()
        }
    }

    private func groupSection(_ group: [Picked], key: UUID) -> some View {
        let note = Binding(get: { notes[key] ?? "" }, set: { notes[key] = $0 })
        return Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: DS.Space.xs) {
                    ForEach(group) { photo in
                        if let thumbnail = photo.thumbnail {
                            Image(decorative: thumbnail, scale: 1).resizable().scaledToFill()
                                .frame(width: 72, height: 72)
                                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
                        }
                    }
                }
            }
            TextField("Meal description", text: note, prompt: Text("What was this?"), axis: .vertical)
                .labelsHidden()
                .lineLimit(1...3)
        } header: {
            Text(group.first?.takenAt.map { MealInboxText.when($0) } ?? "No time on the photo \u{2014} goes \(dayWords)")
        }
    }

    private func suggest() async {
        for group in groups {
            guard let key = group.first?.id, lookedUp.insert(key).inserted else { continue }
            if let words = await MealBacklogProcessor.shared.suggestedWords(forPhotos: group.map(\.jpeg)),
               (notes[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                notes[key] = words
            }
        }
    }

    private func load(_ items: [PhotosPickerItem]) async {
        let kept = Set(items)
        for (item, id) in picked where !kept.contains(item) {
            photos.removeAll { $0.id == id }
            picked[item] = nil
        }
        let fresh = items.filter { picked[$0] == nil }
        reading += fresh.count
        for item in fresh {
            defer { reading -= 1 }
            guard let data = try? await item.loadTransferable(type: Data.self),
                  var photo = await Self.prepare(data) else { continue }
            if !photo.carriesDepth, let id = item.itemIdentifier {
                photo.depth = await MealPhotoLibraryReader.originalDepth(localIdentifier: id)
            }
            picked[item] = photo.id
            photos.append(photo)
        }
    }

    #if os(iOS)
    private func addCameraPhoto(_ data: Data, depthSource: PhotoDepth.Source = .portrait) {
        Task {
            reading += 1
            defer { reading -= 1 }
            if let photo = await Self.prepare(data, takenAt: Date(), depthSource: depthSource) { photos.append(photo) }
        }
    }
    #endif

    private func loadDropped() async {
        var images = initialImages
        #if DEBUG
        if images.isEmpty, ProcessInfo.processInfo.arguments.contains("--meal-dump") { images = Self.previewImages() }
        #endif
        guard photos.isEmpty, !images.isEmpty else { return }
        reading = images.count
        for data in images {
            defer { reading -= 1 }
            if let photo = await Self.prepare(data) { photos.append(photo) }
        }
    }

    private static func prepare(_ data: Data, takenAt fallback: Date? = nil,
                                depthSource: PhotoDepth.Source = .portrait) async -> Picked? {
        await Task.detached(priority: .userInitiated) {
            guard let prepared = MealPhotoImage.prepare(data, depthSource: depthSource) else { return nil }
            return Picked(id: UUID(), jpeg: prepared.jpeg, takenAt: prepared.takenAt ?? fallback,
                          thumbnail: MealPhotoImage.downscaled(prepared.jpeg, maxPixels: 240),
                          depth: prepared.depth, carriesDepth: prepared.carriesDepth)
        }.value
    }

    private func add() {
        var new: [MealInboxItem] = []
        for group in groups {
            guard let key = group.first?.id else { continue }
            for photo in group { MealPhotoStore.shared.save(photo.jpeg, id: photo.id) }
            let note = (notes[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let eatenAt = group.compactMap(\.takenAt).min() ?? MealLogTime.date(on: day, part: nil)
            new.append(MealInboxItem(eatenAt: eatenAt,
                                     photos: group.map { MealPhotoRef(id: $0.id, takenAt: $0.takenAt, depth: $0.depth) },
                                     note: note,
                                     state: .ready,
                                     origin: .picked))
        }
        for piece in pieces {
            new.append(MealInboxItem(eatenAt: MealLogTime.date(on: day, part: piece.part), note: piece.text,
                                     state: .ready, origin: .typed))
        }
        MealInboxStore.shared.add(new)
        dismiss()
    }
}

#if DEBUG
extension MealDumpView {
    static func previewImages(now: Date = Date()) -> [Data] {
        let calendar = Calendar.current
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now) ?? now
        let times = [(12, 31), (12, 44), (19, 5)].compactMap {
            calendar.date(bySettingHour: $0.0, minute: $0.1, second: 0, of: yesterday)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        let colors: [(CGFloat, CGFloat, CGFloat)] = [(0.85, 0.55, 0.2), (0.9, 0.8, 0.5), (0.35, 0.2, 0.15)]
        return zip(times, colors).compactMap { time, color in
            let context = CGContext(data: nil, width: 600, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.setFillColor(CGColor(red: 0.5, green: 0.38, blue: 0.3, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 600, height: 600))
            context.setFillColor(CGColor(red: 0.97, green: 0.97, blue: 0.95, alpha: 1))
            context.fillEllipse(in: CGRect(x: 60, y: 60, width: 480, height: 480))
            context.setFillColor(CGColor(red: color.0, green: color.1, blue: color.2, alpha: 1))
            context.fillEllipse(in: CGRect(x: 160, y: 190, width: 280, height: 200))
            guard let image = context.makeImage() else { return nil }
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
            let exif: [CFString: Any] = [kCGImagePropertyExifDateTimeOriginal: formatter.string(from: time)]
            CGImageDestinationAddImage(destination, image, [kCGImagePropertyExifDictionary: exif] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { return nil }
            return data as Data
        }
    }
}
#endif

struct DroppedMealImage: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(importedContentType: .image) { DroppedMealImage(data: $0) }
        FileRepresentation(importedContentType: .image) { file in
            DroppedMealImage(data: try Data(contentsOf: file.file))
        }
    }
}
#endif
#endif
