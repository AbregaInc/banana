import SwiftUI

struct OneOffAlarmSheet: View {
    @EnvironmentObject var alarms: AlarmStore
    @ObservedObject private var hub = HubStatusStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var fire: Date = Date().addingTimeInterval(3600)
    @State private var label: String = ""
    @State private var busy = false
    #if os(iOS)
    @State private var removingSlot: Int?
    #endif

    private let onHub = DeviceRole.current.isHub

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            MacSheetHeader("Alarms")
            alarmForm
                .editingFormStyle()
            MacSheetFooter {
                Button("Close") { dismiss() }
                    .buttonStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("sheet.close")
                Button {
                    busy = true
                    Task {
                        if await alarms.addOneOff(at: fire, label: label) { label = "" }
                        busy = false
                    }
                } label: {
                    if busy {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Set Alarm")
                    }
                }
                .buttonStyle(.primary)
                .keyboardShortcut(.defaultAction)
                .disabled(busy)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(minWidth: 420, idealWidth: 440, maxWidth: .infinity,
               minHeight: 230, idealHeight: alarms.oneOffAlarms.isEmpty ? 250 : min(440, 250 + CGFloat(alarms.oneOffAlarms.count) * 48),
               maxHeight: .infinity)
        .alert("Alarm", isPresented: Binding(
            get: { alarms.errorMessage != nil },
            set: { if !$0 { alarms.errorMessage = nil } }
        )) { Button("OK", role: .cancel) { alarms.errorMessage = nil } }
        message: { Text(alarms.errorMessage ?? "") }
        #else
        NavigationStack {
            alarmForm
                .navigationTitle("Alarms")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { SheetClose { dismiss() } }
                .alert("Alarm", isPresented: Binding(
                    get: { alarms.errorMessage != nil },
                    set: { if !$0 { alarms.errorMessage = nil } }
                )) { Button("OK", role: .cancel) { alarms.errorMessage = nil } }
                message: { Text(alarms.errorMessage ?? "") }
        }
        #endif
    }

    private var alarmForm: some View {
        Form {
            Section {
                MomentField("Date & Time", selection: $fire, from: Date())
                #if os(macOS)
                LabeledContent("Label") {
                    TextField("Label", text: $label, prompt: Text("Optional"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.leading)
                        .frame(width: 210)
                }
                #else
                TextField("Label (optional)", text: $label)
                Button {
                    busy = true
                    Task {
                        if await alarms.addOneOff(at: fire, label: label) { label = "" }
                        busy = false
                    }
                } label: {
                    HStack {
                        Label("Set alarm", systemImage: "alarm.waves.left.and.right")
                        Spacer()
                        if busy { ProgressView() }
                    }
                }
                .disabled(busy)
                #endif
            } header: {
                Text("New alarm")
            }

            #if os(iOS)
            if !alarms.enabled.isEmpty {
                Section("Daily on this device") {
                    ForEach(alarms.enabled.sorted(), id: \.self) { slot in
                        let time = TimeSlot.formatted(slot)
                        HStack {
                            Text(time).monospacedDigit()
                            if alarms.manualSuspended {
                                Text("Paused").foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Remove", systemImage: "trash", role: .destructive) { removingSlot = slot }
                                .labelStyle(.iconOnly)
                                .iconButton()
                                .accessibilityLabel("Remove daily alarm at \(time)")
                                .disabled(alarms.restoringDailyAlarms)
                                .confirmationDialog("Remove the daily alarm at \(time)?", isPresented: Binding(
                                    get: { removingSlot == slot },
                                    set: { if !$0 { removingSlot = nil } }
                                ), titleVisibility: .visible) {
                                    Button("Remove daily alarm", role: .destructive) {
                                        Task { await alarms.setEnabled(false, slot: slot) }
                                    }
                                }
                        }
                    }
                }
            }
            #endif

            if !alarms.oneOffAlarms.isEmpty {
                Section("Scheduled") {
                    ForEach(alarms.oneOffAlarms) { alarm in
                        row(alarm)
                    }
                }
            }
        }
        .editingFormStyle()
    }

    private func row(_ alarm: OneOffAlarm) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "alarm").foregroundStyle(DS.Palette.accent).frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(alarm.fire, format: .dateTime.weekday(.abbreviated).hour().minute())
                    .font(.body).monospacedDigit()
                if !alarm.label.isEmpty {
                    Text(alarm.label).font(.caption).foregroundStyle(.secondary)
                }
                if !onHub {
                    Text(PhoneStatusText(status: hub.status).alarmLine(alarm.id))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Button(role: .destructive) { DeleteUndo.alarm(alarm.id, in: alarms) } label: {
                Image(systemName: "trash")
            }
            .iconButton()
            .accessibilityLabel("Delete")
        }
    }
}
