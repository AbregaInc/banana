#if !BANANA_PUBLIC
import SwiftUI

/// Where an invitation's event is found and answered: the calendar's own lookup and reply path.
struct MailInviteCalendar {
    var find: @MainActor (_ account: String, _ uid: String) async throws -> MailInviteEvent?
    var answer: @MainActor (_ event: MailInviteEvent, _ response: GoogleCalendarRSVP) async throws -> Void
    var decline: @MainActor (_ event: MailInviteEvent) async -> Void
    var acceptProposal: @MainActor (_ event: MailInviteEvent, _ start: Date, _ end: Date?) async throws -> Void

    /// The account's own calendar, looked up by the invitation's identifier; answered as the week
    /// view answers (`InvitationReply`): Yes and Maybe at once, No with the calendar's Undo.
    static let live = MailInviteCalendar(
        find: { account, uid in
            let service = GoogleCalendarService.shared
            await service.restoreIfNeeded()
            try Task.checkCancellation()
            let ids = MailInviteLookup.calendarIDs(account: account, calendars: service.calendars)
            return try await MailInviteLookup.find(uid: uid, calendars: ids, cachedAfterFailure: { calendar, error in
                PlaybackDiagnostics.shared.log("mail invitation",
                    "lookup failed: " + GoogleCalendarService.invitationLookupFailureReason(error))
                return service.cachedInvitationEvents(calendarID: calendar, accountEmail: account, after: error)
            }) { calendar in
                try await service.events(calendarID: calendar, iCalUID: uid, accountEmail: account)
            }
        },
        answer: { event, response in try await InvitationReply.send(response, to: meeting(event)) },
        decline: { event in await InvitationReply.decline(meeting(event)) },
        acceptProposal: { event, start, end in
            let service = GoogleCalendarService.shared
            var calendarEvent = try await service.event(infoID: event.infoID)
            guard calendarEvent.canEdit else { throw MailInviteProposalError.notOrganizer }
            let duration = max(60, calendarEvent.end.timeIntervalSince(calendarEvent.start))
            calendarEvent.start = start
            calendarEvent.end = end ?? start.addingTimeInterval(duration)
            try await service.updateEvent(calendarEvent, scope: .occurrence)
        })

    /// Sample mail: an event made up for the invitation, answered nowhere (mail's routes never
    /// touch a calendar).
    static let sample = MailInviteCalendar(
        find: { _, _ in
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--mail-invite-missing") { return nil }
            if ProcessInfo.processInfo.arguments.contains("--mail-invite-failed") { throw URLError(.notConnectedToInternet) }
            #endif
            let start = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date().addingTimeInterval(86_400)) ?? Date()
            return MailInviteEvent(calendarID: "sample", eventID: "sample", title: "Design review",
                                   start: start, end: start.addingTimeInterval(45 * 60), isAllDay: false, response: nil)
        },
        answer: { _, _ in },
        decline: { _ in },
        acceptProposal: { _, _, _ in })

    @MainActor private static func meeting(_ event: MailInviteEvent) -> MeetingInfo {
        MeetingInfo(start: event.start, end: event.end, coordinate: nil, address: nil, isVirtual: false,
                    title: event.title, eventID: event.infoID, calendarID: event.calendarID, isAllDay: event.isAllDay)
    }
}

private enum MailInviteProposalError: LocalizedError {
    case notOrganizer
    var errorDescription: String? { "Only the event organizer can move this meeting." }
}

/// An invitation answered in place (MAIL-UX 9.1): the calendar's event, when, and Yes · No · Maybe,
/// the current answer filled. It moves nothing in Mail. An invitation whose event the calendar
/// cannot find keeps an explicit retry state beside the message's original invitation links.
struct MailInviteCard: View {
    let account: String
    let invite: MailInvite
    let calendar: MailInviteCalendar
    @StateObject private var lookup = MailInviteLookup()
    @State private var retry = 0
    @State private var completedKey = ""
    /// The answer as he chose it, shown at once; put back if the calendar refuses it.
    @State private var chosen: GoogleCalendarRSVP?
    @State private var acceptedProposal = false
    @State private var acceptingProposal = false

    var body: some View {
        let requestKey = account.lowercased() + "\u{0}" + invite.uid + ":" + String(retry)
        Group {
            if completedKey != requestKey {
                HStack { ProgressView().controlSize(.small); Text("Loading invitation") }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(DS.Space.m)
            } else {
            switch lookup.phase {
            case .ready(let event): card(event)
            case .loading:
                HStack { ProgressView().controlSize(.small); Text("Loading invitation") }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(DS.Space.m)
            case .missing, .failed:
                HStack {
                    Label(lookup.phase == .missing ? "Invitation not found" : "Couldn’t load invitation", systemImage: "calendar.badge.exclamationmark")
                    Spacer(minLength: DS.Space.s)
                    Button("Retry") { retry += 1 }
                        .accessibilityIdentifier("mail.invite.retry")
                }
                .padding(DS.Space.m)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("mail.invite.unavailable")
            }
        }
        }
        .task(id: requestKey) {
            chosen = nil
            acceptedProposal = false
            acceptingProposal = false
            await lookup.load(account: account, uid: invite.uid, find: calendar.find)
            guard !Task.isCancelled else { return }
            completedKey = requestKey
            if case .ready(let event) = lookup.phase { chosen = event.response }
        }
    }

