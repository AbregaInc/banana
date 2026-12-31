#if !BANANA_PUBLIC
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import PhotosUI
#endif

extension View {
    func mailComposerMenu() -> some View {
        menuStyle(.button)
            .menuIndicator(.hidden)
            .menuOrder(.fixed)
    }

    func mailComposerTool() -> some View {
        font(DS.Mail.composerToolFont)
            .symbolRenderingMode(.monochrome)
            .mailSymbolTarget()
    }

    func mailSymbolTarget() -> some View {
        dynamicTypeSize(...DS.Typeface.gridLargest)
            .frame(width: DS.Mail.controlTarget, height: DS.Mail.controlTarget)
            .contentShape(Rectangle())
    }
}

struct MailComposerGlyph: View {
    enum Artwork {
        case symbol(String)
        case banana(BananaControlPlacement)
    }

    let artwork: Artwork
    @ScaledMetric(relativeTo: .callout) private var scaledHeight = DS.Mail.composerGlyphHeight

    var body: some View {
        let size = DS.Mail.composerGlyphSize(scaledHeight: scaledHeight)
        switch artwork {
        case .symbol(let name):
            Image(systemName: name)
                .resizable()
                .scaledToFit()
                .font(DS.Mail.composerToolFont)
                .symbolRenderingMode(.monochrome)
                .frame(width: size.width, height: size.height)
        case .banana(let placement):
            BananaAIIcon(placement: placement, size: size.height)
        }
    }
}

@propertyWrapper
struct MailFormatBarVisibility: DynamicProperty {
    @AppStorage("mailFormatBarShown") private var card = true
    static let boxKey = "mailFormatBarShownInBox"
    @AppStorage(MailFormatBarVisibility.boxKey) private var docked = false
    @Environment(\.mailComposerBox) private var box

    var wrappedValue: Bool {
        get { box == nil ? card : docked }
        nonmutating set {
            if box == nil { card = newValue } else { docked = newValue }
        }
    }
}

struct MailComposerTools: View {
    let model: MailComposerModel
    var maxSlots: Int? = nil
    @ObservedObject private var booking = BookingCenter.shared
    @MailFormatBarVisibility private var showsBar: Bool
    #if os(iOS)
    @State private var showsPhotos = false
    @State private var photos: [PhotosPickerItem] = []
    #endif

