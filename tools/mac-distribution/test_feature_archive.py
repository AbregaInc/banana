"""Exercise the release guard on actual Mach-O fixtures, including nested identities."""
import pathlib
import plistlib
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]


class FeatureArchiveTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.scratch = tempfile.TemporaryDirectory()
        cls.root = pathlib.Path(cls.scratch.name)
        source = cls.root / 'fixture.c'
        source.write_text('const char *scope = "gmail.googleapis.com"; int main(void) { return scope[0]; }')
        cls.binary = cls.root / 'fixture'
        subprocess.run(['xcrun', 'clang', '-arch', 'arm64', str(source), '-o', str(cls.binary)], check=True, capture_output=True)
        wa_source = cls.root / 'wa_fixture.c'
        wa_source.write_text('const char *scope = "MacWhatsAppAccount"; int main(void) { return scope[0]; }')
        cls.wa_binary = cls.root / 'wa_fixture'
        subprocess.run(['xcrun', 'clang', '-arch', 'arm64', str(wa_source), '-o', str(cls.wa_binary)], check=True, capture_output=True)
        voice_source = cls.root / 'voice_fixture.c'
        voice_source.write_text('const char *scope = "SystemDictationController"; int main(void) { return scope[0]; }')
        cls.voice_binary = cls.root / 'voice_fixture'
        subprocess.run(['xcrun', 'clang', '-arch', 'arm64', str(voice_source), '-o', str(cls.voice_binary)], check=True, capture_output=True)

    @classmethod
    def tearDownClass(cls):
        cls.scratch.cleanup()

    def app(self, parent, channel='stable', bundle='org.example.banana', marker='EMAIL\n'):
        app = parent / 'Banana.app'
        app.mkdir(parents=True)
        info = {
            'BananaReleaseChannel': channel,
            'CFBundleIdentifier': bundle,
            'BananaPrimaryBundleIdentifier': 'org.example.banana',
            'CFBundleExecutable': 'Banana',
            'BananaModules': 'BANANA_MODULE_EMAIL',
        }
        (app / 'Info.plist').write_bytes(plistlib.dumps(info))
        exe = app / 'Banana'
        exe.write_bytes(self.binary.read_bytes())
        exe.chmod(0o755)
        (app / 'banana-local-features.txt').write_text(marker)
        return app

    def check(self, target, allowed):
        result = subprocess.run(['bash', str(ROOT / 'tools/check-release.sh'), str(target)], capture_output=True, text=True)
        self.assertEqual(result.returncode == 0, allowed, result.stdout + result.stderr)

    def test_production_email_requires_the_complete_public_configuration(self):
        for channel in ('stable', 'appstore'):
            with self.subTest(channel=channel), tempfile.TemporaryDirectory() as directory:
                app = self.app(pathlib.Path(directory), channel, marker='AI\nEMAIL\n')
                info = app / 'Info.plist'
                values = plistlib.loads(info.read_bytes())
                values['BananaServiceHost'] = 'api.bananatheapp.com'
                info.write_bytes(plistlib.dumps(values))
                self.check(app, False)
                (app / 'PrivacyInfo.xcprivacy').write_bytes((ROOT / 'Config/Generated/AppStore-PrivacyInfo.xcprivacy').read_bytes())
                self.check(app, True)
                values['BananaServiceHost'] = 'beta-api.bananatheapp.com'
                info.write_bytes(plistlib.dumps(values))
                self.check(app, False)

    def test_email_marker_alone_cannot_authorize_a_release(self):
        for channel, bundle, allowed in [('testflight', 'org.example.banana', False),
                                         ('stable', 'org.example.banana', False),
                                         ('beta', 'org.example.banana.beta', False),
                                         ('testflight', 'org.example.banana.beta', False),
                                         ('dev', 'org.example.banana.dev', False)]:
            with self.subTest(channel=channel, bundle=bundle), tempfile.TemporaryDirectory() as path:
                self.check(self.app(pathlib.Path(path), channel, bundle), allowed)

    def test_beta_email_requires_beta_feed_and_identity(self):
        for channel, bundle, feed, allowed in [
            ('beta', 'org.example.banana.beta', 'mac-beta', True),
            ('beta', 'org.example.banana.beta', 'mac', False),
            ('stable', 'org.example.banana', 'mac-beta', False),
            ('beta', 'org.example.other', 'mac-beta', False),
        ]:
            with self.subTest(channel=channel, bundle=bundle, feed=feed), tempfile.TemporaryDirectory() as path:
                app = self.app(pathlib.Path(path), channel, bundle)
                info = app / 'Info.plist'; values = plistlib.loads(info.read_bytes())
                values['SUFeedURL'] = f'https://bananatheapp.com/updates/{feed}/appcast.xml'
                info.write_bytes(plistlib.dumps(values))
                self.check(app, allowed)

    def test_missing_primary_identity_fails_closed(self):
        with tempfile.TemporaryDirectory() as path:
            app = self.app(pathlib.Path(path), 'testflight')
            info = app / 'Info.plist'
            values = plistlib.loads(info.read_bytes())
            del values['BananaPrimaryBundleIdentifier']
            info.write_bytes(plistlib.dumps(values))
            self.check(app, False)

    def test_nested_testflight_does_not_authorize_stable(self):
        with tempfile.TemporaryDirectory() as path:
            app = self.app(pathlib.Path(path))
            self.app(app / 'Nested', 'testflight', 'org.example.banana')
            self.check(app, False)

    def test_testflight_cannot_ship_email_or_ai(self):
        with tempfile.TemporaryDirectory() as path:
            self.check(self.app(pathlib.Path(path), 'testflight', 'org.example.banana', 'EMAIL\nAI\n'), False)

    def test_ambiguous_archive_fails_closed(self):
        with tempfile.TemporaryDirectory() as path:
            root = pathlib.Path(path)
            self.app(root / 'one', 'testflight', 'org.example.banana')
            self.app(root / 'two')
            self.check(root, False)

    def test_whatsapp_requires_beta_direct_identity_and_feed(self):
        for channel, bundle, feed, allowed in [
            ('beta', 'org.example.banana.beta', 'mac-beta', True),
            ('beta', 'org.example.banana.beta', 'mac', False),
            ('stable', 'org.example.banana', 'mac-beta', False),
            ('testflight', 'org.example.banana', 'mac-beta', False),
            ('appstore', 'org.example.banana', 'mac-beta', False),
            ('beta', 'org.example.other', 'mac-beta', False),
        ]:
            with self.subTest(channel=channel, bundle=bundle, feed=feed), tempfile.TemporaryDirectory() as path:
                app = self.app(pathlib.Path(path), channel, bundle, 'EMAIL\nWHATSAPP\n')
                (app / 'Banana').write_bytes(self.wa_binary.read_bytes())
                (app / 'wacli').write_bytes(b'helper')
                info = app / 'Info.plist'
                values = plistlib.loads(info.read_bytes())
                values['BananaModules'] = 'BANANA_MODULE_EMAIL BANANA_FEATURE_WHATSAPP'
                values['SUFeedURL'] = f'https://bananatheapp.com/updates/{feed}/appcast.xml'
                info.write_bytes(plistlib.dumps(values))
                self.check(app, allowed)

    def test_voice_requires_beta_direct_identity_and_feed(self):
        for channel, bundle, feed, allowed in [
            ('beta', 'org.example.banana.beta', 'mac-beta', True),
            ('beta', 'org.example.banana.beta', 'mac', False),
            ('stable', 'org.example.banana', 'mac-beta', False),
            ('testflight', 'org.example.banana', 'mac-beta', False),
            ('appstore', 'org.example.banana', 'mac-beta', False),
            ('beta', 'org.example.other', 'mac-beta', False),
        ]:
            with self.subTest(channel=channel, bundle=bundle, feed=feed), tempfile.TemporaryDirectory() as path:
                app = self.app(pathlib.Path(path), channel, bundle, 'EMAIL\nVOICE\n')
                (app / 'Banana').write_bytes(self.voice_binary.read_bytes())
                (app / 'dictation-model.json').write_text('{}')
                info = app / 'Info.plist'
                values = plistlib.loads(info.read_bytes())
                values['BananaModules'] = 'BANANA_MODULE_EMAIL BANANA_FEATURE_VOICE'
                values['SUFeedURL'] = f'https://bananatheapp.com/updates/{feed}/appcast.xml'
                info.write_bytes(plistlib.dumps(values))
                self.check(app, allowed)
