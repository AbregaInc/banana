#if !BANANA_PUBLIC && os(iOS)
import UIKit
import XCTest

final class MailReadingInkTests: XCTestCase {
    private let pages: [(UIUserInterfaceStyle, [UInt32])] = [
        (.light, [0xFFFFFF, 0xF2F2F7]),
        (.dark, [0x000000, 0x1C1C1E]),
    ]

    private func colour(_ hex: UInt32) -> UIColor {
        UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    private func flattened(_ ink: UIColor, on page: UIColor) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        var pr: CGFloat = 0, pg: CGFloat = 0, pb: CGFloat = 0, pa: CGFloat = 0
        ink.getRed(&r, green: &g, blue: &b, alpha: &a)
        page.getRed(&pr, green: &pg, blue: &pb, alpha: &pa)
        return UIColor(red: r * a + pr * (1 - a), green: g * a + pg * (1 - a), blue: b * a + pb * (1 - a), alpha: 1)
    }

    private func contrast(_ ink: UIColor, on page: UIColor) -> CGFloat {
        func luminance(_ colour: UIColor) -> CGFloat {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            colour.getRed(&r, green: &g, blue: &b, alpha: &a)
            func channel(_ v: CGFloat) -> CGFloat { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)
        }
        let one = luminance(flattened(ink, on: page)), other = luminance(page)
        return (max(one, other) + 0.05) / (min(one, other) + 0.05)
    }

    func testQuotedAndFinePrintWordsUseTheQuietInkAndTheMessageDoesNot() {
        XCTAssertEqual(MailTextInk.of(.quote(depth: 1), secondary: false), .quiet)
        XCTAssertEqual(MailTextInk.of(.quote(depth: 3), secondary: false), .quiet)
        XCTAssertEqual(MailTextInk.of(.fineprint, secondary: false), .quiet)
        XCTAssertEqual(MailTextInk.of(.paragraph, secondary: false), .message)
        XCTAssertEqual(MailTextInk.of(.heading(level: 2), secondary: false), .message)
        XCTAssertEqual(MailTextInk.of(.paragraph, secondary: true), .quiet)
    }

    func testTheQuietInkReadsOnEveryPageYetStaysQuieterThanTheMessage() {
        for (style, backgrounds) in pages {
            for level in [UIAccessibilityContrast.normal, .high] {
                let traits = UITraitCollection { $0.userInterfaceStyle = style; $0.accessibilityContrast = level }
                let quiet = DS.Palette.quietInk.resolvedColor(with: traits)
                let message = UIColor.label.resolvedColor(with: traits)
                for hex in backgrounds {
                    let page = colour(hex)
                    let place = "\(style == .dark ? "dark" : "light") \(level == .high ? "high contrast" : "") on #\(String(hex, radix: 16))"
                    XCTAssertGreaterThanOrEqual(contrast(quiet, on: page), 4.5, place)
                    XCTAssertLessThan(contrast(quiet, on: page), contrast(message, on: page), place)
                }
            }
        }
    }

    func testTheSystemsSecondaryLabelIsTooFaintForSmallWords() {
        let secondary = UIColor.secondaryLabel.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        XCTAssertLessThan(contrast(secondary, on: colour(0xFFFFFF)), 4.5)
    }
}
#endif
