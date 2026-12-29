#if !BANANA_PUBLIC
import SwiftUI

struct MailSendLaterPanel: View {
    @ObservedObject var model: MailComposerModel

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            if let picker = model.timePicker {
                MailTimePickerPanel(picker: picker, choose: { model.chooseSchedule($0) },
                                    close: { model.toggleTimePicker() })
            }
            if let line = model.scheduleLine {
                HStack(spacing: DS.Space.s) {
                    Image(systemName: "clock").foregroundStyle(DS.Palette.quietText)
                    Text(line).font(.callout).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button { model.clearSchedule() } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(DS.Palette.quietText)
                            .mailSymbolTarget()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(MailScheduleCopy.clear)
                    .accessibilityIdentifier(MailID.composerScheduleClear)
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(MailID.composerSchedule)
            }
        }
    }
}

struct MailTimePickerPanel<Extra: View>: View {
    @ObservedObject var picker: MailTimePickerModel
    let choose: (Date) -> Void
    let close: () -> Void
    @ViewBuilder var extra: Extra

    @Environment(\.layoutClass) private var layoutClass
    @FocusState private var isTyping: Bool

    private var takesTheCaret: Bool {
        #if os(macOS)
        true
        #else
        layoutClass == .regular
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DS.Space.s) {
                Image(systemName: "clock").foregroundStyle(DS.Palette.quietText)
                TextField(MailScheduleCopy.pickerPrompt, text: $picker.text)
                    .textFieldStyle(.plain)
                    .focused($isTyping)
                    .frame(minHeight: DS.Mail.controlTarget)
                    .onSubmit { if let date = picker.chosen() { choose(date) } }
                    .onKeyPress(.downArrow) {
                        picker.moveHighlight(by: 1)
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        picker.moveHighlight(by: -1)
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        close()
                        return .handled
                    }
                    .accessibilityLabel(picker.title)
                    .accessibilityHint("For example, tomorrow at 9 AM or in two hours.")
                    .accessibilityIdentifier(MailID.timePickerField)
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(DS.Palette.quietText)
                        .mailSymbolTarget()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
            .padding(.leading, DS.Space.m)
            .frame(minHeight: DS.Mail.oneLineRow)
            MailDivider(axis: .horizontal)
            if picker.isPast {
                Text(MailScheduleCopy.inThePast)
                    .font(.callout).foregroundStyle(DS.Palette.danger)
                    .padding(.horizontal, DS.Space.m)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: DS.Mail.oneLineRow, alignment: .leading)
                    .accessibilityIdentifier(MailID.timePickerPast)
            }
            ViewThatFits(in: .horizontal) {
                choices(stacked: false)
                choices(stacked: true)
            }
            .fixedSize(horizontal: false, vertical: true)
            extra
            if !picker.note.isEmpty {
                MailDivider(axis: .horizontal)
                Text(picker.note)
                    .font(.caption).foregroundStyle(DS.Mail.composerDetail)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(DS.Space.m)
            }
        }
        .background(Color.primary.opacity(DS.Tint.wash),
                    in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).strokeBorder(DS.Palette.separator)
        }
        .task {
            guard takesTheCaret else { return }
            isTyping = true
            await MailCaretChase.run(isWanted: { !Task.isCancelled }, isThere: { isTyping },
                                     ask: { isTyping = true }, landed: {})
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(MailID.timePicker)
    }

    private func choices(stacked: Bool) -> some View {
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Space.hair))
            : AnyLayout(HStackLayout(spacing: DS.Space.s))
        return VStack(spacing: 0) {
            ForEach(Array(picker.rows.enumerated()), id: \.element.id) { index, row in
                Button { choose(row.date) } label: {
                    layout {
                        Text(row.title).fixedSize(horizontal: !stacked, vertical: true)
                        if !stacked { Spacer(minLength: 0) }
                        Text(row.time).monospacedDigit().foregroundStyle(DS.Mail.composerDetail)
                            .fixedSize(horizontal: !stacked, vertical: true)
                    }
                    .font(.callout)
                    .multilineTextAlignment(.leading)
                    .padding(.horizontal, DS.Space.m)
                    .padding(.vertical, stacked ? DS.Space.s : DS.Space.xs)
                    .frame(maxWidth: .infinity, minHeight: DS.Mail.oneLineRow, alignment: .leading)
                    .background(index == picker.highlighted && !picker.isPast ? DS.Palette.selection : .clear,
                                in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(MailID.timePickerRow(row.id))
            }
        }
    }
}

extension MailTimePickerPanel where Extra == EmptyView {
    init(picker: MailTimePickerModel, choose: @escaping (Date) -> Void, close: @escaping () -> Void) {
        self.init(picker: picker, choose: choose, close: close) { EmptyView() }
    }
}

#endif
