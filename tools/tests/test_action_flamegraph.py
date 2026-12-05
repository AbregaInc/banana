from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'physical-stress-tests'))
import flamegraph
import stationary_scope


class ActionFlameGraphTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.xml = Path(directory.name) / 'samples.xml'
        main = '<thread fmt="Main Thread (app)"/>'
        worker = '<thread fmt="Worker (app)"/>'
        trace = '<tagged-backtrace ref="stack"/>'
        # The frame, stack, binary and PID definitions occur after their first references.
        def row(time, thread, pid, weight, stack=trace):
            return (f'<row><sample-time>{time}</sample-time>{thread}<process><pid ref="{pid}"/></process>'
                    f'<weight>{weight}</weight>{stack}</row>')
        self.xml.write_text('<table>' + row(9, main, 'p1', 99) + row(10, main, 'p1', 3)
                            + row(11, worker, 'p1', 9) + row(12, main, 'p2', 99)
                            + row(19, main, 'p1', 7) + row(20, main, 'p1', 13)
                            + row(21, main, 'p1', 4, '<sentinel/>')
                            + '<pid id="p1">7</pid><pid id="p2">8</pid>'
                            + '<tagged-backtrace id="stack"><frame ref="leaf"/><frame name="root"/></tagged-backtrace>'
                            + '<frame id="leaf" name="leaf;a%"><binary ref="module"/></frame>'
                            + '<binary id="module" name="app"/></table>')
        self.scope = dict(traceSHA256=flamegraph.sha256(self.xml), pid=7, thread='main',
                          phases={'tap': [[10, 20]], 'undo': [[20, 22]]})

    def testWeightsScopeOrderAndUnattributedStack(self):
        stacks, counts = flamegraph.fold(self.xml, self.scope)
        self.assertEqual(counts, {'tap': [2], 'undo': [2]})
        self.assertEqual(flamegraph.folded_text(stacks['tap']), 'root;app!leaf%3Ba%25 10\n')
        self.assertEqual(stacks['undo'][('[no backtrace]',)], 4)
        self.assertEqual(sum(stacks['undo'].values()), 17)
        self.scope['thread'] = 'all'
        stacks, _ = flamegraph.fold(self.xml, self.scope)
        self.assertEqual(sum(stacks['tap'].values()), 19)

    def testMismatchedTraceOverlappingWindowsAndEmptySamplesFail(self):
        for changes in ({'traceSHA256': 'different'}, {'pid': 100}, {'phases': {'gone': [[1, 2]]}},
                        {'phases': {'tap': [[10, 20]], 'undo': [[19, 21]]}},
                        {'phases': {'tap': [[1, 2], [10, 20]]}, 'requireSamplesPerWindow': True},
                        {'phases': {'missing-stack': [[21, 22]]}}):
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                flamegraph.fold(self.xml, dict(self.scope, **changes))

    def testDanglingFrameReferenceFails(self):
        self.xml.write_text(self.xml.read_text().replace('<frame ref="leaf"/>', '<frame ref="missing"/>'))
        self.scope['traceSHA256'] = flamegraph.sha256(self.xml)
        with self.assertRaisesRegex(ValueError, 'frame reference'):
            flamegraph.fold(self.xml, self.scope)

    def test_ambiguous_reference_definitions_fail(self):
        self.xml.write_text(self.xml.read_text().replace('</table>', '<pid id="p1">19</pid></table>'))
        self.scope['traceSHA256'] = flamegraph.sha256(self.xml)
        with self.assertRaisesRegex(ValueError, 'Duplicate'):
            flamegraph.fold(self.xml, self.scope)


class StationaryTraceScopeTests(unittest.TestCase):
    def setUp(self):
        self.report = {'actions': [{'phase': 'complete', 'wallTime': 1002, 'began': 22},
                                   {'phase': 'undo', 'wallTime': 1003, 'began': 23}],
                       'frames': {'complete': [{'time': 22.25}, {'time': 22.5}],
                                  'undo': [{'time': 23.5}]}}

    def test_uses_observed_callbacks_and_excludes_uncertain_clock_edges(self):
        windows, margin = stationary_scope.action_windows(self.report, ['complete', 'undo'], 1000, 4_000_000_000)
        self.assertEqual(margin, 1_000_000)
        self.assertEqual(windows, {'complete': [[2_001_000_000, 2_499_000_000]],
                                   'undo': [[3_001_000_000, 3_499_000_000]]})

    def test_incomplete_recordings_missing_phases_and_clock_steps_fail(self):
        for phases, duration in [(['complete'], 2_250_000_000), (['missing'], 4_000_000_000),
                                 (['undo', 'undo'], 4_000_000_000)]:
            with self.subTest(phases=phases, duration=duration), self.assertRaises(ValueError):
                stationary_scope.action_windows(self.report, phases, 1000, duration)
        self.report['actions'][0]['wallTime'] += 0.01
        with self.assertRaisesRegex(ValueError, 'clock uncertainty'):
            stationary_scope.action_windows(self.report, ['complete'], 1000, 4_000_000_000)

    def test_real_tap_begins_at_verified_contact_and_rejects_unmatched_contacts(self):
        phase = 'reminder-completion'
        self.report['manualTap'] = True
        self.report['actions'][0]['phase'] = phase
        self.report['frames'][phase] = self.report['frames'].pop('complete')
        contact = {'actions': {phase: {'down': 22.25, 'up': 22.3}}}
        windows, _ = stationary_scope.action_windows(self.report, [phase], 1000, 4_000_000_000, contact)
        self.assertEqual(windows[phase], [[2_251_000_000, 2_499_000_000]])
        contact['actions'][phase]['firstChangedGeometry'] = 22.5
        self.report['frames'][phase].append({'time': 22.75})
        windows, _ = stationary_scope.action_windows(self.report, [phase], 1000, 4_000_000_000, contact, True)
        self.assertEqual(windows[phase], [[2_301_000_000, 2_499_000_000]])
        for invalid in [22.25, 22.45, None]:
            contact['actions'][phase]['firstChangedGeometry'] = invalid
            with self.assertRaisesRegex(ValueError, 'geometry sample'):
                stationary_scope.action_windows(self.report, [phase], 1000, 4_000_000_000, contact, True)
        for other in [None, {'actions': {phase: {'down': 21.9, 'up': 22.3}}},
                      {'actions': {phase: {'down': 22.25, 'up': 22.9}}}]:
            with self.subTest(presentation=other), self.assertRaisesRegex(ValueError, 'native contact'):
                stationary_scope.action_windows(self.report, [phase], 1000, 4_000_000_000, other)

    def test_selects_every_long_update_and_counts_overlapping_surfaces_once(self):
        windows = {'action': [[10, 100]]}
        updates = [(20, 35), (20, 35), (30, 43), (50, 60), (70, 82), (0, 10)]
        self.assertEqual(stationary_scope.slow_updates(windows, updates, 10), {'action': [[20, 43], [70, 82]]})
        for failed in [[(5, 30)], [(90, 110)], [(30, 40)], [(30, 29), (70, 82)]]:
            with self.subTest(updates=failed), self.assertRaises(ValueError):
                stationary_scope.slow_updates(windows, failed, 10)
