import copy
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'mail-index-tests'))
from profile_body import check_comparison_conditions, check_replay, trace_scope


class MailBodyProfileTests(unittest.TestCase):
    def setUp(self):
        self.replay = {
            'pid': 7, 'inputSHA256': 'original', 'bodySHA256': 'body', 'paragraphs': 1200,
            'startClock': {'unixSeconds': 1.1, 'uptimeNS': 0, 'uncertaintyNS': 100},
            'endClock': {'unixSeconds': 1.2, 'uptimeNS': 100_000_000, 'uncertaintyNS': 100},
            'samples': [{'state': state, 'preparedHit': state == 'prepared',
                         'startUptimeNS': i * 20_000_000, 'endUptimeNS': i * 20_000_000 + 8_000_000}
                        for i, state in enumerate(('rebuild', 'prepared', 'prepared', 'rebuild'))]}

    def testChangedBehaviorOrMissingWorkCannotCompare(self):
        self.assertEqual(check_replay(self.replay, self.replay, 1)['prepared']['medianMS'], 8)
        for key in ('inputSHA256', 'bodySHA256', 'paragraphs'):
            with self.subTest(key=key), self.assertRaises(ValueError):
                check_replay(self.replay, dict(self.replay, **{key: 'different'}), 1)
        for update in ({'state': 'prepared'}, {'preparedHit': True}, {'endUptimeNS': 110_000_000}):
            replay = copy.deepcopy(self.replay)
            replay['samples'][0].update(update)
            with self.subTest(update=update), self.assertRaises(ValueError):
                check_replay(replay, self.replay, 1)
        with self.assertRaises(ValueError):
            check_replay(self.replay, self.replay, 2)

    def testPreparedOpeningUsesTheSameReadWindow(self):
        self.replay['requestedOpening'] = True
        for row in self.replay['samples']:
            if row['preparedHit']:
                row['openingUptimeNS'] = row['startUptimeNS'] + 2_000_000
        self.assertEqual(check_replay(self.replay, self.replay, 1)['preparedOpening']['medianMS'], 2)
        row = self.replay['samples'][1]
        row['openingUptimeNS'] = row['endUptimeNS'] + 1
        with self.assertRaises(ValueError):
            check_replay(self.replay, self.replay, 1)
        del row['openingUptimeNS']
        with self.assertRaises(ValueError):
            check_replay(self.replay, self.replay, 1)

    def testClockBoundsAndVerifiedTarget(self):
        with tempfile.TemporaryDirectory() as directory:
            toc = Path(directory) / 'toc.xml'
            xml = Path(directory) / 'samples.xml'
            xml.write_text('<table/>')
            def set_toc(pid, duration):
                toc.write_text(f'<trace-toc><run><info><target><process pid="{pid}"/></target><summary>'
                               f'<start-date>1970-01-01T00:00:01.000+00:00</start-date><duration>{duration}</duration>'
                               '</summary></info></run></trace-toc>')
            set_toc(7, 1)
            result = trace_scope(toc, xml, self.replay)
            self.assertEqual(result['phases']['rebuild'][0], [101_000_100, 106_999_900])
            self.assertEqual(len(result['phases']['prepared']), 2)
            set_toc(7, .15)
            with self.assertRaisesRegex(ValueError, 'cover'):
                trace_scope(toc, xml, self.replay)
            set_toc(8, 1)
            with self.assertRaisesRegex(ValueError, 'process'):
                trace_scope(toc, xml, self.replay)
            set_toc(7, 1)
            self.replay['endClock']['unixSeconds'] += .010
            with self.assertRaisesRegex(ValueError, 'clock uncertainty'):
                trace_scope(toc, xml, self.replay)

    def test_controlled_comparison_allows_a_changed_binary_and_requires_the_same_conditions(self):
        control = dict(cycles=24, order=['rebuild', 'prepared', 'prepared', 'rebuild'], hostModel='host',
                       architecture='arm64', osBuild='one', toolchain='swift', binarySHA256='base')
        check_comparison_conditions(dict(control, binarySHA256='candidate'), control)
        for field in ('cycles', 'hostModel', 'architecture', 'osBuild', 'toolchain', 'order'):
            with self.subTest(field=field), self.assertRaisesRegex(ValueError, field):
                check_comparison_conditions(dict(control, **{field: 'different'}), control)
