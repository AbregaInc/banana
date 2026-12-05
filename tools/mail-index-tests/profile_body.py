#!/usr/bin/env python3
"""Replay one release XCTest bundle on macOS with plain controls around a Time Profiler capture."""
import argparse
from datetime import datetime
import json
import math
import os
from pathlib import Path
import platform
import plistlib
import re
import shutil
import signal
import statistics
import subprocess
import sys
import tempfile
import time
import xml.etree.ElementTree as ET

TOOLS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS / 'physical-stress-tests'))
sys.path.insert(0, str(TOOLS))
from flamegraph import export, sha256
from instruments_temp import remove_recording_temps
from performance_host import HostMonitor

CASE = 'MailIndexChecks.MailBodyReplayTests/testFixedDiskBodyReplay'
ORDER = ['rebuild', 'prepared', 'prepared', 'rebuild']


def write(path, value):
    path.write_text(json.dumps(value, indent=2, sort_keys=True) + '\n')


def bundle_binary(bundle):
    with (bundle / 'Contents/Info.plist').open('rb') as file:
        executable = plistlib.load(file)['CFBundleExecutable']
    return bundle / 'Contents/MacOS' / executable


def retain_bundle(bundle, suite):
    target = suite / 'Products' / bundle.name
    target.parent.mkdir(exist_ok=False)
    shutil.copytree(bundle, target, symlinks=True)
    binary = bundle_binary(target)
    def identities(path):
        output = subprocess.check_output(['xcrun', 'dwarfdump', '--uuid', str(path)], text=True)
        return dict((arch, uuid) for uuid, arch in re.findall(r'UUID: ([0-9A-Fa-f-]+) \(([^)]+)\)', output))
    architectures = identities(binary)
    if not architectures or sha256(binary) != sha256(bundle_binary(bundle)):
        raise ValueError('Retained test bundle identity mismatch')
    symbols = bundle.with_suffix('.xctest.dSYM')
    if symbols.is_dir():
        retained = shutil.copytree(symbols, target.parent / symbols.name, symlinks=True)
        if identities(retained) != architectures:
            raise ValueError('Retained dSYM belongs to a different binary')
    return {'bundle': str(target.relative_to(suite)), 'binarySHA256': sha256(binary),
            'architectures': architectures, 'dSYMPresent': symbols.is_dir()}


def check_replay(replay, reference, cycles):
    for key in ('inputSHA256', 'bodySHA256', 'paragraphs'):
        if replay[key] != reference[key]:
            raise ValueError(f'Replay differs from the reference in {key}')
    rows = replay['samples']
    if [row['state'] for row in rows] != ORDER * cycles:
        raise ValueError('Incomplete or reordered workload')
    previous = replay['startClock']['uptimeNS']
    for row in rows:
        if not previous <= row['startUptimeNS'] < row['endUptimeNS'] <= replay['endClock']['uptimeNS']:
            raise ValueError('Unordered or incomplete action timestamps')
        if row['preparedHit'] is not (row['state'] == 'prepared'):
            raise ValueError('Observed cache state differs from requested state')
        opening = row.get('openingUptimeNS')
        if (opening is not None) != (replay.get('requestedOpening', False) and row['preparedHit']):
            raise ValueError('Opening receipt differs from the requested read mode')
        if opening is not None and not row['startUptimeNS'] <= opening <= row['endUptimeNS']:
            raise ValueError('Opening receipt is outside the complete body read')
        previous = row['endUptimeNS']
    result = {}
    for state in sorted(set(ORDER)):
        values = sorted((r['endUptimeNS'] - r['startUptimeNS']) / 1e6 for r in rows if r['state'] == state)
        result[state] = {'count': len(values), 'medianMS': statistics.median(values),
                         'p95MS': values[math.ceil(len(values) * .95) - 1], 'maxMS': values[-1]}
    opening_times = sorted((r['openingUptimeNS'] - r['startUptimeNS']) / 1e6
                           for r in rows if r.get('openingUptimeNS') is not None)
    if opening_times:
        result['preparedOpening'] = {'count': len(opening_times), 'medianMS': statistics.median(opening_times),
                                     'p95MS': opening_times[math.ceil(len(opening_times) * .95) - 1],
                                     'maxMS': opening_times[-1]}
    return result


