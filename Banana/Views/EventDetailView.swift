#if os(iOS)
import SwiftUI

struct EventDetailView: View {
    let meeting: MeetingInfo
    var onChange: (() -> Void)? = nil
    var close: (() -> Void)? = nil
    private var usesWorkspaceLayout: Bool { close != nil }
    @ScaledMetric(relativeTo: .subheadline) private var inspectorIconWidth: CGFloat = 18

    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var smart: SmartScheduleStore
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    private struct LoadKey: Equatable {
        let meetingID: String
        let attempt: Int
    }

    @State private var loader = EventDetailLoadTracker<GoogleCalendarEvent>()
    @State private var loadAttempt = 0
    @State private var notesText: AttributedString?
    private var details: GoogleCalendarEvent? { loader.details }
    private var loadState: DetailsLoadState { loader.loadState }
    @State private var editing = false
    #if BANANA_AI
    @State private var asking = false
    #endif
    #if BANANA_MODULE_NOTES && BANANA_FEATURE_VOICE
    @ObservedObject private var noteStore = VoiceNoteStore.shared
    #endif
    #if BANANA_AI && BANANA_MODULE_NOTES && BANANA_FEATURE_VOICE
    @State private var askingMeetingNote: VoiceNote?
    #endif
    @State private var askDirections = false
    @State private var reply: MeetingResponse?
    @State private var declined = false
    @State private var replyError: String?

    private func finish() {
        if let close { close() } else { dismiss() }
    }

    private var calendarDot: Color {
        (details?.calendarColorHex ?? meeting.calendarID.flatMap { smart.calendarColorHex[$0] })
            .map { calendarTint($0) } ?? .secondary
    }

