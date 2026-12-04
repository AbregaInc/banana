#if !BANANA_PUBLIC
import SwiftUI

struct MailSendLaterButton: View {
    @ObservedObject var model: MailComposerModel

    var body: some View {
        Button { model.toggleTimePicker() } label: {
            Image(systemName: model.schedule == nil ? "clock" : "clock.fill")
                .frame(width: DS.Row.minHeight, height: DS.Mail.header)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .composerShortcut("l", [.command, .shift])
        .disabled(!model.isReady)
        .accessibilityLabel(MailScheduleCopy.sendLater)
        .accessibilityIdentifier(MailID.composerSendLater)
        .help("\(MailScheduleCopy.sendLater) (\u{21E7}\u{2318}L)")
    }
}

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
                    Image(systemName: "clock").foregroundStyle(DS.Palette.info)
                    Text(line).font(.callout).monospacedDigit()
                    Spacer(minLength: 0)
                    Button { model.clearSchedule() } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                            .frame(width: DS.Mail.glyphSlot, height: DS.Mail.glyphSlot)
                            .contentShape(Rectangle())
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
                Image(systemName: "clock").foregroundStyle(.secondary)
                TextField(MailScheduleCopy.pickerPrompt, text: $picker.text)
                    .textFieldStyle(.plain)
                    .focused($isTyping)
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
                    .accessibilityIdentifier(MailID.timePickerField)
                Button(action: close) {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
            .padding(.horizontal, DS.Space.m)
            .frame(height: DS.Row.minHeight)
            MailDivider(axis: .horizontal)
            if picker.isPast {
                Text(MailScheduleCopy.inThePast)
                    .font(.callout).foregroundStyle(DS.Palette.danger)
                    .padding(.horizontal, DS.Space.m)
                    .frame(height: DS.Mail.oneLineRow, alignment: .leading)
                    .accessibilityIdentifier(MailID.timePickerPast)
            }
            ForEach(Array(picker.rows.enumerated()), id: \.element.id) { index, row in
                Button { choose(row.date) } label: {
                    HStack(spacing: DS.Space.s) {
                        Text(row.title).font(.callout).lineLimit(1)
                        Spacer(minLength: DS.Space.s)
                        Text(row.time).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, DS.Space.m)
                    .frame(height: DS.Mail.oneLineRow)
                    .background(index == picker.highlighted && !picker.isPast ? DS.Palette.selection : .clear,
                                in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(MailID.timePickerRow(row.id))
            }
            extra
            if !picker.note.isEmpty {
                MailDivider(axis: .horizontal)
                Text(picker.note)
                    .font(.caption).foregroundStyle(.secondary)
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
}

extension MailTimePickerPanel where Extra == EmptyView {
    init(picker: MailTimePickerModel, choose: @escaping (Date) -> Void, close: @escaping () -> Void) {
        self.init(picker: picker, choose: choose, close: close) { EmptyView() }
    }
}

#endif
