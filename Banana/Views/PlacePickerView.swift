import CoreLocation
import SwiftUI

struct PlacePickerView: View {
    let locationText: String
    var context: String? = nil
    var eventTitle: String? = nil
    var isEditingSavedPlace = false

    @ObservedObject private var smart = SmartScheduleStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var query = ""
    @State private var results: [PlaceCandidate] = []
    @State private var searching = false
    @State private var searched = false
    @State private var mode: TransitMode?
    @State private var searchTask: Task<Void, Never>?
    @State private var settingLocation: LocationKind?

    private var current: SavedPlace? { smart.settings.savedPlaces.place(for: locationText) }

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: DS.Space.m) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(isEditingSavedPlace ? locationText : "Which \u{201C}\(locationText)\u{201D}?")
                        .font(.system(size: 15, weight: .semibold))
                    if let context {
                        Text(context)
                            .font(.system(size: 12.5))
                            .foregroundStyle(DS.Palette.quietText)
                    }
                }
                HStack(spacing: DS.Space.s) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13))
                        .foregroundStyle(DS.Palette.quietText)
                    ZStack(alignment: .leading) {
                        if query.isEmpty {
                            Text("Business name or address")
                                .font(.system(size: 13))
                                .foregroundStyle(DS.Palette.quietText)
                                .allowsHitTesting(false)
                        }
                        TextField("", text: $query)
                            .labelsHidden()
                            .textFieldStyle(.plain)
                            .font(.system(size: 13))
                            .onSubmit { startSearch() }
                            .accessibilityLabel("Search places")
                    }
                    if !query.isEmpty {
                        Button {
                            query = ""
                            results = []
                            searched = false
                        } label: {
                            PaletteDismissIcon(size: 12.5)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(
                    Color(nsColor: .controlBackgroundColor),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
                }
            }
            .padding(.horizontal, DS.Space.xl)
            .padding(.vertical, DS.Space.l)

            Divider()

            Form {
                Section {
                    if searching && results.isEmpty {
                        HStack(spacing: DS.Space.s) {
                            ProgressView().controlSize(.small)
                            Text("Searching\u{2026}").foregroundStyle(.secondary)
                        }
                    } else if results.isEmpty && searched && searchCenter != nil {
                        Text("No places found").foregroundStyle(.secondary)
                    } else if results.isEmpty && searchCenter == nil {
                        Text("Add Home or Work to search nearby.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(DS.Palette.quietText)
                    }
                    ForEach(results) { candidate in
                        Button { choose(candidate) } label: { row(candidate) }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("placePicker.result")
                            .accessibilityAddTraits(isCurrent(candidate) ? .isSelected : [])
                    }
                    if smart.travelSearchCenter == nil {
                        setLocationButton(.home).accessibilityIdentifier("placePicker.setHome")
                        setLocationButton(.work).accessibilityIdentifier("placePicker.setWork")
                    }
                } header: {
                    if query == locationText, let start = smart.settings.travelStart {
                        Text(start == .home ? "Near Home" : "Near Work")
                    } else {
                        Text("Places")
                    }
                }

                Section {
                    Picker("Travel mode", selection: $mode) {
                        Text("Automatic").tag(TransitMode?.none)
                        ForEach(TransitMode.allCases) { mode in
                            Text(mode.label).tag(TransitMode?.some(mode))
                        }
                    }
                }
            }
            .editingFormStyle()
            .padding(.horizontal, 4)

            MacSheetFooter {
                Button("Cancel") { dismiss() }
                    .buttonStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("sheet.cancel")
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(minWidth: 440, idealWidth: 460, maxWidth: .infinity, minHeight: 340, idealHeight: 400, maxHeight: .infinity)
        .task {
            query = locationText
            mode = current?.mode
            startSearch()
        }
        .onDisappear { searchTask?.cancel() }
        .sheet(item: $settingLocation, onDismiss: { startSearch() }) { kind in
            HomeLocationPicker(kind: kind).environmentObject(smart)
        }
        #else
        NavigationStack {
            Form {
                Section {} header: {
                    VStack(alignment: .leading, spacing: DS.Space.hair) {
                        Text(isEditingSavedPlace ? locationText : "Which \u{201C}\(locationText)\u{201D}?")
                            .font(.headline)
                            .foregroundStyle(Color(uiColor: .label))
                        if let context {
                            Text(context)
                                .font(.subheadline)
                                .foregroundStyle(DS.Palette.quietText)
                        }
                    }
                    .textCase(nil)
                    .padding(.top, DS.Space.xs)
                }

                Section {
                    if searching && results.isEmpty {
                        HStack(spacing: DS.Space.s) {
                            ProgressView()
                            Text("Searching…").foregroundStyle(.secondary)
                        }
                    } else if results.isEmpty && searched && searchCenter != nil {
                        Text("No places found").foregroundStyle(.secondary)
                    }
                    ForEach(results) { candidate in
                        Button { choose(candidate) } label: { row(candidate) }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("placePicker.result")
                            .accessibilityAddTraits(isCurrent(candidate) ? .isSelected : [])
                    }
                    if smart.travelSearchCenter == nil {
                        setLocationButton(.home).accessibilityIdentifier("placePicker.setHome")
                        setLocationButton(.work).accessibilityIdentifier("placePicker.setWork")
                    }
                } header: {
                    if query == locationText, let start = smart.settings.travelStart {
                        Text(start == .home ? "Near Home" : "Near Work")
                    } else {
                        Text("Places")
                    }
                }

                Section {
                    Picker("Travel mode", selection: $mode) {
                        Text("Automatic").tag(TransitMode?.none)
                        ForEach(TransitMode.allCases) { mode in
                            Text(mode.label).tag(TransitMode?.some(mode))
                        }
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .navigationTitle(isEditingSavedPlace ? "Change Place" : "Where is this?")
            .searchable(text: $query, prompt: "Business name or address")
            .onSubmit(of: .search) { startSearch() }
            .toolbar {
                SheetCancel { dismiss() }
            }
            .task {
                query = locationText
                mode = current?.mode
                startSearch()
            }
            .onDisappear { searchTask?.cancel() }
            .sheet(item: $settingLocation, onDismiss: { startSearch() }) { kind in
                HomeLocationPicker(kind: kind).environmentObject(smart)
            }
        }
        #endif
    }

    private func setLocationButton(_ kind: LocationKind) -> some View {
        Button { settingLocation = kind } label: {
            HStack(spacing: DS.Space.s) {
                Image(systemName: kind == .home ? "house" : "briefcase")
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                #if os(macOS)
                Text("Set \(kind.title) Address\u{2026}")
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
                #else
                Text("Set \(kind.rawValue) address")
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
                RowChevron()
                #endif
            }
            #if os(macOS)
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            #else
            .frame(maxWidth: .infinity, alignment: .leading)
            #endif
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func row(_ candidate: PlaceCandidate) -> some View {
        let distance = Text(PlaceDistance.text(candidate.distanceMeters))
            .font(.subheadline.monospacedDigit())
            .foregroundStyle(.secondary)
        return HStack(spacing: DS.Space.m) {
            if !typeSize.isAccessibilitySize {
                IconTile(systemImage: "mappin", tint: DS.Palette.travel, style: .soft)
            }
            VStack(alignment: .leading, spacing: DS.Space.hair) {
                Text(candidate.name).foregroundStyle(.primary)
                if let subtitle = candidate.subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                if typeSize.isAccessibilitySize { distance }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: DS.Space.s)
            if !typeSize.isAccessibilitySize { distance.fixedSize(horizontal: true, vertical: false) }
            if isCurrent(candidate) {
                Image(systemName: "checkmark").foregroundStyle(DS.Palette.accent)
            }
        }
        .frame(minHeight: DS.Row.minHeight)
        .contentShape(Rectangle())
    }

    private func isCurrent(_ candidate: PlaceCandidate) -> Bool {
        guard let current else { return false }
        return abs(current.latitude - candidate.latitude) < 1e-5 && abs(current.longitude - candidate.longitude) < 1e-5
    }

    private var searchCenter: CLLocationCoordinate2D? {
        smart.travelSearchCenter ?? CLLocationManager().location?.coordinate
    }

    private func candidates(for text: String, eventTitle: String?, useModel: Bool) async -> [PlaceCandidate] {
        if smart.travelSearchCenter != nil {
            return await smart.placeCandidates(for: text, eventTitle: eventTitle, useModel: useModel)
        }
        guard let here = searchCenter else { return [] }
        let service = TravelService()
        return await service.candidates(for: text, eventTitle: eventTitle, useModel: useModel, near: here)
    }

    private func startSearch() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        searchTask?.cancel()
        searching = true
        searchTask = Task {
            let title = text == locationText ? eventTitle : nil
            let quick = await candidates(for: text, eventTitle: title, useModel: false)
            guard !Task.isCancelled else { return }
            results = quick
            searched = true
            guard title != nil else { searching = false; return }
            let full = await candidates(for: text, eventTitle: title, useModel: true)
            guard !Task.isCancelled else { return }
            if !full.isEmpty { results = full }
            searching = false
        }
    }

    private func choose(_ candidate: PlaceCandidate) {
        smart.confirmPlace(locationText, name: candidate.name, address: candidate.subtitle,
                           coordinate: candidate.coordinate, mode: mode, replacingMode: true)
        ToastCenter.shared.notify("\u{201C}\(locationText)\u{201D} is \(candidate.name)")
        dismiss()
    }
}

struct GettingThereView: View {
    enum Style {
        case inspector
        case form
    }

    let meeting: MeetingInfo
    var style: Style = .inspector
    @ObservedObject private var smart = SmartScheduleStore.shared
    @State private var picking = false

    private var leg: (leaveBy: Date, detail: TravelLegDetail)? {
        if let leg = smart.commuteLegs.first(where: {
            abs($0.start.timeIntervalSince(meeting.start)) < 60 && $0.title == meeting.title
        }), let detail = leg.detail {
            return (leg.leaveBy, detail)
        }
        if let block = OccurrenceStore.shared.occurrences.first(where: {
            $0.behavior == .block && $0.title == "Travel to \(meeting.title)"
                && abs($0.resolvedEnd.timeIntervalSince(meeting.start)) < 60
        }), let detail = block.travel {
            return (block.start, detail)
        }
        return nil
    }

    var body: some View {
        if meeting.hasPhysicalLocation, meeting.start > Date(), let leg {
            switch style {
            case .inspector:
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    Divider()
                    Text("Getting There")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    rows(leg)
                }
            case .form:
                Section("Getting there") { rows(leg) }
            }
        }
    }

    private func rows(_ leg: (leaveBy: Date, detail: TravelLegDetail)) -> some View {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                row(leg.detail.mode.systemImage) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(leg.detail.mode.label) · \(leg.detail.minutes) min")
                        Text("Leave by \(TimeRangeText.time(leg.leaveBy))")
                            .foregroundStyle(.secondary)
                        if let basis = leg.detail.basis {
                            Text(basis).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: DS.Space.s)
                    if !leg.detail.needsConfirming, let query = leg.detail.query {
                        modeMenu(query: query, detail: leg.detail)
                    }
                }
                row("mappin.and.ellipse") {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(leg.detail.placeName ?? meeting.address ?? "")
                            .lineLimit(2)
                        if leg.detail.needsConfirming {
                            Text("A guess \u{2014} \u{201C}\(leg.detail.query ?? "")\u{201D} could be several places")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: DS.Space.s)
                    if leg.detail.query != nil {
                        Button(leg.detail.needsConfirming ? "Where is this?" : "Change") { picking = true }
                            .buttonStyle(.inline)
                            .accessibilityIdentifier("gettingThere.place")
                    }
                }
            }
            .sheet(isPresented: $picking) {
                PlacePickerView(locationText: leg.detail.query ?? meeting.address ?? "",
                                context: "\(meeting.title) at \(TimeRangeText.time(meeting.start))",
                                eventTitle: meeting.title)
            }
    }

    private func row<Content: View>(_ symbol: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            Image(systemName: symbol)
                .foregroundStyle(DS.Palette.travel)
                .frame(width: 18)
            content()
        }
    }

    private func modeMenu(query: String, detail: TravelLegDetail) -> some View {
        let saved = smart.settings.savedPlaces.place(for: query)
        return Menu {
            Picker("Getting there", selection: Binding(
                get: { saved?.mode },
                set: { mode in
                    smart.setMode(mode, forPlace: query, fallbackName: detail.placeName ?? query,
                                  coordinate: saved?.coordinate ?? detail.coordinate ?? meeting.coordinate)
                }
            )) {
                Text("Automatic").tag(TransitMode?.none)
                ForEach(TransitMode.allCases) { mode in
                    Label(mode.label, systemImage: mode.systemImage).tag(TransitMode?.some(mode))
                }
            }
            .pickerStyle(.inline)
        } label: {
            Text("Mode")
        }
        .menuIndicator(.visible)
        .fixedSize()
        .help("How you get to \(detail.placeName ?? query) — remembered for this place")
    }
}

struct PlaceQuestionCard: View {
    @ObservedObject private var smart = SmartScheduleStore.shared
    @State private var picking = false

    static func hasQuestion(_ smart: SmartScheduleStore) -> Bool { question(in: smart) != nil }

    private var question: (leg: NotificationService.CommuteLeg, detail: TravelLegDetail, query: String)? {
        Self.question(in: smart)
    }

    private static func question(in smart: SmartScheduleStore)
    -> (leg: NotificationService.CommuteLeg, detail: TravelLegDetail, query: String)? {
        smart.commuteLegs
            .filter { $0.start > Date() }
            .sorted { $0.start < $1.start }
            .lazy
            .compactMap { leg in
                guard let detail = leg.detail, detail.needsConfirming, let query = detail.query,
                      smart.settings.savedPlaces.place(for: query) == nil else { return nil }
                return (leg, detail, query)
            }
            .first
    }

    var body: some View {
        if let question {
            PromptCard(symbol: "mappin.and.ellipse", tint: DS.Palette.travel,
                       title: "Where is \u{201C}\(question.query)\u{201D}?", id: "today.placeQuestion") {
                if let coordinate = question.detail.coordinate {
                    Button("Keep guess") {
                        smart.confirmPlace(question.query, name: question.detail.placeName ?? question.query,
                                           address: nil, coordinate: coordinate)
                    }
                    .buttonStyle(.secondary)
                    .accessibilityIdentifier("today.placeQuestion.keep")
                }
                Button("Choose") { picking = true }
                    .buttonStyle(.primary)
                    .accessibilityIdentifier("today.placeQuestion.choose")
            }
            .accessibilityIdentifier("today.placeQuestion")
            .sheet(isPresented: $picking) {
                PlacePickerView(locationText: question.query,
                                context: "\(question.leg.title) at \(TimeRangeText.time(question.leg.start))",
                                eventTitle: question.leg.title)
            }
        }
    }
}

struct SavedPlacesView: View {
    @ObservedObject private var smart = SmartScheduleStore.shared
    @State private var editing: SavedPlace?

    private var sortedPlaces: [SavedPlace] {
        smart.settings.savedPlaces.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    var body: some View {
        Group {
            if smart.settings.savedPlaces.isEmpty {
                ContentUnavailableView {
                    Label("No Saved Places", systemImage: "mappin.and.ellipse")
                } description: {
                    Text("Places you confirm or set a travel mode for appear here.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Form {
                    Section {
                        ForEach(sortedPlaces) { place in
                            placeRow(place)
                        }
                        #if os(iOS)
                        .onDelete { offsets in
                            let current = sortedPlaces
                            offsets.map { current[$0] }.forEach(forget)
                        }
                        #endif
                    }
                }
                .settingsFormStyle()
            }
        }
        .navigationTitle("Saved Places")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .sheet(item: $editing) { place in
            PlacePickerView(locationText: place.query, isEditingSavedPlace: true)
        }
    }

    private func placeRow(_ place: SavedPlace) -> some View {
        let showsQuery = place.query.localizedCaseInsensitiveCompare(place.name) != .orderedSame
        return HStack(spacing: DS.Space.m) {
            IconTile(systemImage: place.mode?.systemImage ?? "mappin",
                     tint: DS.Palette.travel, style: .soft)
            VStack(alignment: .leading, spacing: DS.Space.hair) {
                Text(place.name)
                if showsQuery {
                    Text(place.query)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: DS.Space.s)
            #if os(macOS)
            Picker("Travel mode", selection: modeBinding(for: place)) {
                Text("Automatic").tag(TransitMode?.none)
                ForEach(TransitMode.allCases) { mode in
                    Text(mode.label).tag(TransitMode?.some(mode))
                }
            }
            .labelsHidden()
            .fixedSize()
            Menu {
                Button("Change Place…") { editing = place }
                Button("Remove", role: .destructive) { forget(place) }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .tint(.secondary)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Actions for \(place.name)")
            #else
            Text(place.mode?.label ?? "Automatic")
                .foregroundStyle(.secondary)
            #endif
        }
        #if os(iOS)
        .frame(minHeight: DS.Row.minHeight)
        .contentShape(Rectangle())
        .onTapGesture { editing = place }
        .contextMenu {
            Button("Change Place…") { editing = place }
            Button("Remove", role: .destructive) { forget(place) }
        }
        #endif
    }

    private func modeBinding(for place: SavedPlace) -> Binding<TransitMode?> {
        Binding(
            get: { place.mode },
            set: { newMode in
                var places = smart.settings.savedPlaces
                if let index = places.firstIndex(where: { $0.query == place.query }) {
                    places[index].mode = newMode
                    smart.settings.savedPlaces = places
                }
            }
        )
    }

    private func forget(_ place: SavedPlace) {
        let smart = smart
        var places = smart.settings.savedPlaces
        places.removeAll { $0.query == place.query }
        smart.settings.savedPlaces = places
        Task {
            await ToastCenter.shared.offerUndo("Removed \(place.name)") {
                var restored = smart.settings.savedPlaces
                restored.remember(place)
                smart.settings.savedPlaces = restored
                return nil
            }
        }
    }
}
