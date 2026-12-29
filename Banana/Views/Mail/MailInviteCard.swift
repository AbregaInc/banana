#if !BANANA_PUBLIC
import SwiftUI

struct MailInviteCalendar {
    var find: @MainActor (_ account: String, _ invite: MailInvite) async throws -> MailInviteEvent?
    var answer: @MainActor (_ account: String, _ event: MailInviteEvent, _ response: GoogleCalendarRSVP) async throws -> Void
    var decline: @MainActor (_ account: String, _ event: MailInviteEvent) async throws -> Void
    var answerByEmail: @MainActor (_ account: String, _ invite: MailInvite, _ me: Set<String>,
                                   _ response: GoogleCalendarRSVP) throws -> Void
    var pendingAnswer: @MainActor (_ account: String, _ uid: String, _ recurrenceID: String?,
                                   _ eventID: String?) -> GoogleCalendarRSVP?
    var acceptProposal: @MainActor (_ event: MailInviteEvent, _ start: Date, _ end: Date?) async throws -> Void

    static let live = MailInviteCalendar(
        find: { account, invite in
            let service = GoogleCalendarService.shared
            await service.restoreIfNeeded()
            try Task.checkCancellation()
            let uid = invite.uid
            let ids = MailInviteLookup.calendarIDs(account: account, connected: service.accounts.map(\.id),
                                                   calendars: service.calendars)
            guard !ids.isEmpty else { return nil }
            let found = try await MailInviteLookup.find(uid: uid, recurrenceID: invite.recurrenceID, sequence: invite.sequence,
                                                        calendars: ids,
                                                        cachedAfterFailure: { calendar, error in
                PlaybackDiagnostics.shared.log("mail invitation",
                    "lookup failed: " + GoogleCalendarService.invitationLookupFailureReason(error))
                return service.cachedInvitationEvents(calendarID: calendar, accountEmail: account, after: error)
            }) { calendar in
                try await service.events(calendarID: calendar, iCalUID: uid, accountEmail: account)
            }
            if found == nil {
                PlaybackDiagnostics.shared.log("mail invitation", "not found across \(ids.count) calendar(s)")
            }
            return found
        },
        answer: { account, event, response in try await InvitationReply.send(response, to: meeting(event), accountEmail: account) },
        decline: { account, event in try await InvitationReply.decline(meeting(event), accountEmail: account) },
        answerByEmail: { account, invite, me, response in
            guard let answer = CalendarChange.Invitation(account: account, invite: invite, me: me, response: response,
                                                         at: Date()) else { throw MailInviteAnswerError.notAGuest }
            try CalendarChanges.shared.answer(answer)
        },
        pendingAnswer: { account, uid, recurrenceID, eventID in
            CalendarChanges.shared.answer(account: account, uid: uid, recurrenceID: recurrenceID, eventID: eventID)
        },
        acceptProposal: { event, start, end in
            let service = GoogleCalendarService.shared
            var calendarEvent = try await service.event(infoID: event.infoID)
            guard calendarEvent.canEdit else { throw MailInviteProposalError.notOrganizer }
            let duration = max(60, calendarEvent.end.timeIntervalSince(calendarEvent.start))
            calendarEvent.start = start
            calendarEvent.end = end ?? start.addingTimeInterval(duration)
            try await service.updateEvent(calendarEvent, scope: .occurrence)
        })

    static let sample = MailInviteCalendar(
        find: { _, _ in
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--mail-invite-missing") { return nil }
            if ProcessInfo.processInfo.arguments.contains("--mail-invite-failed") { throw URLError(.notConnectedToInternet) }
            #endif
            let meeting = sampleMeeting
            return MailInviteEvent(calendarID: "sample", eventID: "sample", title: "Design review",
                                   start: meeting.start, end: meeting.end, isAllDay: false, response: nil)
        },
        answer: { _, _, _ in },
        decline: { _, _ in },
        answerByEmail: { _, _, _, _ in },
        pendingAnswer: { _, _, _, _ in nil },
        acceptProposal: { _, _, _ in })

    private static var sampleMeeting: DateInterval {
        #if DEBUG || MAIL_FIXTURES
        return MailFixtureConversations.invitedMeeting
        #else
        let start = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date().addingTimeInterval(86_400)) ?? Date()
        return DateInterval(start: start, duration: 45 * 60)
        #endif
    }

    @MainActor private static func meeting(_ event: MailInviteEvent) -> MeetingInfo {
        MeetingInfo(start: event.start, end: event.end, coordinate: nil, address: nil, isVirtual: false,
                    title: event.title, eventID: event.infoID, calendarID: event.calendarID, isAllDay: event.isAllDay)
    }
}

private enum MailInviteProposalError: LocalizedError {
    case notOrganizer
    var errorDescription: String? { "Only the event organizer can move this meeting." }
}

private enum MailInviteAnswerError: LocalizedError {
    case notAGuest
    var errorDescription: String? { "You aren\u{2019}t a guest on this invitation." }
}

