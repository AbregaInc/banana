#if !BANANA_PUBLIC
import SwiftUI
import QuickLook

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
                                               progress: opener.progress(for: file.id)) {
                        opener.open(file)
                    }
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
    @ScaledMetric(relativeTo: .body) private var glyphSlot = DS.Mail.glyphSlot

    var body: some View {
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
                } else if file.localFile == nil, !file.isProgram {
                    Image(systemName: didFail ? "arrow.clockwise" : "arrow.down.circle").foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, DS.Space.s)
            .padding(.vertical, DS.Space.xs)
            .background(Color.primary.opacity(DS.Tint.soft), in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let url = file.localFile, !file.isProgram { ShareLink(item: url) }
        }
        .accessibilityLabel("\(file.name), \(file.sizeText), \(file.kindText)")
        .accessibilityValue(didFail ? "Couldn\u{2019}t download, retry" : isWaiting ? "Downloading" : "")
        .accessibilityIdentifier(MailID.receivedAttachment(file.name))
    }
}

struct MailAttachmentPreviewHost: ViewModifier {
    @ObservedObject var opener: MailAttachmentOpener

    func body(content: Content) -> some View {
        content.quickLookPreview($opener.preview)
    }
}

#endif
