import CoreTransferable
import SwiftUI
#if os(iOS)
import UIKit
#endif

struct BookingSettingsView: View {
    @ObservedObject private var center = BookingCenter.shared
    @ObservedObject private var store = BookingTypeStore.shared
    @ObservedObject private var account = BananaAccount.shared
    @State private var draft = ""
    @State private var editing: String?
    @State private var addingType = false
    @State private var copied = false
    @FocusState private var handleFocused: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    #if os(iOS)
    @State private var shareAnchor = ShareAnchor()
    #endif

    var body: some View {
        Form {
            linkSection
            typesSection.id("booking.types")
        }
        .settingsFormStyle()
        .navigationTitle("Booking")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .navigationDestination(item: $editing) { id in
            BookingTypeEditor(id: id)
        }
        .sheet(isPresented: $addingType) {
            NavigationStack {
                BookingTypeEditor(id: nil)
            }
            #if os(macOS)
            .frame(width: 500, height: 620)
            #endif
        }
        .onAppear {
            store.openedBooking()
            draft = center.handle ?? center.suggestion ?? ""
            #if DEBUG
            if center.isPreview, ProcessInfo.processInfo.arguments.contains("--booking-editor"), editing == nil,
               let first = store.types.first {
                editing = first.id
            }
            #endif
        }
        .task { await center.refresh() }
        .onChange(of: center.handle) { _, handle in
            if !handleFocused, center.refusal == nil { draft = handle ?? center.suggestion ?? "" }
        }
        .onChange(of: center.state.suggested) { _, _ in
            if !handleFocused, center.handle == nil, center.refusal == nil { draft = center.suggestion ?? "" }
        }
    }

    private var typed: String { BookingHandle.normalised(draft) }
    private var showsUse: Bool { !typed.isEmpty && typed != center.handle }

    @ViewBuilder private var linkSection: some View {
        Section {
            if !center.isAvailable {
                #if os(macOS)
                LabeledContent("Google account") {
                    Button(GoogleScopes.connectTitle) { Task { await GoogleCalendarService.shared.connect() } }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("booking.connect")
                }
                #else
                Button(GoogleScopes.connectTitle) { Task { await GoogleCalendarService.shared.connect() } }
                    .accessibilityIdentifier("booking.connect")
                #endif
            } else {
                handleRow
                if let link = center.link, !showsUse, center.pendingHandle == nil {
                    shareRow(link)
                }
            }
        } header: {
            Text("Your Link")
        } footer: {
            linkFooter
        }
    }

