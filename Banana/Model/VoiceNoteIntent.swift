#if BANANA_MODULE_NOTES
#if os(iOS)
import AppIntents

struct RecordVoiceNoteIntent: AppIntent {
    static var title: LocalizedStringResource = "Record Voice Note"
    static var description = IntentDescription("Start or stop a Banana voice note. Ideal on the Action Button.")

    static var openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        let store = VoiceNoteStore.shared
        if store.isRecording {
            store.finishCapture()
        } else if store.justEndedByInterruption {
        } else {
            store.beginCapture()
        }
        return .result()
    }
}

struct BananaPhoneShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RecordVoiceNoteIntent(),
            phrases: ["Record a note in \(.applicationName)", "New \(.applicationName) note"],
            shortTitle: "Record Voice Note",
            systemImageName: "mic.fill")
        AppShortcut(
            intent: WhatsNextIntent(),
            phrases: ["What's next in \(.applicationName)", "\(.applicationName) what's next"],
            shortTitle: "What's Next",
            systemImageName: "arrow.right.circle.fill")
        AppShortcut(
            intent: DaySummaryIntent(),
            phrases: ["What's on in \(.applicationName)", "\(.applicationName) my day"],
            shortTitle: "What's On",
            systemImageName: "sun.max.fill")
        AppShortcut(
            intent: CreateTaskIntent(),
            phrases: ["Add a task to \(.applicationName)", "New \(.applicationName) task"],
            shortTitle: "Add Task",
            systemImageName: "checklist")
        AppShortcut(
            intent: StartRoutineIntent(),
            phrases: ["Start a routine in \(.applicationName)", "Start \(\.$routine) in \(.applicationName)"],
            shortTitle: "Start Routine",
            systemImageName: "play.circle.fill")
        AppShortcut(
            intent: CompleteTaskIntent(),
            phrases: ["Complete a task in \(.applicationName)", "Tick off a \(.applicationName) task"],
            shortTitle: "Complete Task",
            systemImageName: "checkmark.circle.fill")
        AppShortcut(
            intent: CopyBookingLinkIntent(),
            phrases: ["Copy my \(.applicationName) booking link", "Copy my booking link in \(.applicationName)"],
            shortTitle: "Copy Booking Link",
            systemImageName: "link")
        AppShortcut(
            intent: ShareBookingLinkIntent(),
            phrases: ["Share my \(.applicationName) booking link", "Share my booking link in \(.applicationName)"],
            shortTitle: "Share Booking Link",
            systemImageName: "square.and.arrow.up")
    }
}
#endif
#endif
