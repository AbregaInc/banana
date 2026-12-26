import SwiftUI
import MapKit
import CoreLocation

@MainActor
final class LocationSearchModel: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published var query = "" {
        didSet { scheduleSearch() }
    }
    private struct Response {
        let query: String
        let results: [MKLocalSearchCompletion]
        let message: String?
    }

    @Published private var response: Response?
    private var cleanQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var currentResponse: Response? { response?.query == cleanQuery ? response : nil }
    var results: [MKLocalSearchCompletion] { currentResponse?.results ?? [] }
    var searchMessage: String? { currentResponse?.message }

    private let completer = MKLocalSearchCompleter()
    private var searchTask: Task<Void, Never>?
    private var suppressNextSearch = false

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        let results = completer.results
        let fragment = completer.queryFragment
        Task { @MainActor in
            guard !fragment.isEmpty, fragment == self.cleanQuery else { return }
            self.response = Response(query: fragment, results: results, message: results.isEmpty ? "No matching addresses" : nil)
        }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        let fragment = completer.queryFragment
        Task { @MainActor in
            guard !fragment.isEmpty, fragment == self.cleanQuery else { return }
            self.response = Response(query: fragment, results: [], message: "Address search is unavailable. Try again.")
        }
    }

    private func scheduleSearch() {
        if suppressNextSearch {
            suppressNextSearch = false
            return
        }
        searchTask?.cancel()
        let clean = cleanQuery
        guard clean.count >= 2 else {
            completer.queryFragment = ""
            if response != nil { response = nil }
            return
        }
        searchTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            self?.completer.queryFragment = clean
        }
    }

    func resolve(_ completion: MKLocalSearchCompletion) async -> (CLLocationCoordinate2D, String)? {
        guard let item = await resolveItem(completion) else { return nil }
        let label = [completion.title, completion.subtitle].filter { !$0.isEmpty }.joined(separator: ", ")
        return (item.location.coordinate, label)
    }

    func resolveItem(_ completion: MKLocalSearchCompletion) async -> MKMapItem? {
        let request = MKLocalSearch.Request(completion: completion)
        guard let response = try? await MKLocalSearch(request: request).start(),
              let item = response.mapItems.first else { return nil }
        return item
    }

    func finish(with value: String) {
        searchTask?.cancel()
        completer.queryFragment = ""
        response = nil
        suppressNextSearch = true
        query = value
    }
}

@MainActor
final class EventLocationRecents: ObservableObject {
    static let shared = EventLocationRecents()

    @Published private(set) var locations: [CalendarEventLocation] = []
    private let key = "eventLocationRecents.v1"

    private init() {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode([CalendarEventLocation].self, from: data)
        else { return }
        locations = decoded
    }