    @ViewBuilder
    private func card(_ event: MailInviteEvent) -> some View {
        let isCounter = invite.method == .counter || (invite.method == .reply && invite.proposedStart != nil)
        let titleText = (invite.summary?.isEmpty == false ? invite.summary! : nil)
            ?? (event.title.isEmpty ? (isCounter ? "Proposed new time" : "Invitation") : event.title)
        VStack(alignment: .leading, spacing: DS.Space.m) {
            HStack(alignment: .top, spacing: DS.Space.s) {
                Image(systemName: isCounter ? "calendar.badge.clock" : "calendar")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(width: DS.Mail.face)
                VStack(alignment: .leading, spacing: DS.Space.hair) {
                    if isCounter {
                        Text("Proposed new time")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    Text(titleText)
                        .font(.headline)
                        .lineLimit(2)
                    if isCounter, let start = invite.proposedStart {
                        let end = invite.proposedEnd ?? start.addingTimeInterval(max(60, event.end.timeIntervalSince(event.start)))
                        Text(when(start: start, end: end, isAllDay: event.isAllDay))
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                        if start != event.start {
                            Text("Currently \(when(event))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text(when(event))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if isCounter, let comment = invite.comment, !comment.isEmpty {
                        Text(comment)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.top, DS.Space.hair)
                    }
                }
            }
            if isCounter {
                proposalButtons(event)
            } else {
                HStack(spacing: DS.Space.s) {
                    answer("Yes", .accepted, event)
                    answer("No", .declined, event)
                    answer("Maybe", .tentative, event)
                }
            }
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(DS.Tint.wash),
                    in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mail.invite")
    }

    @ViewBuilder
    private func proposalButtons(_ event: MailInviteEvent) -> some View {
        if let proposedStart = invite.proposedStart {
            Button {
                applyProposal(event, start: proposedStart, end: invite.proposedEnd)
            } label: {
                Text(acceptedProposal ? "Moved to new time" : "Accept new time")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(acceptedProposal ? .secondarySmall : .primarySmall)
            .disabled(acceptingProposal || acceptedProposal)
            .accessibilityIdentifier("mail.invite.acceptProposal")
        }
    }

    private func applyProposal(_ event: MailInviteEvent, start: Date, end: Date?) {
        guard !acceptingProposal, !acceptedProposal else { return }
        let key = completedKey
        acceptingProposal = true
        Task {
            do {
                try await calendar.acceptProposal(event, start, end)
                if completedKey == key {
                    acceptedProposal = true
                    acceptingProposal = false
                }
                let day = start.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
                ToastCenter.shared.notify("Moved to \(day)")
            } catch {
                if completedKey == key { acceptingProposal = false }
                ToastCenter.shared.notify("Couldn\u{2019}t update event: \(error.localizedDescription)")
            }
        }
    }

    private func when(_ event: MailInviteEvent) -> String {
        when(start: event.start, end: event.end, isAllDay: event.isAllDay)
    }

    private func when(start: Date, end: Date, isAllDay: Bool) -> String {
        let day = start.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
        return isAllDay ? day : "\(day) \u{00B7} \(TimeRangeText.compact(start, end))"
    }

    @ViewBuilder
    private func answer(_ title: String, _ response: GoogleCalendarRSVP, _ event: MailInviteEvent) -> some View {
        let isChosen = chosen == response
        Button { send(response, event) } label: {
            Text(title).frame(maxWidth: .infinity)
        }
        .buttonStyle(isChosen ? .primarySmall : .secondarySmall)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
        .accessibilityIdentifier("mail.invite." + response.rawValue)
    }

    private func send(_ response: GoogleCalendarRSVP, _ event: MailInviteEvent) {
        guard chosen != response else { return }
        let before = chosen
        let key = completedKey
        chosen = response
        Task {
            if response == .declined {
                await calendar.decline(event)
                return
            }
            do {
                try await calendar.answer(event, response)
                ToastCenter.shared.notify(response.confirmation(title: event.title))
            } catch {
                if completedKey == key { chosen = before }
                ToastCenter.shared.notify("Couldn\u{2019}t reply: \(error.localizedDescription)")
            }
        }
    }
}

#endif
