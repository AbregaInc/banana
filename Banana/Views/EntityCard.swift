#if BANANA_UNRELEASED && (os(macOS) || (os(iOS) && BANANA_FEATURE_WHATSAPP))
import SwiftUI

@MainActor protocol WhatsAppPhotoDirectory: AnyObject {
    var portraitSessionID: String? { get }
    func profilePhoto(for jid: String, full: Bool) async -> CGImage?
    func savedProfilePhoto(for jid: String, full: Bool) async -> CGImage?
    func cachedProfilePhoto(for jid: String, full: Bool) -> CGImage?
}

extension WhatsAppPhotoDirectory {
    var portraitSessionID: String? { nil }
    func savedProfilePhoto(for jid: String, full: Bool) async -> CGImage? { nil }
    func cachedProfilePhoto(for jid: String, full: Bool) -> CGImage? { nil }
}

#if os(macOS)
@MainActor protocol MacWhatsAppChatDirectory: WhatsAppPhotoDirectory {
    func openDirectChat(for jid: String) -> (() -> Void)?
}

extension EnvironmentValues {
    @Entry var whatsAppDirectory: (any MacWhatsAppChatDirectory)?
}
#else
extension EnvironmentValues {
    @Entry var whatsAppDirectory: (any WhatsAppPhotoDirectory)?
}
#endif

extension EnvironmentValues {
    @Entry var whatsAppPhotoSession: String?
}

struct WhatsAppProfilePhoto<Placeholder: View>: View {
    let jid: String
    var full = false
    var savedOnly = false
    var thumbnailSize: CGFloat? = nil
    @ViewBuilder var placeholder: () -> Placeholder
    @Environment(\.whatsAppDirectory) private var directory
    @Environment(\.whatsAppPhotoSession) private var session
    private struct Request: Hashable { let session: String?; let jid: String; let full: Bool; let savedOnly: Bool }
    @State private var attempted: Request?
    @State private var loaded: (Request, CGImage)?

    var body: some View {
        let request = Request(session: session, jid: jid, full: full, savedOnly: savedOnly)
        let ready = loaded.flatMap { $0.0 == request ? $0.1 : nil }
            ?? (session == nil ? nil : directory?.cachedProfilePhoto(for: jid, full: full))
        ZStack {
            if let ready {
                Image(decorative: ready, scale: 1).renderingMode(.original).resizable().aspectRatio(contentMode: full ? .fit : .fill)
                    .frame(width: thumbnailSize, height: thumbnailSize).clipped()
            } else if full && session != nil && attempted != request { ProgressView() }
            else { placeholder() }
        }
        .task(id: request) {
            guard session != nil, let directory else { return }
            while !Task.isCancelled {
                let image = savedOnly ? await directory.savedProfilePhoto(for: jid, full: full) : await directory.profilePhoto(for: jid, full: full)
                guard !Task.isCancelled else { return }
                attempted = request
                loaded = image.map { (request, $0) }
                do { try await Task.sleep(for: .seconds(image == nil ? 65 : 905)) } catch { return }
            }
        }
    }
}
#endif

#if os(macOS) && BANANA_UNRELEASED
import SwiftUI
import ContactsUI
import Contacts

struct EntityNameButton<Title: View>: View {
    let reference: EntityReference
    var email: ((String) -> Void)? = nil
    var showDetails: (() -> Void)? = nil
    @ViewBuilder var title: () -> Title
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: { title() }
            .buttonStyle(.plain)
            .accessibilityHint("Shows contact card")
            .popover(isPresented: $showing) {
                EntityCard(reference: reference, email: email, showDetails: showDetails, close: { showing = false })
                    .id(reference)
            }
    }
}

struct EntityCard: View {
    let reference: EntityReference
    var email: ((String) -> Void)? = nil
    var openChat: (() -> Void)? = nil
    var showDetails: (() -> Void)? = nil
    var close: () -> Void = {}
    @Environment(\.whatsAppDirectory) private var directory
    @Environment(\.whatsAppPhotoSession) private var photoSession
    @Environment(\.openURL) private var openURL
    @State private var entity: ContactEntity?
    @State private var revision = 0
    @State private var expanded = false
    @State private var portrait = false
    @State private var permission = CNContactStore.authorizationStatus(for: .contacts)
    @State private var resolved = false
    @State private var contactsFailed = false

