#if !BANANA_PUBLIC
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import PhotosUI
#endif

struct MailComposerTools: View {
    static let footerRoom: CGFloat = 440

    let files: MailComposerFiles
    let chords: MailComposerChords
    let format: MailComposerFormat
    var isReadOnly = false
    @ObservedObject private var booking = BookingCenter.shared
    @State private var showsBookingSettings = false
    @AppStorage("mailFormatBarShown") private var showsCardBar = true
    @AppStorage(MailComposerBoxStyle.formatBarKey) private var showsBoxBar = false
    @Environment(\.mailComposerBox) private var box
    private var showsBar: Bool {
        get { box == nil ? showsCardBar : showsBoxBar }
        nonmutating set { if box == nil { showsCardBar = newValue } else { showsBoxBar = newValue } }
    }
    @State private var showsFilePanel = false
    @State private var chordOwner = UUID()
    #if os(iOS)
    @State private var showsPhotos = false
    @State private var photos: [PhotosPickerItem] = []
    #endif

    var body: some View {
        HStack(spacing: 0) {
            attachControl
            if box != nil { photoControl }
            formatToggle
            schedulingLink
        }
        .background {
            Button("") { showsFilePanel = true }
                .composerShortcut("a", [.command, .shift])
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        .sheet(isPresented: $showsBookingSettings, onDismiss: { format.isPresentingSheet = false }) {
            NavigationStack {
                BookingSettingsView().toolbar { SheetClose { showsBookingSettings = false } }
            }
            .toastHost()
        }
        .fileImporter(isPresented: $showsFilePanel, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { files.add(urls) }
        }
        #if os(macOS)
        .onAppear { chords.register(.attach, owner: chordOwner) { showsFilePanel = true } }
        .onDisappear { chords.unregister(owner: chordOwner) }
        #endif
        #if os(iOS)
        .photosPicker(isPresented: $showsPhotos, selection: $photos, matching: .any(of: [.images, .videos]))
        .onChange(of: photos) { _, items in
            guard !items.isEmpty else { return }
            photos = []
            Task { @MainActor in
                for item in items {
                    if let file = try? await item.loadTransferable(type: MailPickedFile.self) {
                        files.add([file.url])
                    }
                }
            }
        }
        #endif
    }

    private var formatToggle: some View {
        Button { showsBar.toggle() } label: {
            Text("Aa")
                .font(.callout.weight(.semibold))
                .frame(width: DS.Row.minHeight, height: DS.Mail.header)
                .foregroundStyle(showsBar ? Color.primary : .secondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(showsBar ? "Hide formatting" : "Show formatting")
        .accessibilityIdentifier(MailID.formatToggle)
        .help(showsBar ? "Hide the format bar" : "Show the format bar")
    }

    @ViewBuilder private var attachControl: some View {
        #if os(iOS)
        Menu {
            Button { showsPhotos = true } label: { Label("Photos", systemImage: "photo.on.rectangle") }
            Button { showsFilePanel = true } label: { Label("Files", systemImage: "folder") }
            PasteButton(supportedContentTypes: MailIncoming.types) { providers in
                MailIncoming.receive(providers, into: files)
            }
        } label: { attachLabel }
        .accessibilityLabel("Attach")
        .accessibilityIdentifier(MailID.attach)
        #else
        Menu {
            Button { showsFilePanel = true } label: { Label("Choose Files\u{2026}", systemImage: "folder") }
            Button { MailIncoming.pasteFromPasteboard(into: files) } label: {
                Label("Paste File or Picture", systemImage: "doc.on.clipboard")
            }
        } label: { attachLabel }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Attach")
        .accessibilityIdentifier(MailID.attach)
        .help("Attach files (\u{21E7}\u{2318}A)")
        #endif
    }

    @ViewBuilder private var photoControl: some View {
        Button {
            #if os(iOS)
            showsPhotos = true
            #else
            showsFilePanel = true
            #endif
        } label: {
            Image(systemName: "photo")
                .frame(width: DS.Row.minHeight, height: DS.Mail.header)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Photo")
        .accessibilityIdentifier(MailID.composerPhoto)
    }

    private var schedulingLink: some View {
        Button {
            guard !isReadOnly else { return }
            if booking.isAvailable, booking.pendingHandle == nil, let url = booking.link {
                format.requestLinkInsertion(url)
            } else {
                format.isPresentingSheet = true
                showsBookingSettings = true
            }
        } label: {
            Image(systemName: "calendar.badge.clock")
                .frame(width: DS.Row.minHeight, height: DS.Mail.header)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(isReadOnly)
        .accessibilityLabel("Insert scheduling link")
        .accessibilityIdentifier(MailID.composerSchedulingLink)
        .help("Insert scheduling link")
    }

    private var attachLabel: some View {
        Image(systemName: "paperclip")
            .frame(width: DS.Row.minHeight, height: DS.Mail.header)
            .contentShape(Rectangle())
    }
}

#endif
