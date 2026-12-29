#if !BANANA_PUBLIC
import Foundation

enum MailComposerChord: Hashable, Sendable {
    case send, sendAndDone
    case format(MailFormatting.Trait)
    case paragraph(MailParagraphKind)
    case listMove(MailFormatting.ListMove)
    case pastePlain
    case attach
    case sendLater
    case discard
    case recipient(MailRecipientField)

    static func resolve(isReturn: Bool, characters: String, command: Bool, shift: Bool, option: Bool,
                        control: Bool) -> MailComposerChord? {
        guard command, !option, !control else { return nil }
        if isReturn { return shift ? .sendAndDone : .send }
        let key = Self.key(of: characters)
        if !shift {
            if key == "[" { return .listMove(.outdent) }
            if key == "]" { return .listMove(.indent) }
            return MailFormatting.Trait.allCases.first { String($0.chordKey) == key }.map { .format($0) }
        }
        switch key {
        case "7": return .paragraph(.number)
        case "8": return .paragraph(.bullet)
        case "9": return .paragraph(.quote)
        case "v": return .pastePlain
        case "a": return .attach
        case "l": return .sendLater
        case ",": return .discard
        case "o": return .recipient(.to)
        case "c": return .recipient(.cc)
        case "b": return .recipient(.bcc)
        default: return nil
        }
    }

    static func isOffered(commandMenuShown: Bool, inFilePanel: Bool) -> Bool {
        !commandMenuShown && !inFilePanel
    }

    static func key(of characters: String) -> String {
        let shifted: [String: String] = ["&": "7", "*": "8", "(": "9", "<": ","]
        let lowered = characters.lowercased()
        return shifted[lowered] ?? lowered
    }
}

@MainActor
final class MailComposerChords {
    private var handlers: [MailComposerChord: (owner: UUID, enabled: () -> Bool, run: () -> Void)] = [:]

    func register(_ chord: MailComposerChord, owner: UUID, enabled: @escaping () -> Bool = { true },
                  _ run: @escaping () -> Void) {
        handlers[chord] = (owner, enabled, run)
    }

    func unregister(owner: UUID) {
        handlers = handlers.filter { $0.value.owner != owner }
    }

    @discardableResult
    func perform(_ chord: MailComposerChord) -> Bool {
        guard let handler = handlers[chord], handler.enabled() else { return false }
        handler.run()
        return true
    }
}

#endif
