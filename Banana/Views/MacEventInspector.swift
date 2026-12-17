#if os(macOS)
import AppKit
import SwiftUI

struct MacEventInspectorView: View {
    let meeting: MeetingInfo
    @Environment(\.weekSmartStore) private var smartRef
    @ObservedObject private var nav = MacNavigator.shared

    @State private var details: GoogleCalendarEvent?
    @State private var notesText: AttributedString?
    @State private var editingGoogle = false
    #if BANANA_MODULE_NOTES && BANANA_FEATURE_VOICE
    @ObservedObject private var noteStore = VoiceNoteStore.shared
    #endif
    #if BANANA_AI && BANANA_MODULE_NOTES && BANANA_FEATURE_VOICE
    @State private var askingMeetingNote: VoiceNote?
    #endif

    @State private var reply: MeetingResponse?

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
                       meeting.hasPhysicalLocation || meeting.joinURL == nil {
                        infoRow("mappin.and.ellipse") {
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

                if meeting.myResponse != nil || reply != nil {
                    rsvpRow
                }

                GettingThereView(meeting: meeting)
                    .font(.system(size: 13))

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
                    if details?.canEditPersonal != false {
                        Button("Edit event") { editingGoogle = true }
                            .buttonStyle(.secondary)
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
        .task(id: meeting.id) { reply = nil; await reload() }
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
        let current = reply ?? meeting.myResponse
        return HStack(spacing: DS.Space.m) {
            Text("Going?").font(.system(size: 13, weight: .medium))
            Spacer(minLength: DS.Space.s)
            HStack(spacing: DS.Space.xs) {
                rsvpButton("Yes", .accepted, response: .accepted, current: current)
                rsvpButton("No", .declined, response: nil, current: current)
                rsvpButton("Maybe", .tentative, response: .tentative, current: current)
            }
        }
    }

    private func rsvpButton(_ title: String, _ rsvp: GoogleCalendarRSVP, response: MeetingResponse?,
                            current: MeetingResponse?) -> some View {
        let selected = response != nil && response == current
        return Button {
            if let response { reply = response }
            MacCommandCenter.shared.perform(.respond(rsvp))
        } label: {
            Text(title).fontWeight(selected ? .semibold : .regular)
        }
        .buttonStyle(.secondarySmall)
        .tint(selected ? DS.Palette.accent : .secondary)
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
        details = nil
        notesText = nil
        guard let loaded = try? await GoogleCalendarService.shared.event(for: meeting) else { return }
        details = loaded
        notesText = ShowNotes.attributed(loaded.notes)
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
