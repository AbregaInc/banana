#if !BANANA_PUBLIC
import SwiftUI

struct MailSignatureBlock: View {
    @ObservedObject var model: MailComposerModel

    var body: some View {
        Group {
            if let part = model.signature {
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    HStack(spacing: DS.Space.s) {
                        Label("Signature", systemImage: "signature")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Button { model.removeSignature() } label: {
                            Image(systemName: "xmark")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.secondary)
                                .frame(width: DS.Mail.glyphSlot, height: DS.Mail.glyphSlot)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove signature")
                        .accessibilityIdentifier(MailID.composerSignatureRemove)
                        .help("Send this message without its signature")
                    }
                    if let text = part.text {
                        MailTextView(text: text, secondary: true)
                    }
                }
                .padding(.top, DS.Space.xs)
                .overlay(alignment: .top) { MailDashedLine() }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(MailID.composerSignature)
            } else if model.canPutSignatureBack {
                Button { model.putSignatureBack() } label: {
                    Label("Signature removed from this message \u{00B7} Put it back", systemImage: "arrow.uturn.backward")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .padding(.top, DS.Space.xs)
                .accessibilityIdentifier(MailID.composerSignaturePutBack)
            }
        }
    }
}

private struct MailDashedLine: View {
    var body: some View {
        Rectangle()
            .stroke(DS.Palette.gridHour, style: StrokeStyle(lineWidth: 1, dash: [DS.Space.xs, DS.Space.xs]))
            .frame(height: 1)
    }
}

#endif