    private var profile: EntityProfile { EntityProfile(reference: reference, contact: entity) }

    private func addToContacts(_ draft: EntityContactDraft) {
        contactsFailed = false
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let title = (draft.name ?? draft.phone).components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: " ")
        let file = folder.appending(path: title + ".vcf")
        guard let card = draft.vCard,
              let contacts = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.AddressBook"),
              (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
              (try? card.write(to: file, options: .atomic)) != nil else {
            contactsFailed = true
            return
        }
        NSWorkspace.shared.open([file], withApplicationAt: contacts, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            Task { @MainActor in
                if error == nil { close() } else { contactsFailed = true }
            }
        }
    }

    private var usesSavedPhoto: Bool {
        if case .whatsApp = reference.endpoint { return false }
        return true
    }

    private func changeLink(_ id: String?) {
        UserDefaults.standard.set(id, forKey: EntityContacts.preference(reference.endpoint))
        entity = nil
        resolved = false
        revision += 1
    }

    private func sendEmail(_ address: String) {
        close()
        if let email { email(address) }
        else {
            var components = URLComponents()
            components.scheme = "mailto"
            components.percentEncodedPath = address.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "@.-_+"))) ?? ""
            if let url = components.url { openURL(url) }
        }
    }

    @ViewBuilder private var fallbackPortrait: some View {
        if let data = entity?.thumbnail, let image = NSImage(data: data) {
            Image(nsImage: image).resizable().scaledToFill()
        } else {
            Image(systemName: profile.kind == .organization ? "building.2.fill" : profile.kind == .group ? "person.2.fill" : "person.fill")
                .foregroundStyle(Color.accentColor).frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.accentColor.opacity(0.12))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Group {
                    if let jid = profile.portraitJID, directory != nil {
                        Button { portrait.toggle() } label: { WhatsAppProfilePhoto(jid: jid, savedOnly: usesSavedPhoto, thumbnailSize: 40) { fallbackPortrait } }
                            .buttonStyle(.plain)
                            .accessibilityLabel(portrait ? "Collapse profile photo" : "Expand profile photo")
                    } else { fallbackPortrait }
                }.frame(width: 40, height: 40).clipShape(Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: profile.name).font(.headline).fixedSize(horizontal: false, vertical: true)
                    if let entity, entity.kind == .person, !entity.organization.isEmpty {
                        Text(verbatim: entity.organization).font(.subheadline)
                    }
                    Text(verbatim: reference.context).font(.caption).foregroundStyle(.secondary)
                }
            }
            if portrait, let jid = profile.portraitJID, directory != nil {
                WhatsAppProfilePhoto(jid: jid, full: true, savedOnly: usesSavedPhoto) {
                    WhatsAppProfilePhoto(jid: jid, savedOnly: usesSavedPhoto) { fallbackPortrait }
                }
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: 256, maxHeight: 256)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            let fields = profile.methods
            if !fields.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(Array(fields.prefix(expanded ? fields.count : 2)), id: \.endpoint.key) { field in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(verbatim: field.label).font(.caption).foregroundStyle(.secondary)
                                    Text(verbatim: field.endpoint.value).textSelection(.enabled)
                                }
                                Spacer()
                                if case let .email(address) = field.endpoint {
                                    Button { sendEmail(address) } label: { Image(systemName: "envelope").foregroundStyle(.secondary) }
                                        .iconButton()
                                        .help("Email " + address).accessibilityLabel("Email " + address)
                                }
                                if case .email = reference.endpoint, case let .phone(value) = field.endpoint,
                                   let number = EntityEndpoint.normalizedPhone(value),
                                   let chat = directory?.openDirectChat(for: String(number.dropFirst()) + "@s.whatsapp.net") {
                                    Button { close(); chat() } label: { Image(systemName: "bubble.left").foregroundStyle(.secondary) }
                                        .iconButton()
                                        .help("Open chat with " + value).accessibilityLabel("Open chat with " + value)
                                }
                                Button {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(field.endpoint.value, forType: .string)
                                } label: { Image(systemName: "doc.on.doc").foregroundStyle(.secondary) }
                                .iconButton()
                                .help("Copy " + field.label).accessibilityLabel("Copy " + field.endpoint.value)
                            }
                        }
                    }.padding(.vertical, 2)
                }.frame(maxHeight: 210).fixedSize(horizontal: false, vertical: true)
                if fields.count > 2 {
                    Button(expanded ? "Show less" : "Show all contact methods") { expanded.toggle() }
                }
            }
            let chatAction: (() -> Void)? = {
                if let openChat { return openChat }
                if case let .whatsApp(jid) = reference.endpoint { return directory?.openDirectChat(for: jid) }
                return nil
            }()
            if let chatAction { Button { close(); chatAction() } label: { Label("Message", systemImage: "bubble.left") } }
            if resolved, let draft = profile.unsavedContact {
                Button { addToContacts(draft) } label: { Label("Add to Contacts", systemImage: "person.crop.circle.badge.plus") }
                if contactsFailed { Text("Contacts couldn’t open this card.").font(.caption).foregroundStyle(.red) }
            }
            if let showDetails {
                Button("Message details") {
                    close()
                    showDetails()
                }
                .accessibilityIdentifier("contact.card.messageDetails")
            }
            if reference.allowsMatching {
                if let entity {
                    HStack {
                        Button("Open in Contacts") {
                            var components = URLComponents()
                            components.scheme = "addressbook"
                            components.percentEncodedHost = entity.id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-")))
                            if let url = components.url { openURL(url) }
                        }
                        Spacer()
                        Button("Unlink") { changeLink("") }
                    }.buttonStyle(.link)
                } else if permission == .notDetermined {
                    Button("Allow Contacts access…") {
                        Task {
                            _ = try? await CNContactStore().requestAccess(for: .contacts)
                            permission = CNContactStore.authorizationStatus(for: .contacts)
                            revision += 1
                        }
                    }
                    .help("Ask macOS for permission to match this person with your saved contacts.")
                } else if permission == .authorized {
                    EntityContactPicker { changeLink($0) }
                } else if permission == .denied || permission == .restricted {
                    Link("Contacts Settings\u{2026}", destination: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Contacts")!)
                        .font(.callout)
                }
            }
        }
        .environment(\.whatsAppPhotoSession, photoSession ?? directory?.portraitSessionID)
        .padding(16).frame(width: 288, alignment: .leading)
        .task(id: revision) {
            let match = await EntityContacts.resolve(reference, override: UserDefaults.standard.string(forKey: EntityContacts.preference(reference.endpoint)))
            if !Task.isCancelled { entity = match; resolved = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: .CNContactStoreDidChange)) { _ in
            permission = CNContactStore.authorizationStatus(for: .contacts)
            entity = nil
            resolved = false
            revision += 1
        }
    }
}

