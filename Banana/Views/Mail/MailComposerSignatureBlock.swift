#if !BANANA_PUBLIC
import SwiftUI

struct MailSignatureBlock: View {
    @ObservedObject var model: MailComposerModel
    var compact = false

    var body: some View {
        if model.isChangingIdentity {
            ProgressView()
                .controlSize(.small)
                .frame(minWidth: DS.Mail.controlTarget, minHeight: DS.Mail.controlTarget)
                .accessibilityLabel("Updating signature")
        } else if let part = model.signature {
            if compact {
                Menu {
                    Section {
                        remove
                    } header: {
                        Text(part.attribution.isEmpty ? "Signature" : part.attribution)
                    }
                } label: {
                    title("Signature", symbol: "signature")
                }
                .mailComposerMenu()
                .buttonStyle(.plain)
                .accessibilityLabel("Signature")
                .accessibilityValue("Included")
                .accessibilityIdentifier(MailID.composerSignatureMenu)
            } else {
                block(part)
            }
        } else if model.canPutSignatureBack {
            Button { model.putSignatureBack() } label: {
                title("Add signature", symbol: "pencil.tip.crop.circle.badge.plus")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Add signature")
            .accessibilityIdentifier(MailID.composerSignaturePutBack)
        }
    }

    private func title(_ text: String, symbol: String) -> some View {
        ViewThatFits(in: .horizontal) {
            if compact {
                MailComposerHeaderLabel(disclosure: model.signature != nil) {
                    Text(text)
                }
                .fixedSize()
            } else {
                Label(text, systemImage: symbol).font(DS.Mail.composerFieldFont).fixedSize()
            }
            Image(systemName: symbol).mailComposerTool()
        }
        .foregroundStyle(DS.Palette.quietText)
        .frame(minWidth: DS.Mail.controlTarget, minHeight: DS.Mail.controlTarget)
        .contentShape(Rectangle())
    }

    private var remove: some View {
        Button { model.removeSignature() } label: {
            Label("Remove signature", systemImage: "minus.circle")
        }
        .accessibilityLabel("Remove signature")
        .accessibilityIdentifier(MailID.composerSignatureRemove)
    }

    private func block(_ part: MailDraftPart) -> some View {
        HStack(alignment: .top, spacing: DS.Space.xs) {
            MailSignaturePreview(part: part)
            Menu { remove } label: {
                Image(systemName: "signature")
                    .foregroundStyle(DS.Palette.quietText)
                    .mailComposerTool()
            }
            .mailComposerMenu()
            .buttonStyle(.plain)
            .accessibilityLabel("Signature options")
            .accessibilityValue("Included")
            .accessibilityIdentifier(MailID.composerSignatureMenu)
            .help("Signature options")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(MailID.composerSignature)
    }
}

struct MailSignaturePreview: View {
    let part: MailDraftPart

    var body: some View {
        Group {
            if let text = part.text {
                MailTextView(text: text, secondary: true)
            } else {
                Text(part.attribution.isEmpty ? "Signature" : part.attribution)
                    .foregroundStyle(DS.Palette.quietText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#endif
