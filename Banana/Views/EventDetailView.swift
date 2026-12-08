#if os(iOS)
import SwiftUI

struct EventDetailView: View {
    let meeting: MeetingInfo
    var onChange: (() -> Void)? = nil
    var close: (() -> Void)? = nil

    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var smart: SmartScheduleStore
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    @State private var details: GoogleCalendarEvent?
    @State private var notesText: AttributedString?
    @State private var editing = false
    #if BANANA_AI
    @State private var asking = false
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
            if close != nil {
                VStack(spacing: 0) {
                    panelBar
                    Divider()
                    page
                }
                .background(Color(.systemGroupedBackground))
            } else {
                NavigationStack {
                    page
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            SheetClose { finish() }
                            if canEdit {
                                ToolbarItem(placement: .primaryAction) {
                                    Button("Edit") { editing = true }
                                        .accessibilityIdentifier("eventDetail.edit")
                                }
                            }
                        }
                }
            }
        }
        .task(id: meeting.id) { await reload() }
        #if BANANA_AI
        .sheet(isPresented: $asking) {
            AssistantView(showsDoneButton: true, initialEventContext: meeting)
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

    private var canEdit: Bool { details?.canEditPersonal != false }

    private var page: some View {
        List {
            Section { header }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: DS.Space.xs, bottom: DS.Space.s, trailing: DS.Space.xs))
            if meeting.joinURL != nil || meeting.hasPhysicalLocation {
                Section { primaryAction }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
            }
            facts
            #if BANANA_AI
            if !meeting.isAvailabilityOnly {
                Section {
                    Button { asking = true } label: {
                        Label("Ask about this event", systemImage: "sparkle")
                    }
                    .accessibilityIdentifier("eventDetail.ask")
                }
            }
            #endif
            if meeting.myResponse != nil || reply != nil { rsvp }
            GettingThereView(meeting: meeting, style: .form)
            guests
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

    private var panelBar: some View {
        HStack {
            Button(role: .close) { finish() } label: {
                Label("Close", systemImage: "xmark").labelStyle(.iconOnly)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityIdentifier("sheet.close")
            Text("Details").font(.headline)
            Spacer()
            if canEdit {
                Button("Edit") { editing = true }
                    .buttonStyle(.inline)
                    .accessibilityIdentifier("eventDetail.edit")
            }
        }
        .padding(.horizontal, DS.Space.l)
        .padding(.vertical, DS.Space.m)
    }

    private var header: some View {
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
            Text(meeting.title)
                .font(.title2.bold())
                .textSelection(.enabled)
            VStack(alignment: .leading, spacing: 2) {
                Text(meeting.start.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                Text(meeting.isAllDay
                     ? AllDayEvents.timeText(from: meeting.start, to: meeting.end)
                     : Self.timeText(meeting.start, meeting.end ?? meeting.start))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .font(.body)
        }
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
            }
            .buttonStyle(.primaryPage)
            .contextMenu {
                Button { UIPasteboard.general.url = url } label: {
                    Label("Copy link", systemImage: "doc.on.doc")
                }
            }
            .accessibilityIdentifier("eventDetail.join")
        } else if meeting.hasPhysicalLocation {
            Button { directions() } label: {
                Label("Directions", systemImage: "arrow.triangle.turn.up.right.diamond.fill")
            }
            .buttonStyle(.primaryPage)
            .accessibilityIdentifier("eventDetail.directions")
        }
    }

    @ViewBuilder private var facts: some View {
        let place = Self.place(meeting.address)
        let busyOn = GoogleCalendarService.shared.busyOnLine(meeting)
        if place != nil || details?.recurrence.detailLine(start: meeting.start) != nil || meeting.showsAsFree || busyOn != nil {
            Section {
                if let place {
                    Button { directions() } label: {
                        row("mappin", title: place.name, detail: place.rest, opens: true)
                    }
                    .buttonStyle(.plain)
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
                if let busyOn {
                    row("calendar.badge.clock", title: busyOn)
                        .accessibilityIdentifier("eventDetail.busyOn")
                }
            }
        }
    }

    static func place(_ address: String?) -> (name: String, rest: String?)? {
        guard let address = address?.trimmingCharacters(in: .whitespacesAndNewlines), !address.isEmpty else { return nil }
        guard let comma = address.range(of: ", "), address.first?.isNumber == false else { return (address, nil) }
        let rest = String(address[comma.upperBound...])
        return (String(address[..<comma.lowerBound]), rest.isEmpty ? nil : rest)
    }

    private var rsvp: some View {
        let current = reply ?? meeting.myResponse
        return Section {
            HStack {
                Text("Going?")
                Spacer()
                HStack(spacing: DS.Space.s) {
                    rsvpButton("Yes", .accepted, response: .accepted, current: current)
                    declineButton
                    rsvpButton("Maybe", .tentative, response: .tentative, current: current)
                }
                .buttonStyle(.borderless)
            }
        } footer: {
            if let replyError {
                Text(replyError).foregroundStyle(DS.Palette.danger)
            }
        }
    }

    private var declineButton: some View {
        Button {
            declined = true
            reply = nil
            Task {
                await InvitationReply.decline(meeting)
                onChange?()
                try? await Task.sleep(for: .milliseconds(250))
                finish()
            }
        } label: {
            Text("No")
        }
        .buttonStyle(.secondarySmall)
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
            Text(title)
        }
        .buttonStyle(.secondarySmall)
        .tint(selected ? DS.Palette.accent : .primary)
    }

    @ViewBuilder private var guests: some View {
        if let attendees = details?.attendees, !attendees.isEmpty {
            Section("Guests \u{00B7} \(attendees.count)") {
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

    @ViewBuilder private var notes: some View {
        if let notesText {
            Section("Notes") {
                Text(notesText)
                    .font(.subheadline)
                    .textSelection(.enabled)
            }
        }
    }

    private func row(_ symbol: String, title: String, detail: String? = nil, opens: Bool = false) -> some View {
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

    private func reload() async {
        #if DEBUG
        if SmartScheduleStore.isStoreCapture { return }
        if ProcessInfo.processInfo.arguments.contains("--event-detail-links") {
            notesText = Self.linkified("""
            Agenda: https://docs.example.com/review
            Questions: mailto:sam@example.com
            Run this first: shortcuts://run-shortcut?name=Export
            Or: javascript:alert(document.cookie)
            Settings: prefs:root=General
            """)
            return
        }
        #endif
        guard let loaded = try? await GoogleCalendarService.shared.event(for: meeting) else { return }
        details = loaded
        notesText = ShowNotes.attributed(loaded.notes)
    }

    static func linkified(_ text: String) -> AttributedString {
        ShowNotes.attributed(text) ?? AttributedString()
    }
}
#endif
