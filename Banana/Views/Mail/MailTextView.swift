#if !BANANA_PUBLIC
import SwiftUI

struct MailTextView: View {
    let text: MailText
    var styled: [AttributedString?]? = nil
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
        #if STRESS_DEVICE_AUDIT && os(iOS)
        .onAppear { StressPresentationClock.recordMailReaderAppearance(text.blocks.first) }
        .onChange(of: text.blocks.count, initial: true) { _, _ in StressPresentationClock.recordReaderBlockCount(text) }
        #endif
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
            Divider().padding(.vertical, DS.Space.xs)
        case .picture(let picture):
            MailPictureView(picture: picture)
        case .table(let table):
            MailTableView(table: table)
        case .paragraph, .quote, .item, .heading, .preformatted, .fineprint:
            EmptyView()
        }
    }
}

private struct MailTableView: View {
    let table: MailTable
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
        .accessibilityIdentifier(MailID.bodyTable)
    }
}

#endif
