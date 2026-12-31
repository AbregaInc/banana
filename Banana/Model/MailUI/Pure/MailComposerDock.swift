#if !BANANA_PUBLIC
import Foundation

struct MailComposerFooterFrames: Equatable, Sendable {
    let tools: CGRect
    let send: CGRect
    let size: CGSize

    static func sendProposal(width: CGFloat?, gap: CGFloat, target: CGFloat, toolSpacing: CGFloat,
                             assistant: Bool, compactSend: CGFloat) -> CGFloat? {
        guard let width, width.isFinite else { return nil }
        let minimumTools = target * (assistant ? 3 : 2) + toolSpacing
        let available = max(0, width - minimumTools - gap)
        if available < compactSend { return width }
        return available >= compactSend + target ? available - target : available
    }

    static func toolSlots(width: CGFloat?, sendWidth: CGFloat, gap: CGFloat, target: CGFloat,
                          toolSpacing: CGFloat, assistant: Bool) -> Int {
        guard let width, width.isFinite, width > 0, target > 0 else { return 4 }
        let fixed = target * (assistant ? 2 : 1) + toolSpacing
        let inlineRoom = width - max(0, sendWidth) - gap - fixed
        let room = inlineRoom >= target ? inlineRoom : width - fixed
        return max(1, min(4, Int(floor((room + 0.5) / target))))
    }

    init(width proposal: CGFloat?, gap: CGFloat, send action: CGSize,
         minimumTools: CGFloat = 0, measureTools: (CGFloat?) -> CGSize) {
        let width = proposal.flatMap { $0.isFinite ? max(0, $0) : nil }
        if let width, minimumTools > 0, minimumTools + gap + action.width > width {
            let row = measureTools(width)
            let span = max(width, row.width, action.width)
            tools = CGRect(origin: .zero, size: row)
            send = CGRect(origin: CGPoint(x: span - action.width, y: row.height + gap), size: action)
            size = CGSize(width: span, height: send.maxY)
            return
        }
        let inline = measureTools(width.map { max(0, $0 - action.width - gap) })
        let required = inline.width + gap + action.width
        if let width, required > width {
            let row = measureTools(width)
            let span = max(width, row.width, action.width)
            tools = CGRect(origin: .zero, size: row)
            send = CGRect(origin: CGPoint(x: span - action.width, y: row.height + gap), size: action)
            size = CGSize(width: span, height: send.maxY)
        } else {
            let span = width ?? required
            let height = max(inline.height, action.height)
            tools = CGRect(origin: CGPoint(x: 0, y: (height - inline.height) / 2), size: inline)
            send = CGRect(origin: CGPoint(x: span - action.width, y: (height - action.height) / 2), size: action)
            size = CGSize(width: span, height: height)
        }
    }
}

struct MailComposerDock: Equatable, Sendable {
    enum Mode: Equatable, Sendable { case docked, full, folded }

    enum Event: Equatable, Sendable {
        case expand
        case collapse
        case dragEnded(translation: Double)
        case minimize
        case resume
    }

    enum Effect: Equatable, Sendable {
        case none
        case keepFocus
        case putAway
    }

    static let dragThreshold: Double = 60
    static let awayDistance: Double = 200

    private(set) var mode: Mode

    init(new: Bool) { mode = new ? .full : .docked }
    init(mode: Mode) { self.mode = mode }

    var isFolded: Bool { mode == .folded }

    static func verticalTravel(_ delta: CGSize) -> CGFloat {
        guard delta.height.isFinite, delta.width.isFinite, abs(delta.height) > abs(delta.width) else { return 0 }
        return delta.height
    }

    static func viewportHeight(content: CGFloat?, limit: CGFloat?, reserved: CGFloat) -> CGFloat? {
        guard let limit else { return content }
        return min(content ?? .infinity, max(0, limit - reserved))
    }

    struct Layout: Equatable {
        let pinsHandle: Bool
        let pinsFooter: Bool
        let fieldLimit: CGFloat?

        init(limit: CGFloat?, header: CGFloat, footer: CGFloat, spacing: CGFloat,
             bottom: CGFloat, target: CGFloat, reading: Bool) {
            let space = max(0, (limit ?? .infinity) - bottom)
            let controls = header + footer + 2 * spacing
            pinsFooter = space >= footer + spacing + target
            pinsHandle = space >= controls + 2 * target
            let reserved = (pinsFooter ? footer + spacing : 0) + (pinsHandle ? header + spacing : 0)
            let thread = reading ? min(2 * target, max(0, space - controls - 2 * target)) : 0
            fieldLimit = limit.map { _ in max(0, space - reserved - thread) }
        }
    }

    mutating func handle(_ event: Event) -> Effect {
        switch (event, mode) {
        case (.expand, .docked):
            mode = .full; return .keepFocus
        case (.expand, .folded):
            mode = .full; return .keepFocus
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
            if dy <= -Self.dragThreshold { mode = .docked; return .keepFocus }
            if dy >= Self.dragThreshold { return .putAway }
            return .none
        case (.minimize, .docked):
            mode = .folded; return .none
        case (.resume, .folded):
            mode = .docked; return .keepFocus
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
