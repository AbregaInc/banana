#if !BANANA_PUBLIC
import Foundation

extension MailID {
    static let snoozeMenu = "mail.snooze"
    static let snoozeSheet = "mail.snooze.sheet"
    static let snoozeCustom = "mail.snooze.custom"
    static let snoozeCustomPicker = "mail.snooze.custom.picker"
    static let snoozeCustomDone = "mail.snooze.custom.done"
    static let unsnooze = "mail.snooze.unsnooze"
    static func snoozePreset(_ id: String) -> String { "mail.snooze.preset." + id }
}

#endif
