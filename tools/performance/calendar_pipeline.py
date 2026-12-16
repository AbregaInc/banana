"""Run the app's real calendar pipeline, with external writes on, against an in-process sample Google.

  python3 tools/performance/calendar_pipeline.py phone --app PATH --out DIR [--launches 3]
  python3 tools/performance/calendar_pipeline.py mac --app PATH --out DIR [--launches 3]
  python3 tools/performance/calendar_pipeline.py check DIR/summary.json
"""
import argparse
import json
import os
from pathlib import Path
import plistlib
import shutil
import statistics
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[2]
BUNDLE = 'com.example.banana.calendarrig'
COUNTS = ('PlannerTab', 'WeekView', 'MacWeekView', 'RootView', 'Calendar.prepareDays', 'Grid.push', 'Grid.relayout', 'Grid.reload',
          'Grid.resize', 'published.occurrences', 'published.window', 'request.owned', 'request.events', 'request.write')
LIMITS = {
    'unchangedOwnedRequests': 0,
    'unchangedWrites': 0,
    'unchangedWindowPublications': 0,
    'unchangedGridRelayouts': 0,
    'busyShownAfterMilliseconds': 3000,
    'launchOccurrencePublications': 1,
    'launchGridResizesAfterFirst': 0,
    'launchPlanEvaluationsAfterFirstFrame': 1,
    'unseenEvaluations': 0,
    'recheckCarriedRows': 0,
    'recheckDrawnCarried': 0,
}
PHASES = ('launch', 'unchanged', 'unchangedAgain', 'unseen', 'changeWhileBusy', 'otherDevice', 'recheck', 'leftovers')
UNSEEN = ('RootView', 'PlannerTab', 'WeekView', 'MacWeekView')


def private_copy(app, folder):
    copy = folder / 'copy' / app.name
    shutil.rmtree(copy.parent, ignore_errors=True)
    copy.parent.mkdir(parents=True)
    subprocess.run(['cp', '-cR', str(app), str(copy)], check=True)
    mac = (copy / 'Contents/Info.plist').exists()
    plist = copy / ('Contents/Info.plist' if mac else 'Info.plist')
    info = plistlib.loads(plist.read_bytes())
    info['CFBundleIdentifier'] = BUNDLE
    info['BananaServiceHost'] = ''
    info['GIDClientID'] = 'rig.apps.googleusercontent.com'
    plist.write_bytes(plistlib.dumps(info))
    for name in ('PlugIns', 'Watch', 'Extensions', 'Contents/PlugIns', 'Contents/Extensions', 'Contents/embedded.provisionprofile'):
        path = copy / name
        shutil.rmtree(path, ignore_errors=True) if path.is_dir() else path.unlink(missing_ok=True)
    for dylib in copy.rglob('*.dylib'):
        subprocess.run(['codesign', '--force', '--sign', '-', str(dylib)], check=True, capture_output=True)
    subprocess.run(['codesign', '--force', '--deep', '--sign', '-', str(copy)], check=True, capture_output=True)
    return copy


def arguments(out):
    return ['--calendar-rig', str(out), '--disable-icloud', '-onboardingCompleted', 'YES']


def wait_for(report, timeout, alive):
    deadline = time.time() + timeout
    while time.time() < deadline:
        if report.exists():
            return json.loads(report.read_text())
        if not alive():
            time.sleep(1)
            if report.exists():
                return json.loads(report.read_text())
            raise SystemExit(f'the app stopped without a report: {report}')
        time.sleep(0.5)
    raise SystemExit(f'no report within {timeout} s: {report}')


def run_phone(app, out, launches, device):
    copy = private_copy(app, out)
    booted = device in subprocess.run(['xcrun', 'simctl', 'list', 'devices', 'booted'], capture_output=True, text=True).stdout
    if not booted:
        subprocess.run(['xcrun', 'simctl', 'boot', device], check=True)
    reports = []
    try:
        subprocess.run(['xcrun', 'simctl', 'bootstatus', device], check=True, capture_output=True)
        subprocess.run(['xcrun', 'simctl', 'uninstall', device, BUNDLE], capture_output=True)
        subprocess.run(['xcrun', 'simctl', 'install', device, str(copy)], check=True)
        for index in range(launches + 1):
            folder = out / ('seed' if index == 0 else f'run{index}')
            folder.mkdir(parents=True)
            started = subprocess.run(['xcrun', 'simctl', 'launch', device, BUNDLE, *arguments(folder)],
                                     check=True, capture_output=True, text=True)
            pid = int(started.stdout.split(':')[1])
            reports.append(wait_for(folder / 'report.json', 420, lambda: alive(pid)))
            time.sleep(2)
        container = subprocess.run(['xcrun', 'simctl', 'get_app_container', device, BUNDLE, 'data'],
                                   capture_output=True, text=True).stdout.strip()
        keep_journal(Path(container), out)
    finally:
        subprocess.run(['xcrun', 'simctl', 'uninstall', device, BUNDLE], capture_output=True)
        if not booted:
            subprocess.run(['xcrun', 'simctl', 'shutdown', device], capture_output=True)
        shutil.rmtree(out / 'copy', ignore_errors=True)
    return reports


