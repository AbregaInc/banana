#!/usr/bin/env python3
"""Fold CPU samples from one process into named action windows and optionally render interactive SVGs."""
import argparse
from bisect import bisect_right
from collections import Counter
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess

from time_profile import samples


def sha256(path):
    digest = hashlib.sha256()
    with path.open('rb') as file:
        for chunk in iter(lambda: file.read(1024 * 1024), b''):
            digest.update(chunk)
    return digest.hexdigest()


def fold(xml, scope):
    if sha256(xml) != scope['traceSHA256']:
        raise ValueError('Action windows belong to a different Time Profiler export')
    pid, thread, phases = scope['pid'], scope['thread'], scope['phases']
    if type(pid) is not int or pid <= 0 or thread not in ('main', 'all') or not phases:
        raise ValueError('Provide a positive PID, main/all thread scope and named phases')
    windows = []
    for name, spans in phases.items():
        if not re.fullmatch(r'[a-z0-9][a-z0-9-]{0,63}', name) or not spans:
            raise ValueError('Each phase needs a simple filename and at least one interval')
        for start, end in spans:
            if type(start) is not int or type(end) is not int or not 0 <= start < end:
                raise ValueError(f'Invalid nanosecond interval in {name}')
            windows.append((start, end, name))
    windows.sort()
    if any(left[1] > right[0] for left, right in zip(windows, windows[1:])):
        raise ValueError('Overlapping intervals would count the same CPU twice')
    starts = [window[0] for window in windows]
    stacks = {name: Counter() for name in phases}
    window_counts = [0] * len(windows)
    for sample in samples(xml, pid):
        if thread == 'main' and not sample.main:
            continue
        index = bisect_right(starts, sample.time_ns) - 1
        if index < 0 or sample.time_ns >= windows[index][1]:
            continue
        name = windows[index][2]
        stacks[name][sample.stack] += sample.weight_ns
        window_counts[index] += 1
    counts = {name: [] for name in phases}
    for (_, _, name), count in zip(windows, window_counts):
        counts[name].append(count)
    for name in phases:
        if not any(counts[name]):
            raise ValueError(f'No attributed samples in {name}. Verify PID, thread and trace clock')
        if scope.get('requireSamplesPerWindow') and 0 in counts[name]:
            raise ValueError(f'An expected {name} window has no attributed samples')
        if not any(any(frame != '[no backtrace]' and not frame.endswith('[unresolved]') for frame in stack)
                   for stack in stacks[name]):
            raise ValueError(f'No symbolicated frames in {name}')
    return stacks, counts


def folded_text(stacks):
    # Semicolon delimits frames in the folded format. Escape literal delimiters in symbols.
    def escape(frame):
        return frame.replace('%', '%25').replace(';', '%3B').replace('\n', '%0A').replace('\r', '%0D')

    return ''.join(';'.join(escape(frame) for frame in stack) + f' {weight}\n'
                   for stack, weight in sorted(stacks.items()))


def export(xml, scope_path, out, renderer=None):
    scope = json.loads(scope_path.read_text())
    stacks, counts = fold(xml, scope)
    out.mkdir(parents=True, exist_ok=False)
    summary = {'traceSHA256': scope['traceSHA256'], 'scopeSHA256': sha256(scope_path),
               'pid': scope['pid'], 'thread': scope['thread'], 'phases': {}}
    if renderer:
        summary['rendererSHA256'] = sha256(renderer)
    for phase, data in sorted(stacks.items()):
        folded = out / (phase + '.folded')
        folded.write_text(folded_text(data), encoding='utf-8')
        result = {'windows': len(scope['phases'][phase]), 'samples': sum(counts[phase]),
                  'samplesPerWindow': counts[phase],
                  'weightNS': sum(data.values()), 'distinctStacks': len(data),
                  'noBacktraceWeightNS': data.get(('[no backtrace]',), 0),
                  'unresolvedLeafWeightNS': sum(w for stack, w in data.items() if stack[-1].endswith('[unresolved]')),
                  'foldedSHA256': sha256(folded)}
        if renderer:
            graph = out / (phase + '.svg')
            # v1.0 emits rectangles in Perl hash order. Fix it as well as the colors.
            env = dict(os.environ, LC_ALL='C', PERL_HASH_SEED='0', PERL_PERTURB_KEYS='0')
            with graph.open('wb') as svg:
                subprocess.run(['perl', str(renderer), '--hash', '--encoding', 'UTF-8',
                                '--title', phase.replace('-', ' '), '--countname', 'sampled CPU ns',
                                str(folded)], stdout=svg, check=True, env=env)
            result['svgSHA256'] = sha256(graph)
        summary['phases'][phase] = result
    (out / 'summary.json').write_text(json.dumps(summary, indent=2, sort_keys=True) + '\n')
    return summary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('xml', type=Path)
    parser.add_argument('scope', type=Path, help='Matching traceSHA256, pid, thread and named [startNS, endNS) intervals')
    parser.add_argument('--out', type=Path, required=True, help='New evidence directory')
    parser.add_argument('--renderer', type=Path, help='Local Brendan Gregg flamegraph.pl')
    args = parser.parse_args()
    export(args.xml, args.scope, args.out, args.renderer)


if __name__ == '__main__':
    main()
