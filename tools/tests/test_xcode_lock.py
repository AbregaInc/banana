import os
import shutil
import signal
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / 'agents' / 'xcode-lock.sh'


class XcodeLockReleaseTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix='xcode-lock-'))
        self.locks = self.tmp / 'locks'
        self.bin = self.tmp / 'bin'
        self.bin.mkdir()
        self.script = self.bin / 'xcode-lock.sh'
        shutil.copy(SCRIPT, self.script)
        self.sleepers = []

    def tearDown(self):
        for process in self.sleepers:
            self.stop(process)
        shutil.rmtree(self.tmp, ignore_errors=True)

    @staticmethod
    def stop(process):
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            process.kill()
        process.communicate()

    def env(self, **extra):
        env = {k: v for k, v in os.environ.items() if not k.startswith('BANANA_')}
        env.update(BANANA_LOCK_DIR=str(self.locks), BANANA_LOCK_POLL='0.1')
        env.update(extra)
        return env

    def sleeper(self):
        process = subprocess.Popen(['sleep', '60'], start_new_session=True)
        self.sleepers.append(process)
        return process.pid

    def lock(self, *args, **env):
        return subprocess.Popen([str(self.script), *args], cwd=self.tmp, env=self.env(**env),
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, start_new_session=True)

    def finishes(self, process, within=5):
        try:
            out, err = process.communicate(timeout=within)
        except subprocess.TimeoutExpired:
            self.stop(process)
            self.fail('the lock did not let the command run')
        self.assertEqual(process.returncode, 0, err)
        return out, err

    def waits(self, process, reason, within=1.5):
        time.sleep(within)
        self.assertIsNone(process.poll(), 'the command ran instead of waiting')
        os.killpg(process.pid, signal.SIGKILL)
        _, err = process.communicate()
        self.assertIn(reason, err)

    def take_release(self, holder):
        self.finishes(self.lock('--take', 'release', str(holder), 'ship-beta 900'))

    def hold_build(self):
        process = self.lock('-l', 'build', 'sleep', '60')
        self.sleepers.append(process)
        deadline = time.time() + 5
        while not (self.locks / 'xcode.lock' / 'child').exists():
            self.assertLess(time.time(), deadline, 'the agent build never took the lock')
            time.sleep(0.05)

    def test_new_agent_builds_wait_for_a_running_release(self):
        self.take_release(self.sleeper())
        self.waits(self.lock('-l', 'build', 'true'), 'waiting for the release')

    def test_release_builds_run_beside_an_agent_build_already_running(self):
        self.hold_build()
        out, _ = self.finishes(self.lock('-l', 'build', 'echo', 'built', BANANA_LOCKS_HELD='release'))
        self.assertIn('built', out)

    def test_quiet_release_step_waits_for_running_agent_builds(self):
        self.hold_build()
        self.waits(self.lock('-l', 'build', 'true', BANANA_LOCKS_HELD='release', BANANA_RELEASE_QUIET='1'),
                   'waiting for build')

    def test_new_agent_simulator_runs_wait_for_a_running_release(self):
        self.take_release(self.sleeper())
        self.waits(self.lock('-l', 'sim-phone', 'true'), 'waiting for the release')

    def test_release_simulator_runs_take_the_simulator(self):
        self.take_release(self.sleeper())
        self.finishes(self.lock('-l', 'sim-phone', 'true', BANANA_LOCKS_HELD='release'))

    def test_dropping_the_release_lets_agent_builds_start(self):
        holder = self.sleeper()
        self.take_release(holder)
        self.finishes(self.lock('--drop', 'release', str(holder)))
        self.finishes(self.lock('-l', 'build', 'true'))

    def test_only_the_holder_can_drop_the_release(self):
        holder = self.sleeper()
        self.take_release(holder)
        self.finishes(self.lock('--drop', 'release', str(self.sleeper())))
        self.waits(self.lock('-l', 'build', 'true'), 'waiting for the release')

    def test_a_release_that_died_does_not_block_agent_builds(self):
        gone = subprocess.Popen(['true'])
        gone.wait()
        self.take_release(gone.pid)
        self.finishes(self.lock('-l', 'build', 'true'))

    def test_a_second_release_waits_for_the_first(self):
        self.take_release(self.sleeper())
        self.waits(self.lock('--take', 'release', str(self.sleeper()), 'ship-beta 901'), 'waiting for release')


if __name__ == '__main__':
    unittest.main()
