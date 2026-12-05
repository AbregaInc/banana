#!/usr/bin/env python3
"""Evaluate device timing samples against docs/performance/ui-performance-contract.md.

Input JSON: {"environment": {"device": "...", "os": "...", "build": "...",
"physicalDevice": true, "refreshHz": 120, "measurementMethod": "..."},
"scenarios": [{"name": "notes typing", "kind": "direct", "cache": "cold",
"trace": "capture/scroll.trace", "samplesMS": [4.2, 5.1]}]}. Kinds: frame, direct, ui. Durations must be measured
frame work or input-to-visible-response timings, not XCTest gesture wall time or
CADisplayLink callback gaps. This tool evaluates supplied evidence; it does not collect it.
"""
import argparse
import json
import math
import pathlib


DEFAULT_WORKFLOWS = pathlib.Path(__file__).with_name('ui-performance-workflows.json')
MINIMUM_SAMPLES = {'direct': 20, 'ui': 20, 'frame': 120}


def evaluate(report, workflows=None, evidence_root=None):
    workflows = json.loads(DEFAULT_WORKFLOWS.read_text()) if workflows is None else workflows
    evidence_root = pathlib.Path.cwd() if evidence_root is None else pathlib.Path(evidence_root)
    if not isinstance(workflows, dict) or not workflows or any(
        not isinstance(name, str) or not name.strip() or not isinstance(kinds, list) or not kinds
        or any(kind not in MINIMUM_SAMPLES for kind in kinds) for name, kinds in workflows.items()
    ):
        raise ValueError('a workflow plan must name each workflow and its measurement kinds')

    environment = report.get('environment', {})
    required = ('device', 'os', 'build', 'measurementMethod')
    if any(not isinstance(environment.get(k), str) or not environment[k].strip() for k in required):
        raise ValueError('environment must identify device, os, build and measurementMethod')
    refresh = environment.get('refreshHz')
    if isinstance(refresh, bool) or not isinstance(refresh, (int, float)) or not math.isfinite(refresh) or refresh <= 0:
        raise ValueError('refreshHz must be a positive finite number')
    if not isinstance(environment.get('physicalDevice'), bool):
        raise ValueError('physicalDevice must be an explicit boolean')
    eligible = environment['physicalDevice'] and refresh >= 120
    scenarios = report.get('scenarios')
    if not isinstance(scenarios, list) or not scenarios:
        raise ValueError('at least one measured scenario is required')
    results = []
    covered = {}
    evidence = {}
    for scenario in scenarios:
        kind = scenario.get('kind')
        if kind not in ('frame', 'direct', 'ui'):
            raise ValueError('scenario kind must be frame, direct or ui')
        if not scenario.get('name') or scenario.get('cache') not in ('cold', 'warm', 'mixed', 'evicted'):
            raise ValueError('each scenario needs a name and cold/warm/mixed/evicted cache state')
        samples = scenario.get('samplesMS')
        if not isinstance(samples, list) or not samples or any(
            isinstance(v, bool) or not isinstance(v, (int, float)) or not math.isfinite(v) or v < 0
            for v in samples
        ):
            raise ValueError('samplesMS must contain finite, nonnegative durations; missing data cannot pass')
        ordered = sorted(samples)
        percentile = lambda p: ordered[max(0, math.ceil(len(ordered) * p) - 1)]
        limit = {'frame': 8.3, 'direct': 20, 'ui': 100}[kind]
        violations = [{'sample': i, 'ms': value} for i, value in enumerate(samples) if value > limit]
        p95 = percentile(.95)
        target_met = p95 <= 8.3 if kind == 'frame' else p95 < 10 if kind == 'direct' else p95 <= 50
        results.append(dict(name=scenario['name'], kind=kind, cache=scenario['cache'],
                            count=len(samples), p50MS=percentile(.5), p95MS=p95, p99MS=percentile(.99),
                            maxMS=ordered[-1], limitMS=limit, violations=violations,
                            targetMet=target_met, preferred32MSMet=p95 <= 32 if kind == 'ui' else None,
                            passed=not violations and (target_met if kind == 'direct' else True)))
        key = (scenario['name'], kind, scenario['cache'])
        if key in covered:
            raise ValueError('duplicate workflow, kind and cache state; submit all samples in one bucket')
        trace = scenario.get('trace')
        if isinstance(trace, str) and trace.strip() and trace not in evidence:
            path = evidence_root / trace
            if path.is_dir() and path.suffix in ('.trace', '.xcresult'):
                evidence[trace] = any(f.is_file() and f.stat().st_size > 0 for f in path.rglob('*'))
            else:
                evidence[trace] = path.is_file() and path.stat().st_size > 0
        covered[key] = len(samples) if isinstance(trace, str) and evidence.get(trace) else 0
    missing = []
    for name, kinds in workflows.items():
        for kind in kinds:
            for cache in ('cold', 'warm', 'evicted'):
                if covered.get((name, kind, cache), 0) < MINIMUM_SAMPLES[kind]:
                    missing.append(f'{name}/{kind}/{cache}')
    failed = any(not item['passed'] for item in results)
    status = 'fail' if failed else 'unmeasured' if missing or not eligible else 'pass'
    return dict(status=status, acceptanceEligible=eligible, missingCoverage=missing,
                environment=environment, scenarios=results)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('input', type=pathlib.Path)
    parser.add_argument('--out', type=pathlib.Path)
    parser.add_argument('--workflows', type=pathlib.Path, default=DEFAULT_WORKFLOWS,
                        help='Independent workflow plan for this device and measurement scope')
    parser.add_argument('--evidence-root', type=pathlib.Path,
                        help='Base for relative trace files and bundles (defaults to the input report directory)')
    args = parser.parse_args()
    try:
        result = evaluate(json.loads(args.input.read_text()), json.loads(args.workflows.read_text()),
                          args.evidence_root or args.input.resolve().parent)
    except (OSError, ValueError, TypeError, AttributeError) as error:
        parser.error(str(error))
    output = json.dumps(result, indent=2) + '\n'
    if args.out:
        args.out.write_text(output)
    print(output, end='')
    return {'pass': 0, 'fail': 1, 'unmeasured': 2}[result['status']]


if __name__ == '__main__':
    raise SystemExit(main())
