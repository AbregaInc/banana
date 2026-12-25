#if !BANANA_PUBLIC
import SwiftUI
import QuickLook
import UniformTypeIdentifiers
#if os(macOS)
import Security
#endif

private struct MailAttachmentCopy: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .data) { file in
            SentTransferredFile(file.url)
        }
    }

    static let canChooseDestination: Bool = {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let sandbox = SecTaskCopyValueForEntitlement(task, "com.apple.security.app-sandbox" as CFString, nil) as? Bool
        let write = SecTaskCopyValueForEntitlement(task, "com.apple.security.files.user-selected.read-write" as CFString, nil) as? Bool
        return sandbox != true || write == true
        #else
        return true
        #endif
    }()
}

struct MailReceivedAttachments: View {
    private static let limit = 6
    private static let shownBeforeMore = 5

    let files: [MailAttachmentDisplay]
    @ObservedObject var opener: MailAttachmentOpener
    @State private var showsAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            MailFlowLayout(spacing: DS.Space.xs) {
                ForEach(shown) { file in
                    MailReceivedAttachmentChip(file: file, isWaiting: opener.waiting == file.id, didFail: opener.failed.contains(file.id),
                                               progress: opener.progress(for: file.id),
                                               open: { opener.open(file) }, save: { opener.save(file) },
                                               download: { opener.download(file) })
                }
                if hidden > 0 {
                    Button("+\(hidden) more") { showsAll = true }
                        .buttonStyle(.plain)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, DS.Space.s)
                        .padding(.vertical, DS.Space.xs)
                }
            }
            if let notice = opener.notice {
                Text(notice).font(.caption).foregroundStyle(DS.Palette.warning)
            }
        }
    }

    private var shown: [MailAttachmentDisplay] {
        files.count > Self.limit && !showsAll ? Array(files.prefix(Self.shownBeforeMore)) : files
    }

    private var hidden: Int { files.count - shown.count }
}

private struct MailReceivedAttachmentChip: View {
    let file: MailAttachmentDisplay
    let isWaiting: Bool
    let didFail: Bool
    @ObservedObject var progress: MailProgress
    let open: () -> Void
    let save: () -> Void
    let download: () -> Void
    @ScaledMetric(relativeTo: .body) private var glyphSlot = DS.Mail.glyphSlot

    private var transfer: MailAttachmentDisplay.Transfer? {
        file.transfer(canChooseDestination: MailAttachmentCopy.canChooseDestination)
    }

    private func transferIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.body)
            .frame(minWidth: DS.Row.minHeight, minHeight: DS.Row.minHeight)
            .contentShape(Rectangle())
    }

    @ViewBuilder private var transferButton: some View {
        switch transfer {
        case .save:
            Button(action: save) { transferIcon("arrow.down.circle") }
                .help("Save Attachment…")
                .accessibilityLabel("Save Attachment… \(file.name)")
                .accessibilityIdentifier("mail.attachment.save." + file.name)
        case .download:
            Button(action: download) { transferIcon("arrow.down.circle") }
                .help("Download Attachment")
                .accessibilityLabel("Download \(file.name)")
                .accessibilityIdentifier("mail.attachment.download." + file.name)
        case .share(let url):
            ShareLink(item: url) { transferIcon("square.and.arrow.up") }
                .help("Share Attachment…")
                .accessibilityLabel("Share \(file.name)")
                .accessibilityIdentifier("mail.attachment.share." + file.name)
        case nil:
            EmptyView()
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            #if os(macOS)
            if !file.isProgram, let url = file.localFile {
                previewButton.draggable(MailAttachmentCopy(url: url))
            } else {
                previewButton
            }
            #else
            previewButton
            #endif
            transferButton.buttonStyle(.plain).disabled(isWaiting)
        }
        .background(Color.primary.opacity(DS.Tint.soft), in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
        .contextMenu {
            if !file.isProgram {
                if transfer == .save {
                    Button("Save Attachment…", action: save).disabled(isWaiting)
                } else if transfer == .download {
                    Button("Download Attachment", action: download).disabled(isWaiting)
                }
                if let url = file.localFile { ShareLink(item: url) }
            }
        }
    }

    private var previewButton: some View {
        Button(action: open) {
            HStack(alignment: .center, spacing: DS.Space.s) {
                Image(systemName: file.symbol)
                    .foregroundStyle(file.isProgram ? DS.Palette.warning : .secondary)
                    .frame(width: glyphSlot)
                VStack(alignment: .leading, spacing: DS.Space.hair) {
                    Text(file.name).font(.callout).lineLimit(1).truncationMode(.middle)
                    Text(file.sizeText + " \u{00B7} " + file.kindText)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if didFail {
                        Text("Couldn\u{2019}t download \u{00B7} Retry")
                            .font(.caption).foregroundStyle(DS.Palette.warning)
                            .accessibilityIdentifier(MailID.attachmentFailure)
                    } else if let note = file.note {
                        Text(note)
                            .font(.caption).foregroundStyle(DS.Palette.warning)
                            .accessibilityIdentifier(MailID.attachmentNote)
                    }
                }
                if isWaiting {
                    if progress.fraction > 0, progress.fraction < 1 {
                        ProgressView(value: progress.fraction).progressViewStyle(.circular).controlSize(.mini)
                    } else {
                        ProgressView().controlSize(.mini)
                    }
                } else if didFail {
                    Image(systemName: "arrow.clockwise").foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, DS.Space.s)
            .padding(.vertical, DS.Space.xs)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(file.name), \(file.sizeText), \(file.kindText)")
        .accessibilityValue(didFail ? "Couldn\u{2019}t download, retry" : isWaiting ? "Downloading" : "")
        .accessibilityIdentifier(MailID.receivedAttachment(file.name))
    }
}

struct MailAttachmentPreviewHost: ViewModifier {
    @ObservedObject var opener: MailAttachmentOpener

    func body(content: Content) -> some View {
        content
            .quickLookPreview($opener.preview)
            .fileExporter(isPresented: Binding(
                get: { MailAttachmentCopy.canChooseDestination && opener.export != nil },
                set: { if !$0 { opener.export = nil } }
            ), item: opener.export?.localFile.map { MailAttachmentCopy(url: $0) },
            defaultFilename: opener.export?.name) { result in
                if case .failure = result { opener.exportFailed() }
            }
    }
}

#endif
