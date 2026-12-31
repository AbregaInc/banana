import SwiftUI

struct WriteBackCalendarPicker: View {
    @EnvironmentObject private var smart: SmartScheduleStore
    @ObservedObject private var writeBack = CalendarWriteBack.shared
    @ObservedObject private var google = GoogleCalendarService.shared

    private var readiness: WriteBackSetupReadiness {
        writeBack.setupReadiness(
            isLoading: google.isWorking,
            excludedIDs: smart.settings.writeBackExcludedCalendarIDs,
            includedShared: smart.settings.writeBackSharedCalendarIDs
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            switch readiness.pickerState {
            case .loading:
                HStack(spacing: DS.Space.s) {
                    ProgressView()
                    Text("Loading calendars\u{2026}")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            case .empty:
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    Text("No writable calendars found.")
                        .foregroundStyle(.secondary)
                    Button("Refresh") {
                        Task {
                            await google.refresh()
                            writeBack.refreshCalendars()
                        }
                    }
                    .disabled(google.isWorking)
                    .accessibilityIdentifier("calendars.refresh")
                }
            case .ready:
                let owned = writeBack.writableCalendars.filter(\.isOwner)
                let shared = writeBack.writableCalendars.filter { !$0.isOwner }
                let ownedLabels = TaskCalendarChoice.groupedLabels(owned.map { ($0.id, $0.title, $0.sourceTitle) }) {
                    GoogleCalendarIDs.rawCalendarID(from: $0) ?? $0
                }
                let sharedLabels = TaskCalendarChoice.labels(shared.map { ($0.id, $0.title, $0.sourceTitle) }) {
                    GoogleCalendarIDs.rawCalendarID(from: $0) ?? $0
                }
                ForEach(Self.accounts(of: owned), id: \.self) { account in
                    let accountCalendars = owned.filter { $0.sourceTitle == account }
                    group(account.isEmpty ? "Your calendars" : account) {
                        ForEach(accountCalendars) { calendar in
                            row(calendar, name: ownedLabels[calendar.id] ?? calendar.title, isOn: binding(for: calendar))
                            #if os(macOS)
                            if calendar.id != accountCalendars.last?.id {
                                Divider().padding(.leading, 36)
                            }
                            #endif
                        }
                    }
                }
                if !shared.isEmpty {
                    group("Shared with you", footer: "A busy block on a shared calendar notifies everyone it\u{2019}s shared with.") {
                        ForEach(shared) { calendar in
                            row(calendar, name: sharedLabels[calendar.id] ?? calendar.title, isOn: binding(for: calendar), shared: true)
                            #if os(macOS)
                            if calendar.id != shared.last?.id {
                                Divider().padding(.leading, 36)
                            }
                            #endif
                        }
                    }
                }
            }
        }
        .onAppear { writeBack.refreshCalendars() }
    }

    static func accounts(of calendars: [CalendarWriteBack.WritableCalendar]) -> [String] {
        var seen: [String] = []
        for calendar in calendars where !seen.contains(calendar.sourceTitle) { seen.append(calendar.sourceTitle) }
        return seen
    }

    private func group<Content: View>(_ title: String, footer: String? = nil, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.xs + 2) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, DS.Space.xs)
                .fixedSize(horizontal: false, vertical: true)
            #if os(macOS)
            VStack(spacing: 0) {
                content()
            }
            .background(
                Color.primary.opacity(0.04),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            }
            #else
            content()
            #endif
            if let footer {
                Text(footer)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, DS.Space.xs)
                    .padding(.top, 2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func row(_ calendar: CalendarWriteBack.WritableCalendar, name: String, isOn: Binding<Bool>, shared: Bool = false) -> some View {
        let tint = smart.calendarColorHex[calendar.id].map { calendarTint($0) } ?? Color.secondary
        return Button {
            isOn.wrappedValue.toggle()
        } label: {
            #if os(macOS)
            HStack(spacing: DS.Space.m) {
                Circle()
                    .fill(tint)
                    .overlay {
                        Circle().strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
                    }
                    .frame(width: 11, height: 11)
                CalendarSettingsName(name: name)
                    .font(.system(size: 13))
                    .foregroundStyle(.primary)
                Spacer(minLength: DS.Space.s)
                if isOn.wrappedValue {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DS.Palette.accent)
                }
            }
            .padding(.horizontal, DS.Space.m)
            .padding(.vertical, 8)
            .frame(minHeight: 36)
            .contentShape(Rectangle())
            #else
            HStack(spacing: DS.Space.m) {
                ZStack {
                    Circle()
                        .strokeBorder(tint, lineWidth: 2)
                    if isOn.wrappedValue {
                        Circle().fill(tint)
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 22, height: 22)
                CalendarSettingsName(name: name)
                    .foregroundStyle(.primary)
                Spacer(minLength: DS.Space.s)
            }
            .frame(minHeight: DS.Row.minHeight)
            .contentShape(Rectangle())
            #endif
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn.wrappedValue ? [.isSelected] : [])
        .accessibilityLabel(Text(verbatim: shared ? "\(name), Shared" : "\(name), \(calendar.sourceTitle)"))
    }

    private func binding(for calendar: CalendarWriteBack.WritableCalendar) -> Binding<Bool> {
        let id = calendar.id
        return Binding(
            get: { readiness.selectedDestinationIDs.contains(id) },
            set: { include in
                var settings = smart.settings
                if include {
                    settings.writeBackSharedCalendarIDs.insert(id)
                    settings.writeBackExcludedCalendarIDs.remove(id)
                } else {
                    settings.writeBackSharedCalendarIDs.remove(id)
                    if calendar.isOwner { settings.writeBackExcludedCalendarIDs.insert(id) }
                }
                smart.settings = settings
            }
        )
    }
}

