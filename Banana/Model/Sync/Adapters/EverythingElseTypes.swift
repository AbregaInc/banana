import Foundation

enum EverythingElseTypes {
    static let all: [String] = [
        "plan.routine", "plan.alarm", "plan.wake", "plan.override", "plan.extra",
        "podcast.show", "podcast.settings", "podcast.progress", "podcast.listen",
        "podcast.skipPlan", "podcast.adSlots", "podcast.skipCorrection",
        "podcast.narratorReading", "podcast.narratorGender", "podcast.narratorOverride",
        "podcast.transcript", "notes.voiceNote",
        "core.appSettings", "core.modules", "core.smartSettings", "core.wakePlan", "core.hubStatus", "core.hubRequest", "core.desktopPeer",
        "plan.taskDuration", "plan.reminderAnchor", "plan.reminderAnchorUsual", "plan.missedRepeat",
        "plan.declinedSuggestion", "plan.notNow", "core.guestPick",
        "plan.bookingType", "plan.whereabouts", "assistant.conversation", "assistant.morningBriefing",
        "messaging.state", "messaging.thread", "messaging.action",
    ]

    static let withoutAdapter: [String] = []
}
