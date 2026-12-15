#if !BANANA_PUBLIC
import SwiftUI

struct MailThreadBookingBanner: View {
    let conversation: MailConversation
    let isSample: Bool
    @ObservedObject private var booking = BookingCenter.shared

    var body: some View {
        if !isSample {
            let matches = MailThreadBookingMatch.matching(
                booking.upcoming.map {
                    MailThreadBookingCandidate(
                        id: $0.id,
                        title: $0.title,
                        start: $0.start,
                        end: $0.end,
                        status: $0.status,
                        guestName: $0.guest.name,
                        guestEmail: $0.guest.email,
                        guestPhone: $0.guest.phone,
                        placeKind: $0.place?.kind,
                        placeDetail: $0.place?.detail
                    )
                },
                in: conversation
            )
            ForEach(matches) { item in
                MailBookingCard(booking: item)
            }
        }
    }
}

struct MailBookingCard: View {
    let booking: MailThreadBookingCandidate

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.s) {
            Image(systemName: "calendar")
                .foregroundStyle(.secondary)
                .frame(width: DS.Mail.face)
                .padding(.top, DS.Space.hair)
            VStack(alignment: .leading, spacing: DS.Space.hair) {
                Text(booking.title)
                    .font(.subheadline.weight(.semibold))
                Text(whenLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let guestLine {
                    Text(guestLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let placeLine {
                    if let url = placeURL {
                        Link(placeLine, destination: url)
                            .font(.caption)
                    } else {
                        Text(placeLine)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Button("Show in Plan") { showInPlan() }
                    .buttonStyle(.bordered)
                    .padding(.top, DS.Space.xs)
            }
            Spacer(minLength: 0)
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mail.booking.card")
    }

    private var whenLine: String {
        let formatter = DateIntervalFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: booking.start, to: booking.end)
    }

    private var guestLine: String? {
        switch (booking.guestName, booking.guestEmail) {
        case (let name?, let email?) where !name.isEmpty && !email.isEmpty && name != email:
            return "\(name) (\(email))"
        case (let name?, _) where !name.isEmpty:
            return name
        case (_, let email?) where !email.isEmpty:
            return email
        default:
            return nil
        }
    }

    private var placeLine: String? {
        switch booking.placeKind {
        case "meet":
            return booking.placeDetail.flatMap { $0.isEmpty ? nil : "Google Meet: \($0)" } ?? "Google Meet"
        case "zoom":
            return booking.placeDetail.flatMap { $0.isEmpty ? nil : "Zoom: \($0)" } ?? "Zoom"
        case "link":
            return booking.placeDetail.flatMap { $0.isEmpty ? nil : $0 }
        case "phone_host_calls":
            if let phone = booking.guestPhone, !phone.isEmpty { return "Call \(phone)" }
            return "Phone call"
        case "phone_guest_calls":
            if let phone = booking.placeDetail, !phone.isEmpty { return "Guest calls \(phone)" }
            return "Phone call"
        case "in_person":
            return booking.placeDetail.flatMap { $0.isEmpty ? nil : $0 }
        default:
            return nil
        }
    }

    private var placeURL: URL? {
        guard booking.placeKind == "meet" || booking.placeKind == "zoom" || booking.placeKind == "link",
              let raw = booking.placeDetail,
              let url = URL(string: raw),
              url.scheme == "https" || url.scheme == "http" else { return nil }
        return url
    }

    private func showInPlan() {
        PlanOpenRequests.shared.pending = BananaService.BookingPushTarget(start: booking.start)
        #if os(macOS)
        MacNavigator.shared.section = .plan
        #else
        ShellNavigation.shared.state.tab = .plan
        #endif
    }
}
#endif
