import SwiftUI

struct CueOccurrenceSheet: View {
    enum Action { case move, edit, addAnother }

    let occurrence: Occurrence
    let routine: Routine
    let plan: WakePlan?
    var onAction: (Action) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let schedule = routine.triggerKind == .time && occurrence.hasScheduledTime
            ? CueTimeText.schedule(at: occurrence.start, slotID: occurrence.slotID, slots: routine.effectiveSlots,
                                   weekdayLabel: Routine.weekdayLabel)
            : nil
        NavigationStack {
            List {
                Section {
                    HStack(spacing: DS.Space.m) {
                        IconTile(systemImage: routine.icon, tint: routine.color.color, size: DS.Row.glyphTile)
                        VStack(alignment: .leading, spacing: DS.Space.hair) {
                            if let heading = schedule?.heading {
                                Text(heading).font(.subheadline).foregroundStyle(.secondary)
                            }
                            Text(CueTimeText.occurrenceTime(occurrence.hasScheduledTime ? occurrence.start : nil))
                                .font(.title2.weight(.semibold).monospacedDigit())
                                .accessibilityIdentifier("cueSheet.time")
                            Text(CueTimeText.day(occurrence.start))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, DS.Space.xs)
                    if occurrence.completed {
                        Label("Completed", systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
                    }
                    if occurrence.skipped {
                        Label("Skipped", systemImage: "xmark.circle").foregroundStyle(.secondary)
                    }
                } footer: {
                    Text(schedule?.detail ?? CueTimeText.reason(triggerIsWakePlan: routine.triggerKind == .earliestMeeting,
                                            ruleDescription: routine.triggerDescription,
                                            date: occurrence.start, plan: plan))
                        .accessibilityIdentifier("cueSheet.reason")
                }
                #if BANANA_MODULE_PODCASTS
                Section {
                    RoutineStartButton(routine: routine) { dismiss() }
                }
                #endif
                if occurrence.occurrenceKey != nil {
                    Section {
                        if !occurrence.skipped {
                            Button(occurrence.completed ? "Mark not completed" : "Mark completed", systemImage: occurrence.completed ? "circle" : "checkmark.circle") {
                                CueCompletion.toggle(occurrence)
                                dismiss()
                            }
                            .accessibilityIdentifier("cue.complete")
                        }
                        if occurrence.skipped {
                            Button("Restore", systemImage: "arrow.uturn.backward") {
                                CueSkip.restore(occurrence)
                                dismiss()
                            }
                        } else if !occurrence.completed {
                            Button("Skip this one", systemImage: "xmark.circle") {
                                CueSkip.skip(occurrence)
                                dismiss()
                            }
                            Button("Move…", systemImage: "clock.arrow.circlepath") { finish(.move) }
                        }
                    }
                    .labelStyle(CueActionLabelStyle())
                }
                Section {
                    Button("Edit \(routine.name)…", systemImage: "pencil") { finish(.edit) }
                    Button("Add another…", systemImage: "plus.circle") { finish(.addAnother) }
                } footer: {
                    Text(RoutineWording.sheetFooter(sourceLabel: routine.sourceLabel))
                }
                .labelStyle(CueActionLabelStyle())
            }
            .navigationTitle(routine.name)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                SheetClose { dismiss() }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func finish(_ action: Action) {
        onAction(action)
        dismiss()
    }
}

private struct CueActionLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        Label {
            configuration.title.foregroundStyle(.primary)
        } icon: {
            configuration.icon.foregroundStyle(.tint)
        }
        .labelStyle(.titleAndIcon)
    }
}
