#if !BANANA_PUBLIC
import SwiftUI

struct MailControlColumn: View {
    let session: MailSession
    @ObservedObject var places: MailPlacesModel
    @ObservedObject var navigation: MailNavigation

    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    @ObservedObject private var access = FeatureAccessStore.shared
    @ObservedObject private var controller = MessagesInboxController.shared
    #endif

    var body: some View {
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        if access.whatsAppAvailable {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    #if os(macOS)
                    MacMailSourceMenu(session: session, scope: navigation.scope)
                        .frame(height: DS.Mail.header)
                    #else
                    MessagesSourceMenu(session: session, navigation: navigation)
                    #endif
                    ForEach(controller.selection.folders, id: \.self) { folder in
                        MailPlaceRow(place: .init(mailbox: folder.destination.mailbox ?? .inbox,
                                                 title: folder.title(for: controller.accountScope), symbol: folder.symbol),
                                     count: nil, isCurrent: MessagesFolder(navigation.scope, lane: controller.lane) == folder) {
                            session.showMessagesFolder(folder)
                        }
                    }
                }
                .padding(.horizontal, DS.Space.xs)
            }
            .accessibilityIdentifier(MailID.control)
        } else {
            mailColumn
        }
        #else
        mailColumn
        #endif
    }

    private var mailColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Mail")
                .font(.title3.weight(.semibold))
                .padding(.horizontal, DS.Space.l)
                .frame(height: DS.Mail.header)
            ForEach(MailPlacesModel.all) { place in
                MailPlaceRow(place: place, count: places.total(of: place.mailbox),
                             isCurrent: place.mailbox == navigation.scope.mailbox) {
                    session.show(place.mailbox)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DS.Space.xs)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(MailID.control)
    }
}

private struct MailPlaceRow: View {
    let place: MailPlacesModel.Place
    let count: Int?
    let isCurrent: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            HStack(spacing: DS.Space.s) {
                Image(systemName: place.symbol)
                    .frame(width: DS.Mail.glyphSlot)
                    .foregroundStyle(isCurrent ? DS.Palette.accent : .secondary)
                Text(place.title)
                    .fontWeight(isCurrent ? .semibold : .regular)
                Spacer(minLength: DS.Space.xs)
                if let count {
                    Text(MailToastText.number(count))
                        .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, DS.Space.s)
            .frame(height: DS.Mail.oneLineRow)
            .background(isCurrent ? DS.Palette.selection : .clear,
                        in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityIdentifier(MailID.place(place.title))
    }
}

#endif
