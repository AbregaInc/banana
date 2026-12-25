#if os(macOS)
import AppKit
import SwiftUI

struct MacEventInspectorView: View {
    let meeting: MeetingInfo
    @Environment(\.weekSmartStore) private var smartRef
    @ObservedObject private var nav = MacNavigator.shared

    private struct LoadKey: Equatable {
        let meetingID: String
        let attempt: Int
    }

    @State private var loader = EventDetailLoadTracker<GoogleCalendarEvent>()
    @State private var loadAttempt = 0
    @State private var notesText: AttributedString?
    private var details: GoogleCalendarEvent? { loader.details }
    private var loadState: DetailsLoadState { loader.loadState }
    private var canEdit: Bool { DetailsLoadState.canEdit(detailsCanEditPersonal: details?.canEditPersonal) }
    @State private var editingGoogle = false
    #if BANANA_MODULE_NOTES && BANANA_FEATURE_VOICE
    @ObservedObject private var noteStore = VoiceNoteStore.shared
    #endif
    #if BANANA_AI && BANANA_MODULE_NOTES && BANANA_FEATURE_VOICE
    @State private var askingMeetingNote: VoiceNote?
    #endif

    @State private var rsvpSelection = EventRSVPSelectionState()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.l) {
                Text(meeting.title)
                    .font(.system(size: 17, weight: .semibold))
                    .textSelection(.enabled)
                    .accessibilityIdentifier("mac.eventInspector.title")

                VStack(alignment: .leading, spacing: DS.Space.s) {
                    infoRow("clock") {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(meeting.start.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                            Text(meeting.isAllDay
                                 ? AllDayEvents.timeText(from: meeting.start, to: meeting.end)
                                 : TimeRangeText.compact(meeting.start, meeting.end))
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let address = meeting.address, !address.isEmpty,
                       meeting.hasPhysicalLocation || meeting.hasDialInLocation || meeting.joinURL == nil {
                        infoRow(meeting.hasDialInLocation ? "phone" : "mappin.and.ellipse") {
                            VStack(alignment: .leading, spacing: DS.Space.xs) {
                                Text(address).foregroundStyle(.secondary).textSelection(.enabled)
                                if meeting.hasPhysicalLocation { DirectionsButton(meeting: meeting) }
                            }
                        }
                    }
                    if let calendarTitle = details?.calendarTitle {
                        infoRow("calendar") {
                            Text(calendarTitle).foregroundStyle(.secondary)
                        }
                    }
                    if let repeats = details?.recurrence.detailLine(start: meeting.start) {
                        infoRow("repeat") {
                            Text(repeats).foregroundStyle(.secondary)
                        }
                    }
                    if meeting.showsAsFree {
                        infoRow("circle.dashed") {
                            Text("Shown as free").foregroundStyle(.secondary)
                        }
                    }
                    if let busyOn = GoogleCalendarService.shared.busyOnLine(meeting) {
                        infoRow("calendar.badge.clock") {
                            Text(busyOn).foregroundStyle(.secondary)
                        }
                    }
                }
                .font(.system(size: 13))

                if let joinURL = meeting.joinURL {
                    Link(destination: joinURL) {
                        Label(meeting.platform.map { "Join \($0.label)" } ?? "Join meeting",
                              systemImage: "video.fill")
                    }
                    .buttonStyle(.primaryPage)
                }

                if meeting.myResponse != nil || rsvpSelection.hasSelection {
                    rsvpRow
                }

                GettingThereView(meeting: meeting)
                    .font(.system(size: 13))

                detailsStatus

                if let attendees = details?.attendees, !attendees.isEmpty {
                    section("Guests · \(attendees.count)") {
                        VStack(alignment: .leading, spacing: DS.Space.s - 2) {
                            ForEach(attendees) { attendee in
                                HStack(spacing: DS.Space.s) {
                                    statusIcon(attendee.responseStatus)
                                    #if os(macOS) && BANANA_UNRELEASED
                                    EntityNameButton(reference: .guest(email: attendee.email, name: attendee.displayName, organizer: attendee.isOrganizer, response: attendee.responseStatus)) {
                                        Text(attendee.displayName ?? attendee.email)
                                        .font(.system(size: 13))
                                        .lineLimit(1)
                                    }
                                    #else
                                    Text(attendee.displayName ?? attendee.email)
                                        .font(.system(size: 13))
                                        .lineLimit(1)
                                        .textSelection(.enabled)
                                    #endif
                                    if attendee.isOrganizer {
                                        Text("Organizer").font(.caption).foregroundStyle(DS.Palette.quietText)
                                    }
                                    if attendee.isCurrentUser {
                                        Text("You").font(.caption).foregroundStyle(DS.Palette.quietText)
                                    }
                                }
                            }
                        }
                    }
                }
                if let notesText {
                    section("Notes") {
                        Text(notesText)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                #if BANANA_MODULE_NOTES && BANANA_FEATURE_VOICE
                section("Meeting notes") {
                    let recording = noteStore.isRecording
                    Button {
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
                    .buttonStyle(.secondary)
                    .accessibilityIdentifier(recording ? "event.meeting.stop" : "event.meeting.record")

                    ForEach(noteStore.notes(forEventID: meeting.id)) { note in
                        HStack(spacing: DS.Space.s) {
                            Button {
                                AssistantWorkspace.open(.notes, itemID: "note:\(note.id.uuidString)")
                            } label: {
                                HStack(spacing: DS.Space.xs) {
                                    Text(note.displayTitle)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Spacer(minLength: 0)
                                    Image(systemName: "chevron.right")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.primary)
                            #if BANANA_AI
                            Button { askingMeetingNote = note } label: {
                                Label("Ask Banana", systemImage: "sparkle")
                            }
                            .buttonStyle(.inline)
                            .fixedSize()
                            #endif
                        }
                    }
                }
                #endif
                HStack(spacing: DS.Space.m) {
                    if canEdit {
                        Button("Edit event") { editingGoogle = true }
                            .buttonStyle(.secondary)
                            .accessibilityIdentifier("mac.eventInspector.edit")
                    }
                    if let link = details?.htmlLink {
                        Link(destination: link) {
                            Label("Open in Google Calendar", systemImage: "arrow.up.forward")
                        }
                        .buttonStyle(.inline)
                    }
                }
                Spacer()
            }
            .padding(DS.Space.l)
            .frame(maxWidth: .infinity, minHeight: 300, alignment: .topLeading)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: meeting.id) { rsvpSelection.reset() }
        .task(id: LoadKey(meetingID: meeting.id, attempt: loadAttempt)) { await reload() }
        .sheet(isPresented: $editingGoogle) {
            GoogleCalendarEventView(meeting: meeting) {
                Task {
                    await smartRef.store?.refreshAgenda()
                    await OccurrenceStore.shared.recompute()
                    nav.closeDetails(clearSelection: true)
                }
            }
        }
        #if BANANA_AI && BANANA_MODULE_NOTES && BANANA_FEATURE_VOICE
        .sheet(item: $askingMeetingNote) { note in
            AssistantView(showsDoneButton: true, initialNoteID: note.id, initialNoteTitle: note.displayHeader)
                .frame(minWidth: 460, minHeight: 520)
        }
        #endif
    }

    @ViewBuilder private var detailsStatus: some View {
        switch loadState {
        case .loaded:
            EmptyView()
        case .loading:
            HStack(spacing: DS.Space.s) {
                ProgressView()
                    .controlSize(.small)
                Text("Loading details\u{2026}")
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 13))
            .accessibilityIdentifier("mac.eventInspector.loading")
        case .failed(let message):
            VStack(alignment: .leading, spacing: DS.Space.s) {
                Label {
                    Text(message)
                        .foregroundStyle(DS.Palette.danger)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(DS.Palette.danger)
                }
                .font(.system(size: 13))
                Button("Retry") { loadAttempt += 1 }
                    .buttonStyle(.inline)
                    .accessibilityIdentifier("mac.eventInspector.retry")
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("mac.eventInspector.loadError")
        }
    }

    private var rsvpRow: some View {
        HStack(spacing: DS.Space.m) {
            Text("Going?").font(.system(size: 13, weight: .medium))
            Spacer(minLength: DS.Space.s)
            HStack(spacing: DS.Space.xs) {
                rsvpButton("Yes", .accepted)
                rsvpButton("No", .declined)
                rsvpButton("Maybe", .tentative)
            }
        }
    }

    private func rsvpButton(_ title: String, _ rsvp: GoogleCalendarRSVP) -> some View {
        let selected = rsvpSelection.isSelected(rsvp, fallback: meeting.myResponse)
        return Button {
            guard !rsvpSelection.isPending else { return }
            let snapshot = rsvpSelection.begin(rsvp)
            Task {
                let succeeded = await MacCommandCenter.shared.reply(to: meeting, with: rsvp)
                if succeeded {
                    rsvpSelection.confirm(snapshot)
                } else {
                    rsvpSelection.rollback(to: snapshot)
                }
            }
        } label: {
            Text(title).fontWeight(selected ? .semibold : .regular)
        }
        .buttonStyle(.secondarySmall)
        .tint(selected ? DS.Palette.accent : .secondary)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .disabled(rsvpSelection.isPending || (rsvp == .declined && rsvpSelection.declined))
        .help("Reply \(title) (E then \(title.prefix(1)))")
    }

    private func infoRow(_ symbol: String, @ViewBuilder content: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.m) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 16)
            content()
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

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            Text(title.uppercased())
                .font(DS.Typeface.eyebrow)
                .tracking(DS.Typeface.eyebrowTracking)
                .foregroundStyle(DS.Palette.quietText)
            content()
        }
    }
}
#endif
