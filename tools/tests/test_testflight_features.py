import contextlib
import importlib.util
import io
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest
from unittest import mock


ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("modules", ROOT / "tools/modules/modules.py")
modules = importlib.util.module_from_spec(spec)
spec.loader.exec_module(modules)
FEATURES = " ".join(entry["condition"] for entry in modules.MODULES.values() if not entry.get("localOnly"))
PRIMARY = "org.example.banana"
BETA = PRIMARY + ".beta"
HOST = "beta-api.bananatheapp.com"
CLOUD = "iCloud." + BETA


class TestFlightFeatureTests(unittest.TestCase):
    def test_only_ios_beta_with_the_primary_identity_can_archive_testflight_features(self):
        settings = dict(CONFIGURATION="TestFlight", BANANA_RELEASE_CHANNEL="testflight", BANANA_BUNDLE_ID=PRIMARY,
                        PRODUCT_BUNDLE_IDENTIFIER=PRIMARY, BANANA_SERVICE_HOST_BETA=HOST, BANANA_LOCAL_EMAIL="YES",
                        BANANA_LOCAL_AI="YES", BANANA_MODULES=FEATURES, SWIFT_ACTIVE_COMPILATION_CONDITIONS="BANANA_BETA")
        for target in ("Banana", "BananaMacBeta", "BananaMacBetaDirect", "BananaLocalBeta"):
            self.assertFalse(modules.testflight_target(target, dict(settings, TARGET_NAME=target)))
        target = "BananaBeta"
        valid = dict(settings, TARGET_NAME=target)
        self.assertTrue(modules.testflight_target(target, valid))
        for key, wrong in dict(CONFIGURATION="Release", TARGET_NAME="Banana", BANANA_RELEASE_CHANNEL="appstore",
                               PRODUCT_BUNDLE_IDENTIFIER=BETA, BANANA_SERVICE_HOST_BETA="api.bananatheapp.com",
                               BANANA_MODULES="BANANA_MODULE_EMAIL", BANANA_LOCAL_AI="NO",
                               BANANA_LOCAL_EMAIL="NO", SWIFT_ACTIVE_COMPILATION_CONDITIONS="BANANA_BETA MAIL_FIXTURES").items():
            with self.subTest(target=target, key=key):
                self.assertFalse(modules.testflight_target(target, {**valid, key: wrong}))

    def test_stable_uses_the_app_store_privacy_manifest_and_beta_keeps_its_own(self):
        with tempfile.TemporaryDirectory() as tmp:
            manifest = Path(tmp) / "PrivacyInfo.xcprivacy"
            for channel, source in (("stable", 1), ("beta", 0)):
                manifest.write_bytes((ROOT / modules.PRIVACY_MANIFEST[0]).read_bytes())
                env = dict(os.environ, CONFIGURATION="Release", ACTION="build", BANANA_RELEASE_CHANNEL=channel,
                           SRCROOT=str(ROOT), TARGET_BUILD_DIR=tmp, UNLOCALIZED_RESOURCES_FOLDER_PATH=".")
                subprocess.run([ROOT / "tools/local-feature-resources.sh"], env=env, capture_output=True, check=True)
                self.assertEqual(manifest.read_bytes(), (ROOT / modules.PRIVACY_MANIFEST[source]).read_bytes())

    def test_mac_direct_keeps_its_updater_and_drops_app_store_exclusions(self):
        settings = modules.embed_settings(set())
        self.assertIn("BANANA_STABLE_WATCH_EMBED_PATH = ModulesLeftOut/Watch", settings)
        self.assertIn("BANANA_STABLE_EXCLUSIONS = ", settings)
        self.assertNotIn("[config=Release]", settings)
        direct = plistlib.loads((ROOT / "BananaMac/InfoDirect.plist").read_bytes())
        derived = modules.derive_info(direct, set())
        self.assertEqual(derived["SUFeedURL"], direct["SUFeedURL"])
        self.assertNotIn("NSPhotoLibraryUsageDescription", derived)
        self.assertNotIn("_banana-audio._tcp", derived["NSBonjourServices"])

    def test_stable_and_app_store_refuse_unapproved_modules(self):
        for channel in ("stable", "appstore"):
            for name in set(modules.MODULES) - {"email"}:
                with self.subTest(channel=channel, module=name):
                    info = {"BananaReleaseChannel": channel, "BananaModules": modules.MODULES[name]["condition"]}
                    with mock.patch.object(modules, "info_plist", return_value=info), contextlib.redirect_stdout(io.StringIO()):
                        self.assertEqual(modules.check(Path("Banana.app")), 1)

    def test_stable_identity_and_service_are_separate_from_beta(self):
        info = dict(CFBundleIdentifier=PRIMARY, BananaPrimaryBundleIdentifier=PRIMARY, BananaReleaseChannel="stable",
                    BananaModules="", BananaServiceHost="api.bananatheapp.com", CFBundleExecutable="Banana")
        with tempfile.TemporaryDirectory() as tmp, mock.patch.object(modules, "entitlements", return_value={}), \
             mock.patch.object(modules.subprocess, "run", return_value=mock.Mock(stdout="")), \
             contextlib.redirect_stdout(io.StringIO()):
            path = Path(tmp) / "Banana.app"
            with mock.patch.object(modules, "info_plist", return_value=info):
                self.assertEqual(modules.check(path), 0)
                for field, wrong in dict(CFBundleIdentifier=BETA, BananaServiceHost=HOST, BananaPrimaryBundleIdentifier="").items():
                    with self.subTest(field=field), mock.patch.dict(info, {field: wrong}):
                        self.assertEqual(modules.check(path), 1)

    def test_testflight_requires_primary_identity_beta_services_and_no_direct_updater(self):
        info = dict(CFBundleIdentifier=PRIMARY, BananaPrimaryBundleIdentifier=PRIMARY,
                    BananaServiceHost=HOST, BananaCloudContainer=CLOUD)
        have = modules.carried(FEATURES)
        self.assertEqual(modules.testflight_problems(info, have), [])
        for field, wrong in dict(CFBundleIdentifier=BETA, BananaPrimaryBundleIdentifier="",
                                 BananaServiceHost="api.bananatheapp.com", BananaCloudContainer="iCloud." + PRIMARY,
                                 SUFeedURL="https://plan.example/feed.xml", SUPublicEDKey="key").items():
            with self.subTest(field=field):
                self.assertTrue(modules.testflight_problems({**info, field: wrong}, have))
        for feature in have:
            with self.subTest(feature=feature):
                self.assertTrue(modules.testflight_problems(info, have - {feature}))

    def test_ios_archive_requires_beta_storage_features_license_and_watch(self):
        info = dict(CFBundleIdentifier=PRIMARY, BananaPrimaryBundleIdentifier=PRIMARY, BananaServiceHost=HOST,
                    BananaCloudContainer=CLOUD, BananaReleaseChannel="testflight", CFBundleExecutable="Banana",
                    BananaModules=FEATURES)
        with tempfile.TemporaryDirectory() as tmp:
            archive = Path(tmp) / "Banana.xcarchive"
            app = archive / "Products/Applications/Banana.app"
            app.mkdir(parents=True)
            (app / "Info.plist").write_bytes(plistlib.dumps(info))
            (app / "banana-local-features.txt").write_text("AI\nEMAIL\nWHATSAPP\nVOICE\n")
            (app / "wacli-LICENSE").write_text("license")
            entitlements = {"com.apple.developer.icloud-container-identifiers": [CLOUD],
                            "application-identifier": "prefix." + PRIMARY,
                            "com.apple.security.application-groups": ["group." + BETA],
                            "keychain-access-groups": [
                                "prefix." + BETA,
                                "prefix." + BETA + ".widget.agenda",
                                "prefix." + BETA + ".notification-service.auth",
                            ]}
            with mock.patch.object(modules, "entitlements", return_value=entitlements), \
                 mock.patch.object(modules.subprocess, "run", return_value=mock.Mock(stdout="")), \
                 contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(modules.check(archive), 1)
                with mock.patch.object(modules, "watch_problems", return_value=[]), \
                     mock.patch.object(modules, "agenda_widget_problems", return_value=[]), \
                     mock.patch.object(modules, "notification_service_problems", return_value=[]):
                    self.assertEqual(modules.check(archive), 0)
                    for key in entitlements:
                        with self.subTest(key=key), mock.patch.dict(entitlements, {key: ""}):
                            self.assertEqual(modules.check(archive), 1)
                    for name in ("wacli-LICENSE", "banana-local-features.txt"):
                        path = app / name
                        missing = path.rename(path.with_suffix(".missing"))
                        self.assertEqual(modules.check(archive), 1)
                        missing.rename(path)

    def test_agenda_widget_can_read_only_the_beta_snapshot(self):
        group = BETA + ".widget.agenda"
        info = dict(CFBundleIdentifier=PRIMARY, CFBundleVersion="123", CFBundleShortVersionString="1.2.3",
                    BananaWidgetAgendaGroup=group)
        widget = dict(info, CFBundleIdentifier=PRIMARY + ".widget", CFBundleExecutable="Agenda",
                      NSExtension={"NSExtensionPointIdentifier": "com.apple.widgetkit-extension"})
        signed = {"application-identifier": "prefix." + PRIMARY + ".widget", "keychain-access-groups": ["prefix." + group]}
        with tempfile.TemporaryDirectory() as tmp, mock.patch.object(modules, "entitlements", return_value=signed):
            app = Path(tmp)
            bundle = app / "PlugIns/Agenda.appex"
            def problems():
                return modules.agenda_widget_problems(app, info, "prefix.")
            self.assertTrue(problems())
            bundle.mkdir(parents=True)
            for key in widget:
                (bundle / "Info.plist").write_bytes(plistlib.dumps({k: v for k, v in widget.items() if k != key}))
                self.assertTrue(problems(), key)
            (bundle / "Info.plist").write_bytes(plistlib.dumps(widget))
            self.assertEqual(problems(), [])
            for other in (PRIMARY + ".widget.agenda", BETA, BETA + ".watch.calendar"):
                with mock.patch.dict(signed, {"keychain-access-groups": ["prefix." + other]}):
                    self.assertTrue(problems(), other)
            with mock.patch.dict(info, {"BananaWidgetAgendaGroup": PRIMARY + ".widget.agenda"}):
                self.assertTrue(problems())

    def test_notification_service_uses_only_beta_app_group_and_auth_group(self):
        app_group = "group." + BETA
        auth_group = BETA + ".notification-service.auth"
        info = dict(CFBundleIdentifier=PRIMARY, CFBundleVersion="123", CFBundleShortVersionString="1.2.3",
                    BananaAppGroup=app_group, BananaNotificationAuthGroup=auth_group)
        service = dict(info, CFBundleIdentifier=PRIMARY + ".notification-service",
                       CFBundleExecutable="BananaNotificationService",
                       NSExtension={"NSExtensionPointIdentifier": "com.apple.usernotifications.service"})
        signed = {
            "application-identifier": "prefix." + PRIMARY + ".notification-service",
            "com.apple.security.application-groups": [app_group],
            "keychain-access-groups": ["prefix." + auth_group],
        }
        with tempfile.TemporaryDirectory() as tmp, mock.patch.object(modules, "entitlements", return_value=signed):
            app = Path(tmp)
            bundle = app / "PlugIns/BananaNotificationService.appex"
            def problems():
                return modules.notification_service_problems(app, info, "prefix.")
            self.assertTrue(problems())
            bundle.mkdir(parents=True)
            for key in service:
                (bundle / "Info.plist").write_bytes(plistlib.dumps({k: v for k, v in service.items() if k != key}))
                self.assertTrue(problems(), key)
            (bundle / "Info.plist").write_bytes(plistlib.dumps(service))
            self.assertEqual(problems(), [])
            with mock.patch.dict(signed, {"com.apple.security.application-groups": ["group." + PRIMARY]}):
                self.assertTrue(problems())
            with mock.patch.dict(signed, {"keychain-access-groups": ["prefix." + BETA]}):
                self.assertTrue(problems())

    def test_watch_and_widget_match_primary_identity_and_versions_with_beta_storage(self):
        info = dict(CFBundleIdentifier=PRIMARY, CFBundleVersion="123", CFBundleShortVersionString="1.2.3")
        shared = dict(info, BananaWatchCalendarGroup=BETA + ".watch.calendar")
        watch_info = dict(shared, CFBundleIdentifier=PRIMARY + ".watchkitapp", WKCompanionAppBundleIdentifier=PRIMARY)
        widget_info = dict(shared, CFBundleIdentifier=PRIMARY + ".watchkitapp.watchface")
        with tempfile.TemporaryDirectory() as tmp:
            app = Path(tmp) / "Beta.app"
            watch = app / "Watch/BananaWatch.app"
            widget = watch / "PlugIns/BananaWatchWidget.appex"
            for bundle, expected in ((watch, watch_info), (widget, widget_info)):
                self.assertTrue(modules.watch_problems(app, info))
                bundle.mkdir(parents=True)
                (bundle / "Info.plist").write_bytes(plistlib.dumps(expected))
            self.assertEqual(modules.watch_problems(app, info), [])
            for bundle, expected in ((watch, watch_info), (widget, widget_info)):
                for key in expected:
                    with self.subTest(bundle=bundle.name, key=key):
                        (bundle / "Info.plist").write_bytes(plistlib.dumps({**expected, key: "wrong"}))
                        self.assertTrue(modules.watch_problems(app, info))
                        (bundle / "Info.plist").write_bytes(plistlib.dumps(expected))
            (watch.parent / "Second.app").mkdir()
            self.assertTrue(modules.watch_problems(app, info))
