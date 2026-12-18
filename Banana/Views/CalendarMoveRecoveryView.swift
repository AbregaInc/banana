import SwiftUI

struct CalendarMoveRecoveryModifier: ViewModifier {
    let smart: SmartScheduleStore
    @ObservedObject private var recovery = CalendarMoveRecoveryStore.shared
    @ObservedObject private var changes = CalendarChanges.shared
    @State private var showing = false
    #if os(iOS)
    @Environment(\.bottomBarShell) private var bottomBarShell
    @Environment(\.toastBottomInset) private var shellInset
    #endif

    private var shellClearance: CGFloat {
        #if os(iOS)
        bottomBarShell ? shellInset : 0
        #else
        0
        #endif
    }

    private var title: String? {
        CalendarChangeRules.barTitle(moves: recovery.needingAttention.count, entries: changes.entries,
                                     moveProblem: recovery.loadError != nil || !recovery.refused.isEmpty)
    }

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if let title {
                Button { showing = true } label: {
                    Label(title, systemImage: "arrow.triangle.2.circlepath")
                        .frame(maxWidth: .infinity).padding(8)
                }
                .buttonStyle(.plain)
                .background(.regularMaterial)
                .accessibilityIdentifier("calendar.moveRecovery")
                .padding(.bottom, shellClearance)
            }
        }
        .sheet(isPresented: $showing) {
            CalendarMoveRecoveryView(smart: smart)
        }
    }
}

private struct CalendarMoveRecoveryView: View {
    let smart: SmartScheduleStore
    @ObservedObject private var recovery = CalendarMoveRecoveryStore.shared
    @ObservedObject private var changes = CalendarChanges.shared
    @Environment(\.dismiss) private var dismiss
    @State private var discarding: CalendarMoveIntent?
    @State private var discardingChange: PendingChange<CalendarChange>?

    var body: some View {
        NavigationStack {
            List {
                if let error = recovery.loadError {
                    Text(error).foregroundStyle(.red)
                }
                ForEach(changes.needingAttention) { entry in
                    changeRow(entry)
                }
                ForEach(recovery.pending) { intent in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(intent.title).font(.headline)
                        Text("Move to \(intent.destination.formatted(date: .abbreviated, time: .shortened))")
                        if recovery.active.contains(intent.id) {
                            ProgressView("Saving…")
                        } else {
                            Text(recovery.refused.contains(intent.id)
                                 ? recovery.errors[intent.id] ?? "Not saved."
                                 : "Waiting to retry.")
                                .font(.caption).foregroundStyle(.secondary)
                            HStack {
                                Button("Retry") { Task { await smart.retryMoveIntent(intent) } }
                                    .accessibilityIdentifier("calendar.moveRetry.\(intent.id)")
                                Button("Discard", role: .destructive) { discarding = intent }
                                    .accessibilityIdentifier("calendar.moveDiscard.\(intent.id)")
                            }.buttonStyle(.bordered)
                        }
                    }.padding(.vertical, 4)
                }
                if recovery.pending.isEmpty && recovery.loadError == nil && changes.needingAttention.isEmpty {
                    Text("No pending calendar changes.")
                }
            }
            .navigationTitle("Calendar Changes")
            .toolbar { SheetClose { dismiss() } }
            .confirmationDialog("Discard this pending move?", isPresented: Binding(
                get: { discarding != nil }, set: { if !$0 { discarding = nil } })) {
                Button("Discard move", role: .destructive) {
                    if let intent = discarding { Task { await recovery.discard(intent.id) } }
                    discarding = nil
                }
                Button("Cancel", role: .cancel) { discarding = nil }
            } message: {
                Text("This removes the saved retry. It does not undo a change already accepted by the calendar.")
            }
            .confirmationDialog("Discard this change?", isPresented: Binding(
                get: { discardingChange != nil }, set: { if !$0 { discardingChange = nil } })) {
                Button("Discard change", role: .destructive) {
                    if let entry = discardingChange { changes.discard(entry.id) }
                    discardingChange = nil
                }
                Button("Cancel", role: .cancel) { discardingChange = nil }
            } message: {
                Text("Your calendar keeps what it has now.")
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 320)
        #endif
    }

    private func changeRow(_ entry: PendingChange<CalendarChange>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(entry.change.title).font(.headline)
            Text(CalendarChangeRules.describe(entry.change))
            if entry.state == .sending {
                ProgressView("Saving…")
            } else {
                Text(entry.isFailed ? entry.lastError ?? "Not saved." : "Waiting to retry.")
                    .font(.caption).foregroundStyle(entry.isFailed ? DS.Palette.danger : .secondary)
                HStack {
                    Button("Retry") { changes.retry(entry.id) }
                        .accessibilityIdentifier("calendar.changeRetry.\(entry.id)")
                    Button("Discard", role: .destructive) { discardingChange = entry }
                        .accessibilityIdentifier("calendar.changeDiscard.\(entry.id)")
                }.buttonStyle(.bordered)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("calendar.change.\(entry.state.rawValue)")
    }
}
