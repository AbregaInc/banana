#if !BANANA_PUBLIC && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
import SwiftUI

struct WhatsAppChatPortrait: View {
    let jid: String
    let title: String
    let size: CGFloat
    @Environment(\.colorScheme) private var scheme

    private var initials: some View {
        let letters = title.split(whereSeparator: \.isWhitespace).prefix(2).compactMap { $0.first(where: \.isLetter) }
        let color = WhatsAppTheme.senderColor(for: jid, scheme: scheme)
        return ZStack {
            Circle().fill(color.opacity(0.16))
            if letters.isEmpty {
                Image(systemName: jid.hasSuffix("@g.us") ? "person.2.fill" : "person.fill")
            } else {
                Text(String(letters).uppercased()).fontWeight(.semibold)
            }
        }
        .font(.system(size: size * 0.34))
        .foregroundStyle(color)
    }

    var body: some View {
        #if os(iOS)
        MobileWhatsAppPortrait(jid: jid, size: size) { initials }
            .accessibilityHidden(true)
        #elseif os(macOS)
        WhatsAppProfilePhoto(jid: jid, thumbnailSize: size) { initials }
            .frame(width: size, height: size)
            .clipShape(Circle())
            .accessibilityHidden(true)
        #endif
    }
}

struct WhatsAppInspectorAction: Identifiable {
    let id: String
    let title: String
    let accessibilityTitle: String
    let symbol: String
    var isEnabled = true
    let perform: () -> Void
}

struct WhatsAppChatInspector: View {
    let chat: WhatsAppChat
    let names: WhatsAppNames
    let online: Bool
    let members: [String]
    let messages: [WhatsAppText]
    var actions: () -> [WhatsAppInspectorAction] = { [] }
    var onTimer: (() -> Void)? = nil
    var photo: ((WhatsAppText) -> AnyView)? = nil
    var onOpenChat: (() -> Void)? = nil

    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var textSize

    static let macPhotoSize: CGFloat = 80
    #if os(iOS)
    @Environment(\.openEntityCard) private var openEntityCard
    #endif

