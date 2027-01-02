import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest


DEVICES = Path(__file__).resolve().parents[1] / 'release/devices.py'


class ReleaseDeviceTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.retries = self.root / 'retries'
        self.installed = self.root / 'installed'
        (self.root / 'bin').mkdir()
        xcrun = self.root / 'bin/xcrun'
        xcrun.write_text(f'#!/bin/sh\nwhile [ "$1" != --json-output ]; do shift; done\ncp "{self.root}/devices.json" "$2"\n')
        xcrun.chmod(0o755)
        self.env = {**os.environ, 'PATH': f'{self.root}/bin:/usr/bin:/bin', 'BANANA_DEVICE_RETRIES': str(self.retries),
                    'BANANA_RELEASE_PHONE_MODEL': '', 'BANANA_RELEASE_PAD_MODEL': ''}
        self.addCleanup(self.devices, 'cancel', 'phone', 'ipad')

    def connect(self, **tunnels):
        kinds = {'phone': 'iPhone', 'ipad': 'iPad'}
        listed = [{'identifier': role, 'hardwareProperties': {'reality': 'physical', 'deviceType': kinds[role], 'productType': role},
                   'connectionProperties': {'pairingState': 'paired', 'tunnelState': tunnel}} for role, tunnel in tunnels.items()]
        staged = self.root / 'devices.staged'
        staged.write_text(json.dumps({'result': {'devices': listed}}))
        staged.replace(self.root / 'devices.json')

    def devices(self, *args):
        return subprocess.run([sys.executable, str(DEVICES), *args], env=self.env, capture_output=True, text=True, timeout=20)

    def install(self, *options):
        return self.devices('run', 'phone', 'ipad', '--wait', '0', '--poll', '1', '--log', str(self.root / 'log'), *options,
                            '--', 'sh', '-c', f'echo "$1" >> "{self.installed}"', '_', '{id}')

    def received(self):
        return sorted(self.installed.read_text().split()) if self.installed.exists() else []

    def test_every_reachable_device_gets_it(self):
        self.connect(phone='connected', ipad='disconnected')
        result = self.install('--later', '1')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.received(), ['ipad', 'phone'])
        self.assertFalse(self.retries.exists())

    def test_an_unreachable_device_is_left_to_a_background_retry(self):
        self.connect(phone='connected', ipad='unavailable')
        started = time.monotonic()
        result = self.install('--later', '1')
        self.assertLess(time.monotonic() - started, 10)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn('later  ipad', result.stdout)
        self.assertEqual(self.received(), ['phone'])
        os.kill(int((self.retries / 'ipad').read_text()), 0)
        self.assertIn('stopped the background retry for ipad', self.devices('cancel', 'phone', 'ipad').stdout)
        self.assertFalse((self.retries / 'ipad').exists())

    def test_the_background_retry_installs_once_the_device_returns(self):
        self.env['BANANA_DEVICE_RETRY_POLL'] = '1'
        self.connect(phone='connected', ipad='unavailable')
        self.install('--later', '1')
        self.connect(phone='connected', ipad='connected')
        deadline = time.monotonic() + 15
        while self.received() != ['ipad', 'phone'] and time.monotonic() < deadline:
            time.sleep(0.2)
        self.assertEqual(self.received(), ['ipad', 'phone'])

    def test_without_a_background_retry_an_unreachable_device_fails(self):
        self.connect(phone='connected', ipad='unavailable')
        result = self.install()
        self.assertEqual(result.returncode, 1)
        self.assertIn('unreachable ipad', result.stdout)

    def test_a_refused_install_is_a_failure_and_is_not_retried(self):
        self.connect(phone='connected')
        result = self.devices('run', 'phone', '--wait', '0', '--later', '1', '--', 'sh', '-c', 'echo bad signature; exit 1')
        self.assertEqual(result.returncode, 1)
        self.assertIn('FAILED phone', result.stdout)
        self.assertFalse(self.retries.exists())

    def test_cancel_leaves_a_process_that_took_over_the_number(self):
        other = subprocess.Popen(['sleep', '30'], start_new_session=True)
        self.addCleanup(other.wait)
        self.addCleanup(other.kill)
        self.retries.mkdir()
        (self.retries / 'phone').write_text(str(other.pid))
        self.assertEqual(self.devices('cancel', 'phone').stdout, '')
        self.assertIsNone(other.poll())


if __name__ == '__main__':
    unittest.main()
