import contextlib
import importlib.util
import io
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch


TOOLS = Path(__file__).resolve().parents[1]
REVISION = 'a' * 40


class ReleaseRoutingTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        (self.root / 'Service').mkdir()
        self.env = dict(HOME=temporary.name, TMPDIR=temporary.name, BANANA_TESTFLIGHT_VERSION='1.2.3',
                        PATH=os.pathsep.join([str(self.root / 'bin'), str(Path(sys.executable).parent), '/usr/bin', '/bin']))
        for file in ('release/lib.sh', 'release/ship-beta.sh', 'release/ship-stable.sh', 'release/package-mac.sh', 'preflight.sh', 'testflight.sh'):
            target = self.root / 'tools' / file
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(TOOLS / file, target)
        self.write('notes', 'Test release')
        self.write('bin/git', '''case "$1" in
  rev-parse) echo ''' + REVISION + ''' ;;
  symbolic-ref|branch) echo main ;;
  ls-files) echo tree ;;
  status|fetch|diff|tag) ;;
  *) exit 5 ;;
esac''')
        self.write('tools/config.sh', '''
BUILD_JOBS=1
BANANA_SIM_PHONE=simulation
ASC_KEY_ID=test
ASC_ISSUER_ID=test
ASC_KEY_PATH="$PWD/notes"
BANANA_UPDATE_PUBLIC_KEY_BETA=test
BANANA_UPDATE_PUBLIC_KEY_STABLE=test
BANANA_DEVELOPER_ID_PROFILE_BETA=test
BANANA_DEVELOPER_ID_PROFILE_STABLE=test
BANANA_DEVELOPER_ID_IDENTITY_BETA=test
BANANA_DEVELOPER_ID_IDENTITY_STABLE=test
BANANA_SPARKLE_BIN=test
BANANA_SPARKLE_KEY_FILE_STABLE=test
BANANA_SPARKLE_KEY_ACCOUNT_BETA=test
banana_source_revision() { git rev-parse HEAD; }
banana_setting() {
  case "$1" in
    BANANA_BUNDLE_ID) echo org.example.banana ;;
    BANANA_SERVICE_HOST) echo api.plan.example ;;
    BANANA_SERVICE_HOST_BETA) echo beta.plan.example ;;
    DEVELOPMENT_TEAM) echo test ;;
  esac
}
banana_xcode() { echo "$*" >> archive-args; exit 18; }
''')
        self.write('tools/mac-distribution/release-plan.py', '''
import json, sys
def arg(name):
    return sys.argv[sys.argv.index("--"+name)+1]
with open(arg("out"), "x") as f:
    json.dump(dict(tag=arg("channel"), version=arg("build"), shortVersion=arg("version"),
                   baseURL="https://plan.example", sourceCommit="a"*40), f)
''')
        self.write('tools/release/approval.py', '''
import os, sys
with open("checks", "a") as output:
    print(*sys.argv[1:], file=output)
if os.getenv("REFUSE") in sys.argv:
    sys.exit(3)
''')
        self.write('tools/release/status.py', 'import os, sys\nprint(*sys.argv[1:], file=open("asked", "a"))\n'
                   'sys.exit(sys.argv[2] in os.getenv("CLOSED", "").split())')
        self.write('tools/mac-release-tests.py', 'import sys\nsys.exit(0)')
        self.write('tools/check-mac-package.py', 'import sys\nsys.exit(0)')
        self.write('tools/modules/fences.py', 'import sys\nsys.exit(0)')
        self.write('tools/check-release.sh', 'echo "$*" >> validated')
        self.write('bin/xcodegen', 'exit 0')
        self.write('bin/xcodebuild', '''while [ "$1" != -exportPath ]; do shift; done
echo "$2" >> exported
mkdir -p "$2"
touch "$2/Test.pkg"''')
        self.write('bin/xcrun', 'echo "$*" >> called; exit 8')
        self.write('bin/gh', 'exit 9')
        self.write('bin/curl', 'exit 9')
        (self.root / 'TestFlightExportOptions.plist').write_bytes(plistlib.dumps({}))

    def write(self, name, data):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(data if name.endswith('.py') else '#!/bin/sh\n' + data + '\n')
        path.chmod(0o755)

    def invoke(self, script, *args, expected=0):
        result = subprocess.run(['bash', 'tools/' + script, *args], cwd=self.root, env=self.env,
                                capture_output=True, text=True, timeout=20)
        self.assertEqual(result.returncode, expected, result.stdout + result.stderr)
        return result.stdout + result.stderr

    def ship(self, channel, *args, expected=0):
        return self.invoke('release/ship-' + channel + '.sh', '123', '--notes-file', 'notes',
                           '--version', '1.2.3', *args, expected=expected)

    def test_stable_and_app_store_default_to_the_project_version(self):
        (self.root / 'project.yml').write_text('    MARKETING_VERSION: "1.0.9"\n')
        output = self.invoke('release/ship-stable.sh', '123', '--notes-file', 'notes', '--dry-run')
        self.assertIn('Ship Stable 1.0.9 (123)', output)
        for channel in ('appstore', 'stable'):
            with self.subTest(channel=channel):
                preflight = self.invoke('preflight.sh', '--channel', channel, '--build', '123', '--dry-run')
                self.assertIn('version 1.0.9', preflight)

    def test_stable_checks_and_uploads_store_only_without_devices_or_public_group(self):
        output = self.ship('stable', '--dry-run')
        for platform in ('ios', 'mac'):
            for mode in ('check', 'prepare', 'upload'):
                self.assertIn(f'tools/testflight.sh {platform} 123 {mode} appstore', output)
        self.assertIn('tools/mac-release-tests.py verify', output)
        self.assertNotIn('Mac stable build', output)
        self.assertNotIn('stable:direct:', output)
        self.assertNotIn('LandingPage/publish', output)
        self.assertNotIn('notarize', output)
        self.assertIn('appstore-v1.2.3-123', output)
        self.assertNotIn('devices.py', output)
        self.assertNotIn('asc-public-beta.py', output)
        self.assertNotIn('asc-submit.py', output)
        self.assertNotIn('123 upload beta', output)
        self.assertFalse((self.root / 'called').exists())
        self.assertFalse((self.root / 'checks').exists())

    def test_legacy_public_flags_cannot_promote_stable(self):
        for flag in ('--testflight', '--public-beta', '--what-to-test', '--review-notes'):
            with self.subTest(flag=flag):
                self.assertIn('ship-beta.sh', self.ship('stable', flag, '--dry-run', expected=1))
        self.invoke('preflight.sh', '--channel', 'stable', '--testflight', '--dry-run', expected=1)

    def test_only_beta_can_opt_into_testflight_and_external_testing_is_separate(self):
        self.write('.build/preflight/01-clean-tree.log', 'retained')
        original = (self.root / '.build/preflight/01-clean-tree.log').read_bytes()
        for extra in ([], ['--testflight'], ['--public-beta', '--what-to-test', 'notes', '--review-notes', 'notes']):
            with self.subTest(extra=extra):
                output = self.ship('beta', '--dry-run', *extra)
                self.assertNotIn('devices.py run', output)
                self.assertIn('Mac beta build', output)
                self.assertNotIn('appstore', output)
                for platform in ('ios', 'mac'):
                    for mode in ('check', 'prepare', 'upload'):
                        self.assertEqual(f'tools/testflight.sh {platform} 123 {mode} beta' in output, bool(extra) and platform == 'ios')
                self.assertNotIn('beta:mac:123', output)
                self.assertNotIn('iOS Beta build', output)
                self.assertEqual('asc-public-beta.py' in output, '--public-beta' in extra)
        self.assertEqual((self.root / '.build/preflight/01-clean-tree.log').read_bytes(), original)
        self.assertFalse((self.root / 'called').exists())
        self.assertFalse((self.root / 'checks').exists())

    def test_a_mac_only_beta_checks_no_ios_build(self):
        self.assertNotIn('-scheme BananaBeta ', self.invoke('preflight.sh', '--build', '123', '--dry-run'))
        self.assertIn('-scheme BananaBeta ', self.invoke('preflight.sh', '--build', '123', '--ios', '--dry-run'))
        self.assertNotIn('-scheme BananaBeta ', self.ship('beta', '--dry-run'))
        self.assertIn('-scheme BananaBeta ', self.ship('beta', '--install-devices', '--dry-run'))

    def run_checks(self, mac_exit=0, *extra, mac_seconds=1):
        self.write('bin/xcrun', 'exit 0')
        self.write('tools/tests/test_nothing.py', 'import unittest\n\n\nclass Nothing(unittest.TestCase):\n    def test_nothing(self):\n        pass\n')
        timed = 'echo "begin $name" >> events; sleep 1; echo "end $name" >> events'
        configuration = 'config=""; prev=""; for a in "$@"; do [ "$prev" = -configuration ] && config=$a; prev=$a; done'
        self.write('tools/mac-distribution/build.sh', f'name=mac; {timed.replace("sleep 1", f"sleep {mac_seconds}")}; exit {mac_exit}')
        self.write('tools/simulator-run.sh', f'{configuration}; name=test-$config; {timed}; [ ! -e fail-$config ]')
        with open(self.root / 'tools/config.sh', 'a') as config:
            config.write(f'banana_xcode() {{ {configuration}; name=build-$config; {timed}; }}\n')
        (self.root / 'events').unlink(missing_ok=True)
        result = subprocess.run(['bash', 'tools/preflight.sh', '--build', '123', '--version', '1.2.3', '--skip', 'service', *extra],
                                cwd=self.root, env=self.env, capture_output=True, text=True, timeout=30)
        lines = (self.root / 'events').read_text().split('\n')
        return result.returncode, result.stdout + result.stderr, {line: i for i, line in enumerate(lines) if line}

    def test_the_ios_and_mac_beta_apps_build_side_by_side(self):
        with open(self.root / 'tools/config.sh', 'a') as config:
            config.write('banana_xcodebuild() { echo "begin ios-beta" >> events; sleep 1; echo "end ios-beta" >> events; }\n')
        code, output, at = self.run_checks(0, '--ios')
        self.assertEqual(code, 0, output)
        self.assertLess(at['begin ios-beta'], at['end mac'])
        self.assertLess(at['begin mac'], at['end ios-beta'])
        self.assertGreater(at['begin test-Release'], at['end ios-beta'])
        self.assertRegex(output, r'\nios-beta +ok ')

    def test_a_preflight_inside_a_release_runs_once_without_waiting_for_the_build_lock(self):
        lock = self.root / 'tools/agents/xcode-lock.sh'
        lock.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy(TOOLS / 'agents/xcode-lock.sh', lock)
        locks = self.root / 'locks'
        (locks / 'xcode.lock').mkdir(parents=True)
        (locks / 'xcode.lock' / 'owner').write_text(f'{os.getppid()} 09:00 an agent build\n')
        self.env.update(BANANA_LOCK_DIR=str(locks), BANANA_LOCK_POLL='0.1', BANANA_LOCKS_HELD='release')
        code, output, at = self.run_checks()
        self.assertEqual(code, 0, output)
        self.assertEqual(output.count('preflight: beta, build 123'), 1, output)
        self.assertNotIn('waiting for build', output)

    def test_the_testflight_archive_and_the_mac_app_build_side_by_side_from_one_generated_project(self):
        self.write('bin/xcodegen', 'echo generated >> events')
        self.write('tools/testflight.sh', 'echo "begin testflight-$3 ${BANANA_PROJECT_GENERATED:-0}" >> events; sleep 1; echo "end testflight-$3" >> events')
        code, output, at = self.run_checks(0, '--testflight')
        self.assertEqual(code, 0, output)
        self.assertLess(at['begin testflight-check 1'], at['end mac'])
        self.assertLess(at['begin mac'], at['end testflight-check'])
        self.assertNotIn('begin testflight-prepare 1', at)
        self.assertEqual((self.root / 'events').read_text().count('generated'), 1)
        shutil.rmtree(self.root / '.cache')
        code, output, at = self.run_checks(0, '--testflight', '--package', 'true')
        self.assertEqual(code, 0, output)
        self.assertGreater(at['begin testflight-prepare 1'], at['end testflight-check'])
        self.assertGreater(at['begin test-Release'], at['end testflight-prepare'])

    def test_packaging_starts_when_the_mac_app_is_checked_and_holds_up_no_test(self):
        self.write('tools/testflight.sh', 'echo "begin testflight-$3" >> events; sleep 4; echo "end testflight-$3" >> events')
        package = 'echo "begin package" >> events; sleep 7; echo "end package" >> events'
        code, output, at = self.run_checks(0, '--testflight', '--skip', 'service,ios-testflight-export', '--package', package)
        self.assertEqual(code, 0, output)
        self.assertGreater(at['begin package'], at['end mac'])
        self.assertLess(at['begin package'], at['end testflight-check'])
        self.assertLess(at['begin test-Release'], at['end package'])
        self.assertRegex(output, r'\npackage +ok ')
        self.assertFalse((self.root / '.build/preflight/mac-direct.result').exists())

    def test_packaging_that_fails_does_not_decide_the_preflight(self):
        package = 'echo "begin package" >> events; exit 3'
        code, output, at = self.run_checks(0, '--package', package)
        self.assertEqual(code, 0, output)
        self.assertRegex(output, r'\npackage +FAIL ')
        self.assertIn('PREFLIGHT PASSED', output)
        code, output, at = self.run_checks(4, '--package', package)
        self.assertEqual(code, 1, output)
        self.assertNotIn('begin package', at)

    def test_a_rerun_of_the_same_source_repeats_only_the_checks_that_failed(self):
        (self.root / 'fail-Release').touch()
        code, output, at = self.run_checks()
        self.assertEqual(code, 1, output)
        self.assertRegex(output, r'\nunit-optimized +FAIL ')
        (self.root / 'fail-Release').unlink()
        code, output, at = self.run_checks()
        self.assertEqual(code, 0, output)
        for repeated in ('mac', 'build-Release', 'test-Release'):
            self.assertIn('begin ' + repeated, at)
        for kept in ('build-Debug', 'test-Debug'):
            self.assertNotIn('begin ' + kept, at)
        for step in ('tools-tests', 'unit'):
            self.assertRegex(output, rf'\n{step} +passed')
        self.assertIn('PREFLIGHT PASSED', output)
        self.write('bin/git', self.git_script(status=' M App.swift'))
        code, output, at = self.run_checks(0, '--allow-dirty')
        self.assertIn('begin test-Debug', at)

    def git_script(self, status='', remote_tag=2, local_tag=False):
        return '''case "$1" in
  rev-parse) case "$*" in *refs/tags/*) exit ''' + ('0' if local_tag else '1') + ''' ;; esac; echo ''' + REVISION + ''' ;;
  symbolic-ref|branch) echo main ;;
  ls-files) echo tree ;;
  ls-remote) exit ''' + str(remote_tag) + ''' ;;
  status) printf '%s' "''' + status + '''" ;;
  fetch|diff|tag) ;;
  *) exit 5 ;;
esac'''

    def retained_plan(self, commit=REVISION):
        plan = self.root / 'private/releases/beta-123/plan.json'
        plan.parent.mkdir(parents=True, exist_ok=True)
        plan.write_text(json.dumps(dict(channel='beta', shortVersion='1.2.3', version='123', sourceCommit=commit,
                                        tag='mac-beta-v1.2.3-123', baseURL='https://plan.example')))
        return plan

    def test_a_missing_approval_stops_the_ship_before_anything_is_built(self):
        self.env['REFUSE'] = 'beta:direct:123'
        output = self.ship('beta', expected=1)
        self.assertIn('nothing was built', output)
        self.assertEqual((self.root / 'checks').read_text().splitlines(), ['require upload beta:direct:123 --bind-revision'])
        self.assertFalse((self.root / '.build/preflight').exists())
        self.assertFalse((self.root / 'archive-args').exists())

    def test_a_version_apple_has_closed_stops_the_ship_before_anything_is_built(self):
        self.env['CLOSED'] = 'ios'
        for channel, extra in (('beta', ['--testflight']), ('stable', [])):
            for mode in ([], ['--dry-run']):
                with self.subTest(channel=channel, mode=mode):
                    self.assertIn('nothing was built', self.ship(channel, *extra, *mode, expected=1))
        self.assertEqual(set((self.root / 'asked').read_text().splitlines()), {'--require-open ios 1.2.3'})
        self.assertFalse((self.root / '.build/preflight').exists())
        self.assertFalse((self.root / 'archive-args').exists())
        self.ship('beta', '--dry-run')

    def test_a_missing_stable_approval_stops_the_ship_before_anything_is_built(self):
        self.env['REFUSE'] = 'stable:direct:123'
        output = self.ship('stable', '--direct-mac', expected=1)
        self.assertIn('nothing was built', output)
        self.assertEqual((self.root / 'checks').read_text().splitlines(), [
            'require upload appstore:ios:123 --bind-revision', 'require upload appstore:mac:123 --bind-revision',
            'require upload stable:direct:123 --bind-revision'])
        self.assertFalse((self.root / '.build/preflight').exists())
        self.assertFalse((self.root / 'archive-args').exists())

    def test_a_held_mac_app_store_ships_ios_and_the_direct_mac_app_only(self):
        output = self.ship('stable', '--direct-mac', '--hold-mac-app-store', '--dry-run')
        self.assertIn('the Mac App Store waits', output)
        for mode in ('check', 'prepare', 'upload'):
            self.assertIn(f'tools/testflight.sh ios 123 {mode} appstore', output)
            self.assertNotIn(f'tools/testflight.sh mac 123 {mode} appstore', output)
        self.assertNotIn('mac-release-tests.py verify', output)
        self.assertNotIn('appstore:mac:123', output)
        self.assertIn('require upload appstore:ios:123 --bind-revision', output)
        self.assertIn('Mac stable build', output)
        self.assertIn('require upload stable:direct:123 --bind-revision', output)

    def test_stable_notarizes_the_mac_app_beside_the_unit_tests(self):
        output = self.ship('stable', '--direct-mac', '--dry-run')
        self.assertIn('packaging once the Mac app is checked', output)
        self.assertLess(output.index('package and notarize'), output.index('upload App Store ios'))

    def test_a_stable_rerun_sends_apple_only_the_builds_it_does_not_have(self):
        plan = self.root / 'private/releases/stable-123/plan.json'
        plan.parent.mkdir(parents=True)
        plan.write_text(json.dumps(dict(channel='stable', shortVersion='1.2.3', version='123', sourceCommit=REVISION,
                                        tag='mac-v1.2.3-123', baseURL='https://plan.example')))
        receipt = self.root / '.build/ios-appstore/build-123.json'
        receipt.parent.mkdir(parents=True)
        receipt.write_text(json.dumps(dict(platform='ios', build='123', revision=REVISION, action='upload')))
        self.write('tools/testflight.sh', 'echo "$*" >> calls')
        output = self.ship('stable', '--direct-mac', '--skip-preflight', expected=1)
        self.assertIn('resuming the release', output)
        self.assertIn('App Store ios already has build 123 of this commit', output)
        self.assertEqual((self.root / 'calls').read_text().splitlines(), [
            'mac 123 prepare appstore', 'mac 123 upload appstore'])
        receipt.write_text(json.dumps(dict(platform='ios', build='123', revision='b' * 40, action='upload')))
        (self.root / 'calls').unlink()
        self.ship('stable', '--direct-mac', '--skip-preflight', expected=1)
        self.assertEqual((self.root / 'calls').read_text().splitlines()[:2], [
            'ios 123 prepare appstore', 'mac 123 prepare appstore'])

    def test_a_rerun_skips_what_already_reached_apple_github_and_the_site(self):
        self.retained_plan()
        package = self.root / 'private/releases/beta-123/package'
        package.mkdir(parents=True)
        (package / 'Banana.dmg').write_bytes(b'installer')
        (package / 'Banana.dmg.sha256').write_text('sum')
        import hashlib
        (package / 'release.json').write_text(json.dumps(dict(version='123', shortVersion='1.2.3', sourceCommit=REVISION,
                                              notarized=True, sha256=hashlib.sha256(b'installer').hexdigest())))
        self.write('bin/gh', 'echo "$*" >> gh-calls; case "$*" in "release view"*) echo published ;; *) exit 9 ;; esac')
        self.write('bin/curl', 'echo \'sparkle:version="123"\'')
        output = self.ship('beta', '--skip-preflight')
        self.assertIn('resuming the release', output)
        self.assertIn('already holds the notarized installer of 123', output)
        self.assertIn('mac-beta-v1.2.3-123 is already published', output)
        self.assertIn('already offers 123', output)
        self.assertFalse((self.root / 'checks').exists())
        self.assertNotIn('release edit', (self.root / 'gh-calls').read_text())
        (package / 'Banana.dmg').write_bytes(b'changed')
        output = self.ship('beta', '--skip-preflight', expected=1)
        self.assertIn('Mac build failed', output)

    def test_a_slow_device_install_does_not_hold_up_the_mac_release(self):
        self.retained_plan()
        package = self.root / 'private/releases/beta-123/package'
        package.mkdir(parents=True)
        (package / 'Banana.dmg').write_bytes(b'installer')
        (package / 'Banana.dmg.sha256').write_text('sum')
        import hashlib
        (package / 'release.json').write_text(json.dumps(dict(version='123', shortVersion='1.2.3', sourceCommit=REVISION,
                                              notarized=True, sha256=hashlib.sha256(b'installer').hexdigest())))
        app = self.root / '.build/ios-beta/Build/Products/Release-iphoneos/Banana Beta.app'
        app.mkdir(parents=True)
        (app / 'Info.plist').write_bytes(plistlib.dumps(dict(BananaSourceCommit=REVISION, CFBundleVersion='123',
                                                             BananaReleaseChannel='beta', CFBundleIdentifier='org.example.banana.beta')))
        with open(self.root / 'tools/config.sh', 'a') as config:
            config.write('banana_xcodebuild() { :; }\n')
        self.write('bin/codesign', 'exit 0')
        self.write('tools/release/devices.py', 'import sys, time\nif sys.argv[1] == "cancel": sys.exit(0)\nopen("events", "a").write("begin devices\\n")\ntime.sleep(3)\n'
                   'open("events", "a").write("end devices\\n")\n')
        self.write('bin/gh', 'echo "gh $1" >> events; case "$*" in "release view"*) echo published ;; *) exit 9 ;; esac')
        self.write('bin/curl', 'echo \'sparkle:version="123"\'')
        self.write('tools/agents/xcode-lock.sh', 'echo "lock $1 $2 held=${BANANA_LOCKS_HELD:-}" >> events')
        output = self.ship('beta', '--skip-preflight', '--install-devices')
        events = (self.root / 'events').read_text().splitlines()
        self.assertLess(events.index('begin devices'), events.index('gh release'))
        self.assertLess(events.index('gh release'), events.index('end devices'))
        take = next(i for i, line in enumerate(events) if line.startswith('lock --take release'))
        drop = next(i for i, line in enumerate(events) if line.startswith('lock --drop release'))
        self.assertLess(take, events.index('gh release'))
        self.assertLess(events.index('gh release'), drop)
        self.assertLess(drop, events.index('end devices'))
        self.assertRegex(output, r'iOS Beta install result +ok')
        self.assertIn('Beta 1.2.3 (123) shipped', output)

    def test_a_plan_whose_build_was_never_tagged_gives_way_to_the_new_commit(self):
        for remote_tag, local_tag, replaced in ((2, False, True), (0, False, False), (2, True, False), (128, False, False)):
            with self.subTest(remote_tag=remote_tag, local_tag=local_tag):
                plan = self.retained_plan('b' * 40)
                self.write('bin/git', self.git_script(remote_tag=remote_tag, local_tag=local_tag))
                output = self.ship('beta', '--skip-preflight', expected=1)
                self.assertEqual('replacing the plan of bbbbbbbb' in output, replaced, output)
                self.assertEqual(json.loads(plan.read_text())['sourceCommit'] == REVISION, replaced)
                self.assertEqual('retained plan does not match' in output, not replaced)
                plan.unlink()

    def mac_archive(self, folder, build='123'):
        app = self.root / folder / 'Products/Applications/Banana Beta.app/Contents/Info.plist'
        app.parent.mkdir(parents=True, exist_ok=True)
        app.write_bytes(plistlib.dumps(dict(BananaSourceCommit=REVISION, CFBundleShortVersionString='1.2.3',
                                            CFBundleVersion=build, SUFeedURL='https://plan.example/appcast.xml',
                                            SUPublicEDKey='key')))
        (self.root / folder / 'Info.plist').write_bytes(plistlib.dumps(dict(ApplicationProperties=dict(
            Team='team', CFBundleIdentifier='org.example.banana.beta'))))

    def mac_build(self, mode):
        shutil.copy(TOOLS / 'mac-distribution/build.sh', self.root / 'tools/mac-distribution/build.sh')
        self.write('tools/mac-distribution/preserve_symbols.py', 'import sys\nsys.exit(0)')
        self.write('tools/mac-distribution/release-plan.py', f'print("{REVISION} 1.2.3 123")')
        (self.root / 'archive-args').unlink(missing_ok=True)
        (self.root / 'validated').unlink(missing_ok=True)
        env = dict(self.env, BANANA_DISTRIBUTION_CHANNEL='beta', BANANA_UPDATE_FEED_URL='https://plan.example/appcast.xml',
                   BANANA_UPDATE_PUBLIC_KEY='key', BANANA_DEVELOPER_ID_PROFILE='profile', BANANA_DEVELOPER_ID_IDENTITY='identity',
                   BANANA_CHECK_BUILD='123', BANANA_CHECK_VERSION='1.2.3', BANANA_RELEASE_PLAN=str(self.retained_plan()))
        return subprocess.run(['bash', 'tools/mac-distribution/build.sh', mode], cwd=self.root, env=env,
                              capture_output=True, text=True, timeout=20)

    def test_an_archive_of_this_commit_and_build_is_checked_and_shipped_without_compiling_again(self):
        checked, shipped = '.build/mac-distribution/check-beta/Banana.xcarchive', '.build/mac-distribution/Banana.xcarchive'
        self.mac_archive(checked)
        result = self.mac_build('check')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse((self.root / 'archive-args').exists())
        self.assertIn(checked, (self.root / 'validated').read_text())
        result = self.mac_build('release')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse((self.root / checked).exists())
        self.assertIn(shipped, (self.root / 'validated').read_text())
        for mode in ('check', 'release'):
            with self.subTest(mode=mode):
                result = self.mac_build(mode)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertFalse((self.root / 'archive-args').exists())
                self.assertIn(shipped, (self.root / 'validated').read_text())
        self.mac_archive(shipped, build='122')
        self.assertNotEqual(self.mac_build('check').returncode, 0)
        self.assertIn('archive', (self.root / 'archive-args').read_text())

    def test_the_debug_tests_start_beside_the_builds_and_the_optimized_tests_run_alone_after_them(self):
        code, output, at = self.run_checks(mac_seconds=4)
        self.assertEqual(code, 0, output)
        self.assertLess(at['begin build-Release'], at['end mac'])
        self.assertLess(at['begin build-Debug'], at['end mac'])
        self.assertLess(at['begin mac'], at['end build-Release'])
        self.assertGreater(at['begin test-Debug'], at['end build-Debug'])
        self.assertLess(at['end test-Debug'], at['end mac'])
        builds = max(at[name] for name in ('end mac', 'end build-Debug', 'end build-Release'))
        self.assertGreater(at['begin test-Release'], builds)
        self.assertGreater(at['begin test-Release'], at['end test-Debug'])
        for step in ('tools-tests', 'mac-beta', 'unit-build', 'unit', 'unit-optimized-build', 'unit-optimized'):
            self.assertRegex(output, rf'\n{step} +ok ')
        self.assertIn('PREFLIGHT PASSED', output)

    def test_a_check_that_fails_beside_the_others_fails_the_preflight(self):
        code, output, at = self.run_checks(mac_exit=4)
        self.assertEqual(code, 1, output)
        self.assertRegex(output, r'\nmac-beta +FAIL ')
        self.assertIn('end test-Release', at)
        self.assertIn('PREFLIGHT FAILED', output)

    def preflight_record(self, ios):
        import hashlib
        record = self.root / '.cache/banana/preflight' / ('beta-' + hashlib.sha256(b'tree\n').hexdigest()[:40])
        record.parent.mkdir(parents=True, exist_ok=True)
        record.write_text(f'commit={REVISION}\nios={ios}\nat=2026-01-01 09:00\n')

    def reuse(self, *args):
        result = subprocess.run(['bash', 'tools/preflight.sh', '--build', '123', '--reuse', *args], cwd=self.root,
                                env=self.env, capture_output=True, text=True, timeout=20)
        return result.returncode, result.stdout + result.stderr

    def test_checks_that_passed_for_this_source_are_not_run_again(self):
        code, output = self.reuse()
        self.assertNotEqual(code, 0, output)
        self.assertNotIn('already passed', output)
        (self.root / 'archive-args').unlink(missing_ok=True)
        self.preflight_record(ios=0)
        code, output = self.reuse()
        self.assertEqual(code, 0, output)
        self.assertIn('already passed for this source (2026-01-01 09:00, commit aaaaaaaa)', output)
        self.assertFalse((self.root / 'archive-args').exists())

    def test_a_pass_without_the_ios_build_does_not_stand_in_for_one_with_it(self):
        self.preflight_record(ios=0)
        code, output = self.reuse('--ios')
        self.assertNotIn('already passed', output)
        self.preflight_record(ios=1)
        self.assertEqual(self.reuse('--ios')[0], 0)

    def test_a_filtered_or_partial_run_neither_uses_nor_is_a_recorded_pass(self):
        self.preflight_record(ios=1)
        for extra in (['MailTests'], ['--skip', 'unit'], ['--allow-dirty'], ['--testflight']):
            with self.subTest(extra=extra):
                self.assertNotIn('already passed', self.reuse(*extra)[1])

    def test_the_source_fingerprint_follows_the_source_and_ignores_what_a_release_commits(self):
        repo = self.root / 'repo'
        (repo / 'LandingPage/site/updates/mac-beta').mkdir(parents=True)
        (repo / 'App.swift').write_text('one')
        (repo / 'LandingPage/site/updates/mac-beta/appcast.xml').write_text('228')
        (repo / 'LandingPage/site/index.html').write_text('home')
        env = dict(os.environ, HOME=str(self.root), GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_SYSTEM=os.devnull)
        def git(*args):
            subprocess.run(['git', '-c', 'user.name=t', '-c', 'user.email=t@plan.example', *args], cwd=repo, env=env,
                           check=True, capture_output=True)
        def fingerprint():
            script = f'cd {repo} && die() {{ echo "$*" >&2; exit 1; }} && eval "$(sed -n \'/^source_fingerprint()/,/^}}/p\' {TOOLS}/release/lib.sh)" && source_fingerprint'
            result = subprocess.run(['bash', '-c', script], env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertRegex(result.stdout.strip(), '^[0-9a-f]{40}$')
            return result.stdout.strip()
        def commit():
            git('add', '-A'); git('commit', '-q', '-m', 'c')
        git('init', '-q'); commit()
        first = fingerprint()
        (repo / 'LandingPage/site/updates/mac-beta/appcast.xml').write_text('229'); commit()
        self.assertEqual(fingerprint(), first)
        (repo / 'LandingPage/site/index.html').write_text('new home'); commit()
        second = fingerprint()
        self.assertNotEqual(second, first)
        (repo / 'App.swift').write_text('two'); commit()
        self.assertNotEqual(fingerprint(), second)

    def test_the_installer_is_sent_to_the_notary_once(self):
        package = (TOOLS / 'mac-distribution/package.py').read_text()
        self.assertEqual(package.count("'notarytool', 'submit'"), 1)
        self.assertIn("'notarytool', 'submit', dmg", package)

    def test_both_uploads_need_approval_before_the_first_upload(self):
        self.write('tools/testflight.sh', 'echo "$*" >> calls')
        self.env['REFUSE'] = 'appstore:mac:123'
        self.ship('stable', '--direct-mac', '--skip-preflight', expected=1)
        self.assertEqual((self.root / 'calls').read_text().splitlines(),
                         ['ios 123 prepare appstore', 'mac 123 prepare appstore'])
        self.assertEqual((self.root / 'checks').read_text().splitlines(),
                         ['require upload appstore:ios:123 --bind-revision', 'require upload appstore:mac:123 --bind-revision'])

    def test_beta_and_stable_approvals_are_separate(self):
        for channel, flavour in [('beta', 'beta'), ('stable', 'appstore')]:
            extra = ['--testflight'] if channel == 'beta' else ['--direct-mac']
            output = self.ship(channel, '--dry-run', *extra)
            self.assertIn(f'require upload {channel}:direct:123 --bind-revision', output)
            self.assertIn(f'consume upload {channel}:direct:123', output)
            for platform in (('ios',) if channel == 'beta' else ('ios', 'mac')):
                self.assertIn(f'require upload {flavour}:{platform}:123 --bind-revision', output)

    def test_device_install_is_explicit_and_precedes_the_site_commit(self):
        for channel in ('stable', 'beta'):
            output = self.ship(channel, '--install-devices', '--dry-run', *(['--direct-mac'] if channel == 'stable' else []))
            self.assertLess(output.index('devices.py run'), output.index('git commit'))

    def test_stale_plan_stops_before_any_upload_and_is_retained(self):
        plan = self.root / 'private/releases/stable-123/plan.json'
        plan.parent.mkdir(parents=True)
        original = json.dumps(dict(channel='stable', shortVersion='1.2.3', version='123', sourceCommit='b' * 40))
        plan.write_text(original)
        output = self.ship('stable', '--direct-mac', '--skip-preflight', expected=1)
        self.assertIn('retained plan does not match', output)
        self.assertEqual(plan.read_text(), original)
        self.assertFalse((self.root / 'checks').exists())

    def test_mac_beta_is_never_archived_or_uploaded_through_testflight(self):
        for mode in ('check', 'prepare', 'upload'):
            for channel in ('testflight', 'beta'):
                result = self.invoke('testflight.sh', 'mac', '123', mode, channel, expected=2)
                self.assertIn('direct download', result)
        for path in ('archive-args', 'checks', 'called', 'exported'):
            self.assertFalse((self.root / path).exists())

    def test_mac_app_store_package_must_pass_before_transport(self):
        archive = self.root / '.build/mac-appstore/Banana-123.xcarchive'
        info = archive / 'Products/Applications/Test.app/Contents/Info.plist'
        info.parent.mkdir(parents=True)
        info.write_bytes(plistlib.dumps(dict(BananaSourceCommit=REVISION, CFBundleVersion='123',
                                         BananaReleaseChannel='appstore', CFBundleIdentifier='org.example.banana',
                                         CFBundleShortVersionString='1.2.3', BananaServiceHost='api.plan.example')))
        self.write('tools/check-mac-package.py', 'import sys\nsys.exit(19)')
        self.invoke('testflight.sh', 'mac', '123', 'upload', 'appstore', expected=19)
        self.assertFalse((self.root / 'called').exists())
        self.assertIn('mac-appstore/Banana-123.xcarchive', (self.root / 'validated').read_text())
        self.assertEqual((self.root / 'checks').read_text().splitlines(), ['require upload appstore:mac:123 --bind-revision'])

    def test_upload_receipt_distinguishes_the_two_ios_channels_on_the_same_app(self):
        for channel, flavour, folder, host in [('testflight', 'beta', 'beta', 'beta'), ('appstore', 'appstore', 'stable', 'api')]:
            path = self.root / f'.build/ios-{channel}/Banana-123.xcarchive/Products/Applications/Test.app/Info.plist'
            path.parent.mkdir(parents=True)
            path.write_bytes(plistlib.dumps(dict(BananaSourceCommit=REVISION, CFBundleVersion='123',
                                             BananaReleaseChannel=channel, CFBundleIdentifier='org.example.banana',
                                             CFBundleShortVersionString='1.2.3', BananaServiceHost=host + '.plan.example')))
            receipt = self.root / f'private/releases/{folder}-123/ios-upload.json'
            self.invoke('testflight.sh', 'ios', '123', 'prepare', flavour)
            self.assertFalse(receipt.exists())
            self.invoke('testflight.sh', 'ios', '123', 'upload', flavour)
            self.assertEqual(json.loads(receipt.read_text()), dict(action='upload', version='1.2.3', revision=REVISION,
                             build='123', platform='ios', channel=channel, bundle='org.example.banana',
                             environment='beta' if channel == 'testflight' else 'production'))

    def test_scheme_selection_and_email_flag(self):
        for platform, scheme in [('ios', 'Banana'), ('mac', 'BananaMac')]:
            for flavour in (([], ['beta'], ['stable'], ['appstore']) if platform == 'ios' else (['stable'], ['appstore'])):
                store = flavour in (['stable'], ['appstore'])
                with self.subTest(platform=platform, flavour=flavour):
                    self.invoke('testflight.sh', platform, '123', 'check', *flavour, expected=18)
                    invocation = (self.root / 'archive-args').read_text().splitlines()[-1]
                    self.assertIn('-scheme ' + scheme + ('AppStore' if store else 'Beta') +
                                  ' -configuration ' + ('AppStore' if store else 'TestFlight'), invocation)
                    self.assertIn('BANANA_LOCAL_EMAIL=YES', invocation)
                    self.assertIn('MARKETING_VERSION=1.2.3', invocation)

    def test_a_check_archive_of_another_commit_is_rebuilt_instead_of_failing_the_check(self):
        archive = self.root / '.build/ios-testflight-check/Banana-123.xcarchive'
        info = archive / 'Products/Applications/Test.app/Info.plist'
        info.parent.mkdir(parents=True)
        identity = dict(BananaSourceCommit=REVISION, CFBundleVersion='123', BananaReleaseChannel='testflight',
                        CFBundleIdentifier='org.example.banana', CFBundleShortVersionString='1.2.3',
                        BananaServiceHost='beta.plan.example')
        info.write_bytes(plistlib.dumps(identity))
        self.invoke('testflight.sh', 'ios', '123', 'check')
        self.assertFalse((self.root / 'archive-args').exists())
        info.write_bytes(plistlib.dumps({**identity, 'CFBundleIdentifier': 'org.example.banana.beta'}))
        self.invoke('testflight.sh', 'ios', '123', 'check', expected=1)
        self.assertTrue(archive.exists())
        self.assertFalse((self.root / 'archive-args').exists())
        info.write_bytes(plistlib.dumps({**identity, 'BananaSourceCommit': 'b' * 40}))
        self.assertIn('Replacing the check archive', self.invoke('testflight.sh', 'ios', '123', 'check', expected=18))
        self.assertFalse(archive.exists())
        self.assertIn('archive', (self.root / 'archive-args').read_text())

    def test_testflight_rejects_production_then_adopts_and_reuses_beta(self):
        archive = self.root / '.build/ios-testflight-check/Banana-123.xcarchive'
        info = archive / 'Products/Applications/Test.app/Info.plist'
        info.parent.mkdir(parents=True)
        identity = dict(BananaSourceCommit=REVISION, CFBundleVersion='123', BananaReleaseChannel='testflight',
                        CFBundleIdentifier='org.example.banana', CFBundleShortVersionString='1.2.3',
                        BananaServiceHost='beta.plan.example')
        for field, wrong in [('CFBundleIdentifier', 'org.example.banana.beta'), ('BananaServiceHost', 'api.plan.example'),
                             ('BananaReleaseChannel', 'appstore'), ('BananaSourceCommit', 'b' * 40),
                             ('CFBundleShortVersionString', '1.2.2')]:
            with self.subTest(field=field):
                info.write_bytes(plistlib.dumps({**identity, field: wrong}))
                self.invoke('testflight.sh', 'ios', '123', 'prepare', expected=1)
                self.assertTrue(info.exists())
                self.assertFalse((self.root / 'exported').exists())
        info.write_bytes(plistlib.dumps(identity))
        self.invoke('testflight.sh', 'ios', '123', 'check')
        self.invoke('testflight.sh', 'ios', '123', 'prepare')
        self.invoke('testflight.sh', 'ios', '123', 'prepare')
        self.assertEqual((self.root / 'exported').read_text().splitlines(), ['.build/ios-testflight/prepare-123'])
        receipt = json.loads((self.root / '.build/ios-testflight/build-123.json').read_text())
        self.assertEqual(receipt['environment'], 'beta')
        self.assertEqual(receipt['channel'], 'testflight')
        receipt['channel'] = 'appstore'
        (self.root / '.build/ios-testflight/build-123.json').write_text(json.dumps(receipt))
        self.invoke('testflight.sh', 'ios', '123', 'prepare', expected=1)
        self.assertEqual((self.root / 'exported').read_text().splitlines(), ['.build/ios-testflight/prepare-123'])
        self.assertFalse(archive.exists())
        self.assertFalse((self.root / 'archive-args').exists())


class StoreSubmissionTests(unittest.TestCase):
    def test_approval_consumed_only_after_successful_apply(self):
        spec = importlib.util.spec_from_file_location('asc_submit', TOOLS / 'asc-submit.py')
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        for attach in (False, True):
            for apply, valid in ((False, True), (True, True), (True, False)):
                with self.subTest(attach=attach, apply=apply, valid=valid):
                    owner = Mock()
                    apple = Mock()
                    apple.get.return_value = {'data': [{'id': 'app'}]}
                    flags = ['--attach'] if attach else []
                    if apply:
                        flags.append('--apply')
                    draft = dict(id='draft', build=None, attributes=dict(platform='IOS', versionString='1.2.3',
                                 releaseType='MANUAL', appVersionState='PREPARE_FOR_SUBMISSION'))
                    build = dict(id='candidate', platform='IOS', state='VALID', version='1.2.3', expired=False)
                    with patch.object(module, 'asc_module', return_value=apple), \
                         patch.object(module, 'owner_approval', return_value=owner), \
                         patch.object(module, 'versions_in_preparation', return_value=[draft]), \
                         patch.object(module, 'review_submissions', return_value=[]), \
                         patch.object(module, 'builds_numbered', return_value=[build]), \
                         patch.object(module, 'submit', return_value=valid) as submit, \
                         patch.object(module, 'send', return_value={} if valid else {'error': 500}) as send, \
                         patch.object(sys, 'argv', ['asc-submit.py', '123', '--platform', 'IOS', *flags]), \
                         contextlib.redirect_stdout(io.StringIO()), self.assertRaises(SystemExit) as result:
                        module.main()
                    self.assertEqual(result.exception.code, 0 if valid else 1)
                    self.assertEqual(submit.called, not attach)
                    self.assertEqual(send.called, attach and apply)
                    if apply and valid:
                        owner.consume.assert_called_once_with('submit', '123')
                    else:
                        owner.consume.assert_not_called()
