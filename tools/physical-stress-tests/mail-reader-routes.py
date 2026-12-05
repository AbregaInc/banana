#!/usr/bin/env python3
"""Compare cold Mail opens from a fresh inbox, a revisited inbox and another conversation."""
import argparse
import hashlib
import itertools
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[2]
FLAGS = [
    '--mail', '--disable-icloud', '--stress-actionable-calendar', '--stress-days', '90',
    '--stress-mail-days', '90', '--stress-event-days', '365', '--stress-notes', '5000',
    '--stress-podcasts', '20', '--stress-episodes-per-show', '1000', '--mail-fresh',
    '-onboardingCompleted', 'YES', '--stress-mail-long-body', '--stress-mail-disk-reader',
    '--stress-mail-command-open', '--mail-pane', 'off', '--stress-mail-await-trace',
    '--stress-mail-original-only',
]


def sim(*args, env=None):
    return subprocess.run(['xcrun', 'simctl', *map(str, args)], capture_output=True, text=True,
                          timeout=120, check=True, env=env).stdout.strip()


def await_file(path):
    deadline = time.monotonic() + 90
    while not path.is_file():
        if time.monotonic() >= deadline:
            raise TimeoutError(path.name)
        time.sleep(0.025)


def verify_screen(device, image, screen, ocr):
    words = {
        'inbox': ('180,000', 'Planning thread reply', 'Quarterly planning notes'),
        'other': ('Planning team signature', 'Here is the latest reply.'),
        'target': ('Quarterly planning notes', 'Section 2.', 'Section 3.'),
    }[screen]
    deadline = time.monotonic() + 20
    while True:
        sim('io', device, 'screenshot', image)
        text = subprocess.run([ocr, image], capture_output=True, text=True, check=True, timeout=20).stdout
        image.with_suffix('.txt').write_text(text)
        if all(word in text for word in words):
            return
        if time.monotonic() >= deadline:
            raise ValueError(f'Expected {screen} in {image}')


def measure(device, bundle, documents, route, out, ocr):
    token = str(uuid.uuid4()).upper()
    prefix = documents / ('mail-command-' + token)
    options = [] if route == 'list' else ['--mail-open', 'quoted-reader']
    sim('launch', '--terminate-running-process', device, bundle, *FLAGS, *options,
        env=dict(os.environ, SIMCTL_CHILD_STRESS_MAIL_RUN=token))
    try:
        ready = prefix.with_suffix('.ready')
        await_file(ready)
        if ready.read_text() != token:
            raise ValueError('Wrong run token')
        verify_screen(device, out / 'initial.png', 'inbox' if route == 'list' else 'other', ocr)
        if route == 'returned':
            prefix.with_suffix('.back').write_text(token)
        verify_screen(device, out / 'before.png', 'other' if route == 'reader' else 'inbox', ocr)
        prefix.with_suffix('.start').write_text(token)
        result = prefix.with_suffix('.json')
        await_file(result)
        raw = result.read_bytes()
        (out / 'receipt.json').write_bytes(raw)
        data = json.loads(raw)
        read, = data['diskReads']
        if (read['blocks'] != 1200 or read['preparedHit'] != 0 or
                not data['commandBegan'] <= read['began'] <= read['storeReturned'] <= read['ended']):
            raise ValueError(f'Expected an ordered original-body read in {out}')
        verify_screen(device, out / 'after.png', 'target', ocr)
        return (read['ended'] - read['storeReturned']) * 1000
    finally:
        sim('terminate', device, bundle)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', required=True, type=Path, help='Release Simulator stress review app')
    parser.add_argument('--device', required=True, help='Booted test phone Simulator UDID')
    parser.add_argument('--out', required=True, type=Path, help='New private evidence directory')
    args = parser.parse_args()
    if 'sim-phone' not in os.environ.get('BANANA_LOCKS_HELD', '').split(':'):
        lock = ROOT / 'tools/agents/xcode-lock.sh'
        os.execv(str(lock), [str(lock), '-l', 'build', '-l', 'sim-phone', sys.executable, *sys.argv])
    info = plistlib.loads((args.app / 'Info.plist').read_bytes())
    bundle = info['CFBundleIdentifier']
    if bundle != 'com.boris.banana.stressreview':
        raise ValueError('Expected the isolated review app')
    args.out.mkdir(parents=True, exist_ok=False)
    with (args.app / info['CFBundleExecutable']).open('rb') as source:
        digest = hashlib.file_digest(source, 'sha256').hexdigest()
    routes = ('list', 'returned', 'reader')
    (args.out / 'run.json').write_text(json.dumps(dict(binarySHA256=digest, flags=FLAGS,
                                                      order=list(itertools.permutations(routes))), indent=2))
    sim('install', args.device, args.app)
    documents = Path(sim('get_app_container', args.device, bundle, 'data')) / 'Documents'
    observations = {route: [] for route in routes}
    with tempfile.TemporaryDirectory() as scratch:
        ocr = Path(scratch) / 'ocr'
        subprocess.run(['xcrun', 'swiftc', ROOT / 'tools/search-eval/attachment-extract.swift',
                        '-o', ocr], check=True)
        for group, order in enumerate(itertools.permutations(routes)):
            for index, route in enumerate(order):
                out = args.out / f'{group}-{index}-{route}'
                out.mkdir()
                ms = measure(args.device, bundle, documents, route, out, ocr)
                observations[route].append({'receipt': f'{out.name}/receipt.json', 'handoffMS': ms})
                (args.out / 'measurements.json').write_text(json.dumps(observations, indent=2) + '\n')
                print(f'{out.name} {ms:.2f} ms', flush=True)


if __name__ == '__main__':
    main()