def check_comparison_conditions(current, reference):
    for key in ('cycles', 'order', 'hostModel', 'architecture', 'osBuild', 'toolchain'):
        if current[key] != reference[key]:
            raise ValueError(f'Comparison differs in {key}')


def trace_scope(toc, xml, replay):
    run, = ET.parse(toc).getroot().findall('run')
    process = run.find('info/target/process')
    if process is None or int(process.get('pid', 0)) != replay['pid']:
        raise ValueError('Instruments targeted a different process')
    start = datetime.fromisoformat(run.findtext('info/summary/start-date')).timestamp()
    duration_ns = round(float(run.findtext('info/summary/duration')) * 1e9)
    first, last = replay['startClock'], replay['endClock']
    # The trace TOC rounds wall time to milliseconds. Reject wall-clock steps; keep this
    # alignment uncertainty explicit when attributing samples near an action boundary.
    drift = abs(round((last['unixSeconds'] - first['unixSeconds']) * 1e9) - (last['uptimeNS'] - first['uptimeNS']))
    uncertainty = 1_000_000 + drift + max(first['uncertaintyNS'], last['uncertaintyNS'])
    if uncertainty > 2_000_000:
        raise ValueError('Trace-to-action clock uncertainty exceeds 2 ms')
    offset = round((first['unixSeconds'] - start) * 1e9) - first['uptimeNS']
    phases = {}
    for row in replay['samples']:
        begin, end = row['startUptimeNS'] + offset, row['endUptimeNS'] + offset
        if begin < 0 or end > duration_ns:
            raise ValueError('Capture did not cover every timed read')
        # Discard ambiguous boundary samples, including setup and correctness checks.
        if begin + uncertainty >= end - uncertainty:
            raise ValueError('Action too short to isolate with this trace clock')
        phases.setdefault(row['state'], []).append([begin + uncertainty, end - uncertainty])
    return {'traceSHA256': sha256(xml), 'pid': replay['pid'], 'thread': 'all',
            'clockUncertaintyNS': uncertainty, 'requireSamplesPerWindow': True, 'phases': phases}


def run_logged(command, log, environment=None, host=None):
    with log.open('w') as stream:
        process = subprocess.Popen(command, stdout=stream, stderr=subprocess.STDOUT,
                                   env=environment, start_new_session=True)
        with HostMonitor(host, workload_pid=process.pid):
            try:
                status = process.wait(timeout=200)
            except (subprocess.TimeoutExpired, KeyboardInterrupt):
                if process.poll() is None:
                    os.killpg(process.pid, signal.SIGINT)
                    try:
                        process.wait(timeout=15)
                    except subprocess.TimeoutExpired:
                        os.killpg(process.pid, signal.SIGKILL)
                        process.wait()
                raise
        if status:
            raise RuntimeError(f'Command failed ({status}). See {log}')


