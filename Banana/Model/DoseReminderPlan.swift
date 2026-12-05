#if BANANA_MODULE_FOOD
import Foundation

enum DoseReminderPlan {
    static func daysAhead(reminders: Int) -> Int {
        min(6, max(2, 40 / max(reminders, 1) - 1))
    }

    static func fixedTime(usual: Date, isToday: Bool, marked: Bool, now: Date) -> Date? {
        guard isToday else { return usual }
        return !marked && usual > now ? usual : nil
    }

    static func supplementID(notificationID: String, prefix: String) -> UUID? {
        guard notificationID.hasPrefix(prefix) else { return nil }
        return UUID(uuidString: String(notificationID.dropFirst(prefix.count).prefix(36)))
    }
}
#endif
