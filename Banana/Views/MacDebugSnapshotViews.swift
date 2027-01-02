#if DEBUG && os(macOS)
import SwiftUI

enum MacDebugSnapshotViews {
    @MainActor
    static func view(named name: String, smart: SmartScheduleStore) -> AnyView? {
        switch name {
        case "menu-bar": return AnyView(MenuBarAgendaPreview(smart: smart))
        case "settings": return AnyView(SettingsView().toastHost())
        case "settings-calendar-visibility":
            return AnyView(SettingsView(debugSubpage: {
                AnyView(IndividualCalendarsView(
                    previewCalendars: [
                        GoogleCalendar(accountEmail: "noor@plan.example", id: "noor@plan.example", summary: "Personal", summaryOverride: nil, backgroundColor: "#4285F4", accessRole: "owner", primary: true, hidden: false, deleted: false),
                        GoogleCalendar(accountEmail: "noor@plan.example", id: "family@plan.example", summary: "Family", summaryOverride: nil, backgroundColor: "#0B8043", accessRole: "reader", primary: false, hidden: false, deleted: false),
                        GoogleCalendar(accountEmail: "noor@work.example", id: "noor@work.example", summary: "Work", summaryOverride: nil, backgroundColor: "#F4511E", accessRole: "owner", primary: true, hidden: false, deleted: false),
                        GoogleCalendar(accountEmail: "noor@work.example", id: "team@work.example", summary: "Team syncs", summaryOverride: nil, backgroundColor: "#8E24AA", accessRole: "reader", primary: false, hidden: false, deleted: false),
                    ],
                    initialExpandedIDs: ["family@plan.example"]
                ))
            }).toastHost())
        case "settings-all-day":
            return AnyView(SettingsView(debugSubpage: { AnyView(AllDayCalendarsView()) }).toastHost())
        case "settings-calendar-colors":
            return AnyView(SettingsView(debugSubpage: { AnyView(CalendarColorsView()) }).toastHost())
        case "settings-calendar-diagnostics":
            return AnyView(SettingsView(debugSubpage: { AnyView(CalendarDiagnosticsView()) }).toastHost())
        case "settings-saved-places":
            return AnyView(SettingsView(debugSubpage: { AnyView(SavedPlacesView()) }).toastHost())
        case "settings-booking":
            return AnyView(SettingsView(debugSubpage: { AnyView(BookingSettingsView()) }).toastHost())
        case "settings-travel":
            return AnyView(SettingsView(debugSubpage: { AnyView(TravelSettingsView()) }).toastHost())
        case "settings-wake":
            return AnyView(SettingsView(debugSubpage: { AnyView(SmartScheduleView().navigationTitle("Wake & Bedtime")) }).toastHost())
        case "settings-apple-watch":
            return AnyView(SettingsView(debugForcePage: .watch).toastHost())
        case "onboarding": return AnyView(OnboardingView())
        case "command-menu": return AnyView(MacCommandMenu().padding(40))
        case "shortcuts": return AnyView(MacShortcutsSheet())
        case "availability": return AnyView(AvailabilitySheet())
        case "availability-panel":
            return AnyView(HStack(spacing: 0) {
                Color(nsColor: .textBackgroundColor)
                Divider()
                MacAvailabilityPanel().frame(width: 336)
            })
        case "inspector":
            let start = Calendar.current.date(bySettingHour: 14, minute: 0, second: 0, of: Date()) ?? Date()
            let end = start.addingTimeInterval(45 * 60)
            var meeting = MeetingInfo(start: start, end: end, coordinate: nil,
                                      address: nil, isVirtual: true,
                                      title: "Quarterly planning review with product and design",
                                      eventID: "preview-inspector",
                                      joinURL: URL(string: "https://meet.google.com/abc-defg-hij"), platform: .meet)
            meeting.myResponse = .needsAction
            let details = GoogleCalendarEvent(
                id: "preview-inspector",
                calendarInfoID: "preview-work",
                calendarTitle: "Work",
                calendarColorHex: "#4285F4",
                access: .full,
                organizerIsSelf: false,
                etag: "preview",
                isRecurring: false,
                htmlLink: nil,
                attendees: [
                    GoogleCalendarAttendee(email: "noor@plan.example", displayName: "Noor Haddad", responseStatus: "needsAction", isCurrentUser: true, isOrganizer: false),
                    GoogleCalendarAttendee(email: "sam@plan.example", displayName: "Sam Patel", responseStatus: "accepted", isCurrentUser: false, isOrganizer: true),
                    GoogleCalendarAttendee(email: "maya@plan.example", displayName: "Maya Lin", responseStatus: "declined", isCurrentUser: false, isOrganizer: false),
                ],
                timeZoneID: TimeZone.current.identifier,
                originalReminders: .custom([10]),
                title: meeting.title,
                start: start,
                end: end,
                isAllDay: false,
                location: "",
                notes: "Review Q1 roadmap priorities, cross-device design polish, and release milestones.",
                availability: .busy,
                reminders: .custom([10]),
                recurrenceRules: []
            )
            return AnyView(HStack(spacing: 0) {
                Color(nsColor: .textBackgroundColor)
                Divider()
                MacEventInspectorView(meeting: meeting, preloaded: details).frame(width: 350)
            })
        case "inspector-travel":
            let swim = smart.todayMeetings.first { $0.title == "Lap Swim" }
                ?? MeetingInfo(start: Date().addingTimeInterval(3 * 3600), coordinate: nil,
                               address: "Chelsea", isVirtual: false, title: "Lap Swim")
            return AnyView(HStack(spacing: 0) {
                Color(nsColor: .textBackgroundColor)
                Divider()
                MacEventInspectorView(meeting: swim).frame(width: 350)
            })
        #if BANANA_MODULE_FOOD
        case "meal-editor":
            let meal = WellnessStore.shared.meals.first { $0.items.count > 1 }
                ?? MealEntry(items: [MealItem(name: "Eggs", serving: "2 large", macros: .init(calories: 156))])
            return AnyView(FoodTextCaptureView(editing: meal))
        case "supplement-editor":
            let supplement = WellnessStore.shared.supplements.first
                ?? SupplementSchedule(name: "Vitamin D", dose: "1 capsule", hour: 8, minute: 0)
            return AnyView(MacSupplementEditor(supplement: supplement, onDelete: {}))
        case "food-mac":
            return AnyView(WideNutritionView(bodyPage: .food))
        case "taken-mac":
            return AnyView(WideNutritionView(bodyPage: .taken))
        #endif
        #if BANANA_MODULE_WORKOUTS
        case "workouts-mac":
            return AnyView(WideWorkoutsView())
        case "workout-charts":
            return AnyView(MacChartsPreviewHost().frame(width: 720, height: 900))
        #endif
        #if BANANA_MODULE_NOTES
        case "notes-mac":
            return AnyView(NotesView())
        case "note-composer":
            return AnyView(NoteComposer(target: NoteComposer.new))
        #endif
        #if BANANA_MODULE_PODCASTS
        case "library-mac":
            return AnyView(PodcastsView())
        case "add-podcast":
            return AnyView(AddPodcastSheet())
        case "player":
            return AnyView(MacPlayerPreviewHost().frame(width: 480, height: 720))
        #endif
        case "review-mac":
            return AnyView(ReviewView())
        case "routines-mac":
            return AnyView(RoutinesView())
        case "routine-editor":
            let routine = RoutineStore.shared.routines.first ?? CueType.wake.makeRoutine()
            return AnyView(RoutineEditorView(draft: routine, isNew: false))
        case "problem-report":
            return AnyView(ProblemReportSheet(
                draft: ProblemReportDraft(
                    page: "Plan",
                    screenshot: nil,
                    pageContext: .init(row: .toggle("Current email thread", defaultOn: true))
                ),
                send: { _ in true },
                cancel: {}
            ))
        case "permission-guide":
            let model = MacPermissionGuideModel(entries: [
                MacPermissionEntry(id: .notifications, title: "Notifications", symbol: "bell", read: { .allowed }, request: {}),
                MacPermissionEntry(id: .reminders, title: "Reminders", symbol: "checklist", read: { .requestable }, request: {}),
                MacPermissionEntry(id: .microphone, title: "Microphone", symbol: "mic", read: { .settings }, request: {}),
                MacPermissionEntry(id: .location, title: "Location", symbol: "location", read: { .allowed }, request: {}),
            ])
            model.selected = SystemSettingsLink.microphone
            return AnyView(
                MacPermissionGuideView(model: model, appName: "Banana", appIcon: NSApp.applicationIconImage)
                    .task { await model.refresh() }
            )
        #if !BANANA_PUBLIC && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        case "whatsapp-new":
            return AnyView(NewWhatsAppMessageSheet(session: MailSession.shared))
        case "whatsapp-poll":
            return AnyView(WhatsAppNewPoll(
                unconfirmed: false,
                unconfirmedActionKind: .poll,
                onUnlock: {},
                submit: { _, _, _ in true }
            ))
        case "whatsapp-link":
            return AnyView(WhatsAppLinkView(account: MacWhatsAppAccount.shared, retry: {}, cancel: {}))
        #endif
        case "place-picker":
            return AnyView(PlacePickerView(locationText: "Chelsea", context: "Lap Swim at 7:45 PM"))
        case "home-location-picker":
            return AnyView(HomeLocationPicker(kind: .home))
        case "new-event":
            let calendars = [
                CalendarSourceInfo(id: "preview-work", title: "Work", colorHex: "#4285F4", sourceID: "preview", sourceTitle: "noor@plan.example", isDefault: true, provider: .google),
                CalendarSourceInfo(id: "preview-personal", title: "Personal", colorHex: "#0B8043", sourceID: "preview", sourceTitle: "noor@plan.example", isDefault: false, provider: .google),
            ]
            return AnyView(NewCalendarEventSheet(preloadedCalendars: calendars))
        case "date-popover-open":
            let calendars = [
                CalendarSourceInfo(id: "preview-work", title: "Work", colorHex: "#4285F4", sourceID: "preview", sourceTitle: "noor@plan.example", isDefault: true, provider: .google),
            ]
            return AnyView(
                ZStack(alignment: .topTrailing) {
                    NewCalendarEventSheet(preloadedCalendars: calendars)
                    MacDatePopoverContent(selection: .constant(Date()))
                        .background(
                            Color(nsColor: .windowBackgroundColor),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.75)
                        }
                        .shadow(color: Color.black.opacity(0.24), radius: 18, y: 8)
                        .padding(.top, 300)
                        .padding(.trailing, 72)
                }
                .frame(width: 520, height: 790)
            )
        case "edit-event":
            let start = Calendar.current.date(bySettingHour: 14, minute: 0, second: 0, of: Date()) ?? Date()
            let end = start.addingTimeInterval(45 * 60)
            let meeting = MeetingInfo(
                start: start,
                end: end,
                coordinate: nil,
                address: "Studio B, 4th Floor",
                isVirtual: false,
                title: "Quarterly design review",
                eventID: "preview-edit-event",
                joinURL: URL(string: "https://meet.google.com/abc-defg-hij"),
                platform: .meet
            )
            let preloaded = GoogleCalendarEvent(
                id: "preview-edit-event",
                calendarInfoID: "preview-work",
                calendarTitle: "Work",
                calendarColorHex: "#4285F4",
                access: .full,
                organizerIsSelf: true,
                etag: "preview",
                isRecurring: false,
                htmlLink: nil,
                attendees: [
                    GoogleCalendarAttendee(email: "noor@plan.example", displayName: "Noor Haddad", responseStatus: "accepted", isCurrentUser: true, isOrganizer: true),
                    GoogleCalendarAttendee(email: "sam@plan.example", displayName: "Sam Patel", responseStatus: "accepted", isCurrentUser: false, isOrganizer: false),
                ],
                timeZoneID: TimeZone.current.identifier,
                originalReminders: .custom([10]),
                title: "Quarterly design review",
                start: start,
                end: end,
                isAllDay: false,
                location: "Studio B, 4th Floor",
                notes: "Walk through updated macOS sheets and scheduling flows.",
                availability: .busy,
                reminders: .custom([10]),
                recurrenceRules: []
            )
            let calendars = [
                CalendarSourceInfo(id: "preview-work", title: "Work", colorHex: "#4285F4", sourceID: "preview", sourceTitle: "noor@plan.example", isDefault: true, provider: .google),
                CalendarSourceInfo(id: "preview-personal", title: "Personal", colorHex: "#0B8043", sourceID: "preview", sourceTitle: "noor@plan.example", isDefault: false, provider: .google),
            ]
            return AnyView(GoogleCalendarEventView(meeting: meeting, preloaded: preloaded, preloadedCalendars: calendars))
        case "new-task":
            return AnyView(NewTaskSheet())
        #if BANANA_MODULE_WORKOUTS
        case "morning-briefing":
            let cal = Calendar.current
            let today = cal.startOfDay(for: Date())
            let sleepPoints: [MetricPoint] = [7.1, 7.8, 7.6, 8.1, 6.9, 7.4, 7.5].enumerated().compactMap { offset, hrs in
                guard let day = cal.date(byAdding: .day, value: offset - 6, to: today) else { return nil }
                return MetricPoint(date: day, value: hrs)
            }
            let yesterday = cal.date(byAdding: .hour, value: -14, to: Date()) ?? Date()
            let summary = FitnessSessionSummary(session: FitnessSession(
                id: UUID(),
                start: yesterday,
                end: yesterday.addingTimeInterval(3 * 3600),
                activity: "Cycling",
                avgHeartRate: 138,
                totalEnergy: 1_980,
                totalDistance: 82_241,
                samples: []
            ))
            let workout = WorkoutEntry(health: nil, summary: summary)
            let previewNow = cal.date(bySettingHour: 9, minute: 15, second: 0, of: today) ?? Date()
            let nextStart = cal.date(bySettingHour: 10, minute: 0, second: 0, of: today) ?? previewNow.addingTimeInterval(45 * 60)
            let nextMeeting = Occurrence(
                id: "preview-briefing-meeting",
                source: .external,
                behavior: .event,
                schedule: OccurrenceSchedule(mode: .fixed),
                title: "Design sync",
                icon: "calendar",
                tint: .blue,
                start: nextStart,
                end: nextStart.addingTimeInterval(30 * 60)
            )
            return AnyView(MorningBriefingView(
                previewSleep: sleepPoints,
                previewWorkout: workout,
                previewVitals: (rhr: 54, hrv: 68),
                previewNextMeeting: nextMeeting,
                previewGreeting: "Good morning",
                previewNow: previewNow
            ))
        #endif
        case "one-off-alarm":
            return AnyView(OneOffAlarmSheet())
        case "calendar-picker":
            return AnyView(
                VStack(spacing: 0) {
                    HStack {
                        Text("Choose Calendars")
                            .font(.system(size: 15, weight: .semibold))
                        Spacer()
                    }
                    .padding(.horizontal, DS.Space.xl)
                    .frame(height: 48)
                    Divider()
                    ScrollView { WriteBackCalendarPicker().padding(DS.Space.l) }
                    MacSheetFooter {
                        Button("Done") {}
                            .buttonStyle(.primary)
                    }
                }
                .background(Color(nsColor: .windowBackgroundColor))
                .frame(width: 400, height: 460)
                .environmentObject(smart)
                .task {
                    try? await Task.sleep(for: .milliseconds(300))
                    CalendarWriteBack.shared.injectPreviewCalendars([
                        .init(id: "a", title: "Sam", sourceTitle: "bo@zeta.example"),
                        .init(id: "b", title: "Work", sourceTitle: "bo@zeta.example"),
                        .init(id: "c", title: "Sam", sourceTitle: "bo@acme.example"),
                        .init(id: "d", title: "Family", sourceTitle: "bo@acme.example", isOwner: false),
                    ])
                    smart.injectPreviewCalendarColors(["a": "#4285F4", "b": "#0B8043", "c": "#F4511E", "d": "#8E24AA"])
                })
        #if !BANANA_PUBLIC
        case "mail":
            MailOvernightThreadBanner.debugPreview = nil
            return AnyView(MailSection().environment(\.wideShell, true).toastHost())
        #if BANANA_AI
        case "mail-overnight":
            MailOvernightThreadBanner.debugPreview = .init(
                anchor: MailMessageID(account: "noor@plan.example", message: "preview-anchor"),
                run: MailAIRun(
                    outcome: .questions(MailReplyPicker.Picker(
                        reply: .needed,
                        questions: [
                            .init(
                                question: "Confirm manual entry for 30–40 contractors or ask about CSV import?",
                                control: .pickOne,
                                options: ["Confirm manual entry", "Ask about CSV import"],
                                quote: ""
                            ),
                            .init(
                                question: "Should we start with the January pay cycle?",
                                control: .yesNo,
                                options: [],
                                quote: ""
                            ),
                        ]
                    )),
                    model: "preview",
                    thinking: .off
                ),
                record: nil
            )
            return AnyView(MailSection().environment(\.wideShell, true).toastHost())
        #endif
        #endif
        #if BANANA_AI
        case "assistant-panel-empty":
            MacAssistantPreviewSamples.install(mode: .empty)
            return AnyView(MacAssistantPanelPreviewHost(mode: .empty))
        case "assistant-panel-thread":
            MacAssistantPreviewSamples.install(mode: .multiTurnBatch)
            return AnyView(MacAssistantPanelPreviewHost(mode: .multiTurnBatch))
        case "assistant-panel-single":
            MacAssistantPreviewSamples.install(mode: .singleAndStreaming)
            return AnyView(MacAssistantPanelPreviewHost(mode: .singleAndStreaming))
        case "assistant-full-mac":
            MacAssistantPreviewSamples.install(mode: .multiTurnBatch)
            return AnyView(MacAssistantFullPreviewHost())
        #endif
        case "undo-toast":
            ToastCenter.shared.showPreview("Deleted \u{201C}Client review\u{201D}")
            return AnyView(ToastView())
        default: return nil
        }
    }
}

