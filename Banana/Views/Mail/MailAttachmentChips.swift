#if !BANANA_PUBLIC
import SwiftUI

struct MailAttachmentChips: View {
    let session: MailSession
    let model: MailComposerModel
    @ObservedObject var files: MailComposerFiles

    var body: some View {
        if !files.isEmpty || files.notice != nil {
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                if !files.isEmpty {
                    MailFlowLayout(spacing: DS.Space.xs) {
                        ForEach(files.shown) { attachment in
                            MailAttachmentChip(
                                attachment: attachment,
                                look: { files.look(at: attachment.id) },
                                remove: { session.removeAttachment(attachment.id, from: model) })
                        }
                        ForEach(files.pending) { waiting in
                            HStack(spacing: DS.Space.xs) {
                                ProgressView().controlSize(.small)
                                Text(waiting.name).font(.callout).lineLimit(1).truncationMode(.middle)
                            }
                            .foregroundStyle(DS.Palette.quietText)
                            .padding(.horizontal, DS.Space.s)
                            .padding(.vertical, DS.Mail.tokenTextPadding)
                            .frame(minHeight: DS.Mail.controlTarget)
                            .background { MailComposerTokenBackground() }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Attaching \(waiting.name)")
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier(MailID.attachments)
                }
                if let summary = files.summary {
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(files.isOver ? DS.Palette.danger : DS.Palette.quietText)
                        .accessibilityIdentifier(MailID.attachmentsSummary)
                }
                if let notice = files.notice {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(DS.Palette.danger)
                        .accessibilityIdentifier(MailID.attachmentsNotice)
                }
            }
        }
    }
}

private struct MailAttachmentChip: View {
    let attachment: MailDraftAttachmentDisplay
    let look: () -> Void
    let remove: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let details = typeSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Space.hair))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: DS.Space.xs))
        HStack(spacing: 0) {
            Button(action: look) {
                HStack(spacing: DS.Space.xs) {
                    Image(systemName: attachment.symbol)
                        .font(.caption)
                        .foregroundStyle(attachment.isProgram ? DS.Palette.warning : DS.Palette.quietText)
                    details {
                        Text(attachment.name).font(.callout).lineLimit(1).truncationMode(.middle)
                        Text(attachment.sizeText).font(.caption).foregroundStyle(DS.Mail.composerDetail)
                            .lineLimit(1).layoutPriority(1)
                    }
                }
                .padding(.leading, DS.Space.s)
                .padding(.vertical, DS.Mail.tokenTextPadding)
                .frame(minHeight: DS.Mail.controlTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(attachment.name), \(attachment.sizeText)")
            .disabled(attachment.isProgram || attachment.file == nil)
            .accessibilityHint(attachment.isProgram ? MailAttachmentText.program :
                (attachment.file == nil ? "Preview unavailable" : "Preview attachment"))
            .accessibilityIdentifier(MailID.attachmentChip(attachment.name))
            Button(action: remove) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(DS.Palette.quietText)
                    .mailSymbolTarget()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(attachment.name)")
            .accessibilityIdentifier(MailID.attachmentRemove(attachment.name))
        }
        .background { MailComposerTokenBackground() }
    }
}

#endif
