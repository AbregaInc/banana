#if !BANANA_PUBLIC && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
import Contacts
import SwiftUI

struct NewWhatsAppMessageSheet: View {
    let session: MailSession?
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var inboxController = MessagesInboxController.shared
    #if os(macOS)
    @ObservedObject private var account = MacWhatsAppAccount.shared
    #elseif os(iOS)
    @ObservedObject private var account = MobileWhatsApp.shared
    #endif

    @State private var query = ""
    @State private var selectedRecipient: WhatsAppRecipient?
    @State private var messageText = ""
    @State private var contactRecipients: [WhatsAppRecipient] = []
    @State private var sending = false
    @State private var errorMessage: String?
    #if os(macOS)
    @State private var messageFocused = false
    @State private var messageFocusRequest = 0
    #endif

    private var baseChats: [WhatsAppRecipient] {
        #if os(macOS)
        return account.chats.filter { !$0.archived }.map { chat in
            let key = account.names.key(chat.jid)
            return WhatsAppRecipient(
                jid: key,
                title: account.names.title(chat),
                detail: chat.kind == "dm" ? WhatsAppNewMessage.displayPhone(for: key) : "Group",
                isGroup: chat.kind == "group"
            )
        }
        #elseif os(iOS)
        return account.chats.filter { !$0.archived }.map { chat in
            let key = account.names.key(chat.jid)
            return WhatsAppRecipient(
                jid: key,
                title: account.names.title(chat),
                detail: chat.kind == "dm" ? WhatsAppNewMessage.displayPhone(for: key) : "Group",
                isGroup: chat.kind == "group"
            )
        }
        #else
        return []
        #endif
    }

    private var directoryRecipients: [WhatsAppRecipient] {
        #if os(macOS) || os(iOS)
        return account.names.relayDirectory().names.compactMap { jid, name in
            guard jid.hasSuffix("@s.whatsapp.net") || jid.hasSuffix("@lid"),
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return WhatsAppRecipient(
                jid: jid,
                title: name,
                detail: WhatsAppNewMessage.displayPhone(for: jid),
                isGroup: false
            )
        }
        #else
        return []
        #endif
    }

    private var ownerJID: String? {
        #if os(macOS) || os(iOS)
        return account.names.linkedJID
        #else
        return nil
        #endif
    }

    private var mergedRecipients: [WhatsAppRecipient] {
        WhatsAppNewMessage.mergeRecipients(
            chats: baseChats,
            directory: directoryRecipients,
            contacts: contactRecipients,
            ownerJID: ownerJID
        )
    }

    private var matchingRecipients: [WhatsAppRecipient] {
        WhatsAppNewMessage.filter(mergedRecipients, query: query)
    }

    private var directPhoneOption: WhatsAppRecipient? {
        WhatsAppNewMessage.directPhoneRecipient(for: query, existing: mergedRecipients)
    }

    private var resolvedTarget: WhatsAppRecipient? {
        if let selectedRecipient { return selectedRecipient }
        if let jid = WhatsAppNewMessage.jid(fromPhoneInput: query) {
            return mergedRecipients.first(where: { $0.jid == jid }) ?? directPhoneOption
        }
        return nil
    }

    private var existingChatSelected: WhatsAppRecipient? {
        guard let selectedRecipient,
              baseChats.contains(where: { $0.jid == selectedRecipient.jid }) else { return nil }
        return selectedRecipient
    }

    private var isConnectedToSend: Bool {
        #if os(macOS)
        return account.accountID != nil && account.connection == .online
        #elseif os(iOS)
        return account.canSendNow
        #else
        return false
        #endif
    }

    private var sendButtonTitle: String {
        #if os(iOS)
        if account.isUsingMacHub && !account.status.Online && account.canSendNow {
            return "Queue"
        }
        #endif
        return "Send"
    }

    private var connectionNotice: String? {
        #if os(macOS)
        if account.accountID == nil { return "WhatsApp is not linked on this Mac." }
        if account.connection != .online { return "WhatsApp is offline on this Mac." }
        return nil
        #elseif os(iOS)
        if !account.isLinked { return "WhatsApp is not linked." }
        if !account.canSendNow {
            return account.isUsingMacHub ? "Mac offline and encrypted cloud sync is off." : "WhatsApp is offline."
        }
        return nil
        #else
        return "WhatsApp is unavailable."
        #endif
    }

