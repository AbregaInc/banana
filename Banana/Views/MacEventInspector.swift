#if os(macOS)
import AppKit
import SwiftUI

struct MacEventInspectorView: View {
    let meeting: MeetingInfo
    var preloaded: GoogleCalendarEvent? = nil
    @Environment(\.weekSmartStore) private var smartRef
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var nav = MacNavigator.shared

    @State private var loader = EventDetailLoadTracker<GoogleCalendarEvent>()
    @State private var loadAttempt = 0
    private var details: GoogleCalendarEvent? { loader.details }
    private var loadState: DetailsLoadState { loader.loadState }
    private var notesText: AttributedString? { loader.notesText }
    private var canEdit: Bool { DetailsLoadState.canEdit(detailsCanEditPersonal: details?.canEditPersonal) }
    @State private var editingGoogle = false
    @Environment(\.planEditorPresented) private var planEditorPresented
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
                                Text(address)
                                    .foregroundStyle(.primary)
                                    .textSelection(.enabled)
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
                        Label(meeting.platform.map { "Join \($0.label)" } ?? "Join Meeting",
                              systemImage: "video")
                    }
                    .buttonStyle(.primary)
                }

                if meeting.myResponse != nil || rsvpSelection.hasSelection {
                    Divider()
                    rsvpRow
                }

                GettingThereView(meeting: meeting)
                    .font(.system(size: 13))

                EventDetailStatusView(
                    state: loadState,
                    accessibilityPrefix: "mac.eventInspector",
                    controlSize: .small,
                    loadingFont: .system(size: 13),
                    errorFont: .system(size: 12.5),
                    retryStyle: .automatic,
                    onRetry: { loadAttempt += 1 }
                )

                if let attendees = details?.attendees, !attendees.isEmpty {
                    Divider()
                    section("Guests · \(attendees.count)") {
                        VStack(alignment: .leading, spacing: DS.Space.s - 2) {
                            ForEach(attendees) { attendee in
                                EventAttendeeRow(attendee: attendee) {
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
                                }
                            }
                        }
                    }
                }
                if let notesText {
                    Divider()
                    section("Notes") {
                        Text(notesText)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                #if BANANA_MODULE_NOTES && BANANA_FEATURE_VOICE
                Divider()
                section("Meeting Notes") {
                    EventMeetingCaptureButton(
                        meeting: meeting,
                        attendeeNames: details?.attendees.map { $0.displayName ?? $0.email }
                    )
                    .buttonStyle(.secondary)

                    ForEach(noteStore.notes(forEventID: meeting.id)) { note in
                        HStack(spacing: DS.Space.s) {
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
                                Label("Ask Banana", systemImage: "sparkle")
                            }
                            .buttonStyle(.inline)
                            .fixedSize()
                            #endif
                        }
                    }
                }
                #endif
                Divider()
                HStack(spacing: DS.Space.m) {
                    if canEdit {
                        Button("Edit Event") { editingGoogle = true }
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
        .task(id: EventDetailLoadKey(meetingID: meeting.id, attempt: loadAttempt)) {
            if let preloaded {
                loader.finishLoad(preloaded, notes: ShowNotes.attributed(preloaded.notes))
                return
            }
            await EventDetailLoadTracker<GoogleCalendarEvent>.reload(
                override: debugLoadOverride,
                fetch: { try await GoogleCalendarService.shared.event(for: meeting) },
                notes: { ShowNotes.attributed($0.notes) },
                apply: { $0(&loader) }
            )
        }
        .onChange(of: editingGoogle) { _, active in planEditorPresented?.wrappedValue = active }
        .onDisappear { if editingGoogle { planEditorPresented?.wrappedValue = false } }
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

    private var rsvpRow: some View {
        let current = rsvpSelection.isSelected(.accepted, fallback: meeting.myResponse) ? GoogleCalendarRSVP.accepted
            : rsvpSelection.isSelected(.declined, fallback: meeting.myResponse) ? .declined
            : rsvpSelection.isSelected(.tentative, fallback: meeting.myResponse) ? .tentative : nil
        return HStack(spacing: DS.Space.m) {
            Text("Going?")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            Spacer(minLength: DS.Space.s)
            HStack(spacing: 0) {
                rsvpSegment("Yes", .accepted)
                rsvpDivider(hidden: current == .accepted || current == .declined)
                rsvpSegment("No", .declined)
                rsvpDivider(hidden: current == .declined || current == .tentative)
                rsvpSegment("Maybe", .tentative)
            }
            .frame(width: 174)
            .padding(2)
            .background(
                colorScheme == .dark ? Color.white.opacity(0.08) : Color.primary.opacity(0.07),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.09), lineWidth: 0.5)
            }
        }
    }

    private func rsvpDivider(hidden: Bool) -> some View {
        Rectangle()
            .fill(Color.primary.opacity(hidden ? 0 : (colorScheme == .dark ? 0.18 : 0.14)))
            .frame(width: 0.5, height: 13)
    }

    private func rsvpSegment(_ title: String, _ rsvp: GoogleCalendarRSVP) -> some View {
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
            Text(title)
                .font(.system(size: 12, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.primary : Color.primary.opacity(0.82))
                .frame(maxWidth: .infinity, minHeight: 22)
                .background(
                    selected
                        ? (colorScheme == .dark ? Color.white.opacity(0.20) : Color(nsColor: .controlBackgroundColor))
                        : Color.clear,
                    in: RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                )
                .shadow(color: selected ? Color.black.opacity(0.14) : .clear, radius: 1.5, y: 0.5)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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

    private var debugLoadOverride: EventDetailLoadOverride? {
        #if DEBUG
        if SmartScheduleStore.isStoreCapture {
            return .loadedWithoutDetails()
        }
        #endif
        return nil
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            content()
        }
    }
}
#endif
