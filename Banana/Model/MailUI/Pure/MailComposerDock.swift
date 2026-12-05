#if !BANANA_PUBLIC
import Foundation

struct MailComposerDock: Equatable, Sendable {
    enum Mode: Equatable, Sendable { case docked, full, folded }

    enum Event: Equatable, Sendable {
        case expand
        case collapse
        case dragEnded(translation: Double)
        case threadDraggedDown
        case keyboardHidden
        case resume
    }

    enum Effect: Equatable, Sendable {
        case none
        case focusBody
        case keepFocus
        case putAway
    }

    static let dragThreshold: Double = 60
    static let awayDistance: Double = 200

    private(set) var mode: Mode

    init(new: Bool) { mode = new ? .full : .docked }
    init(mode: Mode) { self.mode = mode }

    var isFolded: Bool { mode == .folded }

    mutating func handle(_ event: Event) -> Effect {
        switch (event, mode) {
        case (.expand, .docked):
            mode = .full; return .keepFocus
        case (.expand, .folded):
            mode = .full; return .focusBody
        case (.collapse, .full):
            mode = .docked; return .keepFocus
        case (.dragEnded(let dy), .docked):
            if dy <= -Self.dragThreshold { mode = .full; return .keepFocus }
            if dy >= Self.awayDistance { return .putAway }
            if dy >= Self.dragThreshold { mode = .folded }
            return .none
        case (.dragEnded(let dy), .full):
            if dy >= Self.awayDistance * 2 { return .putAway }
            if dy >= Self.dragThreshold { mode = .docked; return .keepFocus }
            return .none
        case (.dragEnded(let dy), .folded):
            if dy <= -Self.dragThreshold { mode = .docked; return .focusBody }
            if dy >= Self.dragThreshold { return .putAway }
            return .none
        case (.threadDraggedDown, .docked), (.keyboardHidden, .docked):
            mode = .folded; return .none
        case (.resume, .folded):
            mode = .docked; return .focusBody
        default:
            return .none
        }
    }
}

extension MailReplyStyle {
    func label(sameAsReply: Bool) -> String {
        switch self {
        case .replyAll: return sameAsReply ? "Reply" : "Reply all"
        case .reply: return "Reply"
        case .forward: return "Forward"
        }
    }
}

struct MailAssistantUndo: Equatable, Sendable {
    let before: AttributedString
    let written: AttributedString

    func isCurrent(_ body: AttributedString) -> Bool { body == written }
}

#endif