    @ViewBuilder private var linkFooter: some View {
        if let refusal = center.refusal, refusal.handle == typed {
            Text(Self.words(for: refusal.problem))
                .foregroundStyle(DS.Palette.danger)
                .accessibilityIdentifier("booking.handleProblem")
        } else if let failed = center.failedHandle, failed == typed {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Space.xs))
                : AnyLayout(HStackLayout(spacing: DS.Space.s))
            layout {
                Label("Couldn\u{2019}t save link.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(DS.Palette.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("booking.claimError")
                if !typeSize.isAccessibilitySize { Spacer(minLength: DS.Space.s) }
                Button("Retry") { center.retryClaim() }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("booking.claimRetry")
            }
        }
    }

    @ViewBuilder private var handleRow: some View {
        #if os(macOS)
        LabeledContent("Address") {
            HStack(spacing: DS.Space.xs) {
                Text(center.sitePrefix)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                handleField
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 110, maxWidth: 170)
                useButton
            }
        }
        #else
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                Text(center.sitePrefix)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: DS.Space.s) { handleField; useButton }
            }
        } else {
            HStack(spacing: 0) {
                Text(center.sitePrefix)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                handleField
                useButton
            }
        }
        #endif
    }

    private var handleField: some View {
        TextField("Link name", text: $draft, prompt: Text("you"))
            .labelsHidden()
            .focused($handleFocused)
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            .keyboardType(.asciiCapable)
            #endif
            .submitLabel(.done)
            .onSubmit(use)
            .accessibilityIdentifier("booking.handle")
    }

    @ViewBuilder private var useButton: some View {
        if center.isClaiming {
            ProgressView()
                .controlSize(.small)
                .accessibilityIdentifier("booking.claiming")
        } else if showsUse {
            Button("Use", action: use)
                #if os(macOS)
                .buttonStyle(.borderedProminent)
                #else
                .buttonStyle(.primarySmall)
                #endif
                .accessibilityIdentifier("booking.use")
        }
    }

    private func shareRow(_ link: URL) -> some View {
        #if os(macOS)
        return LabeledContent("Share link") {
            HStack(spacing: DS.Space.s) {
                Button(copied ? "Copied" : "Copy Link") {
                    center.copyLink(confirm: false)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("booking.copy")
                ShareLink("Share…", item: link)
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("booking.shareLink")
            }
        }
        #else
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: DS.Space.s)) : AnyLayout(HStackLayout(spacing: DS.Space.m))
        return layout {
            Button {
                center.copyLink(confirm: false)
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            } label: {
                Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.secondary)
            .accessibilityIdentifier("booking.copy")
            Button { shareAnchor.share(link) } label: {
                Label("Share", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.secondary)
            .background { ShareAnchorView(anchor: shareAnchor) }
            .accessibilityIdentifier("booking.shareLink")
        }
        #endif
    }

    private func use() {
        if center.claim(draft) {
            draft = typed
            handleFocused = false
        }
    }

    static func words(for problem: BookingHandle.Problem) -> String {
        switch problem {
        case .taken: "Taken"
        case .reserved: "Reserved"
        case .invalid: "3–30 letters, numbers or dashes"
        }
    }

    private var typesSection: some View {
        Section {
            ForEach(store.types) { entry in
                HStack(spacing: DS.Space.m) {
                    let name = entry.type.title.isEmpty ? "Untitled" : entry.type.title
                    let active = center.isAvailable && entry.type.active
                    Button { editing = entry.id } label: {
                        HStack(spacing: DS.Space.s) {
                            SettingsValueLabel(title: name, value: DS.duration(minutes: Double(entry.type.minutes)))
                                .foregroundStyle(active ? .primary : .secondary)
                            RowChevron()
                        }
                        #if os(iOS)
                        .frame(maxWidth: .infinity, minHeight: DS.Row.minHeight, alignment: .leading)
                        #else
                        .frame(maxWidth: .infinity, alignment: .leading)
                        #endif
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Edit")
                    .accessibilityIdentifier("booking.type.\(entry.type.slug)")
                    Toggle(isOn: Binding(get: { active },
                                         set: { on in store.update(entry.id) { $0.active = on } })) {
                        Text("Bookable, \(name)")
                    }
                    .labelsHidden()
                    .disabled(!center.isAvailable)
                    .accessibilityIdentifier("booking.type.\(entry.type.slug).active")
                }
            }
            #if os(macOS)
            HStack {
                Spacer()
                Button("Add Type…") { addingType = true }
                    .accessibilityIdentifier("booking.addType")
            }
            #else
            Button { addingType = true } label: {
                Label("Add Type…", systemImage: "plus")
            }
            .accessibilityIdentifier("booking.addType")
            #endif
        } header: {
            Text("Types")
        } footer: {
            if !center.isAvailable {
                Text("Connect a Google account to activate your booking link.")
            }
        }
    }
}

struct BookingTypeEditor: View {
    @ObservedObject private var store = BookingTypeStore.shared
    @Environment(\.dismiss) private var dismiss
    private let id: String?
    private let initialDraft: BookingType
    @State private var draft: BookingType
    @State private var showsHours = false
    @State private var showsMore = false
    @State private var confirmingDiscard = false
    @FocusState private var titleFocused: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    init(id: String?) {
        self.id = id
        let existing = id.flatMap { BookingTypeStore.shared.entry($0)?.type }
        var fresh = BookingType.standard(zone: BookingTypeStore.shared.types.first?.type.timeZone ?? BookingType.deviceZone())
        fresh.title = ""
        let initial = existing ?? fresh
        initialDraft = initial
        _draft = State(initialValue: initial)
    }

