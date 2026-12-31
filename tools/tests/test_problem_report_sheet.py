"""The Mac's Report a Problem sheet, drawn offscreen from the real source (nothing opens on the screen).

A hand-built window sheet shows no navigation bar or toolbar, so the old layout drew a grey row and no
Cancel or Send. This renders ProblemReportSheet.swift as the Mac hosts it and checks the window is tall
enough for its content and that a Send button is drawn (in the system's own accent colour, so it holds under
any accent setting). Needs a Mac with swiftc; skipped elsewhere. SHEET_SOURCE points it at another file."""
import os
import platform
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SHEET = Path(os.environ.get("SHEET_SOURCE", ROOT / "Banana/Views/ProblemReports/ProblemReportSheet.swift"))

HARNESS = r'''
import SwiftUI
import AppKit

@MainActor func sample() -> ProblemReportDraft {
    var draft = ProblemReportDraft(page: "plan")
    let image = NSImage(size: NSSize(width: 100, height: 70)); image.lockFocus(); NSColor.systemTeal.setFill()
    NSRect(x: 0, y: 0, width: 100, height: 70).fill(); image.unlockFocus()
    draft.screenshot = image
    draft.pageContext = ProblemReportPageContext(row: .fixed("Calendar days in view"))
    return draft
}

@main struct Harness {
    @MainActor static func main() {
        _ = NSApplication.shared
        let controller = NSHostingController(rootView: SHEET_VIEW)
        let fit = controller.view.fittingSize
        let view = controller.view
        view.frame = NSRect(origin: .zero, size: NSSize(width: max(fit.width, 440), height: max(fit.height, 60)))
        view.appearance = NSAppearance(named: .aqua)
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { print("render=failed"); return }
        view.cacheDisplay(in: view.bounds, to: rep)
        let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .systemBlue
        // Where Send would be: the bottom fifth, the right half. Count pixels that are the accent colour.
        var hits = 0
        for y in Int(Double(rep.pixelsHigh) * 0.78)..<rep.pixelsHigh {
            for x in Int(Double(rep.pixelsWide) * 0.5)..<rep.pixelsWide {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let d = abs(c.redComponent - accent.redComponent) + abs(c.greenComponent - accent.greenComponent) + abs(c.blueComponent - accent.blueComponent)
                if d < 0.25 { hits += 1 }
            }
        }
        print("width=\(Int(fit.width)) height=\(Int(fit.height)) sendPixels=\(hits)")
    }
}
'''


@unittest.skipUnless(platform.system() == "Darwin" and shutil.which("swiftc"), "needs a Mac with swiftc")
class MacReportSheetTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.work = tempfile.TemporaryDirectory()
        work = Path(cls.work.name)
        center = (ROOT / "Banana/Views/ProblemReports/ProblemReportCenter.swift").read_text()
        types = center[center.index("struct ProblemReportPageContext {"):center.index("#if os(iOS)\ntypealias PlatformImage")]
        chrome = (ROOT / "Banana/Views/SheetChrome.swift").read_text()
        mac_chrome = chrome[chrome.index("#if os(macOS)\nstruct MacSheetHeader"):]
        controls = (ROOT / "Banana/Views/Controls.swift").read_text()
        button_styles = controls[controls.index("struct AppButtonStyle:"):controls.index("extension View {\n    func iconButton()")]
        (work / "stubs.swift").write_text(
            "import SwiftUI\nimport AppKit\n"
            "enum DS {\n"
            "    enum Space { static let hair: CGFloat = 2; static let xs: CGFloat = 4; static let s: CGFloat = 8; "
            "static let m: CGFloat = 12; static let l: CGFloat = 16; static let xl: CGFloat = 24 }\n"
            "    enum Row { static let minHeight: CGFloat = 44 }\n"
            "    enum Palette { static let accent = Color.accentColor; static let onAccent = Color.white; static let danger = Color.red }\n"
            "}\n"
            "typealias PlatformImage = NSImage\nextension View { func sheetConfirm() -> some View { self } }\n"
            + types + "\n" + mac_chrome + "\n" + button_styles)
        shutil.copy(ROOT / "Banana/Model/ProblemReports/ProblemReport.swift", work / "ProblemReport.swift")
        shutil.copy(ROOT / "Banana/Model/ProblemReports/ProblemReportPreparation.swift", work / "ProblemReportPreparation.swift")
        sheet = SHEET.read_text().replace("struct ProblemReportSheet: View", "struct SheetUnderTest: View")
        (work / "Sheet.swift").write_text(sheet)
        view = "SheetUnderTest(draft: sample(), send: { _ in true }, cancel: {})"
        (work / "main.swift").write_text(HARNESS.replace("SHEET_VIEW", view + ".frame(width: 440)" if "macSheet" not in sheet else view))
        build = subprocess.run(["swiftc", "-O", "-parse-as-library", "-o", str(work / "harness"), "main.swift", "stubs.swift",
                                "Sheet.swift", "ProblemReport.swift", "ProblemReportPreparation.swift"], cwd=work, capture_output=True, text=True, timeout=240)
        if build.returncode != 0:
            raise RuntimeError(build.stderr[-1500:])
        out = subprocess.run([str(work / "harness")], capture_output=True, text=True, timeout=60).stdout
        cls.metrics = {k: int(v) for k, v in re.findall(r"(\w+)=(\d+)", out)}

    @classmethod
    def tearDownClass(cls):
        cls.work.cleanup()

    def test_the_window_is_tall_enough_to_show_the_field_the_rows_and_the_buttons(self):
        self.assertEqual(self.metrics["width"], 440)
        self.assertGreaterEqual(self.metrics["height"], 290, "a field, three rows and a button row do not fit in less")
        self.assertLess(self.metrics["height"], 520)

    def test_a_send_button_is_drawn(self):
        self.assertGreater(self.metrics["sendPixels"], 600,
                           "no accent-coloured button where Send belongs: the sheet draws no Send")


if __name__ == "__main__":
    unittest.main()
