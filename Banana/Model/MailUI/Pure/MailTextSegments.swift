#if !BANANA_PUBLIC
import Foundation

/// A contiguous run of reader blocks suitable for one native selectable text view, split around
/// non-prose elements (pictures, tables, rules) and the quote-fold control so long messages
/// still virtualize cleanly inside `LazyVStack` while allowing multi-paragraph selection.
enum MailTextSegment: Equatable, Sendable {
    case prose(Range<Int>)
    case nonProse(Int)
    case quoteFoldButton(Int)
}

enum MailTextSegments {
    static let defaultMaxProseBlocks = 60

    static func isProseBlock(_ block: MailTextBlock) -> Bool {
        switch block.kind {
        case .paragraph, .quote, .item, .heading, .preformatted, .fineprint:
            true
        case .rule, .picture, .table:
            false
        }
    }

    static func partition(blocks: [MailTextBlock], hidden: Range<Int>?,
                          maxProseBlocks: Int = defaultMaxProseBlocks) -> [MailTextSegment] {
        let cap = max(1, maxProseBlocks)
        var segments: [MailTextSegment] = []
        var proseStart: Int?

        func flushProse(upTo end: Int) {
            if let start = proseStart, start < end {
                segments.append(.prose(start..<end))
            }
            proseStart = nil
        }

        for index in blocks.indices {
            if hidden?.lowerBound == index {
                flushProse(upTo: index)
                segments.append(.quoteFoldButton(index))
            }
            if hidden?.contains(index) == true {
                flushProse(upTo: index)
                continue
            }
            if isProseBlock(blocks[index]) {
                if let start = proseStart, index - start >= cap {
                    flushProse(upTo: index)
                    proseStart = index
                } else if proseStart == nil {
                    proseStart = index
                }
            } else {
                flushProse(upTo: index)
                segments.append(.nonProse(index))
            }
        }
        flushProse(upTo: blocks.count)
        return segments
    }
}

extension MailReaderTime {
    /// Local-time annotation shown beside a foreign-timezone timestamp in an email body, or nil
    /// when the viewer's timezone matches the source timezone's offset at that date.
    static func localBadge(for note: Note, zone: TimeZone, locale: Locale) -> (display: String, spoken: String)? {
        guard zone.secondsFromGMT(for: note.date) != note.sourceZone.secondsFromGMT(for: note.date) else {
            return nil
        }
        var localCalendar = Calendar(identifier: .gregorian)
        localCalendar.timeZone = zone
        var sourceCalendar = localCalendar
        sourceCalendar.timeZone = note.sourceZone
        let components: Set<Calendar.Component> = [.year, .month, .day]
        let rollover = localCalendar.dateComponents(components, from: note.date)
            != sourceCalendar.dateComponents(components, from: note.date)
        let value = note.date.formatted(
            Date.FormatStyle(date: rollover ? .abbreviated : .omitted,
                             time: .shortened, locale: locale, timeZone: zone)
        )
        let shortZone = zone.abbreviation(for: note.date) ?? zone.identifier
        let longZone = zone.localizedName(
            for: zone.isDaylightSavingTime(for: note.date) ? .daylightSaving : .standard,
            locale: locale
        ) ?? shortZone
        return (display: "\(value) \(shortZone)", spoken: "Banana, your local time, \(value) \(longZone)")
    }
}

#endif
