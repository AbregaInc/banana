import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'physical-stress-tests'))
from mail_handoff import analyze


class MailHandoffTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.xml = Path(directory.name) / 'events.xml'
        self.node = ET.Element('node')
        ET.SubElement(self.node, 'schema', name='os-signpost')

    def row(self, name, stamp, kind='Event', pid=7, main=True):
        row = ET.SubElement(self.node, 'row')
        ET.SubElement(ET.SubElement(row, 'process'), 'pid').text = str(pid)
        ET.SubElement(row, 'thread', fmt='Main Thread (1)' if main else 'Worker Thread')
        subsystem = 'com.apple.UIKit' if name == 'UpdateSequence' else 'com.boris.banana'
        for tag, value in [('signpost-name', name), ('event-time', str(stamp)), ('category', 'perf'),
                           ('subsystem', subsystem), ('event-type', kind), ('os-signpost-identifier', '9')]:
            ET.SubElement(row, tag).text = value

    def read(self):
        root = ET.Element('trace-query-result')
        root.append(self.node)
        ET.ElementTree(root).write(self.xml)
        return analyze(self.xml, 7)

    def test_overlap_excludes_other_process_and_clips_both_edges(self):
        self.row('UpdateSequence', 5, 'Begin')
        self.row('MailStoreReturned', 8, pid=9)
        self.row('MailStoreReturned', 10, main=False)
        self.row('MailReaderResumed', 20)
        self.row('UpdateSequence', 25, 'End')
        self.assertEqual(self.read()['mainThreadIntervals'], [
            dict(name='UpdateSequence', beganNS=5, endedNS=25, overlapNS=10)])

    def test_unpaired_interval_crossing_handoff_fails(self):
        self.row('MailStoreReturned', 10)
        self.row('UpdateSequence', 13, 'End')
        self.row('MailReaderResumed', 20)
        with self.assertRaisesRegex(ValueError, 'Incomplete'):
            self.read()

    def test_repeated_open_is_ambiguous(self):
        self.row('MailStoreReturned', 10)
        self.row('MailReaderResumed', 20)
        self.row('MailStoreReturned', 30)
        with self.assertRaisesRegex(ValueError, 'Expected one'):
            self.read()

    def test_resume_must_be_on_main(self):
        self.row('MailStoreReturned', 10)
        self.row('MailReaderResumed', 20, main=False)
        with self.assertRaisesRegex(ValueError, 'Expected one'):
            self.read()