private struct EntityContactPicker: NSViewRepresentable {
    let select: (String) -> Void
    final class Coordinator: NSObject, CNContactPickerDelegate {
        let picker = CNContactPicker()
        var select: (String) -> Void
        init(_ select: @escaping (String) -> Void) { self.select = select }
        @objc func choose(_ button: NSButton) {
            picker.delegate = self
            picker.showRelative(to: button.bounds, of: button, preferredEdge: .minY)
        }
        func contactPicker(_ picker: CNContactPicker, didSelect contact: CNContact) { select(contact.identifier) }
    }
    func makeCoordinator() -> Coordinator { Coordinator(select) }
    func makeNSView(context: Context) -> NSButton {
        NSButton(title: "Link to contact…", target: context.coordinator, action: #selector(Coordinator.choose(_:)))
    }
    func updateNSView(_ button: NSButton, context: Context) { context.coordinator.select = select }
}
#endif

#if os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
import ContactsUI
import SwiftUI

struct EntityCardRequest: Identifiable {
    let id = UUID()
    let reference: EntityReference
    var email: ((String) -> Void)? = nil
    var showDetails: (() -> Void)? = nil
    var chatOnScreen: String? = nil
}

extension EnvironmentValues {
    @Entry var whatsAppChatOnScreen: String?
}

private struct OpenEntityCardKey: EnvironmentKey {
    static let defaultValue: (@MainActor (EntityCardRequest) -> Void)? = nil
}

extension EnvironmentValues {
    var openEntityCard: (@MainActor (EntityCardRequest) -> Void)? {
        get { self[OpenEntityCardKey.self] }
        set { self[OpenEntityCardKey.self] = newValue }
    }
}

struct EntityNameButton<Title: View>: View {
    let reference: EntityReference
    var email: ((String) -> Void)? = nil
    var showDetails: (() -> Void)? = nil
    @ViewBuilder var title: () -> Title
    @Environment(\.openEntityCard) private var openEntityCard
    @Environment(\.whatsAppChatOnScreen) private var chatOnScreen
    @State private var showing = false

