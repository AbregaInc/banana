import SwiftUI

struct EventAttendeeStatusIcon: View {
    let status: String?

    var body: some View {
        switch status {
        case "accepted":
            let badge = DS.FilledControl(DS.Palette.success)
            Image(systemName: "checkmark.circle.fill")
                .symbolRenderingMode(.palette)
                .foregroundStyle(badge.foreground, badge.background)
        case "declined":
            let badge = DS.FilledControl(DS.Palette.danger)
            Image(systemName: "xmark.circle.fill")
                .symbolRenderingMode(.palette)
                .foregroundStyle(badge.foreground, badge.background)
        case "tentative":
            let badge = DS.FilledControl(DS.Palette.warning)
            Image(systemName: "questionmark.circle.fill")
                .symbolRenderingMode(.palette)
                .foregroundStyle(badge.foreground, badge.background)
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
            #if os(macOS)
            HStack(alignment: .center, spacing: DS.Space.s) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(Color.white, DS.Palette.danger)
                Text(message)
                    .font(errorFont)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: DS.Space.xs)
                Button("Retry", action: onRetry)
                    .buttonStyle(.secondarySmall)
                    .accessibilityIdentifier("\(accessibilityPrefix).retry")
            }
            .padding(.horizontal, DS.Space.m)
            .padding(.vertical, DS.Space.s + 2)
            .background(
                DS.Palette.danger.opacity(0.09),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(DS.Palette.danger.opacity(0.22), lineWidth: 0.5)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("\(accessibilityPrefix).loadError")
            #else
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
            #endif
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
            Label {
                Text(recording ? "Stop Recording" : "Record Meeting")
                    .foregroundStyle(recording ? DS.Palette.danger : .primary)
            } icon: {
                Image(systemName: recording ? "stop.circle.fill" : "mic.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(Color.white, recording ? DS.Palette.danger : DS.Palette.accent)
            }
        }
        .accessibilityIdentifier(recording ? "event.meeting.stop" : "event.meeting.record")
    }
}
#endif
