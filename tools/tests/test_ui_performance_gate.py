import importlib.util
import pathlib
import tempfile
import unittest

spec = importlib.util.spec_from_file_location('gate', pathlib.Path(__file__).parents[1] / 'ui-performance-gate.py')
gate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gate)


class UIPerformanceGateTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.evidence = pathlib.Path(directory.name)
        (self.evidence / 'fixture.trace').write_bytes(b'synthetic unit-test evidence')

    def fixture(self):
        return dict(environment=dict(device='Test device', os='Test OS', build='fixture',
                                     measurementMethod='Synthetic unit-test data', physicalDevice=True, refreshHz=120),
                    scenarios=[dict(name='calendar' if kind != 'ui' else 'mail', kind=kind, cache=cache,
                                    trace='fixture.trace', samplesMS=[5] * gate.MINIMUM_SAMPLES[kind])
                               for kind in ('direct', 'ui', 'frame') for cache in ('cold', 'warm', 'evicted')])

    def evaluate(self, report):
        return gate.evaluate(report, {'calendar': ['direct', 'frame'], 'mail': ['ui']}, self.evidence)

    def test_absent_and_empty_trace_artifacts_cannot_certify_a_bucket(self):
        report = self.fixture()
        report['scenarios'][0]['trace'] = 'missing.trace'
        (self.evidence / 'empty.xcresult').mkdir()
        report['scenarios'][1]['trace'] = 'empty.xcresult'
        self.assertEqual(self.evaluate(report)['missingCoverage'], ['calendar/direct/cold', 'calendar/direct/warm'])


    def testSingleSlowSampleCannotBeHiddenByPercentiles(self):
        report = self.fixture()
        report['scenarios'][3]['samplesMS'] = [1] * 1000 + [100.01]
        result = self.evaluate(report)
        self.assertEqual(result['status'], 'fail')
        self.assertEqual(result['scenarios'][3]['violations'], [dict(sample=1000, ms=100.01)])

    def testFrameAndDirectLimits(self):
        for index, value in [(0, 20.01), (6, 8.31)]:
            report = self.fixture()
            report['scenarios'][index]['samplesMS'] = [value]
            self.assertEqual(self.evaluate(report)['status'], 'fail')
        report = self.fixture()
        report['scenarios'][0]['samplesMS'] = [10]  # Most direct responses must be under 10.
        self.assertEqual(self.evaluate(report)['status'], 'fail')

    def testExactly100AllowedButTargetMissIsReported(self):
        report = self.fixture()
        report['scenarios'][3]['samplesMS'] = [100] * 20
        result = self.evaluate(report)
        self.assertEqual(result['status'], 'pass')
        self.assertFalse(result['scenarios'][3]['targetMet'])

    def testSimulatorAndMissingCoverageCannotCertifyAcceptance(self):
        report = self.fixture()
        report['environment']['physicalDevice'] = False
        self.assertEqual(self.evaluate(report)['status'], 'unmeasured')
        report = self.fixture()
        report['scenarios'].pop()
        self.assertEqual(self.evaluate(report)['missingCoverage'], ['calendar/frame/evicted'])
        self.assertEqual(self.evaluate(report)['status'], 'unmeasured')

    def testColdSamplesFromAnotherWorkflowCannotFillTheGap(self):
        report = self.fixture()
        report['scenarios'][3]['name'] = 'other'
        report['scenarios'][4]['samplesMS'] = [1]
        report['scenarios'][5]['trace'] = ''
        self.assertEqual(self.evaluate(report)['missingCoverage'], ['mail/ui/cold', 'mail/ui/warm', 'mail/ui/evicted'])

    def testInvalidSamplesAreRejected(self):
        for samples in ([], [float('nan')], [float('inf')], [-1], [True]):
            report = self.fixture()
            report['scenarios'][0]['samplesMS'] = samples
            with self.assertRaises(ValueError):
                self.evaluate(report)


if __name__ == '__main__':
    unittest.main()
