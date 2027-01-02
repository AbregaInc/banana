#if !BANANA_PUBLIC
import SwiftUI

struct MailDetailsColumn: View {
    @ObservedObject var pane: MailPaneModel
    let session: MailSession

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Details")
                .font(.title3.weight(.semibold))
                .padding(.horizontal, DS.Space.l)
                .frame(height: DS.Mail.header)
            MailDivider(axis: .horizontal)
            if let reader = pane.reader {
                MailDetailsContent(reader: reader)
                    .id(reader.id)
            } else {
                #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
                if let id = pane.whatsAppID {
                    MailWhatsAppInspector(session: session, id: id, onTimer: {
                        pane.whatsAppTimerRequests.send()
                    })
                    .id(id)
                } else {
                    Spacer(minLength: 0)
                }
                #else
                Spacer(minLength: 0)
                #endif
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(MailID.details)
    }
}

struct MailDetailsSheet: View {
    @ObservedObject var reader: MailReaderModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            MailDetailsContent(reader: reader)
                .navigationTitle("Details")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    SheetClose(id: "mail.details.close") { dismiss() }
                }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mail.details.sheet")
    }
}

struct MailDetailsContent: View {
    @ObservedObject var reader: MailReaderModel

    var body: some View {
        ScrollView {
            if let facts = reader.facts {
                VStack(alignment: .leading, spacing: DS.Space.l) {
                    MailDetailSection("People \u{00B7} \(facts.participants.count)") {
                        ForEach(facts.participants) { person in
                            MailParticipantRow(person: person)
                        }
                    }
                    MailDetailSection("Messages") {
                        MailFactRow("Count", facts.messageLine)
                        if let first = facts.firstText { MailFactRow("First", first) }
                        if let last = facts.lastText, facts.messageCount > 1 { MailFactRow("Latest", last) }
                    }
                    if !facts.attachments.isEmpty {
                        MailDetailSection("Attachments \u{00B7} \(facts.attachments.count)") {
                            ForEach(facts.attachments) { attachment in
                                Label("\(attachment.name) \u{00B7} \(attachment.sizeText)",
                                      systemImage: "paperclip")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                    }
                    if !facts.labels.isEmpty || facts.isInvitation {
                        MailDetailSection("Marked") {
                            if facts.isInvitation { MailFactRow("Invitation", "Yes") }
                            if !facts.labels.isEmpty { MailFactRow("Labels", facts.labels.joined(separator: ", ")) }
                        }
                    }
                }
                .padding(DS.Space.l)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

private struct MailDetailSection<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            Text(title.uppercased())
                .font(DS.Typeface.eyebrow)
                .tracking(DS.Typeface.eyebrowTracking)
                .foregroundStyle(DS.Palette.quietText)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MailParticipantRow: View {
    let person: MailConversationFacts.Participant

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.hair) {
            HStack(spacing: DS.Space.xs) {
                Text(person.isMe ? "Me" : (person.name ?? (person.address.isEmpty ? "Unknown sender" : person.address)))
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .textSelection(.enabled)
                if person.isUnverified {
                    Text("Unverified")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(DS.Palette.warning)
                        .padding(.horizontal, DS.Space.s)
                        .padding(.vertical, DS.Space.hair)
                        .background(DS.Palette.warning.opacity(DS.Tint.soft), in: Capsule())
                }
            }
            if !person.address.isEmpty, person.isMe || person.name != nil {
                Text(person.address)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            if person.wrote > 0 {
                Text(person.wrote == 1 ? "Wrote 1 message" : "Wrote \(person.wrote) messages")
                    .font(.caption)
                    .foregroundStyle(DS.Palette.quietText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MailFactRow: View {
    let label: String
    let value: String

    init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.hair) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.subheadline).monospacedDigit().textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
#if os(iOS)
import QuickLook
#endif

struct MailWhatsAppInspector: View {
    let session: MailSession
    let id: MailConversationID
    var onTimer: (() -> Void)? = nil
    var loadedMessages: [WhatsAppText]? = nil

    #if os(macOS)
    @ObservedObject private var account = MacWhatsAppAccount.shared
    #elseif os(iOS)
    @ObservedObject private var account = MobileWhatsApp.shared
    @State private var preview: URL?
    @State private var person: EntityCardRequest?
    #endif
    @State private var members: [String] = []
    @State private var messages: [WhatsAppText] = []

    private var online: Bool {
        #if os(macOS)
        account.connection == .online
        #else
        account.status.Online
        #endif
    }

    var body: some View {
        let chat = session.whatsAppChat(for: id)
        let availableMessages = loadedMessages.flatMap { $0.isEmpty ? nil : $0 } ?? messages
        WhatsAppChatInspector(chat: chat, names: account.names, online: online, members: members,
                              messages: availableMessages, actions: { session.whatsAppInspectorActions(for: id) },
                              onTimer: timerAction, photo: { AnyView(photo($0)) })
            .task(id: id) { await load(chat) }
            #if os(iOS)
            .environment(\.openEntityCard, { person = $0 })
            .sheet(item: $person) { request in
                MobileEntityCard(reference: request.reference, chatOnScreen: request.chatOnScreen)
            }
            .quickLookPreview($preview)
            #endif
    }

    private var timerAction: (() -> Void)? {
        #if os(macOS)
        onTimer
        #else
        nil
        #endif
    }

    @ViewBuilder private func photo(_ message: WhatsAppText) -> some View {
        #if os(macOS)
        if let owner = id.whatsAppOwner {
            MacWhatsAppPhoto(load: { recover in
                try await account.inlineMedia(message, account: owner, recover: recover)
            }, tile: true, squareSide: WhatsAppChatInspector.macPhotoSize)
        }
        #elseif os(iOS)
        MobileWhatsAppAlbumTile(row: message, overflowCount: 0, width: 92, height: 92) { preview = $0 }
            .clipShape(RoundedRectangle(cornerRadius: 8))
        #endif
    }

    private func load(_ chat: WhatsAppChat) async {
        guard let owner = id.whatsAppOwner else { return }
        #if os(macOS)
        async let history = try? account.read(.history(chat.id, limit: 50), account: owner, background: true)
        if chat.kind == "group" {
            members = await account.roster(in: chat.id, account: owner)
        }
        if let data = await history, !Task.isCancelled {
            messages = (try? WhatsAppInbox.records(data).sorted { ($0.Timestamp ?? .distantPast) < ($1.Timestamp ?? .distantPast) }) ?? []
        }
        #elseif os(iOS)
        if loadedMessages?.isEmpty != false {
            var reader = WhatsAppInbox.HistoryReader(owner: owner, chat: chat.id, limit: 50, anchor: nil)
            if let timeline = try? await account.history(&reader), !Task.isCancelled {
                messages = timeline.messages
            }
        }
        if chat.kind == "group" && !Task.isCancelled {
            members = await account.chatRoster(chat.id, owner: owner)
        }
        #endif
    }
}

extension MailSession {
    func whatsAppInspectorActions(for id: MailConversationID) -> [WhatsAppInspectorAction] {
        let chat = whatsAppChat(for: id)
        let archive: MailAction = chat.archived ? .notDone : .done
        let archiveTitle = chat.archived ? "Unarchive" : "Archive"
        return [
            WhatsAppInspectorAction(id: "read", title: chat.unread ? "Read" : "Unread",
                                    accessibilityTitle: chat.unread ? "Mark read" : "Mark unread",
                                    symbol: chat.unread ? "envelope.open" : "envelope.badge",
                                    isEnabled: canPerform(.toggleRead, on: id)) { self.act(.toggleRead, on: id) },
            WhatsAppInspectorAction(id: "archive", title: archiveTitle, accessibilityTitle: archiveTitle,
                                    symbol: chat.archived ? "archivebox.circle" : "archivebox",
                                    isEnabled: canPerform(archive, on: id)) { self.act(archive, on: id) }
        ]
    }
}

#if os(iOS)
struct MailWhatsAppInspectorSheet: View {
    let session: MailSession
    let id: MailConversationID
    let messages: [WhatsAppText]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            MailWhatsAppInspector(session: session, id: id, loadedMessages: messages)
                .navigationTitle("Chat Info")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { SheetClose { dismiss() } }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
#endif
#endif

#endif
