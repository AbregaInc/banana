#if !BANANA_PUBLIC
import Foundation

enum MailDetailsPlacement: Equatable, Sendable {
    case column
    case sheet
}

struct MailArrangement: Equatable, Sendable {

    static let controlWidth = 168.0
    static let listWidth = 320.0
    static let detailsWidth = 248.0
    static let paneMinWidth = 340.0
    static let oneLineListMinWidth = 720.0

    static let paneAt = listWidth + paneMinWidth
    static let controlAt = paneAt + controlWidth
    static let detailsAt = controlAt + detailsWidth

    var width: Double
    var showsControl: Bool
    var showsPane: Bool
    var showsDetails: Bool
    var canShowPane: Bool
    var canShowDetails: Bool

    static func choose(width: Double, wantsPane: Bool = true, wantsDetails: Bool = true,
                       controlColumn: Bool = true) -> MailArrangement {
        let canShowPane = width >= paneAt
        let canShowDetails = width >= (controlColumn ? detailsAt : detailsAt - controlWidth)
        let showsPane = wantsPane && canShowPane
        return MailArrangement(width: width, showsControl: controlColumn && width >= controlAt, showsPane: showsPane,
                               showsDetails: showsPane && wantsDetails && canShowDetails,
                               canShowPane: canShowPane, canShowDetails: canShowDetails)
    }

    var listColumnWidth: Double {
        if showsPane { return Self.listWidth }
        return width - (showsControl ? Self.controlWidth : 0)
    }

    var usesOneLineRows: Bool { listColumnWidth >= Self.oneLineListMinWidth }

    var tapOpens: Bool { !showsPane }

    func detailsPlacement(besidePage: Bool, readerFullWidth: Bool) -> MailDetailsPlacement {
        besidePage && !readerFullWidth && showsPane && canShowDetails ? .column : .sheet
    }

    static let compactBelow = 600.0
    var isCompact: Bool { width < Self.compactBelow }
}

#endif
