import SwiftUI
#if os(iOS)
import UIKit
#endif

@MainActor
struct SetupAccess: DynamicProperty {
    #if os(iOS)
    @EnvironmentObject private var alarms: AlarmStore
    #endif
    #if BANANA_MODULE_WORKOUTS
    @EnvironmentObject private var health: HealthKitStore
    #endif
    #if BANANA_MODULE_PODCASTS
    @EnvironmentObject private var music: MusicController
    #endif
    @EnvironmentObject private var onboarding: OnboardingStore
    @ObservedObject private var occurrences = OccurrenceStore.shared
    @ObservedObject private var google = GoogleCalendarService.shared
    @ObservedObject private var location = LocationAccess.shared
    @ObservedObject private var modules = ModuleStore.shared

    var snapshot: PermissionSnapshot {
        let alarmsAuthorization: PermissionAuthorization = {
            #if os(iOS)
            if alarms.isAuthorized { return .authorized }
            return alarms.authorization == .denied ? .refused : .notDetermined
            #else
            return .notDetermined
            #endif
        }()
        let notificationsAuthorization: PermissionAuthorization =
            onboarding.notificationsGranted ? .authorized
            : onboarding.notificationsDenied ? .refused
            : .notDetermined
        let healthState: SetupState = {
            #if BANANA_MODULE_WORKOUTS
            return health.setupState
            #else
            return .done
            #endif
        }()
        let musicAuthorization: PermissionAuthorization = {
            #if BANANA_MODULE_PODCASTS
            if music.isAuthorized { return .authorized }
            return [.denied, .restricted].contains(music.authorization) ? .refused : .notDetermined
            #else
            return .authorized
            #endif
        }()
        return PermissionSnapshot(
            calendarConnected: google.isConnected,
            remindersRecorded: onboarding.remindersRecorded(authorized: occurrences.remindersAuthorized),
            remindersAskedAndNotAllowed: onboarding.remindersAskedAndNotAllowed,
            alarms: alarmsAuthorization,
            notifications: notificationsAuthorization,
            location: location.standing,
            health: healthState,
            music: musicAuthorization
        )
    }

    var checklist: SetupChecklist {
        snapshot.checklist(isHub: DeviceRole.current.isHub, modules: modules.effectiveChoice)
    }

    func state(of item: SetupItem) -> SetupState {
        snapshot.state(of: item)
    }

    func neverAsked(_ item: SetupItem) -> Bool {
        switch item {
        case .notifications: onboarding.notificationsNeverAsked
        case .reminders: state(of: .reminders) == .todo
        default: state(of: item) == .todo
        }
    }

    func refresh() async { await onboarding.refresh() }

    @discardableResult
    func ask(for item: SetupItem) async -> Bool {
        switch item {
        case .calendar: _ = await onboarding.requestCalendar()
        case .reminders:
            _ = await onboarding.requestReminders()
            _ = await occurrences.requestRemindersAccess()
        case .alarms:
            #if os(iOS)
            await alarms.requestAuthorization()
            #else
            break
            #endif
        case .notifications: _ = await onboarding.requestNotifications()
        case .location:
            location.ask()
            for _ in 0..<120 where location.standing == .notAsked || location.standing == .unknown {
                try? await Task.sleep(for: .milliseconds(500))
                location.recheck()
            }
        case .health:
            #if BANANA_MODULE_WORKOUTS
            await health.connect()
            #else
            break
            #endif
        case .music:
            #if BANANA_MODULE_PODCASTS
            await music.requestAuthorization()
            #else
            break
            #endif
        }
        if state(of: item) == .done {
            Task { await onboarding.refresh() }
            return true
        }
        await onboarding.refresh()
        return state(of: item) == .done
    }

    var calendarProblem: String? { onboarding.calendarErrorMessage }
}

#if os(iOS)
@MainActor
final class SetupPresenter: ObservableObject {
    static let shared = SetupPresenter()
    @Published var isShowing = false
}

