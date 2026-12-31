#if !BANANA_PUBLIC
#if os(macOS)
import AppKit

@MainActor
enum MailKeyDispatch {
    struct Outcome {
        let handled: Bool
        let dropReason: String?
    }

    static func handle(_ event: NSEvent) -> Bool {
        handleWithDiagnostics(event).handled
    }

    static func handleWithDiagnostics(_ event: NSEvent) -> Outcome {
        guard let session = MailSession.existing else {
            return Outcome(handled: false, dropReason: "no_mail_session")
        }
        guard let key = key(from: event) else {
            return Outcome(handled: false, dropReason: "unmapped_key")
        }
        let shift = event.modifierFlags.contains(.shift)
        let isRepeat = event.isARepeat
        let hadComposer = session.composer != nil
        let isWriting = session.scope.isWriting
        let hasTarget = session.model.open != nil || session.model.cursor != nil
        let handled = session.handle(key, shift: shift, isRepeat: isRepeat, typed: event.characters)
        if !handled {
            return Outcome(handled: false, dropReason: hadComposer ? "composer_rejected" : "session_unhandled")
        }
        if key == .character("e"), !shift {
            if hadComposer { return Outcome(handled: true, dropReason: "swallowed_by_composer") }
            if isRepeat { return Outcome(handled: true, dropReason: "repeat_ignored") }
            if isWriting { return Outcome(handled: true, dropReason: "scope_is_writing") }
            if !hasTarget { return Outcome(handled: true, dropReason: "no_selected_conversation") }
        }
        return Outcome(handled: true, dropReason: nil)
    }

    static func handleComposerChord(_ event: NSEvent) -> Bool {
        guard let session = MailSession.existing, session.composer != nil else { return false }
        let flags = event.modifierFlags
        guard let chord = MailComposerChord.resolve(
            isReturn: event.keyCode == 36 || event.keyCode == 76,
            characters: event.charactersIgnoringModifiers ?? "",
            command: flags.contains(.command), shift: flags.contains(.shift),
            option: flags.contains(.option), control: flags.contains(.control)) else { return false }
        return session.perform(chord)
    }

    static var composerWaitsForTheCaret: Bool {
        MailSession.existing?.composer?.awaitingFocus == true
    }

    static func key(from event: NSEvent) -> MailKey? {
        switch event.keyCode {
        case 125: return .down
        case 126: return .up
        case 123: return .left
        case 124: return .right
        case 36, 76: return .returnKey
        case 53: return .escape
        case 51: return .delete
        default:
            guard let text = event.charactersIgnoringModifiers?.lowercased(), text.count == 1,
                  let character = text.first else { return nil }
            return .character(character)
        }
    }
}
#endif

#endif