struct MailInviteCard: View {
    let conversation: MailConversationID
    let sample: Bool
    private var account: String { conversation.account }
    @Environment(\.mailDayInspector) private var dayInspector
    @State private var sheetDay: MailInvitationDay?
    @Environment(\.dynamicTypeSize) private var typeSize
    private var isCounter: Bool { invite.method == .counter || (invite.method == .reply && invite.proposedStart != nil) }
    @ObservedObject private var network = NetworkMonitor.shared
    let invite: MailInvite
    var me: Set<String> = []
    let calendar: MailInviteCalendar
    @StateObject private var lookup = MailInviteLookup()
    @State private var retry = 0
    @State private var completedKey = ""
    @State private var chosen: GoogleCalendarRSVP?
    @State private var acceptedProposal = false
    @State private var acceptingProposal = false

    var body: some View {
        let requestKey = [account.lowercased(), invite.uid, invite.recurrenceID ?? "", String(invite.sequence), String(retry)]
            .joined(separator: "\u{0}")
        Group {
            if completedKey != requestKey {
                HStack { ProgressView().controlSize(.small); Text("Loading invitation") }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(DS.Space.m)
            } else {
            switch lookup.phase {
            case .ready(let event) where event.isCancelled: cancelledCard
            case .ready(let event) where event.isCopy && answersByEmail: emailCard(event)
            case .ready(let event): card(event)
            case .loading:
                HStack { ProgressView().controlSize(.small); Text("Loading invitation") }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(DS.Space.m)
            case .missing, .failed:
                if answersByEmail { emailCard(nil) } else { unavailableCard }
            }
        }
        }
        .sheet(item: $sheetDay) { day in
            NavigationStack {
                MailInviteAvailability(invitation: day)
                    .navigationTitle("Availability")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { SheetClose(id: "mail.day.close") { sheetDay = nil } }
                    .toastHost(edge: .top)
                    .safeAreaInset(edge: .bottom) {
                        sheetResponses
                            .padding(DS.Space.l)
                            .disabled(!network.isOnline)
                    }
            }
            .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
            #if os(macOS)
            .frame(minWidth: 380, minHeight: 440)
            #endif
        }
        .task(id: requestKey) {
            sheetDay = nil
            chosen = nil
            acceptedProposal = false
            acceptingProposal = false
            let recurrenceID = invite.recurrenceID
            await lookup.load(account: account, uid: invite.uid) { account, _ in
                try await calendar.find(account, invite)
            }
            guard !Task.isCancelled else { return }
            completedKey = requestKey
            let found: MailInviteEvent? = if case .ready(let event) = lookup.phase, !event.isCancelled { event } else { nil }
            chosen = calendar.pendingAnswer(account, invite.uid, recurrenceID, found?.infoID) ?? found?.response
        }
    }

    @ViewBuilder private var sheetResponses: some View {
        switch lookup.phase {
        case .ready(let event) where event.isCancelled:
            EmptyView()
        case .ready(let event) where !event.isCopy || !answersByEmail:
            replyActions(event)
        default:
            if answersByEmail {
                let title = invite.summary?.isEmpty == false ? invite.summary ?? "Invitation" : "Invitation"
                responseButtons { sendByEmail($0, title: title) }
            }
        }
    }

    @ViewBuilder private func replyActions(_ event: MailInviteEvent) -> some View {
        if isCounter { proposalButtons(event) }
        else { responseButtons { send($0, event) } }
    }

