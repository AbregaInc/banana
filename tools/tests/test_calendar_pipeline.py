import copy
import importlib.util
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location(
    'calendar_pipeline', Path(__file__).resolve().parents[1] / 'performance/calendar_pipeline.py')
pipeline = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pipeline)


def report():
    def phase(name, counts=None, **values):
        return {'name': name, 'milliseconds': 100, 'values': values, 'frames': [], 'counts': counts or {}}
    return {'blocksAgree': True, 'problems': [], 'phases': [
        phase('launch', {'Grid.resize': 1, 'request.events': 3, 'WeekView': 3}, planAfterFirstFrame=1),
        phase('unchanged'),
        phase('unchangedAgain'),
        phase('unseen'),
        phase('changeWhileBusy', {'request.write': 4}, shownAfter=900, callerWaited=950),
        phase('otherDevice', {'request.owned': 1, 'request.write': 1}),
        phase('recheck', shownAfter=700, carriedLeft=0, drawnCarried=0, bandOnScreen=1),
        phase('leftovers', {'request.write': 2})]}


class CalendarPipelineVerdictTests(unittest.TestCase):
    def verdict(self, *measured):
        return pipeline.verdict(pipeline.summarise([report(), *measured]))

    def changed(self, phase, counts=None, **values):
        changed = copy.deepcopy(report())
        target = next(item for item in changed['phases'] if item['name'] == phase)
        target['counts'].update(counts or {})
        target['values'].update(values)
        return changed

    def test_a_quiet_run_passes_and_the_seed_launch_is_not_judged(self):
        seed = self.changed('launch', {'Grid.resize': 9})
        self.assertEqual(pipeline.verdict(pipeline.summarise([seed, report()])), [])

    def test_no_measured_launch_fails(self):
        self.assertEqual(self.verdict(), ['no measured launches'])

    def test_each_limit_fails_on_its_own(self):
        cases = {
            'unchangedOwnedRequests': self.changed('unchangedAgain', {'request.owned': 1}),
            'unchangedWrites': self.changed('unchangedAgain', {'request.write': 1}),
            'unchangedWindowPublications': self.changed('unchangedAgain', {'published.window': 1}),
            'unchangedGridRelayouts': self.changed('unchangedAgain', {'Grid.relayout': 1}),
            'busyShownAfterMilliseconds': self.changed('changeWhileBusy', shownAfter=3001),
            'launchOccurrencePublications': self.changed('launch', {'published.occurrences': 2}),
            'launchGridResizesAfterFirst': self.changed('launch', {'Grid.resize': 2}),
            'launchPlanEvaluationsAfterFirstFrame': self.changed('launch', planAfterFirstFrame=2),
            'unseenEvaluations': self.changed('unseen', {'PlannerTab': 1}),
            'recheckCarriedRows': self.changed('recheck', carriedLeft=1),
            'recheckDrawnCarried': self.changed('recheck', drawnCarried=1),
        }
        self.assertEqual(set(cases), set(pipeline.LIMITS))
        for name, measured in cases.items():
            failures = self.verdict(report(), measured)
            self.assertEqual(len(failures), 1, failures)
            self.assertIn(f'run 2: {name} ', failures[0])

    def test_one_bad_run_is_not_averaged_away(self):
        self.assertEqual(len(self.verdict(report(), self.changed('unchangedAgain', {'request.owned': 3}), report())), 1)

    def test_missing_phases_and_wrong_blocks_fail(self):
        short = report()
        short['phases'].pop()
        self.assertIn('missing', self.verdict(short)[0])
        wrong = report()
        wrong['blocksAgree'] = False
        self.assertIn('busy blocks disagree', self.verdict(wrong)[0])

    def test_the_root_and_every_plan_view_count_toward_unseen_evaluations(self):
        for name in ('RootView', 'PlannerTab', 'WeekView', 'MacWeekView'):
            failures = self.verdict(self.changed('unseen', {name: 1}))
            self.assertEqual(len(failures), 1, failures)
            self.assertIn('unseenEvaluations 1 > 0', failures[0])

    def test_another_devices_change_must_be_read_and_put_back(self):
        ignored = self.changed('otherDevice', {'request.owned': 0})
        self.assertIn('another device', self.verdict(ignored)[0])


if __name__ == '__main__':
    unittest.main()