    private var hasUnsavedChanges: Bool { id == nil && draft != initialDraft }

    var body: some View {
        Form {
            Section {
                TextField("Title", text: $draft.title)
                    .focused($titleFocused)
                    .submitLabel(.done)
                    .accessibilityIdentifier("booking.editor.title")
                Toggle("Bookable", isOn: $draft.active)
                    .accessibilityIdentifier("booking.editor.active")
            }
            lengthSection
            hoursSection
            BookingPlacesSection(type: $draft)
            moreSection
            if let id, store.types.count > 1 {
                Section {
                    Button("Delete Type", role: .destructive) { delete(id) }
                        .accessibilityIdentifier("booking.editor.delete")
                }
            }
        }
        .editingFormStyle()
        .navigationTitle(id == nil ? "New Type" : draft.title.isEmpty ? "Type" : draft.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if id == nil {
                SheetCancel(id: "booking.editor.cancel", cancel)
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .sheetConfirm()
                        .disabled(!draft.canSave)
                        .accessibilityIdentifier("booking.editor.save")
                }
            }
        }
        .interactiveDismissDisabled(hasUnsavedChanges)
        .confirmationDialog("Discard new type?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button("Discard", role: .destructive) { dismiss() }
            Button("Keep Editing", role: .cancel) {}
        }
        .onAppear { if id == nil { titleFocused = true } }
        .onChange(of: draft) { _, changed in
            guard let id else { return }
            store.updateIfValid(id, to: changed)
        }
    }

    private func save() {
        guard id == nil, draft.canSave else { return }
        var created = draft
        created.title = created.title.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = store.add(created)
        dismiss()
    }

    private func cancel() {
        if hasUnsavedChanges {
            confirmingDiscard = true
        } else {
            dismiss()
        }
    }

    private func delete(_ id: String) {
        guard let entry = store.entry(id) else { return }
        store.remove(id)
        dismiss()
        Task {
            await ToastCenter.shared.offerUndo("Deleted \u{201C}\(entry.type.title)\u{201D}") {
                await MainActor.run { BookingTypeStore.shared.restore(entry) }
                return nil
            }
        }
    }

    private var lengthSection: some View {
        Section("Length") {
            let picker = Picker("Length", selection: Binding(
                get: { BookingType.lengths.contains(draft.minutes) ? draft.minutes : 0 },
                set: { draft.minutes = $0 == 0 ? (BookingType.lengths.contains(draft.minutes) ? 90 : draft.minutes) : $0 })) {
                ForEach(BookingType.lengths, id: \.self) { Text(DS.duration(minutes: Double($0))).tag($0) }
                Text("Other").tag(0)
            }
            .accessibilityIdentifier("booking.editor.length")
            if typeSize.isAccessibilitySize {
                picker.pickerStyle(.menu).labelsHidden()
            } else {
                picker.pickerStyle(.segmented).labelsHidden()
            }
            if !BookingType.lengths.contains(draft.minutes) {
                Stepper(DS.duration(minutes: Double(draft.minutes)), value: $draft.minutes, in: 5...480, step: 5)
            }
        }
    }

    private var hoursSection: some View {
        Section {
            DisclosureGroup(isExpanded: $showsHours) {
                ForEach(BookingText.weekdayOrder(), id: \.self) { day in
                    BookingDayHours(day: day, spans: $draft.hours[day], fallback: fallbackSpans(for: day),
                                    meetingMinutes: draft.minutes)
                }
            } label: {
                Group {
                    if showsHours {
                        Text("Hours")
                    } else {
                        LabeledContent("Hours", value: BookingText.hoursSummary(draft.hours))
                    }
                }
                .accessibilityIdentifier("booking.editor.hours")
            }
        }
    }

    private func fallbackSpans(for day: Int) -> [BookingSpan] {
        let open = draft.hours.filter { !$0.isEmpty }
        let counts = Dictionary(open.map { ($0, 1) }, uniquingKeysWith: +)
        return counts.max { $0.value < $1.value }?.key ?? [BookingSpan(start: 540, end: 1020)]
    }

    private var moreSection: some View {
        Section {
            DisclosureGroup(isExpanded: $showsMore) {
                Picker("Notice", selection: $draft.notice) {
                    ForEach(BookingText.notices, id: \.self) { Text(BookingText.notice($0)).tag($0) }
                    if !BookingText.notices.contains(draft.notice) { Text(BookingText.notice(draft.notice)).tag(draft.notice) }
                }
                .tint(.secondary)
                Picker("Book ahead", selection: $draft.horizonDays) {
                    ForEach(BookingText.horizons, id: \.self) { Text(BookingText.horizon($0)).tag($0) }
                    if !BookingText.horizons.contains(draft.horizonDays) { Text(BookingText.horizon(draft.horizonDays)).tag(draft.horizonDays) }
                }
                .tint(.secondary)
                Picker("Gap before", selection: $draft.bufferBefore) {
                    ForEach(BookingText.buffers, id: \.self) { Text(BookingText.buffer($0)).tag($0) }
                }
                .tint(.secondary)
                Picker("Gap after", selection: $draft.bufferAfter) {
                    ForEach(BookingText.buffers, id: \.self) { Text(BookingText.buffer($0)).tag($0) }
                }
                .tint(.secondary)
                Picker("Bookings per day", selection: $draft.perDay) {
                    Text("Any").tag(Int?.none)
                    ForEach(1...8, id: \.self) { Text("\($0)").tag(Int?.some($0)) }
                }
                .tint(.secondary)
                Toggle("Hours follow where I am", isOn: $draft.followsTravel)
                    .accessibilityIdentifier("booking.editor.followsTravel")
                NavigationLink {
                    BookingZonePicker(selection: $draft.timeZone, title: zoneLabel)
                } label: {
                    LabeledContent(zoneLabel, value: BookingText.city(draft.timeZone))
                }
                .accessibilityIdentifier("booking.editor.zone")
            } label: {
                Text("Booking limits & time zone")
                    .accessibilityIdentifier("booking.editor.more")
            }
        }
    }

    private var zoneLabel: String { draft.followsTravel ? "Fallback zone" : "Time zone" }
}