extension SetupItem {
    var title: String {
        switch self {
        case .calendar: "Google Calendar"
        case .reminders: "Reminders"
        case .alarms: "Alarms"
        case .notifications: "Notifications"
        case .location: "Location"
        case .health: "Apple Health"
        case .music: "Apple Music"
        }
    }

    var line: String {
        switch self {
        case .calendar: "Meetings and free time on your plan"
        case .reminders: "Your reminders beside your meetings"
        case .alarms: "Wake-ups that ring through Silent Mode"
        case .notifications: "When to leave, and what is due"
        case .location: "Local weather and when to leave"
        case .health: "Workouts, sleep and recovery"
        case .music: "Your own music in a routine"
        }
    }

    var symbol: String {
        switch self {
        case .calendar: "calendar"
        case .reminders: "checklist"
        case .alarms: "alarm.fill"
        case .notifications: "bell.badge.fill"
        case .location: "location.fill"
        case .health: "heart.fill"
        case .music: "music.note"
        }
    }

    var tint: Color {
        switch self {
        case .calendar: DS.Palette.Feature.calendar
        case .reminders: DS.Palette.task
        case .alarms: DS.Palette.Feature.wake
        case .notifications: DS.Palette.accent
        case .location: DS.Palette.travel
        case .health: .pink
        case .music: DS.Palette.Feature.podcasts
        }
    }

    var glyphOnTint: Color? {
        self == .notifications ? DS.Palette.onAccent : nil
    }

    var headline: String {
        switch self {
        case .calendar: "Start with your calendar"
        case .reminders: "Put your reminders on the plan"
        case .alarms: "Let Banana wake you"
        case .notifications: "A nudge at the right moment"
        case .location: "Weather and travel for where you are"
        case .health: "Bring in your workouts and sleep"
        case .music: "Start a routine with your music"
        }
    }

    var reasons: [(symbol: String, text: String)] {
        switch self {
        case .calendar: []
        case .reminders: [
            ("checklist", "Due reminders on your day"),
            ("checkmark.circle.fill", "Tick one here, done in Reminders"),
        ]
        case .alarms: [
            ("alarm.fill", "Rings through Silent Mode"),
            ("calendar.badge.clock", "Timed to your first meeting"),
            ("iphone", "Works with Banana closed"),
        ]
        case .notifications: [
            ("figure.walk.departure", "When to leave for a meeting"),
            AppModule.food.isAvailable && FeatureAccessStore.fitnessAllowed
                ? ("pills.fill", "A supplement or reminder that\u{2019}s due")
                : ("checklist", "A reminder that\u{2019}s due"),
            ("moon.fill", "Time to wind down"),
        ]
        case .location: [
            ("cloud.sun.fill", "Today\u{2019}s forecast"),
            ("car.fill", "Travel time, and when to leave"),
            ("hand.raised.fill", "Only while you use Banana"),
        ]
        case .health: [
            ("figure.run", "Workouts, routes and heart rate"),
            ("bed.double.fill", "Sleep and wake-ups"),
            ("applewatch", "Watch workouts saved to Health"),
        ]
        case .music: [
            ("music.note.list", "Pick from your Apple Music library"),
            ("sunrise.fill", "Plays as a routine starts"),
        ]
        }
    }

    var verb: String {
        switch self {
        case .calendar: "Continue with Google"
        case .reminders: "Connect Reminders"
        case .alarms: "Allow alarms"
        case .notifications: "Turn on notifications"
        case .location: "Allow location"
        case .health: "Connect Apple Health"
        case .music: "Connect Apple Music"
        }
    }

    var settingsDirections: String {
        "Turn on \(title) in Settings."
    }
}

struct NotificationPreview: View {
    var title = "Leave soon"
    var message = "~24 min drive to Design review at 2:00 PM. Leave by 1:36 PM."

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.m) {
            BrandMark(size: DS.Row.glyphTile)
            VStack(alignment: .leading, spacing: DS.Space.hair) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Spacer(minLength: DS.Space.s)
                    Text("now").font(.caption).foregroundStyle(.secondary)
                }
                Text(message)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(DS.Space.m + 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DS.Palette.card, in: RoundedRectangle(cornerRadius: DS.Radius.panel, style: .continuous))
        .shadow(color: .black.opacity(0.08), radius: 14, y: 5)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("A sample notification. \(title): \(message)")
    }
}

