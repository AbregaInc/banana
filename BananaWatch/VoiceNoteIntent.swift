import AppIntents

struct RecordVoiceNoteIntent: AppIntent {
    static var title: LocalizedStringResource = "Record Voice Note"
    static var description = IntentDescription("Start or stop a Banana voice note. Ideal on the Action Button.")

    static var openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        WatchVoiceRecorder.shared.toggle()
        return .result()
    }
}

struct BananaShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RecordVoiceNoteIntent(),
            phrases: ["Record a note in \(.applicationName)", "New \(.applicationName) note"],
            shortTitle: "Record Voice Note",
            systemImageName: "mic.fill")
    }
}