private struct BookingDayHours: View {
    let day: Int
    @Binding var spans: [BookingSpan]
    let fallback: [BookingSpan]
    let meetingMinutes: Int
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Toggle(Calendar.current.weekdaySymbols[day], isOn: Binding(
            get: { !spans.isEmpty },
            set: { spans = $0 ? fallback : [] }))
            .accessibilityIdentifier("booking.editor.day.\(day)")
        ForEach(spans.indices, id: \.self) { index in
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Space.s))
                : AnyLayout(HStackLayout(spacing: DS.Space.s))
            layout {
                ClockPicker(title: "From", minutes: Binding(
                    get: { spans.indices.contains(index) ? spans[index].start : 0 },
                    set: { if spans.indices.contains(index) { spans[index].start = min($0, spans[index].end - 5) } }))
                if !typeSize.isAccessibilitySize { Text("–").foregroundStyle(.secondary) }
                ClockPicker(title: "To", minutes: Binding(
                    get: { spans.indices.contains(index) ? spans[index].end : 0 },
                    set: { if spans.indices.contains(index) { spans[index].end = max($0, spans[index].start + 5) } }))
                if !typeSize.isAccessibilitySize { Spacer(minLength: DS.Space.s) }
                if spans.count > 1 {
                    Button { spans.remove(at: index) } label: { Image(systemName: "minus.circle.fill") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        #if os(iOS)
                        .frame(minWidth: DS.Row.controlTarget, minHeight: DS.Row.controlTarget)
                        #endif
                        .accessibilityLabel("Remove these hours")
                } else {
                    Button { addSpan() } label: { Image(systemName: "plus.circle.fill") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        #if os(iOS)
                        .frame(minWidth: DS.Row.controlTarget, minHeight: DS.Row.controlTarget)
                        #endif
                        .accessibilityLabel("More hours on \(Calendar.current.weekdaySymbols[day])")
                }
            }
            .padding(.leading, DS.Space.l)
        }
        if let notice = BookingSpan.hoursNotice(spans, meetingMinutes: meetingMinutes) {
            Label(notice, systemImage: "exclamationmark.triangle")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("booking.hours.notice.\(day)")
        }
    }

    private func addSpan() {
        let last = spans.last?.end ?? 540
        let start = min(last + 60, 1380)
        guard start + 60 <= 1440 else { return }
        spans.append(BookingSpan(start: start, end: start + 60))
    }
}

