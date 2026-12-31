import SwiftUI

struct RoutinesView: View {
    @EnvironmentObject var routines: RoutineStore
    @ObservedObject private var modules = ModuleStore.shared
    @EnvironmentObject var smart: SmartScheduleStore
    @Environment(\.colorScheme) private var colorScheme
    @State private var editing: Routine?
    @State private var selectedItem: MacSelection?
    @State private var pickingTemplate = false
    @State private var pendingType: CueType?
    @State private var newDraft: Routine?
    var showsDoneButton = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.bottomBarShell) private var bottomBarShell

    private enum MacSelection: Hashable {
        case smartSchedule
        case routine(UUID)
    }

    var body: some View {

        let _ = RenderStats.note("RoutinesView")
        NavigationStack {
            Group {
                #if os(macOS)
                if showsDoneButton {
                    Form {
                        routineSections
                    }
                    .formStyle(.grouped)
                    .formControls()
                    .readableColumn()
                } else {
                    macSplitView
                }
                #else
                List {
                    routineSections
                }
                .shellBottomBarClearance()
                .readableColumn()
                #endif
            }
            .modifier(RoutinesAdd(inSheet: showsDoneButton) { pickingTemplate = true })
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
                    if bottomBarShell {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button { pickingTemplate = true } label: {
                                Image(systemName: "plus")
                                    .foregroundStyle(.primary)
                            }
                            .tint(.primary)
                            .accessibilityLabel("Add routine")
                            .accessibilityIdentifier("routines.add")
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) { MoreMenu() }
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

    #if os(macOS)
    private var macSplitView: some View {
        let grouped = routines.grouped(in: modules.effectiveChoice)
        let allRoutines = grouped.flatMap(\.items)
        let activeSelection: MacSelection? = {
            if let selectedItem {
                switch selectedItem {
                case .smartSchedule: return .smartSchedule
                case .routine(let id) where allRoutines.contains(where: { $0.id == id }): return .routine(id)
                default: break
                }
            }
            return allRoutines.first.map { .routine($0.id) } ?? .smartSchedule
        }()
        return WorkspaceColumns {
            VStack(spacing: 0) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        Button {
                            selectedItem = .smartSchedule
                        } label: {
                            HStack(spacing: 10) {
                                IconTile(systemImage: "calendar.badge.clock",
                                         tint: smart.settings.enabled ? DS.Palette.accent : Color.secondary,
                                         size: 26,
                                         glyph: smart.settings.enabled ? DS.Palette.onAccent : nil)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("Wake & bedtime")
                                        .font(.system(size: 13, weight: .medium))
                                    Text(smartScheduleSummary)
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(
                                activeSelection == .smartSchedule
                                    ? DS.Palette.accent.opacity(colorScheme == .dark ? 0.24 : 0.14)
                                    : Color.clear,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        ForEach(grouped, id: \.group) { section in
                            Text(section.group.label)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 10)
                                .padding(.top, 14)
                                .padding(.bottom, 4)

                            ForEach(section.items) { routine in
                                let isSelected = activeSelection == .routine(routine.id)
                                HStack(spacing: 10) {
                                    Button {
                                        selectedItem = .routine(routine.id)
                                    } label: {
                                        HStack(spacing: 10) {
                                            IconTile(systemImage: routine.icon, tint: routine.color.color, size: 26)
                                                .opacity(routine.enabled ? 1 : 0.4)
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(routine.name)
                                                    .font(.system(size: 13, weight: .medium))
                                                    .lineLimit(1)
                                                Text(routine.triggerDescription)
                                                    .font(.system(size: 11))
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                            .opacity(routine.enabled ? 1 : 0.55)
                                            Spacer(minLength: 4)
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    Toggle(routine.name, isOn: Binding(
                                        get: { routine.enabled },
                                        set: { routines.setEnabled(routine.id, $0) }
                                    ))
                                    .toggleStyle(.switch)
                                    .controlSize(.mini)
                                    .tint(DS.Palette.accent)
                                    .labelsHidden()
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(
                                    isSelected
                                        ? DS.Palette.accent.opacity(colorScheme == .dark ? 0.24 : 0.14)
                                        : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                )
                                .contextMenu {
                                    Button("Delete", systemImage: "trash", role: .destructive) {
                                        DeleteUndo.routine(routine.id, in: routines)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 10)
                }
                Divider()
                HStack {
                    Button {
                        pickingTemplate = true
                    } label: {
                        Label("New Routine", systemImage: "plus")
                            .font(.system(size: 12.5, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color(nsColor: .linkColor))
                    .accessibilityIdentifier("routines.add")
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .background(colorScheme == .dark ? Color.white.opacity(0.055) : Color.black.opacity(0.03))
        } detail: {
            Group {
                switch activeSelection {
                case .smartSchedule:
                    SmartScheduleView()
                case .routine(let id):
                    if let routine = allRoutines.first(where: { $0.id == id }) {
                        RoutineEditorView(draft: routine, isNew: false, showsScheduleLink: false, embedded: true)
                            .id(routine.id)
                    } else {
                        ContentUnavailableView("Select a routine", systemImage: "clock.badge.checkmark")
                    }
                case nil:
                    ContentUnavailableView("Select a routine", systemImage: "clock.badge.checkmark")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor))
        }
    }
    #endif

    @ViewBuilder private var routineSections: some View {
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

    private var smartScheduleRow: some View {
        NavigationLink { SmartScheduleView() } label: {
            HStack(spacing: 12) {
                IconTile(systemImage: "calendar.badge.clock",
                         tint: smart.settings.enabled ? DS.Palette.accent : DS.Palette.Feature.wake,
                         style: smart.settings.enabled ? .solid : .soft,
                         size: 34)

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
        HStack(spacing: DS.Space.s) {
            Button { editing = routine } label: {
                HStack(spacing: DS.Space.m) {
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
                    .layoutPriority(1)

                    Spacer(minLength: 0)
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
                    Section("Re-add a built-in routine") {
                        ForEach(missing, id: \.self) { row($0) }
                    }
                }
                Section("Start fresh") { row(.custom) }
            }
            .navigationTitle("New routine")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                SheetCancel { dismiss() }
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
