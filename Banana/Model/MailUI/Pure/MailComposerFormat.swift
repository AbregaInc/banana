#if !BANANA_PUBLIC
import Foundation
import Combine
import SwiftUI

@MainActor
final class MailComposerFormat: ObservableObject {
    enum Direction: String, CaseIterable, Sendable {
        case automatic = "Automatic"
        case leftToRight = "Left to right"
        case rightToLeft = "Right to left"

        func layout(in interface: LayoutDirection) -> LayoutDirection {
            switch self {
            case .automatic: interface
            case .leftToRight: .leftToRight
            case .rightToLeft: .rightToLeft
            }
        }
    }

    @Published var direction = Direction.automatic
    @Published private(set) var linkRequest = 0

    struct LinkInsertion: Equatable {
        let id = UUID()
        let url: URL
    }
    @Published private(set) var linkInsertion: LinkInsertion?

    func requestLinkInsertion(_ url: URL) {
        linkInsertion = LinkInsertion(url: url)
    }

    enum Scheduling: String, Identifiable {
        case link, times
        var id: String { rawValue }
    }

    @Published var scheduling: Scheduling?

    func presentScheduling(_ choice: Scheduling) {
        isPresentingSheet = true
        scheduling = choice
    }

    var isPresentingSheet = false

    var bodySelection = AttributedTextSelection()
    var linkTarget = AttributedTextSelection()
    @Published var linkText = ""
    var bodyFocused = false
    @Published var linkLabel = ""
    var insertingLink = false
    var originalLink: URL?
    var linkSource = AttributedString()

    @discardableResult
    func requestLink() -> Bool {
        guard bodyFocused else { return false }
        linkRequest += 1
        return true
    }
}

#endif