    private var jid: String { names.key(chat.jid) }
    private var title: String { names.title(chat) }
    private var roster: [String] { WhatsAppInspectorContent.members(members, names: names) }
    private var isGroup: Bool { chat.kind == "group" }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: DS.Space.m) {
                identity
                let quickActions = availableActions
                if !quickActions.isEmpty {
                    actionTiles(quickActions)
                }
                if let photo, !messages.isEmpty {
                    let photos = WhatsAppInspectorContent.recentPhotos(messages)
                    if !photos.isEmpty {
                        VStack(alignment: .leading, spacing: DS.Space.s) {
                            Text("Recent photos").font(.headline).accessibilityAddTraits(.isHeader)
                            LazyVGrid(columns: photoColumns, alignment: .leading, spacing: DS.Space.s) {
                                ForEach(photos) { photo($0) }
                            }
                        }
                    }
                }
                if messages.contains(where: { $0.PayloadKind == "protocolMessage:EPHEMERAL_SETTING" }) {
                    Label("Disappearing-message timer changed", systemImage: "timer")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if isGroup && !roster.isEmpty {
                    LazyVStack(alignment: .leading, spacing: DS.Space.xs) {
                        Text("Members · \(roster.count)")
                            .font(.headline)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(roster, id: \.self) { member in memberRow(member) }
                    }
                }
            }
            .padding(DS.Space.l)
        }
        .accessibilityIdentifier("mail.whatsApp.inspector")
    }

    private var photoColumns: [GridItem] {
        #if os(macOS)
        [GridItem(.adaptive(minimum: Self.macPhotoSize, maximum: Self.macPhotoSize), spacing: DS.Space.s)]
        #else
        [GridItem(.adaptive(minimum: 92), spacing: DS.Space.s)]
        #endif
    }

    private var availableActions: [WhatsAppInspectorAction] {
        var items = actions()
        if let onOpenChat {
            items.append(openAction(onOpenChat))
        } else if let url = LinkPolicy.whatsAppChat(WhatsAppChat.nativeChatURL(jid: jid)) {
            items.append(openAction { openURL(url) })
        }
        if let onTimer {
            items.append(WhatsAppInspectorAction(id: "timer", title: "Timer",
                                                 accessibilityTitle: "Disappearing messages", symbol: "timer", perform: onTimer))
        }
        return items
    }

    private func openAction(_ perform: @escaping () -> Void) -> WhatsAppInspectorAction {
        WhatsAppInspectorAction(id: "open", title: "WhatsApp", accessibilityTitle: "Open in WhatsApp",
                                symbol: "arrow.up.forward.app", perform: perform)
    }

    @ViewBuilder private func actionTiles(_ items: [WhatsAppInspectorAction]) -> some View {
        if textSize.isAccessibilitySize {
            VStack(spacing: DS.Space.s) {
                ForEach(items) { actionTile($0, wraps: true) }
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DS.Space.s) {
                    ForEach(items) { actionTile($0, wraps: false) }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: DS.Space.s)], spacing: DS.Space.s) {
                    ForEach(items) { actionTile($0, wraps: true) }
                }
            }
            .frame(maxWidth: CGFloat(items.count) * 96 + CGFloat(items.count - 1) * DS.Space.s)
            .frame(maxWidth: .infinity)
        }
    }

    private func actionTile(_ action: WhatsAppInspectorAction, wraps: Bool) -> some View {
        Button(action: action.perform) {
            VStack(spacing: DS.Space.xs) {
                Image(systemName: action.symbol)
                    .font(.body.weight(.medium))
                    .accessibilityHidden(true)
                Text(action.title)
                    .font(.caption.weight(.medium))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: !wraps, vertical: true)
            }
            .padding(.horizontal, DS.Space.xs)
            .padding(.vertical, DS.Space.xs)
            .frame(minWidth: 44, maxWidth: .infinity, minHeight: 54)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .opacity(action.isEnabled ? 1 : 0.5)
        .disabled(!action.isEnabled)
        .accessibilityLabel(action.accessibilityTitle)
        .accessibilityIdentifier("mail.whatsApp.inspector.\(action.id)")
    }

    private var identity: some View {
        VStack(spacing: DS.Space.xs) {
            chatPortrait
            Text(title)
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            if isGroup, !roster.isEmpty {
                Text(roster.count == 1 ? "1 member" : "\(roster.count) members")
                    .foregroundStyle(.secondary)
            } else if !isGroup, let phone = WhatsAppNewMessage.displayPhone(for: jid), phone != title {
                Text(phone).foregroundStyle(.secondary)
            }
            if !online {
                Label("Offline", systemImage: "wifi.slash")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var chatPortrait: some View {
        let portrait = WhatsAppChatPortrait(jid: jid, title: title, size: 64)
        if let reference = EntityReference.whatsAppChat(jid, name: title) {
            #if os(macOS)
            EntityNameButton(reference: reference) { portrait }
                .accessibilityLabel("Contact info")
            #elseif os(iOS)
            if let openEntityCard {
                Button {
                    openEntityCard(EntityCardRequest(reference: reference, chatOnScreen: jid))
                } label: { portrait }
                .buttonStyle(.plain)
                .accessibilityLabel("Contact info")
            } else {
                portrait
            }
            #endif
        } else {
            portrait
        }
    }

    @ViewBuilder private func memberRow(_ member: String) -> some View {
        let name = names.person(member, suggested: "")
        let isSelf = names.linkedJID.map(names.key) == member
        let reference = EntityReference(endpoint: .whatsApp(member), name: name, context: "WhatsApp",
                                        phone: WhatsAppNewMessage.displayPhone(for: member))
        let label = HStack(spacing: DS.Space.s) {
            WhatsAppChatPortrait(jid: member, title: name, size: 32)
            Text(name)
            if isSelf {
                Text("You").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        if isSelf {
            label.accessibilityElement(children: .combine)
        } else {
            #if os(macOS)
            EntityNameButton(reference: reference) { label }
            #elseif os(iOS)
            if let openEntityCard {
                Button {
                    openEntityCard(EntityCardRequest(reference: reference, chatOnScreen: jid))
                } label: { label }
                .buttonStyle(.plain)
            } else {
                label.accessibilityElement(children: .combine)
            }
            #endif
        }
    }
}
#if os(iOS)
enum WhatsAppInspectorPreview {
    static var opensOnLaunch: Bool {
        #if DEBUG
        ["--ui-preview", "--mail-fixtures", "--messages-review-inspector"].allSatisfy(ProcessInfo.processInfo.arguments.contains)
        #else
        false
        #endif
    }
}
#endif
#endif