def run_mac(app, out, launches):
    copy = private_copy(app, out)
    home = out / 'home'
    (home / 'Library/Preferences').mkdir(parents=True)
    (home / 'Library/Application Support').mkdir(parents=True)
    real = Path.home()
    policy = ('(version 1)(allow default)(deny network-outbound (remote ip))(deny network-bind)(deny network-inbound)'
              '(deny mach-lookup (global-name "com.apple.SecurityServer") (global-name "com.apple.securityd.xpc"))'
              f'(deny file-write* (subpath "{real}/Library/Application Support"))'
              f'(deny file-write* (subpath "{real}/Library/Preferences"))'
              '(deny file-write* (subpath "/Applications"))')
    executable = copy / 'Contents/MacOS' / plistlib.loads((copy / 'Contents/Info.plist').read_bytes())['CFBundleExecutable']
    reports = []
    for index in range(launches + 1):
        folder = out / ('seed' if index == 0 else f'run{index}')
        folder.mkdir(parents=True)
        with (folder / 'output.log').open('w') as log:
            process = subprocess.Popen(['sandbox-exec', '-p', policy, str(executable), *arguments(folder)],
                                       env={**os.environ, 'CFFIXED_USER_HOME': str(home)}, stdout=log, stderr=log)
            try:
                reports.append(wait_for(folder / 'report.json', 420, lambda: process.poll() is None))
            finally:
                try:
                    process.wait(10)
                except subprocess.TimeoutExpired:
                    process.kill()
    keep_journal(home, out)
    shutil.rmtree(home, ignore_errors=True)
    shutil.rmtree(out / 'copy', ignore_errors=True)
    return reports


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False


def keep_journal(container, out):
    for journal in container.rglob('playback.log'):
        shutil.copy(journal, out / 'playback.log')


def summarise(reports):
    runs = []
    for report in reports[1:]:
        phases = {}
        for phase in report['phases']:
            phases[phase['name']] = {'milliseconds': phase['milliseconds'], **phase['values'],
                                     **{name: phase['counts'].get(name, 0) for name in COUNTS}, 'frames': phase['frames']}
        runs.append({'phases': phases, 'blocksAgree': report['blocksAgree'], 'problems': report['problems']})
    return {'runs': runs}


def verdict(summary):
    failures = []

    def limit(run, name, value):
        if value > LIMITS[name]:
            failures.append(f'run {run}: {name} {value} > {LIMITS[name]}')

    if not summary['runs']:
        failures.append('no measured launches')
    for number, run in enumerate(summary['runs'], 1):
        phases = run['phases']
        missing = set(PHASES) - set(phases)
        if missing:
            failures.append(f'run {number}: missing {sorted(missing)}')
            continue
        if not run['blocksAgree'] or run['problems']:
            failures.append(f'run {number}: busy blocks disagree or the run had problems: {run["problems"][:3]}')
        limit(number, 'unchangedOwnedRequests', phases['unchangedAgain']['request.owned'])
        limit(number, 'unchangedWrites', phases['unchangedAgain']['request.write'])
        limit(number, 'unchangedWindowPublications', phases['unchangedAgain']['published.window'])
        limit(number, 'unchangedGridRelayouts', phases['unchangedAgain']['Grid.relayout'])
        limit(number, 'busyShownAfterMilliseconds', phases['changeWhileBusy']['shownAfter'])
        limit(number, 'launchOccurrencePublications', phases['launch']['published.occurrences'])
        limit(number, 'launchGridResizesAfterFirst', max(0, phases['launch']['Grid.resize'] - 1))
        limit(number, 'launchPlanEvaluationsAfterFirstFrame', phases['launch']['planAfterFirstFrame'])
        limit(number, 'unseenEvaluations', sum(phases['unseen'][name] for name in UNSEEN))
        limit(number, 'recheckCarriedRows', phases['recheck']['carriedLeft'])
        limit(number, 'recheckDrawnCarried', phases['recheck']['drawnCarried'])
        if phases['otherDevice']['request.write'] < 1 or phases['otherDevice']['request.owned'] < 1:
            failures.append(f'run {number}: the block another device moved was not read again and put back')
    return failures


def show(summary):
    for phase in PHASES:
        rows = [run['phases'][phase] for run in summary['runs'] if phase in run['phases']]
        if not rows:
            continue
        print(phase)
        for name in ('milliseconds', 'callerWaited', 'shownAfter', 'planAfterFirstFrame', 'carriedLeft', 'drawnCarried', 'bandOnScreen', *COUNTS):
            values = [row[name] for row in rows if name in row]
            if values and any(values):
                print(f'  {name:24} {statistics.median(values):>8g}   {values}')


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('target', choices=('phone', 'mac', 'check'))
    parser.add_argument('summary', nargs='?', type=Path)
    parser.add_argument('--app', type=Path)
    parser.add_argument('--out', type=Path)
    parser.add_argument('--launches', type=int, default=3)
    parser.add_argument('--device', default=os.environ.get('BANANA_SIM_PHONE'))
    parser.add_argument('--measure-only', action='store_true')
    options = parser.parse_args()
    if options.target == 'phone' and not options.device:
        parser.error('name the simulator with --device or BANANA_SIM_PHONE')
    if options.target == 'check':
        summary = json.loads(options.summary.read_text())
    else:
        options.out = options.out.resolve()
        options.out.mkdir(parents=True, exist_ok=False)
        reports = (run_mac(options.app.resolve(), options.out, options.launches) if options.target == 'mac'
                   else run_phone(options.app.resolve(), options.out, options.launches, options.device))
        summary = summarise(reports)
        (options.out / 'summary.json').write_text(json.dumps(summary, indent=1, sort_keys=True))
    show(summary)
    failures = verdict(summary)
    for failure in failures:
        print('FAILED', failure)
    print('PASS' if not failures else f'{len(failures)} failure(s)')
    return 0 if options.target != 'check' and options.measure_only else int(bool(failures))


if __name__ == '__main__':
    sys.exit(main())
