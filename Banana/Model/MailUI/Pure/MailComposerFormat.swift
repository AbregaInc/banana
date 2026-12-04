#if !BANANA_PUBLIC
import Foundation
import Combine

@MainActor
final class MailComposerFormat: ObservableObject {
    @Published private(set) var linkRequest = 0

    struct LinkInsertion: Equatable {
        let id = UUID()
        let url: URL
    }
    @Published private(set) var linkInsertion: LinkInsertion?

    func requestLinkInsertion(_ url: URL) {
        linkInsertion = LinkInsertion(url: url)
    }

    var isPresentingSheet = false

    var bodyFocused = false
    var hasSelection = false

    @discardableResult
    func requestLink() -> Bool {
        guard bodyFocused, hasSelection else { return false }
        linkRequest += 1
        return true
    }
}

#endif