private struct ClockPicker: View {
    let title: String
    @Binding var minutes: Int

    var body: some View {
        #if os(macOS)
        DatePicker(title, selection: FiveMinuteGrid.binding(ClockTime.binding($minutes)), displayedComponents: .hourAndMinute)
            .labelsHidden()
        #else
        FiveMinuteTimeWheel(selection: ClockTime.binding($minutes), mode: .hourAndMinuteOnly, style: .compact)
            .fixedSize()
            .accessibilityLabel(title)
        #endif
    }
}

private struct BookingPlacesSection: View {
    @Binding var type: BookingType

    var body: some View {
        Section("Places") {
            toggle("Google Meet", .meet, made: BookingPlace(kind: .meet))
            toggle("Zoom", .zoom, made: BookingPlace(kind: .zoom, url: ""))
            if let zoom = type.place(.zoom) {
                linkField("Zoom link", zoom, kind: .zoom)
            }
            toggle("Phone", .phoneHostCalls, made: BookingPlace(kind: .phoneHostCalls))
            if let phone = type.place(.phoneHostCalls) {
                Picker("Phone", selection: Binding(
                    get: { phone.kind },
                    set: { kind in type.set(kind, to: BookingPlace(kind: kind, phone: phone.phone)) })) {
                    Text("I call them").tag(BookingPlace.Kind.phoneHostCalls)
                    Text("They call me").tag(BookingPlace.Kind.phoneGuestCalls)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("booking.editor.phoneWho")
                if phone.kind == .phoneGuestCalls {
                    TextField("Your number", text: Binding(
                        get: { phone.phone ?? "" },
                        set: { type.set(.phoneGuestCalls, to: BookingPlace(kind: .phoneGuestCalls, phone: $0)) }))
                        .textContentType(.telephoneNumber)
                        #if os(iOS)
                        .keyboardType(.phonePad)
                        #endif
                }
            }
            toggle("In person", .inPerson, made: BookingPlace(kind: .inPerson, address: ""))
            if let place = type.place(.inPerson) {
                TextField("Address", text: Binding(
                    get: { place.address ?? "" },
                    set: { type.set(.inPerson, to: BookingPlace(kind: .inPerson, address: $0)) }), axis: .vertical)
                    .textContentType(.fullStreetAddress)
            }
            toggle("Other link", .link, made: BookingPlace(kind: .link, url: ""))
            if let link = type.place(.link) {
                linkField("Link", link, kind: .link)
            }
        }
    }

    private func toggle(_ title: String, _ kind: BookingPlace.Kind, made: BookingPlace) -> some View {
        let on = type.place(kind) != nil
        let required = on && type.locations.count == 1
        return Toggle(isOn: Binding(get: { on }, set: { type.set(kind, to: $0 ? made : nil) })) {
            if required {
                Label(title, systemImage: "checkmark.circle.fill")
                    .labelStyle(.titleAndIcon)
            } else {
                Text(title)
            }
        }
            .disabled(required)
            .accessibilityHint(required ? "Select another place before turning this one off." : "")
            .accessibilityIdentifier("booking.editor.place.\(kind.placeID)")
    }

    @ViewBuilder private func linkField(_ title: String, _ place: BookingPlace, kind: BookingPlace.Kind) -> some View {
        let text = place.url ?? ""
        let invalid = !text.isEmpty && BookingPlace.httpsURL(text) == nil
        HStack(spacing: DS.Space.s) {
            TextField(title, text: Binding(get: { text }, set: { type.set(kind, to: BookingPlace(kind: kind, url: $0)) }))
                .textContentType(.URL)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif
                .foregroundStyle(invalid ? DS.Palette.danger : Color.primary)
            if text.isEmpty {
                PasteButton(payloadType: String.self) { strings in
                    guard let first = strings.first else { return }
                    Task { @MainActor in type.set(kind, to: BookingPlace(kind: kind, url: first.trimmingCharacters(in: .whitespacesAndNewlines))) }
                }
                .labelStyle(.iconOnly)
                .buttonBorderShape(.capsule)
            }
        }
        if invalid {
            Label("Use a full https:// link", systemImage: "exclamationmark.triangle")
                .font(.callout)
                .foregroundStyle(DS.Palette.danger)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("booking.editor.place.\(kind.placeID).notice")
        }
    }
}

struct BookingZonePicker: View {
    @Binding var selection: String
    let title: String
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private static let zones: [String] = (TimeZone.knownTimeZoneIdentifiers.filter { $0.contains("/") } + ["UTC"])
        .sorted { BookingText.city($0) < BookingText.city($1) }

