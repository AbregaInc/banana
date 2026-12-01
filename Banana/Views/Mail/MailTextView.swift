#if !BANANA_PUBLIC
import SwiftUI

/// A message's text, drawn natively from its meaning (`MailText`): paragraphs, quotes, lists,
/// headings, preformatted lines and rules, with system link handling.
struct MailTextView: View {
    let text: MailText
    /// The blocks already styled off the main thread (`MailReaderModel.styled`); styled here
    /// only when absent.
    var styled: [AttributedString?]? = nil
    /// The prepared body's `quoteStartsAt`: quoted history waits behind one button.
    var foldFrom: Int? = nil
    var foldEntireTail = false
    var timeNotes: [Int: [MailReaderTime.Note]] = [:]
    var secondary = false
    @State private var showsQuote = false

    var body: some View {
        let ready = styled?.count == text.blocks.count ? styled : nil
        let hidden = MailQuoteFolding.hiddenRange(in: text.blocks, from: foldFrom, expanded: showsQuote,
                                                 entireTail: foldEntireTail)
        let segments = MailTextSegments.partition(blocks: text.blocks, hidden: hidden)
        // Lazy: a 1,200-paragraph message builds bounded segments on screen, not all at once.
        LazyVStack(alignment: .leading, spacing: DS.Space.s) {
            ForEach(segments.indices, id: \.self) { segmentIndex in
                switch segments[segmentIndex] {
                case .quoteFoldButton:
                    showQuoteButton
                case .prose(let range):
                    MailSelectableTextView(
                        blocks: text.blocks[range],
                        styled: ready,
                        timeNotes: timeNotes,
                        secondary: secondary
                    )
                case .nonProse(let index):
                    MailNonProseBlockView(block: text.blocks[index])
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var showQuoteButton: some View {
        Button { showsQuote = true } label: {
            Label("Show quoted text", systemImage: "ellipsis").labelStyle(.iconOnly)
        }
        .buttonStyle(.bordered).controlSize(.small)
        .accessibilityIdentifier("mail.body.quote")
    }

}

private struct MailNonProseBlockView: View {
    let block: MailTextBlock

    var body: some View {
        switch block.kind {
        case .rule:
            Divider()
        case .picture(let picture):
            MailPictureView(picture: picture)
        case .table(let table):
            MailTableView(table: table)
        case .paragraph, .quote, .item, .heading, .preformatted, .fineprint:
            EmptyView()
        }
    }
}

/// A table of data as a grid: columns as wide as their words (to a limit, then wrapping), headers
/// in secondary, a separator between rows. A table wider than the column scrolls sideways on its own,
/// so the message around it keeps its width.
private struct MailTableView: View {
    let table: MailTable
    /// Wider than this, a cell wraps.
    private let widestCell: CGFloat = 220

    var body: some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: DS.Space.l, verticalSpacing: DS.Space.s) {
                ForEach(Array(table.rows.enumerated()), id: \.offset) { index, row in
                    if index > 0 { Divider().gridCellUnsizedAxes(.horizontal) }
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Text(MailAttributedText.make(cell.runs))
                                .font(cell.header ? .footnote.weight(.semibold) : .subheadline)
                                .foregroundStyle(cell.header ? .secondary : .primary)
                                .textSelection(.enabled)
                                .frame(maxWidth: widestCell, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(.vertical, DS.Space.xs)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }
}

#endif
