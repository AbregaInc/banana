#if !BANANA_PUBLIC
import SwiftUI

struct MailSnoozeMenu: View {
    let session: MailSession
    let target: MailConversationID?
    @ObservedObject private var commands: MailCommandState
    @Environment(\.layoutClass) private var layoutClass

    init(session: MailSession, target: MailConversationID? = nil) {
        self.session = session
        self.target = target
        _commands = ObservedObject(wrappedValue: session.commands)
    }

    private var asSheet: Bool {
        #if os(macOS)
        false
        #else
        layoutClass == .compact
        #endif
    }

    var body: some View {
        let state = commands.snapshot
        let probe = MailAction.snooze(until: .distantFuture, ifNoReply: false)
        let enabled = target == nil ? state.canSnooze : session.canPerform(probe, on: target)
        Group {
            if asSheet {
                Button { session.askToSnooze(target) } label: { Label("Snooze\u{2026}", systemImage: "clock") }
                    .accessibilityIdentifier(MailID.snoozeMenu)
            } else {
                Menu {
                    ForEach(MailTimePresets.snoozeRows(now: session.clock()), id: \.id) { preset in
                        Button {
                            let fresh = MailTimePresets.snoozeRows(now: session.clock()).first { $0.id == preset.id }
                            session.snooze(until: (fresh ?? preset).date, on: target)
                        } label: {
                            Text(preset.title)
                            Text(MailScheduleCopy.when(preset.date, now: session.clock()))
                        }
                        .accessibilityIdentifier(MailID.snoozePreset(preset.id))
                    }
                    Divider()
                    Button("Pick a date and time\u{2026}") { session.askToSnooze(target, custom: true) }
                        .accessibilityIdentifier(MailID.snoozeCustom)
                    if state.scope.place == .mailbox(.snoozed) {
                        Button("Unsnooze") { session.unsnooze(target) }
                            .accessibilityIdentifier(MailID.unsnooze)
                    }
                } label: { Label("Snooze", systemImage: "clock") }
                .accessibilityIdentifier(MailID.snoozeMenu)
            }
        }
        .disabled(!enabled)
    }
}

struct MailSnoozeSheetHost: ViewModifier {
    let session: MailSession
    @ObservedObject var navigation: MailNavigation

    func body(content: Content) -> some View {
        content.sheet(item: Binding(get: { navigation.snoozeAsk }, set: { if $0 == nil { session.closeSnoozePicker() } })) { ask in
            MailSnoozeSheet(session: session, ask: ask)
        }
    }
}

struct MailSnoozeSheet: View {
    let session: MailSession
    let ask: MailSnoozeAsk
    @StateObject private var picker: MailTimePickerModel
    @State private var custom: Bool
    @State private var date: Date

    init(session: MailSession, ask: MailSnoozeAsk) {
        self.session = session
        self.ask = ask
        _picker = StateObject(wrappedValue: MailTimePickerModel(snoozingAt: session.clock))
        _custom = State(initialValue: ask.custom)
        _date = State(initialValue: MailTimePresets.tomorrowMorning(now: session.clock(), calendar: .current))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.m) {
                if custom { customPicker } else {
                    MailTimePickerPanel(picker: picker, choose: { session.snooze(until: $0, on: ask.target) },
                                        close: { session.closeSnoozePicker() }) {
                        MailDivider(axis: .horizontal)
                        row("Pick a date and time\u{2026}", id: MailID.snoozeCustom) { custom = true }
                        if ask.isSnoozed {
                            row("Unsnooze", id: MailID.unsnooze) { session.unsnooze(ask.target) }
                        }
                    }
                }
            }
            .padding(DS.Space.m)
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #else
        .frame(width: 420, height: custom ? 460 : 360)
        #endif
        .accessibilityIdentifier(MailID.snoozeSheet)
    }

    private func row(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).font(.callout)
                Spacer(minLength: DS.Space.s)
            }
            .padding(.horizontal, DS.Space.m)
            .frame(height: DS.Mail.oneLineRow)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private var customPicker: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            Text(picker.title).font(.headline)
            DatePicker("", selection: $date, in: session.clock()..., displayedComponents: [.date, .hourAndMinute])
                .datePickerStyle(.graphical)
                .labelsHidden()
                .accessibilityIdentifier(MailID.snoozeCustomPicker)
            HStack {
                Button("Cancel") { session.closeSnoozePicker() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Snooze") { session.snooze(until: date, on: ask.target) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(date <= session.clock())
                    .accessibilityIdentifier(MailID.snoozeCustomDone)
            }
        }
    }
}

#endif