    func record(_ location: CalendarEventLocation) {
        locations.removeAll {
            if let placeID = location.placeID, !placeID.isEmpty {
                return $0.placeID == placeID
            }
            return $0.title.caseInsensitiveCompare(location.title) == .orderedSame
        }
        locations.insert(location, at: 0)
        if locations.count > 20 { locations.removeLast(locations.count - 20) }
        if let data = try? JSONEncoder().encode(locations) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

struct EventLocationField: View {
    @Binding var location: String
    @Binding var structuredLocation: CalendarEventLocation?
    var searchesGivenText = false
    var onLink: ((String) -> Void)? = nil
    @StateObject private var model = LocationSearchModel()
    @ObservedObject private var recents = EventLocationRecents.shared
    @State private var resolving = false
    @FocusState private var locationFocused: Bool

    private var cleanQuery: String {
        model.query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var matchingRecents: [CalendarEventLocation] {
        let candidates = cleanQuery.isEmpty
            ? Array(recents.locations.prefix(3))
            : recents.locations.filter {
                $0.title.localizedCaseInsensitiveContains(cleanQuery)
            }
        return Array(candidates.prefix(3))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("Location", text: $model.query, prompt: Text("Location or room"))
                    .labelsHidden()
                    .focused($locationFocused)
                    .onSubmit(commitLink)
                    .accessibilityIdentifier("event.location")
                if resolving { ProgressView().controlSize(.small) }
            }

            ForEach(matchingRecents, id: \.self) { recent in
                Button {
                    select(recent)
                } label: {
                    Label(recent.title, systemImage: "clock.arrow.circlepath")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
            }

            ForEach(Array(model.results.prefix(5)), id: \.self) { result in
                Button {
                    resolve(result)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(result.title).foregroundStyle(.primary)
                        if !result.subtitle.isEmpty {
                            Text(result.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .disabled(resolving)
            }
        }
        .onAppear {
            if model.query.isEmpty {
                if searchesGivenText && structuredLocation == nil && !location.isEmpty {
                    model.query = location
                } else {
                    model.finish(with: location)
                }
            }
            #if DEBUG
            let args = ProcessInfo.processInfo.arguments
            if let flag = args.firstIndex(of: "--location-query"), args.indices.contains(flag + 1) {
                model.query = args[flag + 1]
            }
            #endif
        }
        .onChange(of: locationFocused) { _, focused in
            if !focused { commitLink() }
        }
        .onChange(of: model.query) {
            location = model.query
            if structuredLocation?.title != model.query {
                structuredLocation = nil
            }
        }
        .onChange(of: location) {
            if location != model.query { model.finish(with: location) }
        }
    }

    private func commitLink() {
        guard let onLink, let link = EventWhere.link(in: model.query) else { return }
        onLink(link)
        model.finish(with: "")
        location = ""
        structuredLocation = nil
    }

    private func select(_ selected: CalendarEventLocation) {
        structuredLocation = selected
        location = selected.title
        model.finish(with: selected.title)
    }

    private func resolve(_ completion: MKLocalSearchCompletion) {
        resolving = true
        Task {
            let trace = Signpost.begin("eventLocationResolve")
            defer { Signpost.end(trace) }
            defer { resolving = false }
            guard let item = await model.resolveItem(completion) else { return }
            let label = [completion.title, completion.subtitle]
                .filter { !$0.isEmpty }
                .joined(separator: ", ")
            let selected = CalendarEventLocation(
                title: label,
                latitude: item.location.coordinate.latitude,
                longitude: item.location.coordinate.longitude,
                placeID: item.identifier?.rawValue
            )
            EventLocationRecents.shared.record(selected)
            select(selected)
        }
    }
}

struct HomeLocationPicker: View {
    var kind: LocationKind = .home
    @EnvironmentObject var smart: SmartScheduleStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = LocationSearchModel()
    @State private var lookup: Task<Void, Never>?
    @State private var lookupError: String?
    @State private var confirmingClear = false

    private var clearTitle: String { "Clear \(kind.rawValue) address" }

    var body: some View {
        NavigationStack {
            List {
                if let address = smart.settings.locationLabel(for: kind), model.query.isEmpty {
                    Section {
                        Text(address)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(clearTitle, role: .destructive) { confirmingClear = true }
                            .accessibilityIdentifier("schedule.\(kind.rawValue).clear")
                            .confirmationDialog("\(clearTitle)?", isPresented: $confirmingClear, titleVisibility: .visible) {
                                Button(clearTitle, role: .destructive) {
                                    smart.settings.clearLocation(kind)
                                    dismiss()
                                }
                                Button("Cancel", role: .cancel) {}
                            }
                    } header: {
                        Text("Saved address")
                    }
                }
                Section {
                    Button { pick(nil) } label: {
                        Label("Use current location", systemImage: "location.fill")
                    }
                    .accessibilityIdentifier("schedule.\(kind.rawValue).current")
                    if lookup != nil {
                        ProgressView("Finding location…")
                    } else if let lookupError {
                        Text(lookupError)
                            .font(.footnote)
                            .foregroundStyle(DS.Palette.danger)
                    }
                }
                if let message = model.searchMessage {
                    Text(message).foregroundStyle(.secondary)
                } else if !model.results.isEmpty {
                    Section("Results") {
                        ForEach(model.results, id: \.self) { result in
                            Button { pick(result) } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(result.title)
                                    if !result.subtitle.isEmpty {
                                        Text(result.subtitle).font(.subheadline).foregroundStyle(.secondary)
                                    }
                                }
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, minHeight: DS.Row.minHeight, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .searchable(text: $model.query, prompt: "Search for an address")
            .disabled(lookup != nil)
            .onChange(of: model.query) { lookupError = nil }
            .navigationTitle("\(kind.title) location")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                SheetCancel {
                    lookup?.cancel()
                    dismiss()
                }
            }
        }
        .onDisappear { lookup?.cancel() }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 520)
        #endif
    }

    private func pick(_ result: MKLocalSearchCompletion?) {
        guard lookup == nil else { return }
        lookupError = nil
        lookup = Task {
            defer { lookup = nil }
            if let result {
                guard let (coord, label) = await model.resolve(result) else {
                    if !Task.isCancelled { lookupError = "Couldn’t find this address. Try another result." }
                    return
                }
                guard !Task.isCancelled else { return }
                switch kind {
                case .home: smart.setHome(latitude: coord.latitude, longitude: coord.longitude, label: label)
                case .work: smart.setWork(latitude: coord.latitude, longitude: coord.longitude, label: label)
                }
            } else {
                guard await smart.useCurrentLocation(for: kind) else {
                    if !Task.isCancelled { lookupError = "Couldn’t get your location. Check Location Services or search instead." }
                    return
                }
            }
            dismiss()
        }
    }
}