private struct SetupRing: View {
    let done: Int
    let total: Int
    var size: CGFloat = 26

    var body: some View {
        let width: CGFloat = 3
        ZStack {
            Circle().stroke(Color.primary.opacity(DS.Tint.soft), lineWidth: width)
            Circle()
                .trim(from: 0, to: total == 0 ? 0 : CGFloat(done) / CGFloat(total))
                .stroke(DS.Palette.accent, style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
        .animation(.easeOut(duration: 0.3), value: done)
        .accessibilityHidden(true)
    }
}

struct SetupLine: View {
    private var setup = SetupAccess()
    @ObservedObject private var presenter = SetupPresenter.shared
    @AppStorage("finishSetupDismissed") private var hidden = false

    var body: some View {
        let checklist = setup.checklist
        if checklist.showsLine(hidden: hidden) {
            HStack(spacing: 0) {
                Button { presenter.isShowing = true } label: {
                    HStack(spacing: DS.Space.m) {
                        SetupRing(done: checklist.done, total: checklist.total)
                        Text("Finish setup").font(.subheadline.weight(.semibold))
                        Spacer(minLength: DS.Space.s)
                        Image(systemName: "chevron.forward")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.leading, DS.Space.m + 2)
                    .frame(minHeight: DS.Row.minHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Finish setup, \(checklist.summary)")
                .accessibilityIdentifier("plan.setup.open")
                Button {
                    hidden = true
                    ToastCenter.shared.notify("Setup is in the \u{2026} menu")
                } label: {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: DS.Row.minHeight, height: DS.Row.minHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Hide setup")
                .accessibilityIdentifier("plan.setup.hide")
            }
            .background(DS.Palette.accent.opacity(DS.Tint.subtle),
                        in: RoundedRectangle(cornerRadius: DS.Radius.panel, style: .continuous))
        }
    }
}

struct SetupMenuItem: View {
    private var setup = SetupAccess()

    var body: some View {
        if setup.checklist.showsMenuItem {
            Button { SetupPresenter.shared.isShowing = true } label: {
                Label("Finish setup", systemImage: "checklist.checked")
            }
            .accessibilityIdentifier("mobile.week.setup")
        }
    }
}

struct SetupSheet: View {
    private var setup = SetupAccess()
    @State private var path: [SetupItem] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let checklist = setup.checklist
        NavigationStack(path: $path) {
            List {
                Section {
                    HStack(spacing: DS.Space.m) {
                        SetupRing(done: checklist.done, total: checklist.total)
                        Text(checklist.summary).font(.headline)
                    }
                    .accessibilityElement(children: .combine)
                }
                Section {
                    ForEach(checklist.rows) { row in
                        SetupRow(row: row) { path.append(row.item) }
                    }
                }
            }
            .navigationTitle("Set up Banana")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                SheetClose { dismiss() }
            }
            .navigationDestination(for: SetupItem.self) { item in
                SetupPrimerPage(item: item)
            }
        }
        .presentationDetents([.large])
    }
}

private struct SetupRow: View {
    let row: SetupChecklist.Row
    let open: () -> Void

    var body: some View {
        let item = row.item
        Button(action: open) {
            HStack(spacing: DS.Space.m) {
                IconTile(systemImage: item.symbol, tint: item.tint, glyph: item.glyphOnTint)
                Text(item.title)
                    .foregroundStyle(row.state == .done ? .secondary : .primary)
                Spacer(minLength: DS.Space.s)
                trailing
            }
            .frame(minHeight: DS.Row.minHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.title), \(word)")
        .accessibilityHint(item.line)
        .accessibilityIdentifier("setup.row.\(item.rawValue)")
    }

    private var word: String {
        switch row.state {
        case .todo: "not set up"
        case .done: "set up"
        case .refused: "off"
        case .asked: "asked"
        }
    }

    @ViewBuilder private var trailing: some View {
        switch row.state {
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(DS.Palette.success)
        case .todo:
            chevron
        case .refused:
            HStack(spacing: DS.Space.xs) { Text("Off").font(.subheadline).foregroundStyle(.secondary); chevron }
        case .asked:
            HStack(spacing: DS.Space.xs) { Text("Asked").font(.subheadline).foregroundStyle(.secondary); chevron }
        }
    }

    private var chevron: some View {
        Image(systemName: "chevron.forward")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.tertiary)
    }
}

struct SetupPrimerPage: View {
    let item: SetupItem
    private var setup = SetupAccess()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var working = false
    @State private var choosingCalendars = false
    @State private var celebrated = 0

    init(item: SetupItem) { self.item = item }

    var body: some View {
        let state = setup.state(of: item)
        OnePage {
            if item == .calendar {
                CalendarPrimer()
            } else {
                if item == .notifications {
                    NotificationPreview()
                        .padding(.top, DS.Space.s)
                } else {
                    IconTile(systemImage: item.symbol, tint: item.tint, size: DS.Page.heroTile, glyph: item.glyphOnTint)
                        .padding(.top, DS.Space.s)
                        .frame(maxWidth: .infinity)
                }
                Text(item.headline)
                    .font(.title2.bold())
                    .pageTitle()
                    .accessibilityAddTraits(.isHeader)
                ReasonCard(reasons: item.reasons.map {
                    Reason(symbol: $0.symbol, text: $0.text, tint: item.tint, glyph: item.glyphOnTint)
                })
            }
        } actions: {
            actions(for: state)
        }
        .navigationTitle(item.title)
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.success, trigger: celebrated)
        .sheet(isPresented: $choosingCalendars) {
            WriteBackCalendarSetupSheet {
                choosingCalendars = false
                dismiss()
            }
        }
    }

    @ViewBuilder
    private func actions(for state: SetupState) -> some View {
        switch state {
        case .todo:
            if item == .calendar, let problem = setup.calendarProblem {
                note(problem, colour: DS.Palette.danger)
            }
            if item == .calendar {
                GoogleButton(working: working) { ask() }
            } else {
                Button(working ? "Asking\u{2026}" : item.verb) { ask() }
                    .buttonStyle(.primaryCapsule)
                    .disabled(working)
                    .accessibilityIdentifier("setup.primer.allow")
            }
            Button("Not now") { dismiss() }
                .buttonStyle(.quiet)
                .accessibilityIdentifier("setup.primer.notNow")
        case .refused:
            note(item.settingsDirections)
            Button("Open Settings") {
                if let url = URL(string: item == .notifications ? UIApplication.openNotificationSettingsURLString
                                                               : UIApplication.openSettingsURLString) { openURL(url) }
            }
            .buttonStyle(.primaryCapsule)
            .accessibilityIdentifier("setup.primer.settings")
        case .asked:
            note("In Health: your picture, Apps, Banana.")
            Button("Open Health") {
                if let url = URL(string: "x-apple-health://") { openURL(url) }
            }
            .buttonStyle(.primaryCapsule)
            .accessibilityIdentifier("setup.primer.health")
        case .done:
            Label("Set up", systemImage: "checkmark.circle.fill")
                .font(.body.weight(.semibold))
                .foregroundStyle(DS.Palette.success)
                .frame(minHeight: DS.Page.buttonHeight)
            if item == .calendar {
                Button("Busy calendars") { choosingCalendars = true }
                    .buttonStyle(.quiet)
                    .accessibilityIdentifier("setup.primer.busy")
            } else {
                Button("Done") { dismiss() }
                    .buttonStyle(.quiet)
            }
        }
    }

    private func note(_ text: String, colour: Color = .secondary) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(colour)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, DS.Space.xs)
    }

    private func ask() {
        guard !working else { return }
        working = true
        Task {
            let done = await setup.ask(for: item)
            working = false
            guard done else { return }
            celebrated += 1
            if item == .calendar {
                choosingCalendars = true
            } else {
                dismiss()
            }
        }
    }
}
#endif
