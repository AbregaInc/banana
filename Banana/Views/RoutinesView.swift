import SwiftUI

struct RoutinesView: View {
    @EnvironmentObject var routines: RoutineStore
    @ObservedObject private var modules = ModuleStore.shared
    @EnvironmentObject var smart: SmartScheduleStore
    @State private var editing: Routine?
    @State private var pickingTemplate = false
    @State private var pendingType: CueType?
    @State private var newDraft: Routine?
    var showsDoneButton = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.bottomBarShell) private var bottomBarShell

    var body: some View {

        let _ = RenderStats.note("RoutinesView")
        NavigationStack {
            List {
                Section {
                    smartScheduleRow
                }

                ForEach(routines.grouped(in: modules.effectiveChoice), id: \.group) { section in
                    Section(section.group.label) {
                        ForEach(section.items) { routine in
                            row(routine)
                                .swipeActions {
                                    Button("Delete", role: .destructive) { DeleteUndo.routine(routine.id, in: routines) }
                                }
                                .contextMenu {
                                    Button("Delete", systemImage: "trash", role: .destructive) { DeleteUndo.routine(routine.id, in: routines) }
                                }
                        }
                    }
                }
                if showsDoneButton {
                    Section {
                        Button { pickingTemplate = true } label: {
                            Label("Add routine", systemImage: "plus")
                        }
                        .accessibilityIdentifier("routines.add")
                    }
                }
            }
            .shellBottomBarClearance()
            .modifier(RoutinesAdd(inSheet: showsDoneButton) { pickingTemplate = true })
            .readableColumn()
            .pageNavigationTitle("Routines", presented: true)
            #if os(macOS)
            .macToolbarActions { if !showsDoneButton { MoreMenu() } }
            #endif
            .toolbar {
                if showsDoneButton {
                    SheetClose { dismiss() }
                }
                #if os(iOS)
                if !showsDoneButton {
                    ReviewToolbarItem(section: .routines)
                    ToolbarItem(placement: .automatic) { MoreMenu() }
                }
                #endif
            }
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .sheet(item: $editing) { RoutineEditorView(draft: $0, isNew: false) }
            .sheet(isPresented: $pickingTemplate, onDismiss: {
                if let t = pendingType { pendingType = nil; newDraft = t.makeRoutine() }
            }) {
                CueTemplatePicker(missing: routines.missingBuiltInTypes(in: modules.effectiveChoice)) { type in
                    pendingType = type
                    pickingTemplate = false
                }
            }
            .sheet(item: $newDraft) { RoutineEditorView(draft: $0, isNew: true) }
        }
        .environment(\.bottomBarShell, showsDoneButton ? false : bottomBarShell)
    }

    private var smartScheduleRow: some View {
        NavigationLink { SmartScheduleView() } label: {
            HStack(spacing: 12) {
                IconTile(systemImage: "calendar.badge.clock",
                         tint: smart.settings.enabled ? DS.Palette.accent : Color.secondary,
                         size: 34,
                         glyph: smart.settings.enabled ? DS.Palette.onAccent : nil)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Wake & bedtime").font(.body.weight(.medium))
                    Text(smartScheduleSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var smartScheduleSummary: String {
        guard smart.settings.enabled else { return "Off" }
        var parts: [String] = []
        if let wake = smart.plan?.days.first(where: { $0.wake != nil })?.wake {
            parts.append("Wake \(wake.formatted(.dateTime.hour().minute()))")
        }
        if smart.settings.accountForTravel { parts.append("travel") }
        if smart.settings.blockTravelTime { parts.append("blocks travel time") }
        if smart.settings.bedtimeRemindersEnabled { parts.append("bedtime") }
        return parts.isEmpty ? "On" : parts.joined(separator: " · ")
    }

    private func row(_ routine: Routine) -> some View {
        HStack(spacing: 12) {
            Button { editing = routine } label: {
                HStack(spacing: 12) {
                    IconTile(systemImage: routine.icon, tint: routine.color.color, size: 34)
                    .opacity(routine.enabled ? 1 : 0.4)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(routine.name).font(.body.weight(.medium))
                        detailLine(triggerIcon(routine.triggerKind), routine.triggerDescription)
                        if let source = sourceLine(routine) {
                            detailLine("waveform", source)
                        }
                    }
                    .opacity(routine.enabled ? 1 : 0.55)

                    Spacer(minLength: DS.Space.s)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Edit")

            #if BANANA_MODULE_PODCASTS
            RoutineStartButton(routine: routine, compact: true)
            #endif

            Toggle(routine.name, isOn: Binding(
                get: { routine.enabled },
                set: { routines.setEnabled(routine.id, $0) }
            ))
            .formControls()
            .labelsHidden()
        }
        .padding(.vertical, 3)
    }

    private func detailLine(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.caption2).frame(width: 14)
            Text(text).font(.footnote)
        }
        .foregroundStyle(.secondary).lineLimit(1)
    }

    private func triggerIcon(_ kind: RoutineTriggerKind) -> String {
        switch kind {
        case .time:            return "clock"
        case .earliestMeeting: return "calendar.badge.clock"
        case .calendarMatch:   return "calendar"
        case .workoutStart:    return "figure.run"
        case .wakeUp:          return "sunrise"
        case .manual:          return "hand.tap"
        }
    }

    private func sourceLine(_ routine: Routine) -> String? {
        guard !routine.sourceLabel.isEmpty, routine.sourceLabel != "Not set" else { return nil }
        var s = routine.sourceLabel
        if let minutes = routine.sleepTimerMinutes { s += " · fade \(minutes)m" }
        return s
    }
}

struct CueTemplatePicker: View {
    let missing: [CueType]
    let onPick: (CueType) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if !missing.isEmpty {
                    Section {
                        ForEach(missing, id: \.self) { row($0) }
                    } header: {
                        Text("Re-add a built-in routine")
                    } footer: {
                        Text("These are the special cues Banana hooks into. You can only have one of each.")
                    }
                }
                Section("Start fresh") { row(.custom) }
            }
            .navigationTitle("New routine")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }

    private func row(_ type: CueType) -> some View {
        Button { onPick(type) } label: {
            HStack(spacing: 12) {
                IconTile(systemImage: type.icon, tint: type.accent.color, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(type.title).font(.body.weight(.medium)).foregroundStyle(.primary)
                    Text(type.blurb).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 3)
        }
        .buttonStyle(.plain)
    }
}

private struct RoutinesAdd: ViewModifier {
    let inSheet: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        if inSheet {
            content
        } else {
            content.addButton(identifier: "routines.add", action: action)
        }
    }
}
