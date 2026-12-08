#if !BANANA_PUBLIC
import Foundation

enum MailKey: Equatable, Sendable {
    case character(Character)
    case up, down, left, right
    case returnKey, escape
    case delete
}

enum MailKeyCommand: Equatable, Sendable {
    case move(MailDirection)
    case open
    case close
    case back
    case act(MailAction)
    case notDone
    case undo
    case togglePane
    case toggleDetails
    case reply
    case replyAll
    case forward
    case compose
    case snooze
}

enum MailKeymap {

    static func command(for key: MailKey, shift: Bool = false, isOpen: Bool,
                        isRepeat: Bool = false) -> MailKeyCommand? {
        if shift {
            return key == .character("e") && !isRepeat ? .notDone : nil
        }
        let command: MailKeyCommand
        switch key {
        case .character("j"), .down: command = .move(.older)
        case .character("k"), .up: command = .move(.newer)
        case .returnKey:
            command = isOpen ? .replyAll : .open
        case .right:
            guard !isOpen else { return nil }
            command = .open
        case .left:
            guard isOpen else { return nil }
            command = .close
        case .escape: command = .back
        case .character("e"): command = .act(.done)
        case .character("s"): command = .act(.toggleStar)
        case .character("u"): command = .act(.toggleRead)
        case .character("z"): command = .undo
        case .character("r"): command = .reply
        case .character("f"): command = .forward
        case .character("c"): command = .compose
        case .character("h"): command = .snooze
        case .character("\\"): command = .togglePane
        case .character("]"): command = .toggleDetails
        case .character, .delete: return nil
        }
        if isRepeat {
            switch command {
            case .move: break
            default: return nil
            }
        }
        return command
    }
}

#endif
