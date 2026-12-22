#if BANANA_MODULE_WORKOUTS
#if os(iOS)
import SwiftUI

struct WorkoutCleanupView: View {
    @EnvironmentObject private var health: HealthKitStore
    @EnvironmentObject private var fitness: FitnessStore

    @State private var excludedSwims: Set<UUID> = []
    @State private var confirmingDuplicates = false
    @State private var confirmingSwims = false
    @State private var working: String?
    @State private var result: WorkoutCleanupResult?

    private var ownBundleID: String { Bundle.main.bundleIdentifier ?? "com.boris.banana" }

    private var duplicateGroups: [OwnWorkoutDuplicates.Group] {
        OwnWorkoutDuplicates.groups(in: health.workouts, ownBundleID: ownBundleID)
    }

    private var extraCopies: Int { duplicateGroups.reduce(0) { $0 + $1.remove.count } }

    private var swimCandidates: [PoolLengthCorrection.Candidate] {
        PoolLengthCorrection.candidates(fitness.summaries)
    }

    private var selectedSwims: [PoolLengthCorrection.Candidate] {
        swimCandidates.filter { !excludedSwims.contains($0.id) }
    }

    private var typicalTwentyFiveYardLap: TimeInterval? {
        let laps = fitness.summaries
            .filter { abs(($0.poolLengthMeters ?? 0) - PoolLengthCorrection.twentyFiveYards) < 0.01 }
            .flatMap { $0.laps.map(\.duration) }
            .sorted()
        return laps.isEmpty ? nil : laps[laps.count / 2]
    }

    var body: some View {
        Form {
            if let working {
                Section { HStack { ProgressView(); Text(working) } }
            } else if let result {
                Section {
                    Label {
                        Text(result.message)
                    } icon: {
                        Image(systemName: result.complete ? "checkmark.circle.fill" : "exclamationmark.triangle")
                            .foregroundStyle(result.complete ? DS.Palette.success : Color.orange)
                    }
                    .accessibilityElement(children: .combine)
                }
            }

            Section {
                if extraCopies == 0 {
                    Label("No extra copies", systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(duplicateGroups.prefix(8), id: \.keep.id) { group in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(group.keep.activity)
                                Text(group.keep.start.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("\(group.remove.count + 1) copies")
                                .foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    if duplicateGroups.count > 8 {
                        Text("and \(duplicateGroups.count - 8) more").font(.caption).foregroundStyle(.secondary)
                    }
                    Button("Remove \(extraCopies) extra \(extraCopies == 1 ? "copy" : "copies")", role: .destructive) {
                        confirmingDuplicates = true
                    }
                    .disabled(working != nil)
                }
            } header: {
                Text("Duplicate workouts")
            } footer: {
                if extraCopies > 0 { Text("Banana keeps the most complete copy of each workout.") }
            }

            Section {
                if swimCandidates.isEmpty {
                    Label("No matching swims", systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(swimCandidates) { swim in
                        Toggle(isOn: Binding(
                            get: { !excludedSwims.contains(swim.id) },
                            set: { if $0 { excludedSwims.remove(swim.id) } else { excludedSwims.insert(swim.id) } }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(swim.start.formatted(date: .abbreviated, time: .shortened))
                                Text(detail(swim)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Button("Correct \(selectedSwims.count) \(selectedSwims.count == 1 ? "swim" : "swims") to 25 yd") {
                        confirmingSwims = true
                    }
                    .disabled(selectedSwims.isEmpty || working != nil)
                }
            } header: {
                Text("Check pool length")
            } footer: {
                if !swimCandidates.isEmpty { Text(swimFooter) }
            }

            let copies = otherAppCopies
            if !copies.isEmpty {
                Section {
                    ForEach(copies, id: \.name) { row in
                        LabeledContent(row.name, value: row.count.formatted())
                    }
                } header: {
                    Text("Copies from other apps")
                } footer: {
                    Text("Banana counts each workout once. Only the app that saved a copy can remove it from Apple Health.")
                }
            }
        }
        .formControls()
        .navigationTitle("Workout cleanup")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Remove \(extraCopies) extra \(extraCopies == 1 ? "copy" : "copies") from Apple Health?",
                            isPresented: $confirmingDuplicates, titleVisibility: .visible) {
            Button("Remove \(extraCopies)", role: .destructive) { Task { await removeDuplicates() } }
        } message: {
            Text("Only copies Banana saved are removed, and one copy of every workout stays.")
        }
        .confirmationDialog("Correct \(selectedSwims.count) \(selectedSwims.count == 1 ? "swim" : "swims") to a 25 yd pool?",
                            isPresented: $confirmingSwims, titleVisibility: .visible) {
            Button("Correct \(selectedSwims.count)") { Task { await correctSwims() } }
        } message: {
            if AppVariant.current.mayWriteHealth {
                Text("Banana backs up each original, recalculates distance and pace, and tries to update Apple Health. Laps and lap times stay as recorded.")
            } else {
                Text("Banana backs up each original and recalculates distance and pace. Laps, lap times and Apple Health stay unchanged.")
            }
        }
    }

    private func detail(_ swim: PoolLengthCorrection.Candidate) -> String {
        var parts = ["\(Int(swim.distance.rounded())) m → \(Int((swim.correctedDistance / 0.9144).rounded())) yd"]
        if swim.lapCount > 0 { parts.append("\(swim.lapCount) laps") }
        if let lap = swim.medianLap { parts.append("typical lap \(Int(lap.rounded()))s") }
        if swim.recordedLength == nil { parts.append("pool length not stored") }
        return parts.joined(separator: " · ")
    }

    private var swimFooter: String {
        var text = "These swims match a 50 m pool setting. Select only swims you did in a 25 yd pool."
        if let lap = typicalTwentyFiveYardLap {
            text += " Your typical 25 yd lap takes \(Int(lap.rounded())) seconds."
        }
        return text
    }

    private var otherAppCopies: [(name: String, count: Int)] {
        let rows = WorkoutEntry.merge(summaries: [], health: health.workouts, ownBundleID: ownBundleID)
        let kept = Set(rows.compactMap { $0.health?.id })
        let dropped = health.workouts.filter { !kept.contains($0.id) && $0.sourceBundleID != ownBundleID }
        return Dictionary(grouping: dropped, by: \.source)
            .map { (name: $0.key, count: $0.value.count) }
            .sorted { $0.count > $1.count }
    }

    private func removeDuplicates() async {
        let targets = duplicateGroups.flatMap(\.remove)
        working = "Removing \(targets.count) copies…"
        var outcomes: [HealthWorkoutRemoval] = []
        for workout in targets where health.canDeleteFromHealth(workout) {
            outcomes.append(await health.remove(workoutID: workout.id))
        }
        working = nil
        result = .duplicates(outcomes, requested: targets.count)
    }

    private func correctSwims() async {
        let targets = selectedSwims
        var corrected = 0
        var updatedInHealth = 0
        for (index, swim) in targets.enumerated() {
            working = "Correcting swim \(index + 1) of \(targets.count)…"
            guard let session = await fitness.session(for: swim.id), !session.samples.isEmpty else { continue }
            let fixed = PoolLengthCorrection.corrected(session, from: swim.recordedLength ?? 50)
            guard await fitness.replaceSession(fixed) else { continue }
            if await health.replaceOwnWorkout(with: fixed, originalStart: session.start,
                                              originalEnd: session.end ?? session.start) {
                updatedInHealth += 1
            }
            corrected += 1
        }
        working = nil
        result = .swims(requested: targets.count, corrected: corrected, updatedInHealth: updatedInHealth)
    }
}
#endif
#endif
