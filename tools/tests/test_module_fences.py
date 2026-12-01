"""A build with no optional module (the App Store app) compiles: nothing it still compiles names a type that exists
only with a module (tools/modules/fences.py). The first App Store archive of 1.0.2 failed 65 times because the
Assistant named the Food, Notes and Workouts types outside their fences; this finds that from the source."""
import importlib.util
import json
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("fences", ROOT / "tools/modules/fences.py")
fences = importlib.util.module_from_spec(spec); spec.loader.exec_module(fences)


def tree(files: dict[str, str]) -> Path:
    """A throwaway source tree with a small Modules.json and the given Swift files under Banana/."""
    directory = tempfile.TemporaryDirectory()
    root = Path(directory.name)
    (root / "Config").mkdir()
    (root / "Config/Modules.json").write_text(json.dumps({
        "modules": {"food": {"condition": "BANANA_MODULE_FOOD", "markers": ["WellnessStore"]},
                    "notes": {"condition": "BANANA_MODULE_NOTES", "markers": ["VoiceNoteStore"]},
                    "email": {"condition": "BANANA_MODULE_EMAIL", "markers": ["gmail.googleapis.com"]}},
        "features": {}}))
    for name, text in files.items():
        path = root / "Banana" / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
    tree.keep.append(directory)
    return root


tree.keep = []


def found(code: str) -> list[tuple[str, int, str, str]]:
    return fences.violations(tree({"A.swift": code}))


class TheSourceTests(unittest.TestCase):
    def test_nothing_a_build_with_no_module_compiles_names_a_modules_type(self):
        problems = fences.violations()
        self.assertEqual(problems, [], "\n".join(f"{p}:{n}: {t} ({m})" for p, n, t, m in problems[:20]))


class ConditionTests(unittest.TestCase):
    def test_a_module_condition_is_off(self):
        for expression in ("BANANA_MODULE_FOOD", " BANANA_FEATURE_TRIP_LEARNING", "os(iOS) && BANANA_MODULE_NOTES",
                           "DEBUG && BANANA_MODULE_FOOD && BANANA_MODULE_NOTES", "BANANA_MODULE_FOOD || BANANA_MODULE_NOTES",
                           "(BANANA_MODULE_FOOD)"):
            self.assertFalse(fences.holds(expression), expression)

    def test_everything_else_is_on(self):
        for expression in ("BANANA_AI", "DEBUG", "os(iOS)", "canImport(UIKit)", "!BANANA_MODULE_FOOD", "os(macOS) || BANANA_MODULE_NOTES",
                           "!BANANA_PUBLIC", "DEBUG && !BANANA_MODULE_NOTES"):
            self.assertTrue(fences.holds(expression), expression)

    def test_a_developers_flag_is_off(self):
        for expression in ("PI_DEVELOPMENT", "PERFORMANCE_TESTING && os(iOS)", "BANANA_DEVELOPMENT", "STRESS_DEVICE_AUDIT"):
            self.assertFalse(fences.holds(expression), expression)
        self.assertTrue(fences.holds("!PI_DEVELOPMENT && !BANANA_DEVELOPMENT"))


class BranchTests(unittest.TestCase):
    def live(self, text):
        return [n for n, _ in fences.compiled_with_no_module(text.splitlines())]

    def test_a_module_branch_is_skipped_and_its_else_is_compiled(self):
        self.assertEqual(self.live("a\n#if BANANA_MODULE_FOOD\nb\n#else\nc\n#endif\nd"), [1, 5, 7])

    def test_a_negated_module_branch_is_compiled_and_its_else_is_not(self):
        self.assertEqual(self.live("#if !BANANA_MODULE_FOOD\nb\n#else\nc\n#endif"), [2])

    def test_elseif_chains(self):
        self.assertEqual(self.live("#if BANANA_MODULE_FOOD && BANANA_MODULE_NOTES\na\n#elseif BANANA_MODULE_FOOD\nb\n"
                                   "#elseif BANANA_MODULE_NOTES\nc\n#else\nd\n#endif"), [8])

    def test_nesting_inside_a_skipped_branch_stays_skipped(self):
        self.assertEqual(self.live("#if BANANA_MODULE_FOOD\n#if DEBUG\na\n#else\nb\n#endif\nc\n#endif\nd"), [9])

    def test_comments_are_not_code(self):
        self.assertEqual([c.strip() for _, c in fences.compiled_with_no_module(["x // WellnessStore", "/* WellnessStore", "VoiceNoteStore */", "y"])],
                         ["x", "y"])


class DetectionTests(unittest.TestCase):
    def test_an_unfenced_use_is_found(self):
        self.assertEqual([(t, m) for _, _, t, m in found("let a = WellnessStore.shared")], [("WellnessStore", "food")])

    def test_a_fenced_use_is_not(self):
        self.assertEqual(found("#if BANANA_MODULE_FOOD\nlet a = WellnessStore.shared\n#endif"), [])
        self.assertEqual(found("#if os(iOS) && BANANA_MODULE_NOTES\nlet a = VoiceNoteStore.shared\n#endif"), [])

    def test_the_wrong_modules_fence_does_not_cover_it_in_a_build_with_nothing_on(self):
        # Notes' fence keeps this out of a no-module build too: it is skipped, so it is not a problem there.
        self.assertEqual(found("#if BANANA_MODULE_NOTES\nlet a = WellnessStore.shared\n#endif"), [])

    def test_the_else_of_a_module_fence_is_compiled_so_it_is_checked(self):
        self.assertEqual(len(found("#if BANANA_MODULE_FOOD\nlet a = 1\n#else\nlet a = WellnessStore.shared\n#endif")), 1)

    def test_a_development_only_use_is_fine(self):
        self.assertEqual(found("#if PI_DEVELOPMENT\nlet a = WellnessStore.shared\n#endif"), [])

    def test_a_use_in_a_comment_is_fine(self):
        self.assertEqual(found("// WellnessStore is Food's\nlet a = 1"), [])

    def test_the_line_and_the_module_are_reported(self):
        result = found("a\nb\nlet x = VoiceNoteStore.shared")
        self.assertEqual([(n, t, m) for _, n, t, m in result], [(3, "VoiceNoteStore", "notes")])

    def test_email_is_not_read_here(self):
        self.assertEqual(found('let u = "gmail.googleapis.com"'), [])


class PipelineTests(unittest.TestCase):
    def test_an_app_store_build_runs_the_check_before_it_archives(self):
        script = (ROOT / "tools/testflight.sh").read_text()
        call = script.index("tools/modules/fences.py")
        self.assertLess(call, script.index('"${auth[@]}" archive'), "before the archive is made")
        self.assertIn('[[ "$flavour" == appstore ]]', script[call - 80:call])


if __name__ == "__main__":
    unittest.main()