    private var canSubmit: Bool {
        !sending
            && isConnectedToSend
            && resolvedTarget != nil
            && !messageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            HStack {
                Text("New WhatsApp Message")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                if let existing = existingChatSelected {
                    Button("Open Chat") {
                        openChat(jid: existing.jid)
                    }
                    .buttonStyle(.secondarySmall)
                    .disabled(sending)
                }
            }
            .padding(.horizontal, DS.Space.l)
            .frame(height: 48)
            Divider()
            VStack(alignment: .leading, spacing: DS.Space.m) {
                recipientSection
                if selectedRecipient != nil || directPhoneOption != nil {
                    messageSection
                } else {
                    recipientList
                }
                if selectedRecipient == nil && directPhoneOption != nil && !matchingRecipients.isEmpty {
                    recipientList
                }
                if let notice = errorMessage ?? connectionNotice {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(errorMessage != nil ? DS.Palette.danger : .secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(DS.Space.l)
            MacSheetFooter {
                Button("Cancel") { dismiss() }
                    .buttonStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
                    .disabled(sending)
                Button(sendButtonTitle) {
                    Task { await send() }
                }
                .buttonStyle(.primary)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canSubmit)
                .accessibilityIdentifier("mail.whatsApp.send")
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(width: 440, height: 440)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mail.whatsApp.new")
        .onChange(of: selectedRecipient) { _, selected in
            if selected != nil {
                messageFocusRequest += 1
            }
        }
        .task { await loadContactsIfAuthorized() }
        #else
        NavigationStack {
            Form {
                Section("To") {
                    if let selectedRecipient {
                        HStack(spacing: DS.Space.s) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(selectedRecipient.title)
                                    .font(.body.weight(.medium))
                                if let detail = selectedRecipient.detail, detail != selectedRecipient.title {
                                    Text(detail)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if let existing = existingChatSelected {
                                Button("Open") { openChat(jid: existing.jid) }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .disabled(sending)
                            }
                            Button {
                                self.selectedRecipient = nil
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Clear recipient")
                        }
                    } else {
                        TextField("Name or phone (+1…)", text: $query)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("mail.whatsApp.to")
                    }
                }
                if selectedRecipient == nil {
                    if let directPhoneOption {
                        Section {
                            Button {
                                selectedRecipient = directPhoneOption
                            } label: {
                                HStack {
                                    Label(directPhoneOption.title, systemImage: "phone.fill")
                                    Spacer()
                                    Text("Use number")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    if !matchingRecipients.isEmpty {
                        Section("People & Chats") {
                            ForEach(matchingRecipients.prefix(30)) { recipient in
                                recipientButton(recipient)
                            }
                        }
                    }
                }
                Section("Message") {
                    TextField("Message", text: $messageText, axis: .vertical)
                        .lineLimit(3...8)
                        .accessibilityIdentifier("mail.whatsApp.message")
                }
                if let notice = errorMessage ?? connectionNotice {
                    Section {
                        Text(notice)
                            .font(.footnote)
                            .foregroundStyle(errorMessage != nil ? .red : .secondary)
                    }
                }
            }
            .navigationTitle("New WhatsApp")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                SheetClose { if !sending { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(sendButtonTitle) {
                        Task { await send() }
                    }
                    .sheetConfirm()
                    .disabled(!canSubmit)
                    .accessibilityIdentifier("mail.whatsApp.send")
                }
            }
            .accessibilityIdentifier("mail.whatsApp.new")
            .task { await loadContactsIfAuthorized() }
        }
        #endif
    }

    #if os(macOS)
    @ViewBuilder private var recipientSection: some View {
        HStack(spacing: DS.Space.s) {
            Text("To:")
                .foregroundStyle(.secondary)
            if let selectedRecipient {
                HStack(spacing: DS.Space.xs) {
                    Text(selectedRecipient.title)
                        .lineLimit(1)
                    if let detail = selectedRecipient.detail, detail != selectedRecipient.title {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Button {
                        self.selectedRecipient = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear recipient")
                }
                .padding(.horizontal, DS.Space.s)
                .padding(.vertical, DS.Space.xs)
                .background(DS.Palette.accent.opacity(DS.Tint.soft), in: RoundedRectangle(cornerRadius: 6))
                Spacer()
            } else {
                ZStack(alignment: .leading) {
                    if query.isEmpty {
                        Text("Name or phone (+1\u{2026})")
                            .font(.system(size: 13))
                            .foregroundStyle(Color(nsColor: .placeholderTextColor))
                            .allowsHitTesting(false)
                    }
                    TextField("", text: $query)
                        .labelsHidden()
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .accessibilityLabel("Recipient")
                        .accessibilityIdentifier("mail.whatsApp.to")
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(
                    Color.primary.opacity(0.045),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
                }
            }
        }
    }

    private var recipientList: some View {
        Group {
            if directPhoneOption == nil && matchingRecipients.isEmpty {
                VStack(spacing: DS.Space.xs) {
                    Text(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                         ? "Enter a name or phone number"
                         : "No matching contacts")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if let directPhoneOption {
                            recipientButton(directPhoneOption)
                        }
                        ForEach(matchingRecipients.prefix(40)) { recipient in
                            recipientButton(recipient)
                        }
                    }
                }
            }
        }
        .frame(maxHeight: 240)
    }

    private var messageSection: some View {
        MacWhatsAppEditorSurface(isFocused: messageFocused) {
            MacWhatsAppTextEditor(
                text: $messageText,
                placeholder: "Message",
                minLines: 4,
                maxLines: 10,
                isDisabled: sending,
                isFocused: $messageFocused,
                focusRequest: messageFocusRequest,
                accessibilityLabel: "Message",
                accessibilityIdentifier: "mail.whatsApp.message",
                onSubmit: { if canSubmit { Task { await send() } } },
                onCancel: { if !sending { dismiss() } }
            )
        }
    }
    #endif

    private func recipientButton(_ recipient: WhatsAppRecipient) -> some View {
        Button {
            selectedRecipient = recipient
            errorMessage = nil
        } label: {
            HStack(spacing: DS.Space.s) {
                Image(systemName: recipient.isGroup ? "person.2" : "person")
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(recipient.title)
                        .lineLimit(1)
                    if let detail = recipient.detail, detail != recipient.title {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DS.Space.s)
            .padding(.vertical, DS.Space.xs)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func openChat(jid: String) {
        let owner: String
        #if os(macOS)
        owner = account.accountID ?? ""
        #elseif os(iOS)
        owner = account.ownerAccount ?? "mobile"
        #else
        owner = ""
        #endif
        guard !owner.isEmpty else { return }
        if inboxController.accountScope == .email {
            inboxController.accountScope = .all
        }
        session?.send(.openExternal(.whatsApp(account: owner, chat: jid)))
        dismiss()
    }

    private func send() async {
        guard !sending, let target = resolvedTarget else { return }
        let body = messageText
        sending = true
        errorMessage = nil
        defer { sending = false }

        do {
            #if os(macOS)
            guard let owner = account.accountID else {
                errorMessage = "WhatsApp is not linked on this Mac."
                return
            }
            let resolvedJID = try await account.sendNewMessage(body, to: target.jid, account: owner)
            if inboxController.accountScope == .email {
                inboxController.accountScope = .all
            }
            session?.send(.openExternal(.whatsApp(account: owner, chat: resolvedJID)))
            dismiss()
            #elseif os(iOS)
            try await account.send(body, in: target.jid)
            let owner = account.ownerAccount ?? "mobile"
            if inboxController.accountScope == .email {
                inboxController.accountScope = .all
            }
            try? await account.refresh(unread: false, limit: 50)
            session?.send(.openExternal(.whatsApp(account: owner, chat: target.jid)))
            dismiss()
            #endif
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadContactsIfAuthorized() async {
        let status = CNContactStore.authorizationStatus(for: .contacts)
        #if os(iOS)
        let allowed = status == .authorized || status == .limited
        #else
        let allowed = status == .authorized
        #endif
        guard allowed else { return }

        let loaded = await Task.detached(priority: .utility) { () -> [WhatsAppRecipient] in
            let store = CNContactStore()
            let keys: [CNKeyDescriptor] = [
                CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
                CNContactOrganizationNameKey as CNKeyDescriptor,
                CNContactPhoneNumbersKey as CNKeyDescriptor
            ]
            let request = CNContactFetchRequest(keysToFetch: keys)
            var result: [WhatsAppRecipient] = []
            try? store.enumerateContacts(with: request) { contact, _ in
                let formatted = CNContactFormatter.string(from: contact, style: .fullName)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let fallback = contact.organizationName.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = formatted.isEmpty ? fallback : formatted
                guard !title.isEmpty else { return }
                for entry in contact.phoneNumbers {
                    guard let jid = WhatsAppNewMessage.jid(fromPhoneInput: entry.value.stringValue) else { continue }
                    let display = WhatsAppNewMessage.displayPhone(for: jid) ?? entry.value.stringValue
                    result.append(WhatsAppRecipient(jid: jid, title: title, detail: display, isGroup: false))
                }
            }
            return result
        }.value

        if !Task.isCancelled {
            contactRecipients = loaded
        }
    }
}
#endif
