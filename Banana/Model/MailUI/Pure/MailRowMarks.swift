#if !BANANA_PUBLIC
import Foundation
import Combine

@MainActor
final class MailRowMark: ObservableObject {
    @Published fileprivate(set) var hasCursor: Bool

    fileprivate init(hasCursor: Bool) {
        self.hasCursor = hasCursor
    }
}

@MainActor
final class MailRowMarks {
    private struct WeakMark { weak var value: MailRowMark? }
    private var marks: [MailConversationID: WeakMark] = [:]
    private var nextCleanup = 128
    private let model: MailListModel
    private var sink: AnyCancellable?

    init(model: MailListModel) {
        self.model = model
        sink = model.markChanges.sink { [weak self] change in
            guard case .cursor(let from, let to) = change, let self else { return }
            if let from { self.marks[from]?.value?.hasCursor = false }
            if let to { self.marks[to]?.value?.hasCursor = true }
        }
    }

    func mark(for id: MailConversationID) -> MailRowMark {
        if let existing = marks[id]?.value { return existing }
        if marks.count >= nextCleanup {
            marks = marks.filter { $0.value.value != nil }
            nextCleanup = max(128, marks.count * 2)
        }
        let made = MailRowMark(hasCursor: model.cursor == id)
        marks[id] = WeakMark(value: made)
        return made
    }
}

#endif
