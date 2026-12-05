import Foundation

@MainActor
enum CueSkip {
    static func skip(_ occurrence: Occurrence) { set(occurrence, skipped: true) }
    static func restore(_ occurrence: Occurrence) { set(occurrence, skipped: false) }

    private static func set(_ occurrence: Occurrence, skipped: Bool) {
        guard let key = occurrence.occurrenceKey else { return }
        let exceptions = ExceptionStore.shared
        let timeline = OccurrenceStore.shared
        let before = exceptions.override(for: key)
        if skipped { exceptions.skip(key) } else { exceptions.clearOverride(key) }
        timeline.markSkipped(key: key, skipped)
        Task { await timeline.recompute() }
        let message = skipped
            ? CueTimeText.skipped(occurrence.title, at: occurrence.start, hasTime: occurrence.hasScheduledTime)
            : CueTimeText.restored(occurrence.title, at: occurrence.start, hasTime: occurrence.hasScheduledTime)
        Task {
            await ToastCenter.shared.offerUndo(message) { @MainActor in
                exceptions.setOverride(key, before)
                timeline.markSkipped(key: key, occurrence.skipped)
                await timeline.recompute()
                return nil
            }
        }
    }
}
