import SwiftUI
import XCTest

final class CalendarNowLineTests: XCTestCase {
    private let minute = Date(timeIntervalSinceReferenceDate: 800_000_040)

    func testTheLineStaysPutWithinAMinuteAndMovesWithTheNext() {
        for seconds in [0, 0.001, 12.5, 59.999] {
            XCTAssertEqual(CalendarNowLine.minute(of: minute.addingTimeInterval(seconds)), minute)
        }
        XCTAssertEqual(CalendarNowLine.minute(of: minute.addingTimeInterval(60)), minute.addingTimeInterval(60))
    }

    func testReturnHomeShowsArrivalWithoutRepeatingTheTravelBand() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let departure = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 8, day: 10, hour: 10, minute: 5)))
        let end = departure.addingTimeInterval(20 * 60)
        let now = departure.addingTimeInterval(60)
        for locale in [Locale(identifier: "en_US"), Locale(identifier: "en_GB")] {
            func display(_ arrival: Date?, at instant: Date) -> CalendarHomeArrival? {
                CalendarHomeArrival(eventStart: departure.addingTimeInterval(-3600), departure: departure,
                                    arrival: arrival, now: instant, calendar: calendar, locale: locale)
            }
            let trip = try XCTUnwrap(display(end, at: now))
            XCTAssertEqual(trip.time, TimeRangeText.time(end, calendar: calendar, locale: locale))
            XCTAssertNotEqual(trip.time, TimeRangeText.time(departure, calendar: calendar, locale: locale))
            XCTAssertEqual(trip.spoken, "Home by " + trip.time)
            XCTAssertNil(display(nil, at: now))
            XCTAssertNil(display(departure, at: departure.addingTimeInterval(-60)))
            XCTAssertNil(display(departure.addingTimeInterval(-1), at: departure.addingTimeInterval(-60)))
            XCTAssertNil(display(end, at: end))
            XCTAssertNil(display(end, at: end.addingTimeInterval(1)))
        }
    }

    func testArrivalIdentifiesTheNextDayAndTheSecondOccurrenceOfAClockTime() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let locale = Locale(identifier: "en_US")
        let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 10, day: 31, hour: 23, minute: 50)))
        let midnight = start.addingTimeInterval(10 * 60)
        let night = try XCTUnwrap(CalendarHomeArrival(eventStart: start, departure: midnight, arrival: midnight.addingTimeInterval(1200),
                                                      now: start, calendar: calendar, locale: locale))
        XCTAssertTrue(night.time.contains("Nov 1"))
        let first = midnight.addingTimeInterval(90 * 60)
        let second = first.addingTimeInterval(3600)
        let repeated = try XCTUnwrap(CalendarHomeArrival(eventStart: midnight, departure: first, arrival: second,
                                                         now: midnight, calendar: calendar, locale: locale))
        XCTAssertNotEqual(calendar.timeZone.secondsFromGMT(for: first), calendar.timeZone.secondsFromGMT(for: second))
        let suffix = calendar.timeZone.abbreviation(for: second) ?? calendar.timeZone.identifier
        XCTAssertTrue(repeated.time.hasSuffix(suffix))
        let laterTrip = try XCTUnwrap(CalendarHomeArrival(eventStart: first, departure: second.addingTimeInterval(-600),
                                                          arrival: second, now: first, calendar: calendar, locale: locale))
        XCTAssertTrue(laterTrip.time.hasSuffix(suffix))
    }

    func testGridSubtractsOnlyTheActualOverlapOnce() {
        func inset(_ bottom: CGFloat, _ bar: CGFloat, automatic: CGFloat = 0,
                   keyboard: CGFloat? = nil, sheet: CGFloat? = nil) -> CGFloat {
            CalendarTitleFrame.bottomInset(viewBottom: bottom, safeBottom: 812, keyboardTop: keyboard,
                                           footer: bar, automatic: automatic, sheetTop: sheet)
        }
        XCTAssertEqual(inset(812, 70), 70)
        XCTAssertEqual(inset(742, 70), 0)
        XCTAssertEqual(inset(760, 70), 18)
        XCTAssertEqual(inset(812, 132), 132)
        XCTAssertEqual(inset(846, 132, automatic: 34), 132)
        XCTAssertEqual(inset(846, 132, automatic: 166), 0)
        XCTAssertEqual(inset(812, 68, keyboard: 500), 380)
        XCTAssertEqual(inset(500, 68, keyboard: 500), 68)
        XCTAssertEqual(inset(432, 68, keyboard: 500), 0)
        XCTAssertEqual(inset(812, 68, sheet: 410), 402)
        XCTAssertEqual(inset(846, 68, automatic: 34, sheet: 410), 402)
        XCTAssertEqual(inset(812, 68, keyboard: 500, sheet: 410), 402)
        XCTAssertEqual(inset(812, 68, keyboard: 500, sheet: 460), 380)
        XCTAssertEqual(inset(410, 68, sheet: 410), 0)
    }

    func testProjectedMoveChangesOnlyTheChosenCopyAcrossMidnightAndDST() throws {
        struct Item: Identifiable, Equatable {
            let id: String
            var start: Date
            var end: Date
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8)))
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: day))
        let yesterday = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: day))
        let item = Item(id: "selected", start: yesterday, end: yesterday.addingTimeInterval(3600))
        let other = Item(id: "other", start: item.start, end: item.end)
        func copy(_ slot: CalendarEditSlot, _ date: Date, _ items: [Item]) -> [Item]? {
            slot.projecting(items, on: date, calendar: calendar, original: item) { copy, start, end in
                copy.start = start
                copy.end = end
            }
        }
        let before = [item, other]
        let move = CalendarEditSlot(eventID: item.id, start: tomorrow.addingTimeInterval(-900),
                                    end: tomorrow.addingTimeInterval(1200))
        XCTAssertTrue(move.moves(item.id, from: item.start, until: item.end))
        XCTAssertFalse(move.moves(other.id, from: item.start, until: item.end))
        XCTAssertFalse(move.moves(item.id, from: move.start, until: move.end))
        XCTAssertEqual(copy(move, yesterday, before), [other])
        let preview = Item(id: item.id, start: move.start, end: move.end)
        XCTAssertEqual(copy(move, day, []), [preview])
        XCTAssertEqual(copy(move, tomorrow, []), [preview])
        XCTAssertEqual(copy(move, day, [item, other]), [other, preview])
        let endingAtMidnight = CalendarEditSlot(eventID: item.id, start: move.start, end: tomorrow)
        XCTAssertNil(copy(endingAtMidnight, tomorrow, []))
        XCTAssertEqual(copy(endingAtMidnight, day, [])?.first?.end, tomorrow)
        let invalid = CalendarEditSlot(eventID: item.id, start: move.end, end: move.start)
        XCTAssertNil(copy(invalid, yesterday, before))
        XCTAssertEqual(before.map(\.start), [yesterday, yesterday])
    }

    func testTitleRevealsOnlyTheCoveredPartAndHandlesVeryLongAppointments() {
        let title = CalendarTitleFrame(request: UUID(), top: 570, height: 260)
        XCTAssertEqual(title.reveal(from: 300, viewport: 410, content: 1440), 300)
        XCTAssertEqual(title.reveal(from: 300, viewport: 260, content: 1440), 370)
        XCTAssertEqual(title.reveal(from: 601, viewport: 410, content: 1440), 562)
        for hour: CGFloat in [42, 60, 92, 150] {
            let grid = 24 * hour
            let tile = CGRect(x: 0, y: grid - hour / 60, width: 110, height: 24)
            let end = CalendarTitleFrame.extent(grid: grid, frame: tile, protectsTitle: true)
            XCTAssertEqual(end, tile.maxY)
            XCTAssertEqual(CalendarTitleFrame.extent(grid: grid, frame: tile, protectsTitle: false), grid)
            let last = CalendarTitleFrame(request: UUID(), top: tile.minY, height: tile.height)
            for viewport: CGFloat in [152, 320, 480] {
                let offset = last.reveal(from: 0, viewport: viewport, content: end)
                XCTAssertLessThanOrEqual(offset, tile.minY)
                XCTAssertEqual(offset + viewport, tile.maxY, accuracy: 0.001)
            }
        }
    }

    func testTimeRuleLeavesATitleAndTravelBandClear() {
        let frames = [
            CGRect(x: 69, y: 3, width: 44, height: 28),
            CGRect(x: -10, y: 12, width: 24, height: 6),
            CGRect(x: 31, y: 10, width: 19, height: 80),
            CGRect(x: 25, y: 10, width: 10, height: 10),
            CGRect(x: 57, y: 19, width: 22, height: 16)
        ]
        XCTAssertEqual(CalendarNowLine.segments(width: 100, at: 15, avoiding: frames), [15..<24, 51..<68])
        XCTAssertEqual(CalendarNowLine.segments(width: 100, at: 100, avoiding: frames), [0..<100])
        XCTAssertEqual(CalendarNowLine.segments(width: 10, at: 12, avoiding: frames), [])
        XCTAssertEqual(CalendarNowLine.segments(width: 0, at: 0, avoiding: []), [])
    }

    func testConflictsUseOneMarkAndLeaveTheTitleLineFreeWhenTimeIsVisible() {
        let meeting = CalendarEventStatus(conflict: true, needsReply: true)
        for distinguish in [false, true] {
            let split = meeting.symbols(besideTime: true, distinguish: distinguish, fallback: "calendar")
            XCTAssertNil(split.title)
            XCTAssertEqual(split.time, "exclamationmark.triangle")
            let compact = meeting.symbols(besideTime: false, distinguish: distinguish, fallback: nil)
            XCTAssertEqual(compact.title, "exclamationmark")
            XCTAssertNil(compact.time)
            XCTAssertEqual(meeting.descriptions(overdue: false), ["Time conflict", "Reply needed"])
            let task = CalendarEventStatus(task: true, conflict: true)
            let check = task.symbols(besideTime: true, distinguish: distinguish, fallback: nil)
            XCTAssertEqual(check.title, "exclamationmark.circle")
            XCTAssertNil(check.time)
        }
    }



    func testSettledTasksHaveOneStatusAndKeepIndependentWarnings() {
        let skipped = CalendarEventStatus(skipped: true, task: true)
        XCTAssertEqual(skipped.symbol(distinguish: false, fallback: nil), "xmark.circle")
        XCTAssertEqual(skipped.descriptions(overdue: false), ["Skipped"])
        let complete = CalendarEventStatus(completed: true, task: true)
        XCTAssertEqual(complete.symbol(distinguish: true, fallback: nil), "checkmark.circle.fill")
        XCTAssertEqual(complete.descriptions(overdue: false), ["Completed"])
        let task = CalendarEventStatus(task: true, conflict: true)
        XCTAssertEqual(task.symbol(distinguish: false, fallback: nil), "exclamationmark.circle")
        XCTAssertEqual(task.descriptions(overdue: true), ["Time conflict", "Incomplete", "Overdue"])
        let reply = CalendarEventStatus(conflict: true, needsReply: true)
        XCTAssertEqual(reply.symbol(distinguish: false, fallback: nil), "exclamationmark.triangle")
        XCTAssertEqual(reply.descriptions(overdue: false), ["Time conflict", "Reply needed"])
    }

    func testCalendarCuesPrioritizeStatusAndKeepTheCalendarLocationSymbolWhenAvailable() {
        let free = CalendarEventStatus(free: true)
        XCTAssertEqual(free.symbol(distinguish: true, fallback: "video.fill"), "circle.dashed")
        XCTAssertEqual(free.symbol(distinguish: false, fallback: "video.fill"), "video.fill")
        XCTAssertNil(free.symbol(distinguish: false, fallback: nil))
        let tentative = CalendarEventStatus(tentative: true, free: true)
        XCTAssertEqual(tentative.symbol(distinguish: true, fallback: "video.fill"), "questionmark.circle")
        XCTAssertEqual(tentative.descriptions(overdue: false), ["Free", "Tentative"])
        let invited = CalendarEventStatus(needsReply: true)
        XCTAssertEqual(invited.symbol(distinguish: false, fallback: nil), "envelope.badge")
    }

    func testEventTitleBudgetKeepsTimeAndLocationWithinTheBlock() {
        func metrics(_ height: CGFloat, desktop: Bool = false) -> DS.Event.TextLayout {
            DS.Event.TextLayout(height: height, desktop: desktop, hasLocation: true, typeSize: .large)
        }
        XCTAssertFalse(metrics(39).showsTime)
        XCTAssertTrue(metrics(40).showsTime)
        XCTAssertEqual(metrics(40).titleLines, 1)
        XCTAssertEqual(metrics(48).titleLines, 2)
        XCTAssertFalse(metrics(63).showsLocation)
        XCTAssertTrue(metrics(64).showsLocation)
        XCTAssertEqual(metrics(76).titleLines, 3)
        XCTAssertTrue(metrics(33, desktop: true).centerSingleLine)
        XCTAssertTrue(metrics(34, desktop: true).showsTime)
        XCTAssertFalse(metrics(.infinity).showsText)
        for height: CGFloat in [40, 48, 64, 76, 96, 180] {
            let large = DS.Event.TextLayout(height: height, desktop: false, hasLocation: true, typeSize: .accessibility5)
            XCTAssertLessThanOrEqual(large.titleLines, metrics(height).titleLines)
            XCTAssertGreaterThanOrEqual(large.titleLines, 1)
            XCTAssertTrue(large.showsTime)
        }
    }

    func testMobileEventSpacingYieldsBeforeTheTitleAndClockAtEveryTypeSize() {
        let lines: [(DynamicTypeSize, CGFloat)] = [(.large, 14), (.xLarge, 16), (.xxLarge, 18), (.xxxLarge, 20), (.accessibility5, 20)]
        for (size, line) in lines {
            let minimum = DS.Event.minimumArrivalHeight(size)
            XCTAssertEqual(minimum, max(34, 2 * line))
            for height in stride(from: line, through: 180, by: 0.5) {
                for arrival in [false, true] {
                    let separateArrival = arrival && height >= minimum
                    let layout = DS.Event.TextLayout(height: height, desktop: false, hasLocation: true,
                                                     typeSize: size, hasArrival: separateArrival)
                    let details: CGFloat = (layout.showsTime || separateArrival ? 1 : 0) + (layout.showsLocation ? 1 : 0)
                    let used = line * (CGFloat(layout.titleLines) + details) + details * layout.rowSpacing + 2 * layout.verticalInset
                    XCTAssertGreaterThanOrEqual(layout.titleLines, 1)
                    XCTAssertLessThanOrEqual(used, height, "\(size) at \(height)")
                    XCTAssertEqual(layout.showsTime, height >= 40)
                }
            }
        }
    }

    func testPendingAndUnansweredChangesNeverLookFinished() {
        for settled in [true, false] {
            for reply in [true, false] {
                for pending in [true, false] {
                    for conflict in [true, false] {
                        let emphasis = CalendarEmphasis.resolve(now: minute, start: minute.addingTimeInterval(-60),
                            end: minute, settled: settled, needsReply: reply, unsettled: pending, conflict: conflict)
                        XCTAssertEqual(emphasis, reply || pending || conflict ? .attention : .quieter)
                    }
                }
            }
        }
        XCTAssertEqual(CalendarEmphasis.resolve(now: minute, start: minute, end: minute.addingTimeInterval(60),
            settled: false, needsReply: false, unsettled: false, conflict: false), .current)
        XCTAssertEqual(CalendarEmphasis.resolve(now: minute, start: minute.addingTimeInterval(30),
            end: minute.addingTimeInterval(60), settled: false, needsReply: false, unsettled: false,
            conflict: false), .usual)
    }

    func testTitleInkKeepsTheStrongestContrastForSelectionAndUnsettledWork() {
        let states: [CalendarEmphasis] = [.quieter, .usual, .current, .attention]
        for state in states {
            XCTAssertEqual(state.textOpacity(selected: true, increasedContrast: false), 1)
            XCTAssertEqual(state.textOpacity(selected: false, increasedContrast: true), 1)
        }
        let normal = states.map { $0.textOpacity(selected: false, increasedContrast: false) }
        XCTAssertGreaterThanOrEqual(normal[0], 0.85)
        XCTAssertLessThan(normal[0], normal[1])
        XCTAssertLessThan(normal[1], normal[2])
        XCTAssertEqual(normal[2], 1)
        XCTAssertEqual(normal[3], 1)
    }

    func testBusyIntervalsUseHalfOpenBoundsAndCatchNestedConflicts() {
        func item(_ id: String, _ start: Double, _ end: Double) -> (String, DateInterval) {
            (id, DateInterval(start: minute.addingTimeInterval(start), duration: end - start))
        }
        let events = [item("early", 0, 60), item("long", 60, 900), item("inner", 180, 240),
                      item("inner2", 240, 300), item("empty", 660, 660), item("tail", 899, 920),
                      item("next", 920, 1000)]
        XCTAssertEqual(CalendarConflict.identifiers(inStartOrder: events), ["long", "inner", "inner2", "tail"])
        XCTAssertEqual(CalendarConflict.identifiers(inStartOrder: [item("a", 0, 30), item("a", 0, 30)]), [])
    }

    func testDatesBeforeTheReferenceDateRoundDownToo() {
        XCTAssertEqual(CalendarNowLine.minute(of: Date(timeIntervalSinceReferenceDate: -1)), Date(timeIntervalSinceReferenceDate: -60))
    }
}