struct BusyCopyNoticeRow: View {
    let notice: BusyCopyNotice
    let perform: (BusyCopyNotice.Action) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(alignment: notice.action == nil ? .center : .firstTextBaseline, spacing: DS.Space.s) {
                if notice.action == nil {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(DS.Palette.warning)
                        .accessibilityHidden(true)
                }
                Text(notice.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("busyBlocks.notice")
            if let action = notice.action, let title = notice.actionTitle {
                Button(title) { perform(action) }
                    .buttonStyle(.secondary)
                    .accessibilityIdentifier("busyBlocks.noticeAction")
            }
        }
    }
}

struct WriteBackCalendarSetupSheet: View {
    let onDone: () -> Void
    @EnvironmentObject private var smart: SmartScheduleStore
    @ObservedObject private var google = GoogleCalendarService.shared
    @ObservedObject private var writeBack = CalendarWriteBack.shared
    @State private var arrived = 0
    @State private var activationError: String?

    private var readiness: WriteBackSetupReadiness {
        writeBack.setupReadiness(
            isLoading: google.isWorking,
            excludedIDs: smart.settings.writeBackExcludedCalendarIDs,
            includedShared: smart.settings.writeBackSharedCalendarIDs
        )
    }

    var body: some View {
        OnePage {
            HStack(spacing: DS.Space.m) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(DS.Palette.success)
                    .symbolEffect(.bounce, value: arrived)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: DS.Space.hair) {
                    Text("Google Calendar connected")
                        .font(.title3.bold())
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    if !accounts.isEmpty {
                        Text(accounts)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
            }
            .padding(.top, DS.Space.l)
            VStack(alignment: .leading, spacing: DS.Space.m) {
                Text("Copy busy time to Google Calendar?")
                    .font(.headline)
                Text("Banana will create Busy events on the calendars you select. People who can see several of your calendars may see both the original event and its Busy copy. Select only calendars that need these copies.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                BusyExample()
            }
            Text("Events on calendars you own supply busy time by default. Shared calendars do not. Review these choices in Settings → Calendar → Calendars.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text("Calendars receiving copies").font(.headline)
            WriteBackCalendarPicker()
        } actions: {
            if let activationError {
                Text(activationError)
                    .font(.footnote)
                    .foregroundStyle(DS.Palette.danger)
                    .fixedSize(horizontal: false, vertical: true)
            } else if readiness.pickerState == .ready && !readiness.canEnable {
                Text("Select at least one calendar to enable busy copies.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Enable busy copies") {
                activationError = nil
                if writeBack.enableFromSetup(
                    excluding: smart.settings.writeBackExcludedCalendarIDs,
                    includingShared: smart.settings.writeBackSharedCalendarIDs
                ) {
                    OccurrenceStore.shared.requestRecompute(reason: "write-back enabled")
                    onDone()
                } else {
                    activationError = writeBack.lastError ?? "Couldn\u{2019}t enable busy copies."
                }
            }
            .buttonStyle(.primaryCapsule)
            .disabled(!readiness.canEnable)
            .accessibilityIdentifier("calendars.continue")
            Button {
                writeBack.setEnabled(false)
                writeBack.answerQuestion()
                onDone()
            } label: {
                Text("Don’t copy busy time")
                    .frame(minHeight: DS.Row.minHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("calendars.skipCopying")
            Button {
                Task {
                    await GoogleCalendarService.shared.connect()
                    writeBack.refreshCalendars()
                }
            } label: {
                Label("Add another Google account", systemImage: "person.badge.plus")
                    .frame(minHeight: DS.Row.minHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(google.isWorking)
            .accessibilityIdentifier("calendars.addAccount")
        }
        #if os(macOS)
        .frame(width: 480, height: 640)
        #endif
        .presentationDetents([.large])
        .interactiveDismissDisabled()
        .onAppear { arrived += 1 }
        .onChange(of: readiness.selectedDestinationIDs) { _, _ in activationError = nil }
        .sensoryFeedback(.success, trigger: arrived)
    }

    private var accounts: String {
        google.accounts.map(\.email).joined(separator: ", ")
    }
}

private struct BusyExample: View {
    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            row(calendar: "Work", title: "Design review", tint: DS.Palette.Brand.purple)
            row(calendar: "Personal", title: "Busy", tint: .secondary)
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsCard()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("For example: Design review, 2 to 3 PM, on Work shows as Busy, 2 to 3 PM, on Personal.")
    }

    private func row(calendar: String, title: String, tint: Color) -> some View {
        HStack(spacing: DS.Space.m) {
            Text(calendar)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 60, alignment: .leading)
            HStack(spacing: 0) {
                HStack(spacing: DS.Space.s) {
                    Text(title).font(.footnote.weight(.semibold))
                    Spacer(minLength: DS.Space.s)
                    Text("2\u{2013}3 PM").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }
                .padding(.horizontal, DS.Space.s)
                .padding(.vertical, DS.Space.xs + 2)
            }
            .background(tint.opacity(DS.Event.fill))
            .clipShape(RoundedRectangle(cornerRadius: DS.Radius.block, style: .continuous))
        }
    }
}