def profile(suite, out, cycles, renderer, compare):
    build = json.loads((suite / 'body-replay-build.json').read_text())
    status = json.loads((suite / 'status.json').read_text())
    if status['status'] != 'pass' or not 1 <= cycles <= 100:
        raise ValueError('A passing body replay and 1...100 cycles are required')
    bundle = suite / build['bundle']
    binary = bundle_binary(bundle)
    reference = json.loads((suite / 'body-replay.json').read_text())
    if compare is not None:
        reference = json.loads(compare.read_text())
    out.mkdir(parents=True, exist_ok=False)
    xctest = subprocess.check_output(['xcrun', '--find', 'xctest'], text=True).strip()
    test = [xctest, '-XCTest', CASE, str(bundle)]
    summary = {key: reference[key] for key in ('inputSHA256', 'bodySHA256', 'paragraphs')}
    summary.update(binarySHA256=build['binarySHA256'], sourceManifestSHA256=sha256(suite / 'source-sha256.json'),
                   osBuild=subprocess.check_output(['sw_vers', '-buildVersion'], text=True).strip(),
                   architecture=platform.machine(), hostModel=subprocess.check_output(['sysctl', '-n', 'hw.model'], text=True).strip(),
                   toolchain=subprocess.check_output(['xcrun', 'swift', '--version'], text=True).strip(),
                   cycles=cycles, order=ORDER, runs={})
    if compare is not None:
        check_comparison_conditions(summary, reference)
    summary['thermalReports'] = {}
    summary['plainControlHostClean'] = {}
    def thermal():
        return subprocess.check_output(['pmset', '-g', 'therm'], text=True).strip()
    trace = out / 'mail.trace'
    for label in ('control-1', 'control-2', 'profiled', 'control-3'):
        if sha256(binary) != build['binarySHA256']:
            raise ValueError('Test binary changed since the correctness run')
        output = out / (label + '.json')
        env = {'MAIL_BODY_REPLAY_OUTPUT': str(output), 'MAIL_BODY_REPLAY_CYCLES': str(cycles)}
        log = out / (label + '.log')
        summary['thermalReports'][label] = {'before': thermal()}
        if label == 'profiled':
            system_temp = Path(os.environ.get('TMPDIR') or tempfile.gettempdir())
            existing_temps = set(system_temp.glob('instruments*.ktrace'))
            recording_start = time.time() - 1
            with tempfile.TemporaryDirectory(prefix='recording-', dir=out) as temp:
                record = ['xcrun', 'xctrace', 'record', '--template', 'Time Profiler', '--no-prompt',
                          '--time-limit', '120s', '--output', str(trace)]
                for key, value in env.items():
                    record += ['--env', f'{key}={value}']
                try:
                    run_logged(record + ['--launch', '--'] + test, log, dict(os.environ, TMPDIR=temp + '/'))
                finally:
                    # The Instruments service can use its own temp location despite the child's TMPDIR.
                    write(out / 'recording-temp.json', remove_recording_temps(system_temp, recording_start,
                                                                            existing=existing_temps))
        else:
            host = out / (label + '-host.json')
            run_logged(test, log, dict(os.environ, **env), host)
            summary['plainControlHostClean'][label] = json.loads(host.read_text())['clean']
        summary['thermalReports'][label]['after'] = thermal()
        replay = json.loads(output.read_text())
        summary['runs'][label] = check_replay(replay, reference, cycles)
        write(out / 'measurements.json', summary)
    summary['controlMedianRangeMS'] = {}
    for state in sorted(set(ORDER)):
        medians = [rows[state]['medianMS'] for name, rows in summary['runs'].items() if name.startswith('control-')]
        summary['controlMedianRangeMS'][state] = [min(medians), max(medians)]
    write(out / 'measurements.json', summary)
    for name, options in [('toc', ['--toc']), ('time-profile', ['--xpath', '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]'])]:
        cmd = ['xcrun', 'xctrace', 'export', '--input', str(trace), *options, '--output', str(out / (name + '.xml'))]
        subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL)
    xml = out / 'time-profile.xml'
    scope = out / 'scope.json'
    write(scope, trace_scope(out / 'toc.xml', xml, json.loads((out / 'profiled.json').read_text())))
    export(xml, scope, out / 'graphs', renderer)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--suite', type=Path, required=True, help='Passing run.py --body-replay directory')
    parser.add_argument('--out', type=Path, required=True, help='New private evidence directory')
    parser.add_argument('--cycles', type=int, default=12, help='Each cycle exercises each storage state twice')
    parser.add_argument('--renderer', type=Path, help='Local flamegraph.pl')
    parser.add_argument('--compare', type=Path, help='Require the fixture and prepared output digests of a previous measurements.json')
    args = parser.parse_args()
    profile(args.suite.resolve(), args.out.resolve(), args.cycles, args.renderer, args.compare)


if __name__ == '__main__':
    main()