    var body: some View {
        Group {
            #if os(iOS)
            if let maxSlots {
                switch maxSlots {
                case 4...:
                    controls(separatePhoto: true)
                case 3:
                    controls(separatePhoto: false)
                case 2:
                    HStack(spacing: 0) {
                        addMenu(includeScheduling: false)
                        schedulingLink
                    }
                    .fixedSize(horizontal: true, vertical: false)
                default:
                    addMenu(includeScheduling: true)
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    controls(separatePhoto: true)
                    controls(separatePhoto: false)
                    HStack(spacing: 0) {
                        addMenu(includeScheduling: false)
                        schedulingLink
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    addMenu(includeScheduling: true)
                }
            }
            #else
            controls(separatePhoto: false)
            #endif
        }
        .background {
            Button("") { model.isChoosingFiles = true }
                .composerShortcut("a", [.command, .shift])
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        #if os(iOS)
        .photosPicker(isPresented: $showsPhotos, selection: $photos, matching: .any(of: [.images, .videos]))
        .onChange(of: photos) { _, items in
            guard !items.isEmpty else { return }
            photos = []
            let files = model.files
            let pending = items.map { item in
                files.beginImport(named: item.supportedContentTypes.contains { $0.conforms(to: .movie) } ? "Video" : "Photo")
            }
            Task { @MainActor in
                for (item, chip) in zip(items, pending) {
                    let file = try? await item.loadTransferable(type: MailPickedFile.self)
                    files.finishImport(chip, url: file?.url)
                }
            }
        }
        #endif
    }

    private var formatToggle: some View {
        Button { showsBar.toggle() } label: {
            MailComposerGlyph(artwork: .symbol("textformat"))
                .foregroundStyle(showsBar ? Color.primary : DS.Palette.quietText)
                .frame(width: DS.Row.iconTile, height: DS.Row.iconTile)
                .background(showsBar ? Color.primary.opacity(DS.Tint.subtle) : .clear,
                            in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
                .mailSymbolTarget()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(showsBar ? "Hide formatting" : "Show formatting")
        .accessibilityAddTraits(showsBar ? .isSelected : [])
        .accessibilityIdentifier(MailID.formatToggle)
        .help(showsBar ? "Hide the format bar" : "Show the format bar")
    }

    private func controls(separatePhoto: Bool) -> some View {
        HStack(spacing: 0) {
            attachControl(separatePhoto: separatePhoto)
            #if os(iOS)
            if separatePhoto { photoControl }
            #endif
            formatToggle
            schedulingLink
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func attachControl(separatePhoto: Bool) -> some View {
        Menu {
            #if os(iOS)
            attachmentChoices(includePhotos: !separatePhoto)
            #else
            Button { model.isChoosingFiles = true } label: { Label("Choose Files\u{2026}", systemImage: "folder") }
            Button { MailIncoming.pasteFromPasteboard(into: model.files) } label: {
                Label("Paste File or Picture", systemImage: "doc.on.clipboard")
            }
            #endif
        } label: {
            MailComposerGlyph(artwork: .symbol("paperclip")).mailSymbolTarget()
        }
        .mailComposerMenu()
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("Attach")
        .accessibilityIdentifier(MailID.attach)
        .help("Attach files (\u{21E7}\u{2318}A)")
    }

    #if os(iOS)
    @ViewBuilder private func attachmentChoices(includePhotos: Bool) -> some View {
        if includePhotos {
            Button { showsPhotos = true } label: { Label("Photos", systemImage: "photo.on.rectangle") }
                .accessibilityIdentifier(MailID.composerPhoto)
        }
        Button { model.isChoosingFiles = true } label: { Label("Files", systemImage: "folder") }
            .accessibilityIdentifier(MailID.attachFiles)
        PasteButton(supportedContentTypes: MailIncoming.types) { providers in
            MailIncoming.receive(providers, into: model.files)
        }
    }

    private func addMenu(includeScheduling: Bool) -> some View {
        Menu {
            attachmentChoices(includePhotos: true)
            Divider()
            Button { showsBar.toggle() } label: {
                Label(showsBar ? "Hide formatting" : "Show formatting", systemImage: "textformat")
            }
            .accessibilityIdentifier(MailID.formatToggle)
            if includeScheduling {
                Divider()
                schedulingChoices
            }
        } label: {
            MailComposerGlyph(artwork: .symbol("plus")).mailSymbolTarget()
        }
        .mailComposerMenu()
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel(includeScheduling ? "Attachments, formatting and scheduling" : "Attachments and formatting")
        .accessibilityIdentifier(MailID.attach)
    }

    private var photoControl: some View {
        Button { showsPhotos = true } label: {
            MailComposerGlyph(artwork: .symbol("photo"))
                .mailSymbolTarget()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Photo")
        .accessibilityIdentifier(MailID.composerPhoto)
    }
    #endif

    @ViewBuilder private var schedulingChoices: some View {
        if booking.isAvailable, booking.pendingHandle == nil, let url = booking.link {
            Button { model.format.requestLinkInsertion(url) } label: {
                Label("Insert scheduling link", systemImage: "link")
            }
            .accessibilityIdentifier(MailID.insertSchedulingLink)
        } else {
            Button { model.format.presentScheduling(.link) } label: {
                Label("Set up scheduling link", systemImage: "link.badge.plus")
            }
            .accessibilityIdentifier(MailID.insertSchedulingLink)
        }
        Button { model.format.presentScheduling(.times) } label: {
            Label("Offer times", systemImage: "calendar.badge.clock")
        }
        .accessibilityIdentifier(MailID.offerTimes)
    }

    private var schedulingLink: some View {
        Menu {
            schedulingChoices
        } label: {
            MailComposerGlyph(artwork: .symbol("calendar.badge.clock"))
                .mailSymbolTarget()
        }
        .mailComposerMenu()
        .buttonStyle(.plain)
        .accessibilityLabel("Scheduling")
        .accessibilityIdentifier(MailID.composerSchedulingLink)
        .help("Scheduling")
    }
}

#endif
