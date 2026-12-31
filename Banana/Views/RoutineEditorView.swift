import SwiftUI

struct RoutineEditorView: View {
    @EnvironmentObject var routines: RoutineStore
    #if BANANA_MODULE_PODCASTS
    @EnvironmentObject var library: PodcastLibrary
    #endif
    @EnvironmentObject var smart: SmartScheduleStore
    @Environment(\.dismiss) private var dismiss

    @State var draft: Routine
    private let initialDraft: Routine
    let isNew: Bool
    var showsScheduleLink = true
    var embedded = false
    @State private var confirmingDiscard = false
    @State private var showingSources = false
    @FocusState private var nameFocused: Bool

    private var canSave: Bool {
        !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    init(draft: Routine, isNew: Bool, showsScheduleLink: Bool = true, embedded: Bool = false) {
        _draft = State(initialValue: draft)
        initialDraft = draft
        self.isNew = isNew
        self.showsScheduleLink = showsScheduleLink
        self.embedded = embedded
    }

    private var hasUnsavedChanges: Bool {
        SheetDraftDirtyState.hasUnsavedChanges(current: draft, initial: initialDraft)
    }

    private let icons = ["sunrise.fill", "figure.run", "car.fill", "scope", "figure.walk",
                         "moon.fill", "moon.zzz.fill", "cup.and.saucer.fill", "book.fill", "circle.fill"]

    private var autonomy: Autonomy { Autonomy.default(for: draft.triggerKind) }

    var body: some View {
        #if os(macOS)
        if embedded {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    IconTile(systemImage: draft.icon, tint: draft.color.color, size: 28)
                    Text(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Routine" : draft.name)
                        .font(.system(size: 16, weight: .semibold))
                        .lineLimit(1)
                    Spacer()
                    if !isNew {
                        Button(role: .destructive) {
                            DeleteUndo.routine(draft.id, in: routines)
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
                NavigationStack {
                    routineForm
                        .toolbar(.hidden, for: .windowToolbar)
                }
            }
            .background(Color(nsColor: .textBackgroundColor))
            .onChange(of: draft) { _, _ in
                if canSave { save() }
            }
        } else {
            VStack(spacing: 0) {
                HStack {
                    Text(isNew ? "New Routine" : draft.name)
                        .font(.system(size: 15, weight: .semibold))
                    Spacer()
                }
                .padding(.horizontal, DS.Space.xl)
                .frame(height: 48)
                Divider()
                NavigationStack {
                    routineForm
                        .navigationTitle(isNew ? "New Routine" : draft.name)
                        .toolbar(.hidden, for: .windowToolbar)
                }
                MacSheetFooter {
                    if !isNew {
                        Button("Delete", role: .destructive) {
                            DeleteUndo.routine(draft.id, in: routines)
                            dismiss()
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
                        .disabled(!canSave)
                        .keyboardShortcut(.return, modifiers: .command)
                }
            }
            .background(Color(nsColor: .windowBackgroundColor))
            .frame(width: 500, height: 740)
            .onAppear { if isNew { nameFocused = true } }
            .unsavedDraftGuard(hasUnsavedChanges: hasUnsavedChanges, isConfirmingDiscard: $confirmingDiscard) {
                dismiss()
            }
        }
        #else
        NavigationStack {
            routineForm
                .navigationTitle(isNew ? "New routine" : draft.name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    SheetCancel {
                        if hasUnsavedChanges { confirmingDiscard = true } else { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { save() }
                            .sheetConfirm()
                            .disabled(!canSave)
                    }
                }
        }
        .onAppear { if isNew { nameFocused = true } }
        .unsavedDraftGuard(hasUnsavedChanges: hasUnsavedChanges, isConfirmingDiscard: $confirmingDiscard) {
            dismiss()
        }
        #endif
    }

    private var routineForm: some View {
        Form {
            Section("Routine") {
                #if os(macOS)
                LabeledContent("Name") {
                    ZStack(alignment: .leading) {
                        TextField("", text: $draft.name)
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.leading)
                            .focused($nameFocused)
                            .accessibilityLabel("Name")
                        if draft.name.isEmpty {
                            Text("Morning routine")
                                .foregroundStyle(Color.secondary.opacity(0.62))
                                .padding(.leading, 8)
                                .allowsHitTesting(false)
                        }
                    }
                    .frame(width: 240)
                }
                #else
                TextField("Name", text: $draft.name, prompt: Text("Morning routine"))
                    .focused($nameFocused)
                #endif
            }

            Section {
                Picker("Trigger", selection: $draft.triggerKind) {
                    Text("At a time").tag(RoutineTriggerKind.time)
                    Text("Before first meeting").tag(RoutineTriggerKind.earliestMeeting)
                    if draft.cueType != .wake {
                        Text("When you wake up").tag(RoutineTriggerKind.wakeUp)
                    }
                    Text("With calendar events").tag(RoutineTriggerKind.calendarMatch)
                    if RoutineTriggerKind.workoutStart.isOn(in: ModuleStore.shared.effectiveChoice)
                        || draft.triggerKind == .workoutStart {
                        Text("When a workout starts").tag(RoutineTriggerKind.workoutStart)
                    }
                    Text("Manual (a button)").tag(RoutineTriggerKind.manual)
                }
                .tint(.secondary)
                if draft.triggerKind == .time {
                    TimeField("Time", selection: timeBinding)
                    weekdayPicker
                    ForEach($draft.extraSlots) { $slot in
                        HStack {
                            TimeField("Also at", selection: slotTimeBinding($slot))
                            Button(role: .destructive) {
                                draft.extraSlots.removeAll { $0.id == slot.id }
                            } label: { Image(systemName: "minus.circle.fill") }
                            .iconButton()
                        }
                        weekdayRow($slot.weekdays, identifier: "routine.slot.\(slot.id)")
                    }
                    Button {
                        draft.extraSlots.append(CueSlot(weekdays: [], hour: draft.hour, minute: draft.minute))
                    } label: {
                        Label { Text("Add another time").foregroundStyle(.primary) } icon: { Image(systemName: "plus.circle") }
                    }
                }
                if draft.triggerKind == .calendarMatch {
                    TextField("Title keywords (comma-separated)", text: keywordsBinding, prompt: Text("Title keywords"))
                        .autocorrectionDisabled()
                    Picker("Fire", selection: $draft.leadMinutes) {
                        Text("At event start").tag(0)
                        ForEach([5, 10, 15, 30], id: \.self) { Text("\($0) min before").tag($0) }
                    }
                    .tint(.secondary)
                }
                if draft.triggerKind == .wakeUp {
                    Picker("Starts", selection: $draft.leadMinutes) {
                        Text("When you wake up").tag(0)
                        ForEach(WakeFollowing.minuteChoices, id: \.self) { Text("\($0) min after").tag($0) }
                    }
                    .tint(.secondary)
                    weekdayPicker
                }
                if draft.cueType == .wake && !embedded {
                    Toggle("Play at wake", isOn: $draft.enabled)
                }
                if draft.triggerKind == .earliestMeeting && showsScheduleLink {
                    NavigationLink {
                        SmartScheduleView(fromRoutineEditor: true)
                    } label: {
                        LabeledContent("Wake & bedtime settings", value: smart.settings.enabled ? "On" : "Off")
                    }
                    .accessibilityIdentifier("routine.scheduleSettings")
                }
                if draft.triggerKind == .workoutStart {
                    Picker("Usually takes", selection: $draft.durationMinutes) {
                        ForEach([20, 30, 45, 60, 75, 90, 120], id: \.self) { m in
                            Text(m >= 60
                                 ? (m % 60 == 0 ? "\(m / 60) hr" : "\(m / 60) hr \(m % 60) min")
                                 : "\(m) min").tag(m)
                        }
                    }
                    .tint(.secondary)
                }
            } header: {
                Text("When")
            }

            Section("Playback") {
                #if BANANA_MODULE_PODCASTS
                #if os(macOS)
                LabeledContent("Sources") {
                    Button {
                        showingSources = true
                    } label: {
                        HStack(spacing: 4) {
                            Text(sourceSummary)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
                        }
                    }
                    .buttonStyle(.plain)
                }
                .sheet(isPresented: $showingSources) {
                    NavigationStack {
                        CueSourcesEditor(ids: $draft.podcastIDs, musicItem: $draft.musicItem)
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("Done") { showingSources = false }
                                }
                            }
                    }
                    .frame(width: 420, height: 480)
                }
                #else
                NavigationLink {
                    CueSourcesEditor(ids: $draft.podcastIDs, musicItem: $draft.musicItem)
                } label: {
                    HStack {
                        Text("Sources")
                        Spacer()
                        Text(sourceSummary)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                #endif
                #endif
                Toggle("Sleep timer", isOn: sleepTimerBinding)
                if draft.sleepTimerMinutes != nil {
                    Picker("Fade out after", selection: sleepMinutesBinding) {
                        ForEach(AppSettings.sleepDurationOptions, id: \.self) { Text("\($0) min").tag($0) }
                    }
                    .tint(.secondary)
                }
            }

            Section("Appearance") {
                Picker("Part of day", selection: $draft.group) {
                    ForEach(RoutineGroup.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .tint(.secondary)
                colorPicker
                iconPicker
            }

            #if !os(macOS)
            if !isNew {
                Section {
                    Button("Delete", role: .destructive) {
                        DeleteUndo.routine(draft.id, in: routines); dismiss()
                    }
                }
            }
            #endif
        }
        .editingFormStyle()
    }

    #if BANANA_MODULE_PODCASTS
    private var sourceSummary: String {
        if draft.podcastIDs.count == 1 { return library.podcast(draft.podcastIDs[0])?.title ?? "1 show" }
        if draft.podcastIDs.count > 1 { return "\(draft.podcastIDs.count) shows" }
        if let music = draft.musicItem { return music.title }
        return "None"
    }
    #endif

    private func save() {
        draft.autonomy = autonomy
        #if BANANA_MODULE_PODCASTS
        if draft.podcastIDs.count == 1 { draft.sourceLabel = library.podcast(draft.podcastIDs[0])?.title ?? draft.sourceLabel }
        else if draft.podcastIDs.count > 1 { draft.sourceLabel = "\(draft.podcastIDs.count) shows" }
        else if let music = draft.musicItem { draft.sourceLabel = music.title }
        else if draft.slot == nil { draft.sourceLabel = "Keep playing" }
        #endif
        routines.upsert(draft)
        if !embedded { dismiss() }
    }

    private var weekdayPicker: some View { weekdayRow($draft.weekdays, identifier: "routine") }

    private func weekdayRow(_ weekdays: Binding<[Int]>, identifier: String) -> some View {
        WeekdayToggleRow(
            selection: Binding(
                get: { RoutineEditorValues.days(weekdays.wrappedValue) },
                set: { weekdays.wrappedValue = RoutineEditorValues.weekdays($0) }),
            identifier: identifier,
            allowsEmpty: true)
    }

    private func slotTimeBinding(_ slot: Binding<CueSlot>) -> Binding<Date> {
        Binding(
            get: { RoutineEditorValues.date(hour: slot.wrappedValue.hour, minute: slot.wrappedValue.minute) },
            set: {
                let clock = RoutineEditorValues.clock(of: $0)
                slot.wrappedValue.hour = clock.hour
                slot.wrappedValue.minute = clock.minute
            }
        )
    }

    private var colorPicker: some View {
        #if os(macOS)
        LabeledContent("Color") {
            HStack(spacing: 10) {
                ForEach(RoutineColor.allCases, id: \.self) { c in
                    Circle().fill(c.color).frame(width: 22, height: 22)
                        .overlay { Circle().stroke(Color.primary, lineWidth: draft.color == c ? 2 : 0).padding(-2.5) }
                        .padding(2.5)
                        .contentShape(Circle())
                        .onTapGesture { draft.color = c }
                }
            }
        }
        #else
        HStack(spacing: 0) {
            ForEach(RoutineColor.allCases, id: \.self) { c in
                Circle().fill(c.color).frame(width: 26, height: 26)
                    .overlay { Circle().stroke(Color.primary, lineWidth: draft.color == c ? 2.5 : 0).padding(-3) }
                    .padding(3)
                    .contentShape(Circle())
                    .onTapGesture { draft.color = c }
                if c != RoutineColor.allCases.last {
                    Spacer(minLength: 8)
                }
            }
        }
        .frame(maxWidth: .infinity)
        #endif
    }

    @ViewBuilder private var iconPicker: some View {
        #if os(macOS)
        LabeledContent("Icon") {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 6), count: 5), spacing: 6) {
                iconChoices
            }
            .fixedSize()
        }
        #else
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) { iconChoices }
        }
        #endif
    }

    private var iconChoices: some View {
        ForEach(icons, id: \.self) { name in
            Image(systemName: name)
                .font(.system(size: 16))
                #if os(macOS)
                .frame(width: 34, height: 32)
                #else
                .frame(width: 38, height: 38)
                #endif
                .background(draft.icon == name ? draft.color.color.opacity(DS.Tint.fill) : Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
                .foregroundStyle(draft.icon == name ? draft.color.color : .secondary)
                .contentShape(RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
                .onTapGesture { draft.icon = name }
        }
    }

    private var timeBinding: Binding<Date> {
        Binding(
            get: { RoutineEditorValues.date(hour: draft.hour, minute: draft.minute) },
            set: {
                let clock = RoutineEditorValues.clock(of: $0)
                draft.hour = clock.hour
                draft.minute = clock.minute
            }
        )
    }
    private var keywordsBinding: Binding<String> {
        Binding(
            get: { draft.matchKeywords.joined(separator: ", ") },
            set: {
                draft.matchKeywords = $0.split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
            }
        )
    }
    private var sleepTimerBinding: Binding<Bool> {
        Binding(get: { draft.sleepTimerMinutes != nil },
                set: { draft.sleepTimerMinutes = $0 ? (draft.sleepTimerMinutes ?? 45) : nil })
    }
    private var sleepMinutesBinding: Binding<Int> {
        Binding(get: { draft.sleepTimerMinutes ?? 45 }, set: { draft.sleepTimerMinutes = $0 })
    }

    private static let wakeFollowingNote = "Follows your Wake routine: its time each day, which moves with your first meeting, plus the minutes you choose. With no Wake routine it keeps its own time."

}

#if BANANA_MODULE_PODCASTS
private struct CueSourcesEditor: View {
    @EnvironmentObject var library: PodcastLibrary
    @EnvironmentObject var music: MusicController
    @Binding var ids: [UUID]
    @Binding var musicItem: MusicWakeItem?

    @State private var showingMusicPicker = false

    private var available: [Podcast] { library.podcasts.filter { !ids.contains($0.id) } }

    var body: some View {
        List {
            if !ids.isEmpty {
                Section {
                    ForEach(ids, id: \.self) { id in
                        let rank = (ids.firstIndex(of: id) ?? 0) + 1
                        HStack(spacing: 10) {
                            Text("\(rank)").font(.footnote.weight(.bold)).monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 16, alignment: .trailing)
                                .fixedSize()
                            Text(library.podcast(id)?.title ?? "Unknown show")
                        }
                    }
                    .onMove { ids.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { ids.remove(atOffsets: $0) }
                } header: {
                    Text("Podcasts · priority order")
                }
            }

            if let item = musicItem {
                Section("Apple Music") {
                    Label(item.title, systemImage: "music.note")
                }
            }

            if ids.isEmpty && musicItem == nil {
                Section {
                    Text("No sources yet. Add a show or Apple Music from ✚ above — the routine plays podcasts if any are set, otherwise Apple Music.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        #if os(iOS)
        .environment(\.editMode, .constant(.active))
        #endif
        .navigationTitle("Sources")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .automatic) { addMenu }
        }
        .sheet(isPresented: $showingMusicPicker) {
            NavigationStack { CueMusicPicker(selection: $musicItem) }
        }
    }

    @ViewBuilder private var addMenu: some View {
        Menu {
            if !available.isEmpty {
                Menu {
                    ForEach(available) { podcast in Button(podcast.title) { ids.append(podcast.id) } }
                } label: { Label("Add a show", systemImage: "waveform") }
            } else if library.podcasts.isEmpty {
                Label("Add shows in Library first", systemImage: "info.circle")
            }

            if music.isAuthorized {
                Button { showingMusicPicker = true } label: {
                    Label(musicItem == nil ? "Add Apple Music" : "Change Apple Music", systemImage: "music.note")
                }
                if musicItem != nil {
                    Button(role: .destructive) { musicItem = nil } label: { Label("Remove Apple Music", systemImage: "minus.circle") }
                }
            } else {
                Button { Task { await music.requestAuthorization() } } label: { Label("Connect Apple Music", systemImage: "music.note") }
            }
        } label: {
            Image(systemName: "plus")
        }
    }
}
#endif

#if BANANA_MODULE_PODCASTS
private struct CueMusicPicker: View {
    @EnvironmentObject var music: MusicController
    @Binding var selection: MusicWakeItem?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            section("Playlists", music.playlists)
            section("Albums", music.albums)
            section("Songs", music.songs)
        }
        .navigationTitle("Apple Music")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { SheetCancel { dismiss() } }
        .overlay {
            if music.playlists.isEmpty && music.albums.isEmpty && music.songs.isEmpty {
                if music.isLoading { ProgressView() }
                else { ContentUnavailableView("Nothing found", systemImage: "music.note",
                                               description: Text("No items in your Apple Music library.")) }
            }
        }
        .task { if music.playlists.isEmpty { await music.loadLibrary() } }
        .refreshable { await music.loadLibrary() }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 560)
        #endif
    }

    @ViewBuilder private func section(_ title: String, _ items: [MusicWakeItem]) -> some View {
        if !items.isEmpty {
            Section(title) {
                ForEach(items) { item in
                    Button {
                        selection = item
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: item.systemImage).foregroundStyle(.secondary).frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title).foregroundStyle(.primary).lineLimit(1)
                                if let subtitle = item.subtitle {
                                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            Spacer()
                            if selection == item { Image(systemName: "checkmark").foregroundStyle(DS.Palette.accent) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
#endif
