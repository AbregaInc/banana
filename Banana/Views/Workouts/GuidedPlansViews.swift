#if BANANA_MODULE_WORKOUTS
import SwiftUI

struct WorkoutPlansView: View {
    @EnvironmentObject private var wellness: WellnessStore
    @State private var showBuilder = false

    private static let builderNote = "Plans are built on this device, using Apple Intelligence when available. No workout details go to an external AI provider."

    var body: some View {
        List {
            Section {
                Button { showBuilder = true } label: {
                    Label {
                        Text("Build a workout").foregroundStyle(Color.primary)
                    } icon: {
                        BananaAIIcon(placement: .leading)
                    }
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                }
                .accessibilityIdentifier("wellness.buildWorkout")
                #if os(macOS)
                Text(Self.builderNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                #endif
            } footer: {
                #if os(iOS)
                Text(Self.builderNote)
                #endif
            }

            Section("Saved plans") {
                if wellness.workoutPlans.isEmpty {
                    ContentUnavailableView("No workout plans", systemImage: "figure.strengthtraining.traditional", description: Text("Build a strength, stretch, or mixed session."))
                } else {
                    ForEach(wellness.workoutPlans) { plan in
                        NavigationLink(value: ShellState.WorkoutsRoute.plan(plan.id)) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(plan.title).font(.headline)
                                Text("\(plan.targetMinutes) min · \(plan.exercises.count) exercises · \(plan.focus.title)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .swipeActions { Button("Delete", role: .destructive) { DeleteUndo.workoutPlan(plan.id, in: wellness) } }
                        .contextMenu {
                            Button(role: .destructive) { DeleteUndo.workoutPlan(plan.id, in: wellness) } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Guided plans")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showBuilder) { WorkoutBuilderView() }
    }
}

struct WorkoutBuilderView: View {
    @EnvironmentObject private var wellness: WellnessStore
    @Environment(\.dismiss) private var dismiss
    @State private var preferences = WorkoutPreferences()
    @State private var building = false
    @State private var result: WorkoutBuildResult?
    @State private var builtFor: WorkoutPreferences?

    private var preview: WorkoutBuildResult? { builtFor == preferences ? result : nil }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                editor
                    .onChange(of: building) { _, busy in
                        if !busy, let preview { proxy.scrollTo(preview.plan.id, anchor: .top) }
                    }
            }
            .navigationTitle("Workout builder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                SheetCancel { dismiss() }
                ToolbarItem(placement: .confirmationAction) {
                    if let preview, !preview.plan.exercises.isEmpty {
                        Button("Rebuild") { Task { await build() } }
                    } else {
                        Button(building ? "Building…" : "Build") { Task { await build() } }.sheetConfirm().disabled(building)
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 560)
        #endif
    }

    private var editor: some View {
        Form {
            Section("Workout") {
                Picker("Focus", selection: $preferences.focus) { ForEach(WorkoutFocus.allCases, id: \.self) { Text($0.title).tag($0) } }
                Picker("Experience", selection: $preferences.experience) { ForEach(WorkoutExperience.allCases, id: \.self) { Text($0.title).tag($0) } }
                Stepper("\(preferences.durationMinutes) minutes", value: $preferences.durationMinutes, in: 10...90, step: 5)
            }
            Section("Equipment") {
                LabeledContent(WorkoutEquipment.bodyweight.title, value: "Included")
                ForEach(WorkoutEquipment.allCases.filter { $0 != .bodyweight }, id: \.self) { item in
                    Toggle(item.title, isOn: equipmentBinding(for: item))
                }
            }
            Section {
                NavigationLink {
                    ExerciseExclusionsView(selection: $preferences.avoidExerciseIDs)
                } label: {
                    LabeledContent("Avoid movements", value: preferences.avoidExerciseIDs.isEmpty ? "None" : "\(preferences.avoidExerciseIDs.count)")
                }
                TextField("Other preferences", text: $preferences.notes, axis: .vertical).lineLimit(3...6)
            } footer: { Text("This is not medical care or rehabilitation. Stop for sharp pain, dizziness, numbness, or symptoms that concern you.") }

            if let result = preview, result.plan.exercises.isEmpty {
                Section { Text(result.note).id(result.plan.id) }
            } else if let result = preview {
                Section {
                    Text(result.plan.title).font(.headline).id(result.plan.id)
                    ForEach(result.plan.exercises) { item in
                        if let exercise = ExerciseCatalog.exercise(item.exerciseID) {
                            LabeledContent(exercise.name, value: setDescription(item))
                        }
                    }
                    Button("Save plan") { wellness.saveWorkoutPlan(result.plan); dismiss() }
                        .buttonStyle(.primary)
                } header: {
                    Text("Preview")
                } footer: {
                    Text(result.note)
                }
            }
        }
        .editingFormStyle()
    }

    @MainActor private func build() async {
        guard !building else { return }
        let request = preferences
        building = true
        result = nil
        result = await WorkoutPlanBuilder.build(preferences: request)
        builtFor = request
        building = false
    }

    private func equipmentBinding(for item: WorkoutEquipment) -> Binding<Bool> {
        Binding(
            get: { preferences.equipment.contains(item) },
            set: { enabled in
                if enabled {
                    preferences.equipment.insert(item)
                } else {
                    preferences.equipment.remove(item)
                }
            })
    }
}

private struct ExerciseExclusionsView: View {
    @Binding var selection: Set<String>

    var body: some View {
        List {
            ForEach([ExerciseCategory.strength, .mobility], id: \.self) { category in
                Section(category == .strength ? "Strength" : "Stretch") {
                    ForEach(ExerciseCatalog.all.filter { $0.category == category }) { exercise in
                        Button {
                            if selection.contains(exercise.id) {
                                selection.remove(exercise.id)
                            } else {
                                selection.insert(exercise.id)
                            }
                        } label: {
                            HStack {
                                Text(exercise.name).foregroundStyle(.primary)
                                Spacer()
                                if selection.contains(exercise.id) {
                                    Image(systemName: "checkmark").foregroundStyle(DS.Palette.accent)
                                        .accessibilityHidden(true)
                                }
                            }
                        }
                        .accessibilityAddTraits(selection.contains(exercise.id) ? .isSelected : [])
                    }
                }
            }
        }
        .navigationTitle("Avoid movements")
    }
}

struct WorkoutPlanDetailView: View {
    let plan: WorkoutPlan
    @ObservedObject private var sessions = GuidedSessionStore.shared
    var body: some View {
        List {
            Section {
                Text(plan.rationale).foregroundStyle(.secondary)
                NavigationLink(value: ShellState.WorkoutsRoute.coach(plan.id)) {
                    Label {
                        Text(sessions.session(for: plan.id) == nil ? "Start guided workout" : "Resume guided workout")
                            .foregroundStyle(Color.primary)
                    } icon: {
                        Image(systemName: "play.circle.fill").foregroundStyle(DS.Palette.accent)
                    }
                    .font(.headline)
                }
                .accessibilityIdentifier("wellness.startCoach")
            }
            ForEach(Array(plan.exercises.enumerated()), id: \.element.id) { index, item in
                if let exercise = ExerciseCatalog.exercise(item.exerciseID) {
                    Section("\(index + 1) · \(exercise.name)") {
                        ExerciseFormDiagram(exercise: exercise)
                        Text(setDescription(item)).font(.headline)
                        ForEach(exercise.instructions, id: \.self) { Text($0) }
                        ForEach(exercise.formCues, id: \.self) { Label($0, systemImage: "checkmark.circle").font(.subheadline).foregroundStyle(.secondary) }
                    }
                }
            }
        }
        .navigationTitle(plan.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct WorkoutCoachView: View {
    @EnvironmentObject private var wellness: WellnessStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var sessions = GuidedSessionStore.shared
    let plan: WorkoutPlan
    @State private var showEnd = false

    private var session: GuidedSession { sessions.session(for: plan.id) ?? GuidedSession(plan: plan, now: Date()) }
    private var item: ExercisePrescription { session.item(in: plan) }
    private var exercise: ExerciseDefinition { ExerciseCatalog.exercise(item.exerciseID)! }
    private var phaseKey: String {
        "\(session.index)-\(session.setNumber)-\(session.resting)-\(session.paused)-\(session.phaseEndsAt?.timeIntervalSince1970 ?? 0)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                LabeledContent {
                    Text("Set \(session.setNumber) of \(item.sets)")
                } label: {
                    Text(session.resting ? "Rest" : "Exercise \(session.index + 1) of \(plan.exercises.count)")
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                if session.resting {
                    VStack(spacing: 16) {
                        countdown { Text("\($0) sec").font(.largeTitle.bold()).monospacedDigit() }
                        Text("Up next: \(ExerciseCatalog.exercise(plan.exercises[session.pendingIndex].exerciseID)?.name ?? "Exercise")").foregroundStyle(.secondary)
                        Button("Skip rest") { sessions.update { $0.endRest(in: plan, at: Date()) } }.buttonStyle(.secondary)
                    }.frame(maxWidth: .infinity).padding(.vertical, 30)
                } else {
                    Text(exercise.name).font(.largeTitle.bold())
                    ExerciseFormDiagram(exercise: exercise)
                    Group {
                        if let reps = item.reps {
                            Text("\(reps) reps")
                        } else {
                            countdown { Text("\($0) seconds") }
                        }
                    }
                    .font(.title2.bold()).monospacedDigit().frame(maxWidth: .infinity, alignment: .center)
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(exercise.instructions, id: \.self) { Label($0, systemImage: "circle.fill").font(.subheadline).symbolRenderingMode(.hierarchical) }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Form cues").font(.headline).accessibilityAddTraits(.isHeader)
                        ForEach(exercise.formCues, id: \.self) { Label($0, systemImage: "checkmark.circle.fill").foregroundStyle(.secondary) }
                    }
                    if item.reps != nil {
                        Button("Complete set") { completeSet() }.buttonStyle(.primaryPage)
                    }
                }
                Text("Visual guide only. Use a comfortable range and stop for sharp pain, dizziness, or numbness.").font(.caption).foregroundStyle(.secondary)
            }.padding(20)
        }
        .navigationTitle(plan.title).navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: Self.pausePlacement) {
                Button { sessions.update { $0.togglePause(at: Date()) } } label: {
                    Image(systemName: session.paused ? "play.fill" : "pause.fill")
                }
                .accessibilityLabel(session.paused ? "Resume" : "Pause")
            }
            ToolbarItem(placement: Self.endPlacement) { Button("End") { showEnd = true } }
        }
        .interactiveDismissDisabled()
        .onAppear {
            sessions.begin(plan)
            advance()
        }
        .task(id: phaseKey) {
            guard !session.paused, let end = session.phaseEndsAt else { return }
            while !Task.isCancelled, end.timeIntervalSinceNow > 0 {
                try? await Task.sleep(for: .seconds(end.timeIntervalSinceNow))
            }
            guard !Task.isCancelled else { return }
            advance()
        }
        .confirmationDialog("End this workout?", isPresented: $showEnd) {
            Button("Save partial workout") { finishAndDismiss() }
            Button("Discard", role: .destructive) { sessions.end(); dismiss() }
            Button("Keep going", role: .cancel) {}
        }
    }

    #if os(iOS)
    private static let pausePlacement = ToolbarItemPlacement.topBarTrailing
    private static let endPlacement = ToolbarItemPlacement.topBarLeading
    #else
    private static let pausePlacement = ToolbarItemPlacement.primaryAction
    private static let endPlacement = ToolbarItemPlacement.cancellationAction
    #endif

    private func countdown<V: View>(@ViewBuilder _ content: @escaping (Int) -> V) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            content(session.remaining(at: context.date))
        }
    }

    private func completeSet() {
        var outcome = GuidedSession.Outcome.running
        sessions.update { outcome = $0.completeSet(in: plan, at: Date()) }
        if outcome == .finished { finishAndDismiss() }
    }

    private func advance() {
        var outcome = GuidedSession.Outcome.running
        sessions.update { outcome = $0.tick(in: plan, now: Date()) }
        if outcome == .finished { finishAndDismiss() }
    }

    private func finishAndDismiss() {
        let finished = session
        wellness.recordWorkoutCompletion(.init(planID: plan.id, startedAt: finished.startedAt,
                                               endedAt: finished.finishedAt ?? Date(),
                                               completedExerciseIDs: finished.completed))
        sessions.end()
        dismiss()
    }
}

private func setDescription(_ item: ExercisePrescription) -> String {
    if let reps = item.reps { return "\(item.sets) × \(reps) reps · \(item.restSeconds)s rest" }
    return "\(item.sets) × \(item.durationSeconds ?? 0)s · \(item.restSeconds)s rest"
}
#endif
