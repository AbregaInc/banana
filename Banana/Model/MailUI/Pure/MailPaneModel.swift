#if !BANANA_PUBLIC
import Foundation
import Combine

@MainActor
final class MailPaneModel: ObservableObject {

    static let rest: TimeInterval = 0.15

    @Published private(set) var reader: MailReaderModel?
    @Published private(set) var whatsAppID: MailConversationID?
    @Published private(set) var readsWhatsApp = false

    let whatsAppTimerRequests = PassthroughSubject<Void, Never>()

    private let source: MailSource
    private let timers: MailTimers
    private let markRead: @MainActor (MailTarget) -> Void
    private weak var model: MailListModel?
    var onMarkedRead: (@MainActor (MailConversationID) -> Void)?
    private var subscription: AnyCancellable?
    private var cancelRest: (() -> Void)?
    private var cancelDwell: (() -> Void)?
    private(set) var isActive = false

    init(source: MailSource, timers: MailTimers, markRead: @escaping @MainActor (MailTarget) -> Void) {
        self.source = source
        self.timers = timers
        self.markRead = markRead
    }

    func follow(_ model: MailListModel) {
        self.model = model
        subscription = model.markChanges.sink { [weak self] change in
            if case .cursor = change { self?.cursorMoved() }
        }
        cancelRest?()
        cancelRest = nil
        if isActive { showCursor() }
    }

    func setActive(_ on: Bool, retaining current: MailReaderModel? = nil) {
        guard on != isActive else { return }
        isActive = on
        cancelRest?()
        cancelRest = nil
        if on {
            if let current, current.id == model?.cursorConversation { reader = current }
            showCursor()
        } else {
            cancelDwell?()
            cancelDwell = nil
            reader = nil
            whatsAppID = nil
            readsWhatsApp = false
        }
    }

    private func cursorMoved() {
        guard isActive else { return }
        if model?.cursorChangeDefersPane == true,
           let displayed = reader?.id ?? whatsAppID,
           model?.rows.contains(where: { $0.id == displayed }) == true {
            cancelRest?()
            cancelRest = timers.schedule(Self.rest) { [weak self] in
                self?.cancelRest = nil
                self?.showCursor()
            }
            return
        }
        cancelRest?()
        cancelRest = nil
        showCursor()
    }

    private func showCursor() {
        cancelDwell?()
        cancelDwell = nil
        guard let model, let id = model.cursorConversation else {
            reader = nil
            whatsAppID = nil
            readsWhatsApp = false
            return
        }
        let chosen = model.cursorWasChosen
        if id.isWhatsApp {
            reader = nil
            if !chosen, readsWhatsApp { readsWhatsApp = false }
            if whatsAppID != id { whatsAppID = id }
            if chosen, !readsWhatsApp { readsWhatsApp = true }
            return
        }
        whatsAppID = nil
        readsWhatsApp = false
        if reader?.id != id { reader = MailReaderModel(id: id, source: source) }
        guard chosen, isUnread(id) else { return }
        cancelDwell = timers.schedule(MailListModel.readDelay) { [weak self] in
            self?.cancelDwell = nil
            self?.dwelled(on: id)
        }
    }

    private func dwelled(on id: MailConversationID) {
        guard isActive, reader?.id == id, isUnread(id) else { return }
        guard let row = model?.rows.first(where: { $0.id == id }) else { return }
        onMarkedRead?(id)
        markRead(.asShown([row]))
    }

    private func isUnread(_ id: MailConversationID) -> Bool {
        model?.rows.first { $0.id == id }?.isUnread == true
    }
}

#endif
