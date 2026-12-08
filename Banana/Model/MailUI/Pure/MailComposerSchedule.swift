#if !BANANA_PUBLIC
import Foundation

extension MailComposerModel {

    func chooseSchedule(_ date: Date) {
        guard allowsScheduling else { return }
        schedule = date
        timePicker = nil
        edited()
    }

    func toggleTimePicker() {
        guard allowsScheduling else { return }
        timePicker = timePicker == nil ? MailTimePickerModel(now: clock, holder: .thisDevice(name: device)) : nil
    }

    func clearSchedule() {
        guard schedule != nil else { return }
        schedule = nil
        edited()
    }

    var scheduleLine: String? {
        schedule.map { MailScheduleCopy.sendsAt($0, now: clock()) }
    }

    func schedulePassed(now: Date) -> Bool {
        guard let schedule else { return false }
        return schedule <= now
    }
}

#endif