    var body: some View {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        let shown = query.isEmpty ? Self.zones : Self.zones.filter {
            $0.lowercased().contains(query) || BookingText.city($0).lowercased().contains(query)
        }
        List(shown, id: \.self) { zone in
            Button {
                selection = zone
                dismiss()
            } label: {
                HStack {
                    Text(BookingText.city(zone)).foregroundStyle(.primary)
                    Spacer()
                    if zone == selection {
                        Image(systemName: "checkmark").foregroundStyle(DS.Palette.accent).accessibilityHidden(true)
                    }
                }
                #if os(iOS)
                .frame(minHeight: DS.Row.minHeight)
                #endif
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(zone == selection ? .isSelected : [])
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        .readableColumn()
        #endif
        .overlay {
            if shown.isEmpty {
                ContentUnavailableView.search(text: search)
                    .accessibilityIdentifier("booking.zone.noMatches")
            }
        }
        .searchable(text: $search, prompt: "Search by city or region")
        .navigationTitle(title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

enum BookingText {
    static let notices = [0, 60, 120, 240, 720, 1440, 2880, 10_080]
    static let horizons = [7, 14, 30, 60, 90]
    static let buffers = [0, 5, 10, 15, 30, 60]

    static func notice(_ minutes: Int) -> String {
        switch minutes {
        case 0: "None"
        case 10_080: "1 week"
        case let m where m % 1440 == 0: m == 1440 ? "1 day" : "\(m / 1440) days"
        default: DS.duration(minutes: Double(minutes))
        }
    }

    static func horizon(_ days: Int) -> String {
        switch days {
        case 7: "1 week"
        case 14: "2 weeks"
        default: "\(days) days"
        }
    }

    static func buffer(_ minutes: Int) -> String { minutes == 0 ? "None" : DS.duration(minutes: Double(minutes)) }

    static func city(_ zone: String) -> String {
        (zone.split(separator: "/").last.map(String.init) ?? zone).replacingOccurrences(of: "_", with: " ")
    }

    static func weekdayOrder(_ calendar: Calendar = .current) -> [Int] {
        (0..<7).map { (calendar.firstWeekday - 1 + $0) % 7 }
    }

    static func hoursSummary(_ hours: [[BookingSpan]], calendar: Calendar = .current) -> String {
        let open = weekdayOrder(calendar).filter { !hours[$0].isEmpty }
        guard let first = open.first else { return "Off" }
        let symbols = calendar.shortWeekdaySymbols
        let same = open.allSatisfy { hours[$0] == hours[first] }
        let days: String = {
            let positions = open.compactMap { weekdayOrder(calendar).firstIndex(of: $0) }
            let consecutive = positions.count > 2 && positions.last! - positions.first! == positions.count - 1
            if consecutive { return "\(symbols[open.first!])–\(symbols[open.last!])" }
            return open.map { symbols[$0] }.joined(separator: ", ")
        }()
        guard same else { return days }
        let spans = hours[first].map { span in
            TimeRangeText.compact(ClockTime.date(minutes: span.start, calendar: calendar),
                                  ClockTime.date(minutes: min(span.end, 1439), calendar: calendar), calendar: calendar)
        }
        return "\(days), \(spans.joined(separator: ", "))"
    }
}

struct BookingLinkItem: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(exporting: { (item: BookingLinkItem) -> URL in
            Task { @MainActor in BookingCenter.shared.shared(item.url) }
            return item.url
        })
    }
}

struct BookingShareButton: View {
    @ObservedObject private var center = BookingCenter.shared
    @ObservedObject private var account = BananaAccount.shared
    #if os(iOS)
    @State private var anchor: ShareAnchor = {
        let anchor = ShareAnchor()
        anchor.identifier = "booking.share"
        return anchor
    }()
    #endif

    var body: some View {
        if center.isAvailable, let url = center.shareURL {
            #if os(iOS)
            Button {
                anchor.share(url) { center.shared(url) }
            } label: {
                Label("Share booking link", systemImage: "square.and.arrow.up")
            }
            .background { ShareAnchorView(anchor: anchor) }
            .accessibilityIdentifier("booking.share")
            #else
            ShareLink(item: BookingLinkItem(url: url), subject: Text("Book a time"),
                      preview: SharePreview("Book a time")) {
                Label("Share booking link", systemImage: "square.and.arrow.up")
            }
            .help("Share booking link (\u{21E7}\u{2318}L copies it)")
            .accessibilityIdentifier("booking.share")
            #endif
        }
    }
}

#if os(iOS)
@MainActor
final class ShareAnchor {
    var frame: CGRect = .zero

    func share(_ url: URL, completed: @escaping @MainActor () -> Void = {}) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.filter { $0.activationState == .foregroundActive }.flatMap(\.windows) + scenes.flatMap(\.windows)
        guard let window = windows.first(where: \.isKeyWindow) ?? windows.first, var top = window.rootViewController else { return }
        while let shown = top.presentedViewController { top = shown }
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        sheet.completionWithItemsHandler = { _, done, _, _ in
            guard done else { return }
            Task { @MainActor in completed() }
        }
        if let popover = sheet.popoverPresentationController {
            if let item = identifier.flatMap({ Self.barItem($0, in: window) }) {
                popover.sourceItem = item
            } else {
                popover.sourceView = window
                popover.sourceRect = frame == .zero
                    ? CGRect(x: window.bounds.maxX - 60, y: window.safeAreaInsets.top + 20, width: 1, height: 1)
                    : window.convert(frame, from: nil)
            }
        }
        top.present(sheet, animated: true)
    }

    var identifier: String?

    private static func barItem(_ id: String, in view: UIView) -> UIBarButtonItem? {
        if let bar = view as? UINavigationBar {
            for navigationItem in bar.items ?? [] {
                let items = (navigationItem.leftBarButtonItems ?? []) + (navigationItem.rightBarButtonItems ?? [])
                    + navigationItem.trailingItemGroups.flatMap(\.barButtonItems)
                    + navigationItem.leadingItemGroups.flatMap(\.barButtonItems)
                    + navigationItem.centerItemGroups.flatMap(\.barButtonItems)
                if let match = items.first(where: { $0.accessibilityIdentifier == id }) { return match }
            }
        }
        for child in view.subviews { if let match = barItem(id, in: child) { return match } }
        return nil
    }
}

private struct ShareAnchorView: View {
    let anchor: ShareAnchor

    var body: some View {
        Color.clear
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { anchor.frame = $0 }
    }
}
#endif

struct CopyBookingLinkButton: View {
    @ObservedObject private var center = BookingCenter.shared
    @ObservedObject private var account = BananaAccount.shared
    var confirm = true
    var label = "Copy booking link"
    @State private var copied = false

    var body: some View {
        if center.isAvailable, center.shareURL != nil {
            Button {
                center.copyLink(confirm: confirm)
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            } label: {
                Label(copied ? "Copied" : label, systemImage: copied ? "checkmark" : "link")
            }
            .accessibilityIdentifier("booking.copyLink")
        }
    }
}