    var body: some View {
        Button {
            let request = EntityCardRequest(reference: reference, email: email, showDetails: showDetails, chatOnScreen: chatOnScreen)
            if let openEntityCard {
                openEntityCard(request)
            } else {
                showing = true
            }
        } label: { title().contentShape(Rectangle()) }
            .buttonStyle(.borderless)
            .tint(.primary)
            .accessibilityLabel(reference.name)
            .accessibilityHint("Shows contact card")
            .sheet(isPresented: $showing) { MobileEntityCard(reference: reference, email: email, showDetails: showDetails, chatOnScreen: chatOnScreen) }
    }
}

struct MobileEntityCard: View {
    let reference: EntityReference
    var email: ((String) -> Void)? = nil
    var showDetails: (() -> Void)? = nil
    var chatOnScreen: String? = nil
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var whatsApp = MobileWhatsApp.shared
    @State private var entity: ContactEntity?
    @State private var saved: CNContact?
    @State private var revision = 0
    @State private var permission = CNContactStore.authorizationStatus(for: .contacts)
    @State private var showsPhoto = false
    @State private var resolved = false
    @State private var adding: EntityContactDraft?
    @State private var added = false
    @State private var detent = PresentationDetent.medium

    private static let portrait: CGFloat = 48

    private var usesSavedPhoto: Bool {
        if case .whatsApp = reference.endpoint { return false }
        return true
    }

    @ViewBuilder private func savedPicture(_ kind: ContactEntity.Kind) -> some View {
        if let bytes = entity?.thumbnail, let image = UIImage(data: bytes) {
            Image(uiImage: image).resizable().scaledToFill()
        } else {
            Image(systemName: kind == .organization ? "building.2.fill" : kind == .group ? "person.2.fill" : "person.fill")
                .foregroundStyle(Color.accentColor).frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.accentColor.opacity(DS.Tint.fill))
        }
    }

