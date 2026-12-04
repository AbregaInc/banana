#if os(iOS)
import AppIntents
import AlarmKit

struct WakeStopIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop Alarm & Wake"
    static let description = IntentDescription("Stops the alarm and starts your wake podcast or music.")

    @Parameter(title: "Alarm ID") var alarmID: String

    init() {}
    init(alarmID: String) { self.alarmID = alarmID }

    func perform() async throws -> some IntentResult {
        Log.wake.notice("WakeStopIntent: Stop for alarm \(alarmID, privacy: .public)")
        if let uuid = UUID(uuidString: alarmID) {
            try? AlarmManager.shared.stop(id: uuid)
        }
        #if BANANA_MODULE_PODCASTS
        await WakeCoordinator.shared.startWake(reason: "stopIntent")
        #endif
        return .result()
    }
}

struct WakeOpenIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Open Banana"
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        Log.wake.notice("WakeOpenIntent: Open")
        return .result()
    }
}
#endif
