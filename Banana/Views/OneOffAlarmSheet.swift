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
        NavigationStack {
            Form {
                Section {
                    MomentField("Time", selection: $fire, from: Date())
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
                } header: {
                    Text("New alarm")
                } footer: {
                    Text(onHub
                         ? "Rings once, then clears itself. For something that repeats, add a routine in Routines."
                         : "Rings once on your iPhone, then clears itself. For something that repeats, add a routine in Routines.")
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
            .navigationTitle("Alarms")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { SheetClose { dismiss() } }
            .alert("Alarm", isPresented: Binding(
                get: { alarms.errorMessage != nil },
                set: { if !$0 { alarms.errorMessage = nil } }
            )) { Button("OK", role: .cancel) { alarms.errorMessage = nil } }
            message: { Text(alarms.errorMessage ?? "") }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 360)
        #endif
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
