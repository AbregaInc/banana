import SwiftUI
import XCTest

final class HIGRulesTests: XCTestCase {

    private func environment(_ scheme: ColorScheme) -> EnvironmentValues {
        var values = EnvironmentValues()
        values.colorScheme = scheme
        return values
    }

    private func luminance(_ c: Color.Resolved) -> Double {
        func channel(_ v: Float) -> Double {
            let v = Double(v)
            return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(c.red) + 0.7152 * channel(c.green) + 0.0722 * channel(c.blue)
    }

    private func contrast(_ a: Color.Resolved, _ b: Color.Resolved) -> Double {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    private func over(_ a: Color.Resolved, _ b: Color.Resolved, _ alpha: Float) -> Color.Resolved {
        Color.Resolved(red: a.red * (1 - alpha) + b.red * alpha,
                       green: a.green * (1 - alpha) + b.green * alpha,
                       blue: a.blue * (1 - alpha) + b.blue * alpha)
    }

    private func srgb(_ hex: UInt32) -> Color.Resolved {
        Color.Resolved(red: Float((hex >> 16) & 0xFF) / 255, green: Float((hex >> 8) & 0xFF) / 255,
                       blue: Float(hex & 0xFF) / 255)
    }

    private let pages: [ColorScheme: [UInt32]] = [
        .light: [0xFFFFFF, 0xF2F2F7, 0xF5F5F5],
        .dark: [0x000000, 0x1C1C1E, 0x1E1E1E, 0x2C2C2E],
    ]

    func testQuietTextIsReadableOnEveryPage() {
        for (scheme, backgrounds) in pages {
            let text = DS.Palette.quietText.resolve(in: environment(scheme))
            for page in backgrounds {
                XCTAssertGreaterThanOrEqual(contrast(text, srgb(page)), 4.5, "\(scheme) on #\(String(page, radix: 16))")
            }
        }
    }

    func testComposerDetailsAreReadableOnFilesSuggestionsAndScheduleChoices() {
        for (scheme, backgrounds) in pages {
            let values = environment(scheme)
            let text = DS.Mail.composerDetail.resolve(in: values)
            let chip = Color.primary.opacity(DS.Tint.subtle).resolve(in: values)
            let panel = Color.primary.opacity(DS.Tint.wash).resolve(in: values)
            let selected = DS.Palette.selection.resolve(in: values)
            for page in backgrounds {
                let surface = srgb(page)
                let picker = over(surface, panel, panel.opacity)
                let fills = [surface, over(surface, chip, chip.opacity), over(surface, selected, selected.opacity),
                             picker, over(picker, selected, selected.opacity)]
                for fill in fills {
                    let label = over(fill, text, text.opacity)
                    XCTAssertGreaterThanOrEqual(contrast(label, fill), 4.5, "\(scheme) on #\(String(page, radix: 16))")
                }
            }
        }
    }

    func testTheSystemsTertiaryLabelWasNotReadable() {
        let tertiary = Color(uiColor: .tertiaryLabel).resolve(in: environment(.light))
        XCTAssertLessThan(contrast(over(srgb(0xFFFFFF), tertiary, tertiary.opacity), srgb(0xFFFFFF)), 4.5)
    }

    func testBlockInkIsReadableOnItsFillForEveryCalendarColour() {
        for scheme in [ColorScheme.light, .dark] {
            let env = environment(scheme)
            let page = scheme == .light ? srgb(0xFFFFFF) : srgb(0x000000)
            var worst = Double.infinity
            for hue in stride(from: 0, to: 360, by: 6) {
                for saturation in [0.0, 0.3, 0.6, 1.0] {
                    for brightness in [0.3, 0.6, 1.0] {
                        let source = UIColor(hue: CGFloat(hue) / 360, saturation: saturation, brightness: brightness, alpha: 1)
                        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                        source.getRed(&r, green: &g, blue: &b, alpha: &a)
                        let hex = String(format: "%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
                        guard let tint = CalendarColor.color(hex: hex) else { return XCTFail(hex) }
                        let fill = over(page, tint.resolve(in: env), Float(DS.Event.fill))
                        let ink = DS.Event.ink(tint).resolve(in: env)
                        worst = min(worst, contrast(ink, fill))
                    }
                }
            }
            XCTAssertGreaterThanOrEqual(worst, 4.5, "\(scheme)")
        }
    }

    func testCalendarTextResolvesAgainstTintedFillsAcrossEmphasisAndContrastStates() {
        let states: [CalendarEmphasis] = [.quieter, .usual, .current, .attention]
        let values = [0.0, 0.5, 1.0]
        let colors = values.flatMap { red in
            values.flatMap { green in values.map { blue in Color(red: red, green: green, blue: blue) } }
        }
        for (scheme, backgrounds) in pages {
            let env = environment(scheme)
            let tints = colors.map { $0.resolve(in: env) }
            for state in states {
                let fills = state == .quieter ? [DS.Event.quietFill] : [DS.Event.quietFill, DS.Event.fill]
                for increased in [false, true] {
                    let opacity = state.textOpacity(selected: false, increasedContrast: increased)
                    let ink = Color.primary.opacity(opacity).resolve(in: env)
                    var worst = Double.infinity
                    for page in backgrounds {
                        for tint in tints {
                            for opacity in fills {
                                let fill = over(srgb(page), tint, Float(opacity))
                                let text = over(fill, ink, ink.opacity)
                                worst = min(worst, contrast(text, fill))
                            }
                        }
                    }
                    XCTAssertGreaterThanOrEqual(worst, 4.5, "\(scheme) \(state) increased \(increased)")
                }
            }
        }
    }

    func testFilledControlsKeepTheirLabelsReadableAcrossAccentsAndContrastSettings() {
        for scheme in [ColorScheme.light, .dark] {
            let env = environment(scheme)
            let gray = DS.FilledControl(DS.Palette.quietText)
            for colors in [DS.FilledControl.action, gray] {
                let ink = colors.foreground.resolve(in: env)
                let fill = colors.background.resolve(in: env)
                XCTAssertGreaterThanOrEqual(contrast(ink, fill), 4.5, "\(scheme)")
                XCTAssertEqual(fill.opacity, 1)
                XCTAssertEqual(ink.opacity, 1)
            }
            let neutral = gray.background.resolve(in: env)
            XCTAssertEqual(neutral.red, neutral.blue, accuracy: 0.03)
        }
        let levels = (0...16).map { Float($0) / 16 }
        for increased in [false, true] {
            var worst = Double.infinity
            func check(_ tint: Color.Resolved) {
                let pair = DS.FilledControl.resolve(tint, increasedContrast: increased)
                worst = min(worst, contrast(pair.foreground, pair.background))
            }
            for red in levels {
                for green in levels {
                    for blue in levels {
                        check(Color.Resolved(red: red, green: green, blue: blue))
                    }
                }
            }
            for hex: UInt32 in [0x0078F9, 0x067EFF, 0x007AFF, 0x6C6C70, 0x98989D, 0x48484A, 0xC7C7CC] {
                check(srgb(hex))
            }
            XCTAssertGreaterThanOrEqual(worst, increased ? 7 : 4.5)
            for hex: UInt32 in [0x000000, 0xFFFFFF] {
                let tint = srgb(hex)
                XCTAssertEqual(DS.FilledControl.resolve(tint, increasedContrast: increased).background, tint)
            }
        }
    }

    func testNoTextIsSmallerThanThePlatformAllows() {
        XCTAssertEqual(DS.Typeface.minimumSize, 11)
        for size in DynamicTypeSize.allCases {
            XCTAssertGreaterThanOrEqual(DS.Typeface.Size.meta(size), DS.Typeface.minimumSize, "\(size)")
            XCTAssertGreaterThanOrEqual(DS.Typeface.Size.title(size), DS.Typeface.minimumSize, "\(size)")
        }
    }

    func testTheGridGrowsWithDynamicTypeUpToItsLimit() {
        XCTAssertGreaterThan(DS.Typeface.Size.title(.xxLarge), DS.Typeface.Size.title(.large))
        XCTAssertEqual(DS.Typeface.Size.title(.accessibility5), DS.Typeface.Size.title(DS.Typeface.gridLargest))
    }

    private func swiftSources() throws -> [(path: String, lines: [String])] {
        let root = SourceTree.root
        var found: [(String, [String])] = []
        for folder in ["Banana", "Shared", "BananaWidget"] {
            let base = root.appending(path: folder)
            guard let walk = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in walk where url.pathExtension == "swift" {
                let text = try String(contentsOf: url, encoding: .utf8)
                found.append((url.path.replacingOccurrences(of: root.path + "/", with: ""), text.components(separatedBy: "\n")))
            }
        }
        XCTAssertGreaterThan(found.count, 100, "the sources were not found under \(root.path)")
        return found
    }

    func testEverySwitchHasALabel() throws {
        for (path, lines) in try swiftSources() {
            for (i, line) in lines.enumerated() where line.contains("Toggle(\"\",") {
                XCTFail("\(path):\(i + 1) a switch with no label")
            }
        }
    }

    func testNoWordsInTheTertiaryColour() throws {
        for (path, lines) in try swiftSources() {
            for (i, line) in lines.enumerated() where line.contains(".tertiary)") && line.contains("foregroundStyle") {
                let window = lines[max(0, i - 3)...i].joined(separator: "\n")
                if window.contains("Image(") || window.contains("placeholder") { continue }
                XCTFail("\(path):\(i + 1) words in the tertiary colour")
            }
        }
    }

    func testNoFixedSizeBelowTheFloor() throws {
        let pattern = try NSRegularExpression(pattern: #"\.system\(size: ?([0-9]+(\.[0-9]+)?)[,)]"#)
        for (path, lines) in try swiftSources() {
            for (i, line) in lines.enumerated() {
                let range = NSRange(line.startIndex..., in: line)
                for match in pattern.matches(in: line, range: range) {
                    guard let r = Range(match.range(at: 1), in: line), let size = Double(line[r]) else { continue }
                    XCTAssertGreaterThanOrEqual(size, 10, "\(path):\(i + 1)")
                }
            }
        }
    }

    func testSheetsCloseWithCloseAndConfirmProminently() throws {
        for (path, lines) in try swiftSources() where !path.hasSuffix("SheetChrome.swift") {
            for (i, line) in lines.enumerated() where line.contains("placement: .confirmationAction") {
                let item = lines[i...min(lines.count - 1, i + 6)].joined(separator: "\n")
                if item.contains("Button(\"Done\")"), !item.contains(".sheetConfirm()") {
                    XCTFail("\(path):\(i + 1) a Done that only closes the sheet: use SheetClose")
                } else if !item.contains("Button(\"Done\")"), !item.contains(".sheetConfirm()") {
                    XCTFail("\(path):\(i + 1) a sheet's confirming button without .sheetConfirm()")
                }
            }
        }
    }

    func testMailMessageOriginalButtonUsesBorderlessIconControl() throws {
        let entry = try XCTUnwrap(try swiftSources().first { $0.path == "Banana/Views/Mail/MailConversationScreen.swift" })
        let source = entry.lines.joined(separator: "\n")
        XCTAssertFalse(source.contains("Button(\"Original\")"))
        let original = try XCTUnwrap(entry.lines.firstIndex { $0.contains("mail.body.original.") })
        let modifiers = entry.lines[max(0, original - 6)...original]
        XCTAssertTrue(modifiers.contains { $0.contains(".buttonStyle(.borderless)") })
    }
}
