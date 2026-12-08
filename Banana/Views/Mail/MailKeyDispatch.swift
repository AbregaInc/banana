#if !BANANA_PUBLIC
#if os(macOS)
import AppKit

@MainActor
enum MailKeyDispatch {

    static func handle(_ event: NSEvent) -> Bool {
        guard let session = MailSession.existing, let key = key(from: event) else { return false }
        return session.handle(key, shift: event.modifierFlags.contains(.shift), isRepeat: event.isARepeat,
                              typed: event.characters)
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
