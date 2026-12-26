import unittest
from collections import Counter
from run import FIXTURES, MODES, schedule, validate_setup, word_errors


class BenchTests(unittest.TestCase):
    def test_requires_comparable_setup(self):
        baseline = dict(setup="transfer", loads=1, ctcCachedBefore=False, vadCachedBefore=False,
                        parallelEligible=True, warmedDuringDownload=0, loadStartMs=100, installationMs=100,
                        thermalStart=0, thermalEnd=0)
        validate_setup(baseline, "transfer")
        validate_setup({**baseline, "setup": "serial", "parallelEligible": False}, "serial")
        validate_setup({"setup": "bare"}, "bare")
        for change in [dict(loads=0), dict(ctcCachedBefore=True), dict(vadCachedBefore=True),
                       dict(parallelEligible=False), dict(warmedDuringDownload=1), dict(loadStartMs=80),
                       dict(thermalEnd=2), dict(setup="bare")]:
            with self.subTest(change=change), self.assertRaises(ValueError):
                validate_setup({**baseline, **change}, "transfer")

    def test_counterbalance(self):
        plan = list(schedule(1, 4000))
        self.assertEqual(len(plan), len(FIXTURES) * len(MODES))
        self.assertEqual(set((i, m, 4000) for i in range(len(FIXTURES)) for m in MODES), set(plan))
        self.assertEqual(Counter(m for _, m, _ in plan[::3]), {m: 2 for m in MODES})

    def test_number_and_negation_mistakes_count(self):
        self.assertEqual(word_errors("Do not move it.", "Do move it."), (1, 4))
        self.assertEqual(word_errors("Meet at two.", "Meet at three."), (1, 3))
        self.assertEqual(word_errors("Yes, do it!", "yes do it"), (0, 3))
        self.assertEqual(word_errors("Yes", ""), (1, 1))
