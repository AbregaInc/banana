import SwiftUI

struct EventAttendeeStatusIcon: View {
    let status: String?

    var body: some View {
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
}

enum EventDetailRetryStyle {
    case automatic
    case inline
}

struct EventDetailStatusView: View {
    let state: DetailsLoadState
    let accessibilityPrefix: String
    var controlSize: ControlSize = .small
    var loadingFont: Font? = nil
    var errorFont: Font = .subheadline
    var retryStyle: EventDetailRetryStyle = .inline
    let onRetry: () -> Void

    var body: some View {
        switch state {
        case .loaded:
            EmptyView()
        case .loading:
            HStack(spacing: DS.Space.s) {
                ProgressView()
                    .controlSize(controlSize)
                Text("Loading details\u{2026}")
                    .foregroundStyle(.secondary)
            }
            .font(loadingFont)
            .accessibilityIdentifier("\(accessibilityPrefix).loading")
        case .failed(let message):
            VStack(alignment: .leading, spacing: DS.Space.s) {
                Label {
                    Text(message)
                        .foregroundStyle(DS.Palette.danger)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(DS.Palette.danger)
                }
                .font(errorFont)
                retryButton
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("\(accessibilityPrefix).loadError")
        }
    }

    @ViewBuilder private var retryButton: some View {
        switch retryStyle {
        case .automatic:
            Button("Retry", action: onRetry)
                .accessibilityIdentifier("\(accessibilityPrefix).retry")
        case .inline:
            Button("Retry", action: onRetry)
                .buttonStyle(.inline)
                .accessibilityIdentifier("\(accessibilityPrefix).retry")
        }
    }
}

struct EventAttendeeRow<NameContent: View>: View {
    let attendee: GoogleCalendarAttendee
    @ViewBuilder let nameContent: () -> NameContent

    var body: some View {
        HStack(spacing: DS.Space.s) {
            EventAttendeeStatusIcon(status: attendee.responseStatus)
            nameContent()
            if attendee.isOrganizer {
                Text("Organizer").font(.caption).foregroundStyle(DS.Palette.quietText)
            }
            if attendee.isCurrentUser {
                Text("You").font(.caption).foregroundStyle(DS.Palette.quietText)
            }
        }
    }
}

#if BANANA_MODULE_NOTES && BANANA_FEATURE_VOICE
struct EventMeetingCaptureButton: View {
    let meeting: MeetingInfo
    let attendeeNames: [String]?
    @ObservedObject private var noteStore = VoiceNoteStore.shared

    var body: some View {
        let recording = noteStore.isRecording
        Button {
            if recording {
                noteStore.finishCapture()
            } else {
                noteStore.beginMeetingCapture(for: meeting, attendees: attendeeNames)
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
}
#endif
