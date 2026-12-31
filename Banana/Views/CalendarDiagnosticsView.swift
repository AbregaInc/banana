import SwiftUI

struct CalendarDiagnosticsView: View {
    private struct Snapshot {
        var eventCount = 0
        var isComplete: Bool?
        var problems: [String] = []
        var reconciliationReport = ""
    }

    @EnvironmentObject private var smart: SmartScheduleStore
    @ObservedObject private var writeBack = CalendarWriteBack.shared
    @StateObject private var google = GoogleCalendarService.shared
    @State private var snapshot = Snapshot()
    @State private var isRefreshing = false

    private var distinctProblems: [String] {
        snapshot.problems.filter { !$0.lowercased().hasPrefix("calendar list unreadable:") }
    }

    var body: some View {
        Form {
            Section("Google") {
                if google.accounts.isEmpty {
                    LabeledContent("No Google accounts connected") {
                        Button("Add Account…") {
                            Task {
                                await google.connect()
                                await refresh()
                            }
                        }
                        #if os(macOS)
                        .buttonStyle(.borderedProminent)
                        #endif
                    }
                }
                ForEach(google.accounts) { account in
                    let broken = google.accountsToSignInAgain.contains(account.id)
                        || google.accountsWithUnreadableCalendars.contains(account.id)
                    let subtitle: String? = {
                        if let reason = google.reconnectReasons[account.id] {
                            return GoogleTokenMinter.reconnectGuidance(for: reason)
                        }
                        if google.accountsNeedingServiceSignIn.contains(account.id) {
                            return "Sign in to Banana to sync this account"
                        }
                        if google.accountsWithUnreadableCalendars.contains(account.id) {
                            return "Couldn\u{2019}t load calendars"
                        }
                        return nil
                    }()
                    HStack(alignment: .center, spacing: DS.Space.m) {
                        ZStack {
                            Circle().fill(Color.primary.opacity(DS.Tint.soft))
                            Text(String(account.email.prefix(1)).uppercased())
                                .font(.subheadline.weight(.semibold))
                        }
                        .frame(width: DS.Row.avatar, height: DS.Row.avatar)
                        .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: DS.Space.hair) {
                            Text(verbatim: account.email)
                                .foregroundStyle(.primary)
                            HStack(spacing: DS.Space.xs + 2) {
                                StatusDot(status: broken ? .attention : .ok)
                                Text(subtitle ?? "Connected")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: DS.Space.s)
                        if broken {
                            Button("Reconnect…") {
                                Task {
                                    await google.reconnect(email: account.email)
                                    await refresh()
                                }
                            }
                            #if os(macOS)
                            .buttonStyle(.bordered)
                            #else
                            .buttonStyle(.secondary)
                            #endif
                        }
                    }
                }
            }

            Section {
                if google.accounts.isEmpty {
                    Text("Not connected").foregroundStyle(.secondary)
                } else if let complete = snapshot.isComplete {
                    LabeledContent("Events") {
                        Text(!complete && snapshot.eventCount == 0 ? "—" : "\(snapshot.eventCount)")
                            .foregroundStyle(!complete && snapshot.eventCount == 0 ? .secondary : .primary)
                    }
                    let noneIncluded = complete && google.allCalendarInfos.allSatisfy { smart.settings.excludedCalendarIDs.contains($0.id) }
                    LabeledContent("Status") {
                        HStack(spacing: DS.Space.xs + 2) {
                            StatusDot(status: !complete ? .attention : (noneIncluded ? .off : .ok))
                            Text(!complete ? "Incomplete" : (noneIncluded ? "No calendars included" : "Up to date"))
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    ProgressView("Reading calendars…")
                }
                ForEach(distinctProblems, id: \.self) { problem in
                    Text(problem.capitalizedFirst)
                        .font(.footnote)
                        .foregroundStyle(DS.Palette.danger)
                }
            } header: {
                Text("Next 7 Days")
            } footer: {
                if snapshot.isComplete == false {
                    Text("Existing busy holds won\u{2019}t be removed until all calendars can be read.")
                }
            }

            if !google.allCalendarInfos.isEmpty {
                Section("Calendars") {
                    ForEach(google.allCalendarInfos) { calendar in
                        let writable = writeBack.writableCalendars.contains { $0.id == calendar.id }
                        let excluded = smart.settings.excludedCalendarIDs.contains(calendar.id)
                        HStack(alignment: .center, spacing: DS.Space.s) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(calendar.title)
                                Text(calendar.sourceTitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: DS.Space.s)
                            Text(excluded ? "Excluded" : (writable ? "Writable" : "Read-only"))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(excluded ? DS.Palette.accent : .secondary)
                        }
                    }
                }
            }

            if !snapshot.reconciliationReport.isEmpty {
                Section {
                    #if os(macOS)
                    LabeledContent("Troubleshooting report") {
                        ShareLink("Share Report…", item: snapshot.reconciliationReport)
                    }
                    #else
                    ShareLink(item: snapshot.reconciliationReport) {
                        Label("Share Report…", systemImage: "square.and.arrow.up")
                    }
                    #endif
                } footer: {
                    Text("Omits event titles, email addresses, notes, and locations.")
                }
            }
        }
        .settingsFormStyle()
        .navigationTitle("Calendar Diagnostics")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await refresh() }
                } label: {
                    if isRefreshing {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(isRefreshing)
            }
        }
        .task { await refresh() }
    }

    private func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        await google.refresh()
        writeBack.refreshCalendars()
        let start = Calendar.current.startOfDay(for: Date())
        let end = Calendar.current.date(byAdding: .day, value: 7, to: start) ?? start
        let fetch = await google.windowFetch(from: start, to: end,
                                             excluding: smart.settings.excludedCalendarIDs)
        snapshot = Snapshot(eventCount: fetch.window.meetings.count,
                            isComplete: fetch.isComplete,
                            problems: fetch.problems,
                            reconciliationReport: google.calendarReconciliationReport(from: start, to: end,
                                excluding: smart.settings.excludedCalendarIDs))
        await smart.refreshCalendarAuthorization()
    }
}