    var body: some View {
        Group {
            if usesWorkspaceLayout {
                VStack(spacing: 0) {
                    panelBar
                    Divider()
                    inspectorPage
                }
                .background(DS.Palette.card)
            } else {
                NavigationStack {
                    VerticalBarAware { verticalBar in
                        let titleInBar = SideBarControls.titleRowInBar(verticalBar: verticalBar,
                                                                       accessibilityText: typeSize.isAccessibilitySize)
                        page(titleInBar: titleInBar)
                            .navigationTitle(titleInBar ? meeting.title : "")
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar {
                                SheetClose { finish() }
                                if canEdit {
                                    ToolbarItem(placement: .primaryAction) {
                                        Button("Edit") { editing = true }
                                            .accessibilityIdentifier("eventDetail.edit")
                                    }
                                    .sideBarRole(.main)
                                }
                            }
                    }
                }
            }
        }
        .task(id: LoadKey(meetingID: meeting.id, attempt: loadAttempt)) { await reload() }
        #if BANANA_AI
        .sheet(isPresented: $asking) {
            AssistantView(showsDoneButton: true, initialEventContext: meeting)
        }
        #endif
        #if BANANA_AI && BANANA_MODULE_NOTES && BANANA_FEATURE_VOICE
        .sheet(item: $askingMeetingNote) { note in
            AssistantView(showsDoneButton: true, initialNoteID: note.id, initialNoteTitle: note.displayHeader)
        }
        #endif
        .sheet(isPresented: $editing) {
            GoogleCalendarEventView(meeting: meeting) {
                onChange?()
                finish()
            }
        }
        .confirmationDialog("Open directions in", isPresented: $askDirections, titleVisibility: .visible) {
            Button("Apple Maps") { settings.mapsProvider = .apple; openDirections(.apple) }
            Button("Google Maps") { settings.mapsProvider = .google; openDirections(.google) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Pick your maps app. You can change this later in Settings.")
        }
    }

    private var canEdit: Bool { DetailsLoadState.canEdit(detailsCanEditPersonal: details?.canEditPersonal) }

    private func page(titleInBar: Bool) -> some View {
        List {
            Section { header(titleInBar: titleInBar) }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: DS.Space.s, leading: DS.Space.xs, bottom: DS.Space.s, trailing: DS.Space.xs))
            if meeting.joinURL != nil || meeting.hasPhysicalLocation {
                Section { primaryAction }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
            }
            facts
            #if BANANA_AI
            if !meeting.isAvailabilityOnly {
                Section { askAction }
            }
            #endif
            if meeting.myResponse != nil || reply != nil { rsvp }
            GettingThereView(meeting: meeting, style: .form)
            detailsStatus
            guests
            meetingNotesSection
            notes
            if let link = details?.htmlLink {
                Section {
                    Link(destination: link) {
                        Label("Open in Google Calendar", systemImage: "arrow.up.forward")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(.compact)
    }

    private var inspectorPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.l) {
                Text(meeting.title)
                    .font(.title3.weight(.semibold))
                    .textSelection(.enabled)
                    .accessibilityAddTraits(.isHeader)

                VStack(alignment: .leading, spacing: DS.Space.m) {
                    inspectorRow("clock") { eventTime }
                    if let calendar = details?.calendarTitle {
                        inspectorRow("calendar") { Text(calendar) }
                    }
                    factRows
                }
                .font(.subheadline)

                if meeting.joinURL != nil || meeting.hasPhysicalLocation || showsAskAction {
                    VStack(alignment: .leading, spacing: 0) {
                        primaryAction
                        #if BANANA_AI
                        if showsAskAction { askAction.buttonStyle(.inline) }
                        #endif
                    }
                    .font(.subheadline)
                }

                if meeting.myResponse != nil || reply != nil {
                    Divider()
                    rsvpRow
                    rsvpError
                }

                GettingThereView(meeting: meeting)
                    .font(.subheadline)
                detailsStatus
                guests
                meetingNotesInspectorSection
                notes
                if let link = details?.htmlLink {
                    Link(destination: link) {
                        Label("Open in Google Calendar", systemImage: "arrow.up.forward")
                    }
                    .font(.subheadline)
                }
            }
            .padding(DS.Space.l)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var showsAskAction: Bool {
        #if BANANA_AI
        !meeting.isAvailabilityOnly
        #else
        false
        #endif
    }

    #if BANANA_AI
    private var askAction: some View {
        Button { asking = true } label: {
            Label("Ask about this event", systemImage: "sparkle")
                .frame(minHeight: usesWorkspaceLayout ? DS.Row.minHeight : nil)
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier("eventDetail.ask")
    }
    #endif

    private var panelBar: some View {
        HStack(spacing: DS.Space.xs) {
            Text("Details").font(.headline).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if canEdit { editAction.padding(.horizontal, DS.Space.s) }
            Button(role: .close) { finish() } label: {
                Label("Close", systemImage: "xmark")
                    .labelStyle(.iconOnly)
                    .frame(width: DS.Row.minHeight, height: DS.Row.minHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("sheet.close")
        }
        .padding(.horizontal, DS.Space.m)
        .padding(.vertical, DS.Space.s)
    }

    private var editAction: some View {
        Button { editing = true } label: {
            Text("Edit")
                .frame(minHeight: usesWorkspaceLayout ? DS.Row.minHeight : nil)
                .contentShape(Rectangle())
        }
        .buttonStyle(.inline)
        .accessibilityIdentifier("eventDetail.edit")
    }

    private func header(titleInBar: Bool) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            if let calendar = details?.calendarTitle {
                HStack(spacing: DS.Space.xs + 2) {
                    Circle().fill(calendarDot).frame(width: 8, height: 8)
                    Text(calendar)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            if !titleInBar {
                Text(meeting.title)
                    .font(.title2.bold())
                    .textSelection(.enabled)
            }
            eventTime.font(.body)
        }
    }

    private var eventTime: some View {
        VStack(alignment: .leading, spacing: DS.Space.hair) {
            Text(meeting.start.formatted(.dateTime.weekday(.wide).month(.wide).day()))
            Text(meeting.isAllDay
                 ? AllDayEvents.timeText(from: meeting.start, to: meeting.end)
                 : Self.timeText(meeting.start, meeting.end ?? meeting.start))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("eventDetail.time")
    }

    static func timeText(_ start: Date, _ end: Date, zone: TimeZone = .current) -> String {
        guard zone.secondsFromGMT(for: start) != zone.secondsFromGMT(for: end),
              let startZone = zone.abbreviation(for: start),
              let endZone = zone.abbreviation(for: end) else {
            return TimeRangeText.compact(start, end)
        }
        let clock = Date.FormatStyle(date: .omitted, time: .shortened, timeZone: zone)
        return "\(start.formatted(clock)) \(startZone) \u{2013} \(end.formatted(clock)) \(endZone)"
    }

    @ViewBuilder private var primaryAction: some View {
        if let url = meeting.joinURL {
            Button { openURL(url) } label: {
                Label(meeting.platform.map { "Join \($0.label)" } ?? "Join meeting", systemImage: "video.fill")
                    .frame(minHeight: usesWorkspaceLayout ? DS.Row.minHeight : nil)
            }
            .buttonStyle(usesWorkspaceLayout ? .primary : .primaryPage)
            .contextMenu {
                Button { UIPasteboard.general.url = url } label: {
                    Label("Copy link", systemImage: "doc.on.doc")
                }
            }
            .accessibilityIdentifier("eventDetail.join")
        } else if meeting.hasPhysicalLocation, !usesWorkspaceLayout || Self.place(meeting.address) == nil {
            Button { directions() } label: {
                Label("Directions", systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                    .frame(minHeight: usesWorkspaceLayout ? DS.Row.minHeight : nil)
            }
            .buttonStyle(usesWorkspaceLayout ? .primary : .primaryPage)
            .accessibilityIdentifier("eventDetail.directions")
        }
    }

    @ViewBuilder private var facts: some View {
        if Self.place(meeting.address) != nil || details?.recurrence.detailLine(start: meeting.start) != nil
            || meeting.showsAsFree || GoogleCalendarService.shared.busyOnLine(meeting) != nil {
            Section { factRows }
        }
    }

    @ViewBuilder private var factRows: some View {
        if meeting.hasDialInLocation, let number = meeting.address {
            row("phone", title: number)
                .textSelection(.enabled)
                .accessibilityIdentifier("eventDetail.location")
                .contextMenu {
                    Button { UIPasteboard.general.string = number } label: {
                        Label("Copy number", systemImage: "doc.on.doc")
                    }
                }
        } else if let place = Self.place(meeting.address) {
            Button { directions() } label: {
                row("mappin", title: place.name, detail: place.rest, opens: true)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("eventDetail.location")
            .contextMenu {
                Button { UIPasteboard.general.string = meeting.address } label: {
                    Label("Copy address", systemImage: "doc.on.doc")
                }
            }
        }
        if let repeats = details?.recurrence.detailLine(start: meeting.start) {
            row("repeat", title: repeats)
                .accessibilityIdentifier("eventDetail.repeats")
        }
        if meeting.showsAsFree {
            row("circle.dashed", title: "Shown as free")
        }
        if let busyOn = GoogleCalendarService.shared.busyOnLine(meeting) {
            row("calendar.badge.clock", title: busyOn)
                .accessibilityIdentifier("eventDetail.busyOn")
        }
    }

    static func place(_ address: String?) -> (name: String, rest: String?)? {
        guard let address = address?.trimmingCharacters(in: .whitespacesAndNewlines), !address.isEmpty else { return nil }
        guard let comma = address.range(of: ", "), address.first?.isNumber == false else { return (address, nil) }
        let rest = String(address[comma.upperBound...])
        return (String(address[..<comma.lowerBound]), rest.isEmpty ? nil : rest)
    }

    private var rsvp: some View {
        Section { rsvpRow } footer: { rsvpError }
    }

    private var rsvpRow: some View {
        let current = reply ?? meeting.myResponse
        return ViewThatFits(in: .horizontal) {
            HStack {
                Text("Going?")
                Spacer(minLength: DS.Space.s)
                rsvpActions(current)
            }
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                Text("Going?")
                rsvpActions(current)
            }
        }
        .font(usesWorkspaceLayout ? .subheadline : .body)
    }

    private func rsvpActions(_ current: MeetingResponse?) -> some View {
        HStack(spacing: DS.Space.s) {
            rsvpButton("Yes", .accepted, response: .accepted, current: current)
            declineButton
            rsvpButton("Maybe", .tentative, response: .tentative, current: current)
        }
        .buttonStyle(.borderless)
    }

    @ViewBuilder private var rsvpError: some View {
        if let replyError {
            Text(replyError).foregroundStyle(DS.Palette.danger)
        }
    }

    private var declineButton: some View {
        Button {
            let previousReply = reply
            declined = true
            reply = nil
            replyError = nil
            Task { await decline(restoring: previousReply) }
        } label: {
            rsvpLabel("No", selected: declined)
        }
        .buttonStyle(usesWorkspaceLayout ? .inline : .secondarySmall)
        .tint(declined ? DS.Palette.accent : .primary)
        .disabled(declined)
        .accessibilityIdentifier("event.rsvp.no")
    }

    private func rsvpButton(_ title: String, _ rsvp: GoogleCalendarRSVP, response: MeetingResponse?,
                            current: MeetingResponse?) -> some View {
        let selected = !declined && response != nil && response == current
        return Button {
            declined = false
            if let response { reply = response }
            Task { await respond(rsvp) }
        } label: {
            rsvpLabel(title, selected: selected)
        }
        .buttonStyle(usesWorkspaceLayout ? .inline : .secondarySmall)
        .tint(selected ? DS.Palette.accent : .primary)
    }

    @ViewBuilder private func rsvpLabel(_ title: String, selected: Bool) -> some View {
        if usesWorkspaceLayout {
            Text(title)
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? DS.Palette.accent : Color.primary)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, DS.Space.s)
                .padding(.vertical, DS.Space.xs)
                .background((selected ? DS.Palette.accent : Color.primary)
                    .opacity(selected ? DS.Tint.soft : DS.Tint.wash), in: Capsule())
                .frame(minWidth: DS.Row.minHeight, minHeight: DS.Row.minHeight)
                .contentShape(Rectangle())
        } else {
            Text(title)
        }
    }

    @ViewBuilder private var detailsStatus: some View {
        switch loadState {
        case .loaded:
            EmptyView()
        case .loading:
            if usesWorkspaceLayout {
                loadingDetailsRow
                    .font(.subheadline)
            } else {
                Section { loadingDetailsRow }
            }
        case .failed(let message):
            if usesWorkspaceLayout {
                failedDetailsRow(message)
            } else {
                Section { failedDetailsRow(message) }
            }
        }
    }

    private var loadingDetailsRow: some View {
        HStack(spacing: DS.Space.s) {
            ProgressView()
                .controlSize(usesWorkspaceLayout ? .small : .regular)
            Text("Loading details\u{2026}")
                .foregroundStyle(.secondary)
        }
        .accessibilityIdentifier("eventDetail.loading")
    }

    private func failedDetailsRow(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            Label {
                Text(message)
                    .foregroundStyle(DS.Palette.danger)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(DS.Palette.danger)
            }
            .font(.subheadline)
            if usesWorkspaceLayout {
                Button("Retry") { loadAttempt += 1 }
                    .buttonStyle(.inline)
                    .accessibilityIdentifier("eventDetail.retry")
            } else {
                Button("Retry") { loadAttempt += 1 }
                    .accessibilityIdentifier("eventDetail.retry")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("eventDetail.loadError")
    }

    @ViewBuilder private var guests: some View {
        if let attendees = details?.attendees, !attendees.isEmpty {
            detailSection("Guests \u{00B7} \(attendees.count)") {
                ForEach(attendees) { attendee in
                    HStack(spacing: DS.Space.s) {
                        statusIcon(attendee.responseStatus)
                        Text(attendee.displayName ?? attendee.email)
                            .lineLimit(1)
                        if attendee.isOrganizer {
                            Text("Organizer").font(.caption).foregroundStyle(DS.Palette.quietText)
                        }
                        if attendee.isCurrentUser {
                            Text("You").font(.caption).foregroundStyle(DS.Palette.quietText)
                        }
                    }
                    .font(.subheadline)
                }
            }
        }
    }

    @ViewBuilder private var meetingNotesSection: some View {
        #if BANANA_MODULE_NOTES && BANANA_FEATURE_VOICE
        let linked = noteStore.notes(forEventID: meeting.id)
        detailSection("Meeting notes") {
            meetingRecordButton
            ForEach(linked) { note in
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    Button {
                        AssistantWorkspace.open(.notes, itemID: "note:\(note.id.uuidString)")
                    } label: {
                        HStack {
                            Text(note.displayTitle)
                                .lineLimit(2)
                                .foregroundStyle(.primary)
                            Spacer(minLength: DS.Space.s)
                            RowChevron()
                        }
                    }
                    #if BANANA_AI
                    Button { askingMeetingNote = note } label: {
                        Label("Ask Banana about this note", systemImage: "sparkle")
                            .font(.subheadline)
                    }
                    .buttonStyle(.borderless)
                    #endif
                }
            }
        }
        #endif
    }

    @ViewBuilder private var meetingNotesInspectorSection: some View {
        #if BANANA_MODULE_NOTES && BANANA_FEATURE_VOICE
        let linked = noteStore.notes(forEventID: meeting.id)
        detailSection("Meeting notes") {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                meetingRecordButton
                ForEach(linked) { note in
                    HStack(spacing: DS.Space.xs) {
                        Button {
                            AssistantWorkspace.open(.notes, itemID: "note:\(note.id.uuidString)")
                        } label: {
                            Text(note.displayTitle)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.primary)
                        #if BANANA_AI
                        Button { askingMeetingNote = note } label: {
                            Image(systemName: "sparkle")
                        }
                        .accessibilityLabel("Ask Banana about note")
                        .buttonStyle(.inline)
                        .fixedSize()
                        #endif
                    }
                }
            }
        }
        #endif
    }

    #if BANANA_MODULE_NOTES && BANANA_FEATURE_VOICE
    private var meetingRecordButton: some View {
        let recording = noteStore.isRecording
        return Button {
            if recording {
                noteStore.finishCapture()
            } else {
                let names = details?.attendees.map { $0.displayName ?? $0.email }
                noteStore.beginMeetingCapture(for: meeting, attendees: names)
            }
        } label: {
            Label(
                recording ? "Stop recording" : "Record meeting",
                systemImage: recording ? "stop.circle.fill" : "mic.circle.fill"
            )
            .foregroundStyle(recording ? .red : DS.Palette.accent)
        }
        .accessibilityIdentifier(recording ? "event.meeting.stop" : "event.meeting.record")
    }
    #endif

    @ViewBuilder private var notes: some View {
        if let notesText {
            detailSection("Notes") {
                Text(notesText)
                    .font(.subheadline)
                    .textSelection(.enabled)
            }
        }
    }

    @ViewBuilder private func detailSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        if usesWorkspaceLayout {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                content()
            }
        } else {
            Section(title, content: content)
        }
    }

    @ViewBuilder private func row(_ symbol: String, title: String, detail: String? = nil, opens: Bool = false) -> some View {
        if usesWorkspaceLayout {
            inspectorRow(symbol) {
                VStack(alignment: .leading, spacing: DS.Space.hair) {
                    Text(title).foregroundStyle(opens ? DS.Palette.accent : .primary)
                    if let detail { Text(detail).foregroundStyle(.secondary) }
                }
            }
            .frame(minHeight: opens ? DS.Row.minHeight : nil, alignment: .topLeading)
            .contentShape(Rectangle())
        } else {
            HStack(spacing: DS.Space.m) {
                IconTile(systemImage: symbol, tint: DS.Palette.accent, style: .soft)
                VStack(alignment: .leading, spacing: DS.Space.hair) {
                    Text(title).foregroundStyle(.primary).lineLimit(2)
                    if let detail {
                        Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer(minLength: DS.Space.s)
                if opens { RowChevron() }
            }
            .contentShape(Rectangle())
        }
    }

    private func inspectorRow<Content: View>(_ symbol: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
                .frame(width: inspectorIconWidth)
                .accessibilityHidden(true)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func statusIcon(_ status: String?) -> some View {
        switch status {
        case "accepted":
            Image(systemName: "checkmark.circle.fill").foregroundStyle(DS.Palette.success)
        case "declined":
            Image(systemName: "xmark.circle.fill").foregroundStyle(DS.Palette.danger)
        case "tentative":
            Image(systemName: "questionmark.circle.fill").foregroundStyle(DS.Palette.warning)
        default:
            Image(systemName: "circle").foregroundStyle(.secondary)
        }
    }

    private func directions() {
        if let provider = settings.mapsProvider { openDirections(provider) } else { askDirections = true }
    }

    private func openDirections(_ provider: MapsProvider) {
        if let url = provider.directionsURL(for: meeting) { openURL(url) }
    }

    private func respond(_ rsvp: GoogleCalendarRSVP) async {
        do {
            try await InvitationReply.send(rsvp, to: meeting)
            replyError = nil
            onChange?()
        } catch {
            reply = nil
            replyError = "Couldn\u{2019}t send your reply: \(error.localizedDescription)"
        }
    }

    private func decline(restoring previousReply: MeetingResponse?) async {
        do {
            try await InvitationReply.decline(meeting)
            replyError = nil
            onChange?()
            try? await Task.sleep(for: .milliseconds(250))
            finish()
        } catch {
            declined = false
            reply = previousReply
            replyError = "Couldn\u{2019}t send your reply: \(error.localizedDescription)"
        }
    }

    private func reload() async {
        loader.beginLoad()
        notesText = nil
        #if DEBUG
        if SmartScheduleStore.isStoreCapture {
            loader.markLoadedWithoutDetails()
            return
        }
        if ProcessInfo.processInfo.arguments.contains("--event-detail-links") {
            notesText = Self.linkified("""
            Agenda: https://docs.example.com/review
            Questions: mailto:sam@example.com
            Run this first: shortcuts://run-shortcut?name=Export
            Or: javascript:alert(document.cookie)
            Settings: prefs:root=General
            """)
            loader.markLoadedWithoutDetails()
            return
        }
        #endif
        do {
            let loaded = try await GoogleCalendarService.shared.event(for: meeting)
            guard !Task.isCancelled else { return }
            loader.finishLoad(loaded)
            notesText = ShowNotes.attributed(loaded.notes)
        } catch {
            loader.failLoad(error, isCancelled: Task.isCancelled)
            if case .failed = loader.loadState {
                notesText = nil
            }
        }
    }

    static func linkified(_ text: String) -> AttributedString {
        ShowNotes.attributed(text) ?? AttributedString()
    }
}
#endif
