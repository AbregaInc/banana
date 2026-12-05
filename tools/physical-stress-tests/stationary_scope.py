#!/usr/bin/env python3
"""Derive Calendar action windows from a stationary probe and a matching Instruments recording."""
import argparse
from datetime import datetime
import json
import math
from pathlib import Path
from runpy import run_path
import xml.etree.ElementTree as ET

from flamegraph import sha256


def action_windows(report, phases, trace_start, duration_ns, presentation=None, lift_to_geometry=False):
    rows = report['actions']
    by_name = {row['phase']: row for row in rows}
    if not rows or len(by_name) != len(rows) or len(set(phases)) != len(phases) or not phases:
        raise ValueError('Expected distinct recorded and requested phases')
    if not set(phases).issubset(by_name):
        raise ValueError('A requested action is absent from the stationary report')
    offsets = [row['wallTime'] - row['began'] for row in rows]
    if not all(math.isfinite(value) for value in offsets):
        raise ValueError('Invalid stationary wall or monotonic clock')
    # The TOC wall time has millisecond precision. Account for observed drift between
    # the probe’s wall and monotonic clocks, and exclude both uncertain edges.
    margin = 1_000_000 + math.ceil((max(offsets) - min(offsets)) * 1e9)
    if margin > 2_000_000:
        raise ValueError('Stationary trace clock uncertainty exceeds 2 ms')
    windows = {}
    for phase in phases:
        row = by_name[phase]
        stamps = [frame['time'] for frame in report['frames'][phase]]
        if not stamps or not all(math.isfinite(t) for t in stamps) or stamps != sorted(stamps):
            raise ValueError(f'Missing or unordered display callbacks for {phase}')
        stage_start = round((row['wallTime'] - trace_start) * 1e9)
        start = stage_start
        end_time = stamps[-1]
        real_tap = report.get('manualTap') and phase in ('reminder-completion', 'reminder-undo')
        if lift_to_geometry and not real_tap:
            raise ValueError('Lift-to-geometry requires a real reminder tap')
        if real_tap:
            contact = (presentation or {}).get('actions', {}).get(phase, {})
            if not ('down' in contact and 'up' in contact and row['began'] <= contact['down'] < contact['up'] <= stamps[-1]):
                raise ValueError(f'Provide the verified native contact for the actual {phase} tap')
            if lift_to_geometry:
                end_time = contact.get('firstChangedGeometry')
                if end_time not in stamps or end_time <= contact['up']:
                    raise ValueError('Expected a changed geometry sample after lift in the same phase')
            start_time = contact['up'] if lift_to_geometry else contact['down']
            start += round((start_time - row['began']) * 1e9)
        end = stage_start + round((end_time - row['began']) * 1e9)
        if not (0 <= start < end <= duration_ns and start + margin < end - margin):
            raise ValueError(f'Trace does not cover the complete observed {phase} interval')
        windows[phase] = [[start + margin, end - margin]]
    ordered = sorted(spans[0] for spans in windows.values())
    if any(first[1] > second[0] for first, second in zip(ordered, ordered[1:])):
        raise ValueError('Recorded stationary action windows overlap')
    return windows, margin


def slow_updates(windows, updates, threshold_ns):
    if threshold_ns <= 0:
        raise ValueError('Update duration threshold must be positive')
    selected = {}
    ordered = sorted(set(updates))
    if any(begin < 0 or begin >= finish for begin, finish in ordered):
        raise ValueError('Invalid app update interval')
    for phase, ((start, end),) in windows.items():
        spans = []
        for begin, finish in ordered:
            if finish - begin <= threshold_ns or finish <= start or begin >= end:
                continue
            if begin < start or finish > end:
                raise ValueError(f'A long app update crosses the boundary of {phase}')
            if spans and begin < spans[-1][1]:
                spans[-1][1] = max(spans[-1][1], finish)
            else:
                spans.append([begin, finish])
        if not spans:
            raise ValueError(f'No complete app update exceeded the duration threshold in {phase}')
        selected[phase] = spans
    return selected


def scope(directory, report_path, phases, pid, minimum_ms, presentation_path=None, lift_to_geometry=False):
    toc = directory / 'toc.xml'
    run, = ET.parse(toc).getroot().findall('run')
    target = run.find('info/target/process')
    if pid <= 0 or target is None or int(target.get('pid', 0)) != pid:
        raise ValueError('Requested PID differs from the Instruments target')
    start = datetime.fromisoformat(run.findtext('info/summary/start-date')).timestamp()
    duration = round(float(run.findtext('info/summary/duration')) * 1e9)
    sources = {'stationaryReport': sha256(report_path), 'traceTOC': sha256(toc)}
    presentation = None
    if presentation_path is not None:
        presentation = json.loads(presentation_path.read_text())
        if presentation.get('nativeReportSHA256') != sources['stationaryReport']:
            raise ValueError('Contact measurements belong to a different or unverified stationary report')
        sources['presentation'] = sha256(presentation_path)
    windows, margin = action_windows(json.loads(report_path.read_text()), phases, start, duration, presentation, lift_to_geometry)
    if minimum_ms is not None:
        if not math.isfinite(minimum_ms) or minimum_ms <= 0:
            raise ValueError('Update duration threshold must be finite and positive')
        # Reuse the Animation Hitches reader, including its nested process-ID references.
        read_table = run_path(str(Path(__file__).resolve().parents[1] / 'calendar-library-benchmark/report-hitches.py'))['table']
        path = directory / 'hitches-updates.xml'
        updates = []
        for row in read_table(path):
            if row.get('resolvedPID') == pid:
                begin = int(row['start'].text)
                updates.append((begin, begin + int(row['duration'].text)))
        windows = slow_updates(windows, updates, round(minimum_ms * 1e6))
        sources['appUpdates'] = sha256(path)
    return {'traceSHA256': sha256(directory / 'time-profile.xml'), 'pid': pid, 'thread': 'main',
            'phases': windows, 'requireSamplesPerWindow': True, 'clockUncertaintyNS': margin,
            'inputsSHA256': sources, 'appUpdatesOverMS': minimum_ms, 'liftToFirstGeometry': lift_to_geometry}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path, help='Exported tables and TOC from one recording')
    parser.add_argument('stationary_report', type=Path, help='Stationary probe report from that recording')
    parser.add_argument('--pid', type=int, required=True, help='Expected app process from the recording')
    parser.add_argument('--phase', action='append', required=True)
    parser.add_argument('--presentation', type=Path, help='Matching stationary-presentation.json for real reminder taps')
    parser.add_argument('--app-updates-over-ms', type=float, help='Restrict to all app updates over this duration')
    parser.add_argument('--lift-to-geometry', action='store_true', help='Limit a real tap to lift through the first changed geometry callback')
    parser.add_argument('--out', type=Path, required=True)
    args = parser.parse_args()
    result = scope(args.directory, args.stationary_report, args.phase, args.pid, args.app_updates_over_ms, args.presentation, args.lift_to_geometry)
    args.out.parent.mkdir(parents=True, exist_ok=True)
    with args.out.open('x') as output:
        output.write(json.dumps(result, indent=2, sort_keys=True) + '\n')