    var body: some View {
        let profile = EntityProfile(reference: reference, contact: entity)
        NavigationStack {
            List {
                Section {
                    HStack {
                        if let jid = profile.portraitJID {
                            Button { showsPhoto = true } label: {
                                WhatsAppProfilePhoto(jid: jid, savedOnly: usesSavedPhoto, thumbnailSize: Self.portrait) { savedPicture(profile.kind) }
                                    .frame(width: Self.portrait, height: Self.portrait).clipShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Open profile photo")
                            .accessibilityIdentifier("contact.card.portrait")
                        } else if let bytes = entity?.thumbnail, let image = UIImage(data: bytes) {
                            Image(uiImage: image).resizable().scaledToFill().frame(width: Self.portrait, height: Self.portrait).clipShape(Circle())
                        }
                        VStack(alignment: .leading) {
                            Text(profile.name).font(.title2.bold())
                            if let entity, !entity.organization.isEmpty, entity.organization != profile.name { Text(entity.organization) }
                            Text(reference.context).foregroundStyle(.secondary)
                        }
                    }
                }
                if let message = profile.whatsAppPerson.flatMap({
                    whatsApp.openDirectChat(for: $0, name: profile.name, besides: chatOnScreen)
                }) {
                    Section {
                        Button {
                            dismiss()
                            Task { @MainActor in message() }
                        } label: { Label("Message", systemImage: "bubble.left") }
                        .accessibilityIdentifier("contact.card.message")
                    }
                }
                ForEach(profile.methods, id: \.endpoint.key) { method in
                    VStack(alignment: .leading) {
                        Text(method.label).font(.caption).foregroundStyle(.secondary)
                        if case let .email(address) = method.endpoint, let email {
                            Button(address) { dismiss(); email(address) }
                        } else {
                            Text(method.endpoint.value).textSelection(.enabled)
                        }
                    }
                }
                if let saved {
                    NavigationLink("All contact details") { SavedContactView(contact: saved) }
                } else {
                    if resolved && !added && profile.unsavedContact != nil {
                        Button {
                            detent = .large
                            adding = profile.unsavedContact
                        } label: { Label("Add to Contacts", systemImage: "person.crop.circle.badge.plus") }
                            .accessibilityIdentifier("contact.card.addToContacts")
                    }
                    if reference.allowsMatching && permission == .notDetermined {
                        Button("Look up in Contacts") {
                            Task {
                                _ = try? await CNContactStore().requestAccess(for: .contacts)
                                refresh()
                            }
                        }
                    }
                }
                if let showDetails {
                    Section {
                        Button("Message details") {
                            dismiss()
                            Task { @MainActor in showDetails() }
                        }
                        .accessibilityIdentifier("contact.card.messageDetails")
                    }
                }
            }
            .navigationTitle("Contact").navigationBarTitleDisplayMode(.inline)
            .toolbar { SheetClose { dismiss() } }
            .navigationDestination(item: $adding) { draft in
                UnknownContactView(draft: draft) {
                    added = true
                    adding = nil
                    refresh()
                }
                .navigationTitle("Add to Contacts").navigationBarTitleDisplayMode(.inline)
            }
            .navigationDestination(isPresented: $showsPhoto) {
                if let jid = profile.portraitJID {
                    WhatsAppProfilePhoto(jid: jid, full: true, savedOnly: usesSavedPhoto) {
                        WhatsAppProfilePhoto(jid: jid, savedOnly: usesSavedPhoto) { savedPicture(profile.kind) }
                    }
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .navigationTitle(profile.name).navigationBarTitleDisplayMode(.inline)
                }
            }
        }
        .modifier(MobileWhatsAppPhotos())
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .onReceive(NotificationCenter.default.publisher(for: .CNContactStoreDidChange)) { _ in refresh() }
        .task(id: revision) {
            let match = await EntityContacts.resolve(reference, override: UserDefaults.standard.string(forKey: EntityContacts.preference(reference.endpoint)))
            let descriptor = CNContactViewController.descriptorForRequiredKeys()
            let contact = await Task.detached {
                guard let match else { return nil as CNContact? }
                return try? CNContactStore().unifiedContact(withIdentifier: match.id, keysToFetch: [descriptor])
            }.value
            if !Task.isCancelled { entity = match; saved = contact; resolved = true }
        }
    }

    private func refresh() {
        permission = CNContactStore.authorizationStatus(for: .contacts)
        entity = nil
        saved = nil
        resolved = false
        revision += 1
    }
}

private struct UnknownContactView: UIViewControllerRepresentable {
    let draft: EntityContactDraft
    let finish: () -> Void

    final class Coordinator: NSObject, CNContactViewControllerDelegate {
        var finish: () -> Void
        init(_ finish: @escaping () -> Void) { self.finish = finish }
        func contactViewController(_ viewController: CNContactViewController, didCompleteWith contact: CNContact?) {
            if contact != nil { finish() }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(finish) }

    func makeUIViewController(context: Context) -> CNContactViewController {
        let controller = CNContactViewController(forUnknownContact: draft.contact)
        controller.contactStore = CNContactStore()
        controller.allowsActions = false
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: CNContactViewController, context: Context) {
        context.coordinator.finish = finish
    }
}

private struct SavedContactView: UIViewControllerRepresentable {
    let contact: CNContact

    func makeUIViewController(context: Context) -> CNContactViewController {
        let controller = CNContactViewController(for: contact)
        controller.allowsEditing = false
        return controller
    }

    func updateUIViewController(_ controller: CNContactViewController, context: Context) {}
}
#endif