#if BANANA_AI
private struct MacAssistantPanelPreviewHost: View {
    enum Mode { case empty, multiTurnBatch, singleAndStreaming }
    let mode: Mode

    var body: some View {
        HStack(spacing: 0) {
            ZStack {
                Color(nsColor: .textBackgroundColor)
                VStack(alignment: .leading, spacing: 12) {
                    Text("Week of January 4")
                        .font(.title2.weight(.semibold))
                    Text("Calendar workspace behind side panel")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
            }
            Divider()
            AssistantView(panelClose: {})
                .frame(width: 376)
        }
        .onAppear {
            MacAssistantPreviewSamples.install(mode: mode)
        }
    }
}

private struct MacAssistantFullPreviewHost: View {
    var body: some View {
        AssistantView()
            .onAppear {
                MacAssistantPreviewSamples.install(mode: .multiTurnBatch)
            }
    }
}

@MainActor
private enum MacAssistantPreviewSamples {
    static func install(mode: MacAssistantPanelPreviewHost.Mode) {
        switch mode {
        case .empty:
            AssistantStore.shared.injectDesignPreview(messages: [], workspace: nil)

        case .multiTurnBatch:
            let cancel1 = AssistantAction(
                id: "11111111-1111-1111-1111-111111111101",
                kind: .eventCancel,
                title: "PT with Kyle",
                day: "2027-02-03",
                start: "2027-02-03T13:15:00Z",
                end: "2027-02-03T14:00:00Z",
                isAllDay: false,
                location: "269 W 16th St, New York, NY",
                calendarTitle: "Fitness",
                isRecurring: true,
                guestCount: 0,
                editScope: "occurrence"
            )
            let cancel2 = AssistantAction(
                id: "11111111-1111-1111-1111-111111111102",
                kind: .eventCancel,
                title: "PT with Kyle",
                day: "2027-02-10",
                start: "2027-02-10T13:15:00Z",
                end: "2027-02-10T14:00:00Z",
                isAllDay: false,
                location: "269 W 16th St, New York, NY",
                calendarTitle: "Fitness",
                isRecurring: true,
                guestCount: 0,
                editScope: "occurrence"
            )
            let update1 = AssistantAction(
                id: "11111111-1111-1111-1111-111111111103",
                kind: .eventUpdate,
                title: "PT with Kyle",
                day: "2027-03-03",
                start: "2027-03-03T12:25:00Z",
                end: "2027-03-03T13:10:00Z",
                isAllDay: false,
                location: "269 W 16th St, New York, NY",
                calendarTitle: "Fitness",
                originalTitle: "PT with Kyle",
                originalStart: "2027-03-03T13:15:00Z",
                originalEnd: "2027-03-03T14:00:00Z",
                originalIsAllDay: false,
                isRecurring: true,
                editScope: "this_and_following"
            )
            let cancel3 = AssistantAction(
                id: "11111111-1111-1111-1111-111111111104",
                kind: .eventCancel,
                title: "PT with Kyle",
                day: "2027-02-17",
                start: "2027-02-17T13:15:00Z",
                end: "2027-02-17T14:00:00Z",
                isAllDay: false,
                location: "269 W 16th St, New York, NY",
                calendarTitle: "Fitness",
                isRecurring: true,
                guestCount: 0,
                editScope: "occurrence"
            )
            let receiptCard = AssistantCard(
                kind: "action_receipt",
                title: "8 events added",
                windowLabel: "Spear Physical Therapy with Kyle · 2027-01-06 – 2027-02-24",
                totalCount: 8,
                actionKind: "event",
                actionStatus: "saved",
                actionItems: [
                    .init(id: "a1", title: "Spear Physical Therapy with Kyle", date: "2027-01-06", start: "2027-01-06T13:15:00Z", end: "2027-01-06T14:15:00Z", isAllDay: false, calendar: "Personal"),
                    .init(id: "a2", title: "Spear Physical Therapy with Kyle", date: "2027-02-24", start: "2027-02-24T12:25:00Z", end: "2027-02-24T13:25:00Z", isAllDay: false, calendar: "Personal"),
                ]
            )
            let batch = [cancel1, cancel2, update1, cancel3]
            let messages: [AssistantMessage] = [
                .init(id: "m1", role: "user", text: "For this email from Noor can you place all of the calendar events from the PDF on my calendar?"),
                .init(id: "m2", role: "activity", text: "Reading email attachments · Preparing event draft (×8)"),
                .init(id: "m3", role: "card", text: "", card: receiptCard),
                .init(id: "m4", role: "user", text: "Delete the Feb duplicates and move the recurring series to 7:25 AM going forward."),
                .init(id: "m5", role: "activity", text: "Reading calendar events · Preparing event cancellation (×3) · Preparing event update"),
                .init(id: "m6", role: "workspace", text: "", actions: batch),
            ]
            AssistantStore.shared.injectDesignPreview(
                messages: messages,
                workspace: AssistantWorkspaceState(revision: 4, action: cancel1, actions: batch)
            )

        case .singleAndStreaming:
            let eventsCard = AssistantCard(
                kind: "events",
                title: "This week",
                windowLabel: "Jan 4 – Jan 10",
                totalCount: 3,
                items: [
                    .init(title: "Design review", date: "2027-01-05", weekday: "Tue", time: "10:00 – 11:00 AM", calendar: "Work", hasJoinURL: true),
                    .init(title: "PT with Kyle", date: "2027-01-06", weekday: "Wed", time: "8:15 – 9:00 AM", calendar: "Fitness", location: "269 W 16th St"),
                    .init(title: "Dinner with Sam", date: "2027-01-08", weekday: "Fri", time: "7:30 – 9:00 PM", calendar: "Personal"),
                ]
            )
            let messages: [AssistantMessage] = [
                .init(id: "s1", role: "user", text: "What’s on my calendar this week?"),
                .init(id: "s2", role: "activity", text: "Reading calendar events"),
                .init(id: "s3", role: "card", text: "", card: eventsCard),
                .init(id: "s4", role: "assistant", text: "You have three events this week: **Design review** on Tuesday morning, **PT with Kyle** Wednesday at 8:15 AM, and **Dinner with Sam** Friday evening.", canBranch: true),
                .init(id: "s5", role: "user", text: "Check if Sam replied about the restaurant."),
            ]
            AssistantStore.shared.injectDesignPreview(
                messages: messages,
                workspace: nil,
                busy: true,
                streamingStatus: "Reading email…"
            )
        }
    }
}
#endif
#if BANANA_MODULE_PODCASTS
private struct MacPlayerPreviewHost: View {
    @EnvironmentObject private var library: PodcastLibrary
    @EnvironmentObject private var player: PlayerController

    var body: some View {
        NowPlayingView()
            .task {
                library.injectSampleForPreview()
                if let podcast = library.podcasts.first, let episode = podcast.ordered().first {
                    player.loadForPreview(episode, in: podcast)
                }
            }
    }
}

#endif

#if BANANA_MODULE_WORKOUTS
private struct MacChartsPreviewHost: View {
    @State private var workout: FitnessSessionSummary?

    var body: some View {
        ScrollView {
            if let workout {
                WorkoutChartsSection(workout: workout, cursorT: .constant(nil))
                    .padding(24)
            }
        }
        .task {
            await FitnessStore.shared.whenLoaded()
            FitnessStore.shared.injectSampleForPreview()
            workout = FitnessStore.shared.summaries.first
        }
    }
}
#endif
#endif