    private func responseButtons(_ respond: @escaping (GoogleCalendarRSVP) -> Void) -> some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: DS.Space.s))
            : AnyLayout(HStackLayout(spacing: DS.Space.s))
        return layout {
            answer("Yes", .accepted) { respond(.accepted) }
            answer("No", .declined) { respond(.declined) }
            answer("Maybe", .tentative) { respond(.tentative) }
        }
    }

    private func dateButton(start: Date, end: Date?, allDay: Bool, event: MailInviteEvent?, uncertain: Bool, proposed: Bool = false) -> some View {
        Button {
            let day = MailInvitationDay(conversation: conversation, start: start, end: end, allDay: allDay,
                                        proposed: proposed, uncertain: uncertain, zone: invite.timeZone, event: event, sample: sample)
            if let dayInspector { dayInspector.wrappedValue = day } else { sheetDay = day }
        } label: {
            HStack(spacing: DS.Space.xs) {
                Text(when(start: start, end: end, isAllDay: allDay))
                    .multilineTextAlignment(.leading)
                Image(systemName: "chevron.forward").font(.caption).accessibilityHidden(true)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(minHeight: DS.Mail.controlTarget, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Check calendar availability")
        .accessibilityIdentifier("mail.invite.time")
    }

    private var answersByEmail: Bool {
        invite.method == .request && invite.attendee(among: me.union([account])) != nil
    }

    @ViewBuilder
    private func emailCard(_ copy: MailInviteEvent?) -> some View {
        let title = (invite.summary?.isEmpty == false ? invite.summary : nil)
            ?? (copy?.title.isEmpty == false ? copy?.title : nil) ?? "Invitation"
        let start = invite.start ?? copy?.start
        VStack(alignment: .leading, spacing: DS.Space.m) {
            HStack(alignment: .top, spacing: DS.Space.s) {
                Image(systemName: "calendar")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(width: DS.Mail.face)
                VStack(alignment: .leading, spacing: DS.Space.hair) {
                    Text(title)
                        .font(.headline)
                        .lineLimit(2)
                    if let start {
                        dateButton(start: start, end: invite.start == nil ? copy?.end : invite.end,
                                   allDay: invite.start == nil ? copy?.isAllDay == true : invite.isAllDay,
                                   event: copy, uncertain: invite.start != nil && invite.timesUncertain)
                    }
                }
                if lookup.phase == .failed {
                    Spacer(minLength: DS.Space.s)
                    Button("Retry") { retry += 1 }
                        .accessibilityIdentifier("mail.invite.retry")
                }
            }
            responseButtons { sendByEmail($0, title: title) }
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(DS.Tint.wash),
                    in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mail.invite")
    }

    private func sendByEmail(_ response: GoogleCalendarRSVP, title: String) {
        guard chosen != response else { return }
        let before = chosen
        chosen = response
        do {
            try calendar.answerByEmail(account, invite, me, response)
            ToastCenter.shared.notify(response.confirmation(title: title))
        } catch {
            chosen = before
            ToastCenter.shared.notify("Couldn\u{2019}t reply: \(error.localizedDescription)")
        }
    }

    @ViewBuilder
    private var cancelledCard: some View {
        let title = invite.summary?.isEmpty == false ? invite.summary : nil
        let whenText = invite.start.map { when(start: $0, end: invite.end, isAllDay: invite.isAllDay) }
        HStack(alignment: .top, spacing: DS.Space.s) {
            Image(systemName: "calendar.badge.minus")
                .foregroundStyle(.secondary)
                .frame(width: DS.Mail.face)
            VStack(alignment: .leading, spacing: DS.Space.hair) {
                if let title {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                }
                if let whenText {
                    Text(whenText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text("Cancelled")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(DS.Tint.wash),
                    in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mail.invite.cancelled")
    }

    @ViewBuilder
    private var unavailableCard: some View {
        let missing = lookup.phase == .missing
        let title = missing ? (invite.summary?.isEmpty == false ? invite.summary : nil) : nil
        let whenText = missing ? invite.start.map { when(start: $0, end: invite.end, isAllDay: invite.isAllDay) } : nil
        HStack(alignment: (title != nil || whenText != nil) ? .top : .center, spacing: DS.Space.s) {
            Image(systemName: "calendar.badge.exclamationmark")
                .foregroundStyle(.secondary)
                .frame(width: (title != nil || whenText != nil) ? DS.Mail.face : nil)
            if title != nil || whenText != nil {
                VStack(alignment: .leading, spacing: DS.Space.hair) {
                    if let title {
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(2)
                    }
                    if let start = invite.start {
                        dateButton(start: start, end: invite.end, allDay: invite.isAllDay, event: nil,
                                   uncertain: invite.timesUncertain)
                    }
                    Text("Not in your calendar yet")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(missing ? "Not in your calendar yet" : "Couldn’t load invitation")
            }
            Spacer(minLength: DS.Space.s)
            Button("Retry") { retry += 1 }
                .accessibilityIdentifier("mail.invite.retry")
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if title != nil || whenText != nil {
                RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                    .fill(Color.primary.opacity(DS.Tint.wash))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mail.invite.unavailable")
    }

    @ViewBuilder
    private func card(_ event: MailInviteEvent) -> some View {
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
                        dateButton(start: start, end: end, allDay: event.isAllDay,
                                   event: event, uncertain: invite.timesUncertain, proposed: true)
                        if start != event.start {
                            Text("Currently \(when(event))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        dateButton(start: event.start, end: event.end, allDay: event.isAllDay,
                                   event: event, uncertain: false)
                    }
                    if isCounter, let comment = invite.comment, !comment.isEmpty {
                        Text(comment)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.top, DS.Space.hair)
                    }
                }
            }
            replyActions(event)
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

    private func when(start: Date, end: Date?, isAllDay: Bool) -> String {
        AvailabilityTimeText.period(start: start, end: end, allDay: isAllDay, day: .weekday)
    }

    @ViewBuilder
    private func answer(_ title: String, _ response: GoogleCalendarRSVP, action: @escaping () -> Void) -> some View {
        let isChosen = chosen == response
        Button(action: action) {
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
            do {
                if response == .declined {
                    try await calendar.decline(account, event)
                } else {
                    try await calendar.answer(account, event, response)
                    ToastCenter.shared.notify(response.confirmation(title: event.title))
                }
            } catch {
                if completedKey == key { chosen = before }
                ToastCenter.shared.notify("Couldn\u{2019}t reply: \(error.localizedDescription)")
            }
        }
    }
}

#endif
