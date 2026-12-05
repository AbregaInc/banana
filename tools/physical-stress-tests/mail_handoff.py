#!/usr/bin/env python3
"""Measure signpost interval overlap during a single cold Mail reader handoff."""
import argparse
import json
from pathlib import Path
import xml.etree.ElementTree as ET

from flamegraph import sha256


def analyze(path, pid):
    root = ET.parse(path).getroot()
    nodes = root.findall('node')
    if len(nodes) != 1 or nodes[0].find('schema[@name="os-signpost"]') is None:
        raise ValueError('Export one os-signpost table')
    refs = {n.attrib['id']: n for n in root.iter() if 'id' in n.attrib}

    def field(row, tag):
        node = row.find(tag)
        if node is None:
            raise ValueError(f'Missing {tag}')
        if 'ref' in node.attrib:
            node = refs[node.attrib['ref']]
            if node.tag != tag:
                raise ValueError(f'Unexpected reference for {tag}')
        return node

    marks = {}
    open_intervals = {}
    intervals = []
    for row in nodes[0].findall('row'):
        if int(field(field(row, 'process'), 'pid').text) != pid:
            continue
        name = field(row, 'signpost-name').text
        subsystem = field(row, 'subsystem').text
        category = field(row, 'category').text
        stamp = int(field(row, 'event-time').text)
        thread = field(row, 'thread')
        main = thread.get('fmt', '').startswith('Main Thread ')
        kind = field(row, 'event-type').text
        if (subsystem, category) == ('com.boris.banana', 'perf') and name in ('MailStoreReturned', 'MailReaderResumed'):
            if name in marks or kind != 'Event' or (name == 'MailReaderResumed' and not main):
                raise ValueError(f'Expected one valid {name} event')
            marks[name] = stamp
            continue
        if not main or (subsystem, name) not in {
            ('com.apple.UIKit', 'UpdateSequence'), ('com.apple.coreanimation', 'Commit'),
            ('com.apple.Accessibility', 'Automation'),
        }:
            continue
        key = (subsystem, category, name, field(row, 'os-signpost-identifier').text)
        if kind == 'Begin':
            if key in open_intervals:
                raise ValueError(f'Ambiguous begin for {name}')
            open_intervals[key] = stamp
        elif kind == 'End':
            intervals.append((name, open_intervals.pop(key, None), stamp))
    if set(marks) != {'MailStoreReturned', 'MailReaderResumed'}:
        raise ValueError('Missing Mail handoff signposts for requested PID')
    start, end = marks['MailStoreReturned'], marks['MailReaderResumed']
    if start >= end:
        raise ValueError('Unexpected handoff clock order')
    intervals.extend((key[2], began, None) for key, began in open_intervals.items())
    overlaps = []
    for name, began, ended in intervals:
        if (ended is not None and ended <= start) or (began is not None and began >= end):
            continue
        if began is None or ended is None or ended < began:
            raise ValueError(f'Incomplete {name} interval at the handoff')
        overlaps.append(dict(name=name, beganNS=began, endedNS=ended,
                             overlapNS=min(end, ended) - max(start, began)))
    return dict(signpostsSHA256=sha256(path), pid=pid, startNS=start, endNS=end,
                durationNS=end-start, mainThreadIntervals=sorted(overlaps, key=lambda item: item['beganNS']))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('xml', type=Path)
    parser.add_argument('--pid', required=True, type=int)
    args = parser.parse_args()
    print(json.dumps(analyze(args.xml, args.pid), indent=2))
