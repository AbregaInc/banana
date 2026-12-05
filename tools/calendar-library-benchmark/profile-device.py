#!/usr/bin/env python3
"""Retain a bounded physical-device trace. Successful capture alone is not UI acceptance."""
import argparse
import datetime
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from urllib.parse import unquote


sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from instruments_temp import recorders_running, remove_recording_temps


def resolves_to_pid(processes, name, pid):
    matches = [process.get('processIdentifier') for process in processes
               if Path(unquote(process.get('executable') or '')).name == name]
    return matches == [pid]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--device', required=True, help='Instruments device name or identifier')
    parser.add_argument('--core-device', help='CoreDevice identifier of the same device for PID verification')
    parser.add_argument('--pid', required=True, type=int, help='Already-running isolated prototype process')
    parser.add_argument('--process-name', help='Attach by verified executable name if Instruments cannot find the numeric PID')
    parser.add_argument('--out', required=True, type=Path)
    parser.add_argument('--seconds', type=int, default=8)
    parser.add_argument('--template', choices=['Animation Hitches', 'Logging', 'Time Profiler'], default='Animation Hitches')
    parser.add_argument('--extra-metrics', action='store_true', help='Append commit, run-loop and signpost instruments')
    parser.add_argument('--signposts', action='store_true', help='Record os_signpost events for phase attribution')
    parser.add_argument('--notify-started', help='Host Darwin notification posted once recording starts')
    args = parser.parse_args()
    if not 1 <= args.seconds <= 60 or args.pid <= 0:
        parser.error('Use a positive process ID and a 1–60 second recording')
    if args.process_name:
        try:
            inventory = subprocess.run(
                ['xcrun', 'devicectl', 'device', 'info', 'processes', '--device', args.core_device or args.device, '--json-output', '-'],
                capture_output=True, check=True, timeout=30)
            processes = json.loads(inventory.stdout)['result']['runningProcesses']
        except (OSError, subprocess.SubprocessError, ValueError, KeyError) as error:
            parser.error(f'Could not verify the device process list ({type(error).__name__})')
        if not resolves_to_pid(processes, args.process_name, args.pid):
            parser.error('The executable name must uniquely identify the supplied PID on the selected device')
    args.out.mkdir(parents=True, exist_ok=False)
    command = ['xcrun', 'xctrace', 'record', '--device', args.device, '--template', args.template]
    if args.signposts:
        command += ['--instrument', 'os_signpost']
    if args.notify_started:
        command += ['--notify-tracing-started', args.notify_started]
    if args.extra_metrics:
        for instrument in ['Core Animation Commits', 'Run Loops', 'Points of Interest']:
            command += ['--instrument', instrument]
    command += ['--attach', args.process_name or str(args.pid), '--time-limit', f'{args.seconds}s',
                '--output', str((args.out / 'touch.trace').resolve()), '--no-prompt']
    status = dict(status='unmeasured', timestamp=datetime.datetime.now().astimezone().isoformat(),
                  command=command, device=args.device, pid=args.pid,
                  scope='Physical trace collection; verify input overlap, schema, completeness and process identity before analysis')
    def save():
        (args.out / 'record-status.json').write_text(json.dumps(status, indent=2) + '\n')
    save()
    if shutil.disk_usage(args.out).free < 1536 * 1024 * 1024:
        status.update(status='unmeasured', reason='Free disk below 1.5 GiB'); save(); return 2
    began = time.monotonic()
    temp_dir = Path(os.environ.get('TMPDIR') or tempfile.gettempdir())
    existing_temps = set(temp_dir.glob('instruments*.ktrace'))
    began_wall = time.time() - 1
    reason = None
    with (args.out / 'record.log').open('w') as log:
        process = subprocess.Popen(command, stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
        try:
            while process.poll() is None:
                if time.monotonic() - began > args.seconds + 180:
                    reason = 'Recorder/postprocessing deadline'
                elif shutil.disk_usage(args.out).free < 1536 * 1024 * 1024:
                    reason = 'Free disk below 1.5 GiB'
                if reason: break
                time.sleep(1)
        except KeyboardInterrupt:
            reason = 'Interrupted'
        finally:
            if process.poll() is None:
                for sig, timeout in [(signal.SIGINT, 15), (signal.SIGTERM, 5), (signal.SIGKILL, 5)]:
                    try: os.killpg(process.pid, sig)
                    except ProcessLookupError: break
                    try: process.wait(timeout=timeout); break
                    except subprocess.TimeoutExpired: pass
            status.update(status='recorded-unvalidated' if process.returncode == 0 and not reason else 'failed-unmeasured',
                          exitCode=process.returncode, reason=reason, elapsedSeconds=time.monotonic() - began)
            status['temporaryRecordings'] = remove_recording_temps(temp_dir, began_wall, existing=existing_temps)
            save()
    print(json.dumps(status, indent=2))
    return 0 if status['status'] == 'recorded-unvalidated' else 2


if __name__ == '__main__':
    raise SystemExit(main())
