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
from unittest import mock

import yaml


ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("modules", ROOT / "tools/modules/modules.py")
modules = importlib.util.module_from_spec(spec)
spec.loader.exec_module(modules)
PRIMARY = "org.example.banana"
HOST = "api.plan.example"
WITHOUT_MAIL = ("BANANA_MODULE_WORKOUTS BANANA_MODULE_FOOD BANANA_MODULE_NOTES BANANA_MODULE_PODCASTS "
                "BANANA_FEATURE_TRIP_LEARNING")
WITH_MAIL = WITHOUT_MAIL + " BANANA_MODULE_EMAIL"
OWNER = dict(CFBundleIdentifier=PRIMARY, BananaPrimaryBundleIdentifier=PRIMARY, BananaReleaseChannel="owner",
             BananaServiceHost=HOST, BananaCloudContainer="iCloud." + PRIMARY, BananaModules=WITH_MAIL,
             CFBundleExecutable="Banana")
DEVICE = "00000000-0000-0000-0000-000000000001"


class OwnerDeviceConfigurationTests(unittest.TestCase):
    def setUp(self):
        self.project = yaml.safe_load((ROOT / "project.yml").read_text())
        self.settings = self.project["targets"]["Banana"]["settings"]["configs"]["OwnerDevice"]

    def test_configuration_is_optimised_and_reads_the_shared_settings(self):
        self.assertEqual(self.project["configs"]["OwnerDevice"], "release")
        self.assertEqual(self.project["configFiles"]["OwnerDevice"], self.project["configFiles"]["Release"])

    def test_scheme_builds_the_primary_target_and_never_archives_another_configuration(self):
        scheme = self.project["schemes"]["BananaOwnerDevice"]
        self.assertEqual(list(scheme["build"]["targets"]), ["Banana"])
        self.assertEqual(scheme["run"]["config"], "OwnerDevice")
        self.assertEqual(scheme["archive"]["config"], "OwnerDevice")

    def test_primary_target_carries_modules_with_mail_as_its_own_switch(self):
        self.assertEqual(self.settings["BANANA_RELEASE_CHANNEL"], modules.OWNER_CHANNEL)
        self.assertIs(self.settings["BANANA_OWNER_MAIL"], True)
        self.assertEqual(self.settings["BANANA_LOCAL_EMAIL"], "$(BANANA_OWNER_MAIL)")
        self.assertIs(self.settings["BANANA_UNRELEASED"], False)
        for inherited in ("BANANA_MODULES", "INFOPLIST_FILE", "BANANA_WATCH_EMBED_PATH", "PRODUCT_BUNDLE_IDENTIFIER",
                          "EXCLUDED_SOURCE_FILE_NAMES", "SWIFT_ACTIVE_COMPILATION_CONDITIONS"):
            self.assertNotIn(inherited, self.settings)

    def test_shared_settings_give_the_configuration_every_module_and_no_beta_identity(self):
        base = (ROOT / "Config/Base.xcconfig").read_text() + (ROOT / "Config/Generated/Modules.xcconfig").read_text()
        self.assertNotIn("OwnerDevice", base)
        self.assertIn("BANANA_MODULES = $(BANANA_ALL_MODULES)", base)
        self.assertNotIn("WHATSAPP", modules.xcconfig("BANANA_ALL_MODULES"))
        text = (ROOT / "project.yml").read_text()
        block = text[text.index("        OwnerDevice:\n"):text.index("        Release:\n")]
        self.assertNotIn("BETA", block)

    def test_only_the_primary_target_names_the_configuration(self):
        text = (ROOT / "project.yml").read_text()
        self.assertEqual(text.count("        OwnerDevice:\n"), 1)
        for name in ("Release", "AppStore", "TestFlight"):
            self.assertNotIn("OWNER", json.dumps(self.project["targets"]["Banana"]["settings"]["configs"].get(name, {})))


class BetaExtensionConfigurationTests(unittest.TestCase):
    def test_direct_beta_leaves_out_the_widget_while_testflight_and_stable_embed_it(self):
        targets = yaml.safe_load((ROOT / "project.yml").read_text())["targets"]
        beta = targets["BananaBeta"]
        settings = beta["settings"]["configs"]
        excluded = settings["Release"]["EXCLUDED_SOURCE_FILE_NAMES"].split()
        self.assertIn("$(inherited)", excluded)
        self.assertIn("BananaWidgetExtension.appex", excluded)
        self.assertNotIn("BananaWatch.app", excluded)
        for target, config in (("BananaBeta", "TestFlight"), ("Banana", "AppStore")):
            values = targets[target]["settings"]["configs"][config]
            self.assertNotIn("BananaWidgetExtension.appex", values.get("EXCLUDED_SOURCE_FILE_NAMES", ""))
            self.assertIn("BananaWidgetExtension", [d.get("target") for d in targets[target]["dependencies"]])
        dependencies = {d["target"]: d for d in beta["dependencies"] if "target" in d}
        self.assertTrue(dependencies["BananaWidgetExtension"]["embed"])
        self.assertTrue(dependencies["BananaWatch"]["embed"])


class OwnerDeviceCheckTests(unittest.TestCase):
    def test_owner_build_with_or_without_mail_passes(self):
        for carried in (WITH_MAIL, WITHOUT_MAIL):
            with self.subTest(carried=carried):
                self.assertEqual(modules.owner_device_problems({**OWNER, "BananaModules": carried}), [])

    def test_any_other_identity_service_cloud_or_module_set_fails(self):
        wrong = dict(BananaReleaseChannel="stable", CFBundleIdentifier=PRIMARY + ".beta",
                     BananaPrimaryBundleIdentifier="", BananaServiceHost=modules.BETA_SERVICE_HOST,
                     BananaCloudContainer="iCloud." + PRIMARY + ".beta", BananaModules="",
                     )
        for field, value in wrong.items():
            with self.subTest(field=field):
                self.assertTrue(modules.owner_device_problems({**OWNER, field: value}))
        for extra in ("BANANA_FEATURE_WHATSAPP", "BANANA_FEATURE_IMESSAGE", "BANANA_FEATURE_VOICE"):
            with self.subTest(extra=extra):
                self.assertTrue(modules.owner_device_problems({**OWNER, "BananaModules": WITH_MAIL + " " + extra}))
        for channel in ("appstore", "testflight", "beta", "dev"):
            with self.subTest(channel=channel):
                self.assertTrue(modules.owner_device_problems({**OWNER, "BananaReleaseChannel": channel}))

    def test_distribution_check_refuses_an_owner_build_whatever_it_carries(self):
        for carried in (WITH_MAIL, WITHOUT_MAIL, ""):
            with self.subTest(carried=carried), contextlib.redirect_stdout(io.StringIO()) as output, \
                 mock.patch.object(modules, "info_plist", return_value={**OWNER, "BananaModules": carried}):
                self.assertEqual(modules.check(Path("Banana.app")), 1)
                self.assertIn("owner device build", output.getvalue())


class OwnerDeviceNeverReachesAppleTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)

    def app(self, folder, info, flat=True):
        app = self.root / folder / "Banana.app"
        (app if flat else app / "Contents").mkdir(parents=True)
        (app / ("Info.plist" if flat else "Contents/Info.plist")).write_bytes(plistlib.dumps(info))
        return app

    def release_check(self, target):
        return subprocess.run([ROOT / "tools/check-release.sh", target], capture_output=True, text=True)

    def test_release_check_refuses_an_owner_app_archive_or_folder(self):
        for mail in (WITH_MAIL, WITHOUT_MAIL):
            for folder, flat in (("device", True), ("Banana.xcarchive/Products/Applications", True), ("mac", False)):
                with self.subTest(mail=mail, folder=folder):
                    app = self.app(folder, {**OWNER, "BananaModules": mail}, flat)
                    for target in (app, self.root / folder.split("/")[0]):
                        result = self.release_check(target)
                        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                        self.assertIn("owner device build", result.stdout)
                    shutil.rmtree(self.root / folder.split("/")[0])

    def test_release_check_refuses_an_owner_app_beside_another_app(self):
        self.app("one", {**OWNER, "BananaReleaseChannel": "appstore", "BananaModules": ""})
        self.app("two", OWNER)
        result = self.release_check(self.root)
        self.assertEqual(result.returncode, 1)
        self.assertIn("owner device build", result.stdout)

    def test_archive_action_fails_for_the_owner_channel_with_or_without_mail(self):
        for mail in ("YES", "NO"):
            with self.subTest(mail=mail):
                env = dict(os.environ, ACTION="install", CONFIGURATION="OwnerDevice", BANANA_RELEASE_CHANNEL="owner",
                           BANANA_LOCAL_EMAIL=mail, BANANA_LOCAL_AI="YES", BANANA_MODULES=WITHOUT_MAIL,
                           BANANA_BUNDLE_ID=PRIMARY, PRODUCT_BUNDLE_IDENTIFIER=PRIMARY, TARGET_NAME="Banana",
                           SRCROOT=str(ROOT), TARGET_BUILD_DIR=str(self.root), UNLOCALIZED_RESOURCES_FOLDER_PATH=".")
                result = subprocess.run([ROOT / "tools/local-feature-resources.sh"], env=env, capture_output=True, text=True)
                self.assertEqual(result.returncode, 1)
                self.assertIn("never archived", result.stdout)
                self.assertEqual(list(self.root.iterdir()), [])

    def test_upload_refuses_a_planted_owner_archive(self):
        for file in ("testflight.sh", "check-release.sh", "modules/modules.py"):
            (self.root / "tools" / file).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(ROOT / "tools" / file, self.root / "tools" / file)
        (self.root / "Config").mkdir()
        shutil.copy(ROOT / "Config/Modules.json", self.root / "Config/Modules.json")
        revision = "a" * 40
        script(self.root / "tools/config.sh", f'''
ASC_KEY_ID=test
ASC_ISSUER_ID=test
ASC_KEY_PATH="$PWD/key"
banana_source_revision() {{ echo {revision}; }}
banana_setting() {{
  case "$1" in
    BANANA_BUNDLE_ID) echo {PRIMARY} ;;
    BANANA_SERVICE_HOST) echo {HOST} ;;
    DEVELOPMENT_TEAM) echo test ;;
  esac
}}
banana_xcode() {{ echo "$*" >> archive-args; exit 18; }}''')
        script(self.root / "tools/release/approval.py", "import sys\nsys.exit(0)")
        script(self.root / "tools/modules/fences.py", "import sys\nsys.exit(0)")
        script(self.root / "bin/git", f'case "$1" in rev-parse) echo {revision} ;; esac')
        script(self.root / "bin/xcodegen", "exit 0")
        script(self.root / "bin/xcodebuild", 'echo "$*" >> exported')
        script(self.root / "bin/xcrun", 'echo "$*" >> called')
        (self.root / "key").write_text("test")
        (self.root / "project.yml").write_text('    MARKETING_VERSION: "1.2.3"\n')
        (self.root / "TestFlightExportOptions.plist").write_bytes(plistlib.dumps({}))
        self.app(".build/ios-appstore/Banana-123.xcarchive/Products/Applications",
                 dict(OWNER, BananaSourceCommit=revision, CFBundleVersion="123", CFBundleShortVersionString="1.2.3"))
        env = dict(HOME=str(self.root), TMPDIR=str(self.root),
                   PATH=os.pathsep.join([str(self.root / "bin"), str(Path(sys.executable).parent), "/usr/bin", "/bin"]))
        for mode in ("check", "prepare", "upload"):
            with self.subTest(mode=mode):
                result = subprocess.run(["bash", "tools/testflight.sh", "ios", "123", mode, "appstore"],
                                        cwd=self.root, env=env, capture_output=True, text=True)
                self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                for trace in ("exported", "called", "archive-args"):
                    self.assertFalse((self.root / trace).exists(), trace)


def script(path, body):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(body if path.suffix == ".py" else "#!/bin/sh\n" + body + "\n")
    path.chmod(0o755)


class OwnerDeviceInstallRoutingTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        for file in ("ios-install.sh", "check-release.sh", "select-ios-device.py", "modules/modules.py"):
            (self.root / "tools" / file).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(ROOT / "tools" / file, self.root / "tools" / file)
        (self.root / "Config").mkdir()
        shutil.copy(ROOT / "Config/Modules.json", self.root / "Config/Modules.json")
        script(self.root / "tools/config.sh", f'''
banana_setting() {{ [ "$1" != BANANA_BUNDLE_ID ] || echo {PRIMARY}; }}
banana_require_dev() {{ :; }}
banana_source_revision() {{ echo revision; }}
banana_xcodebuild() {{ printf '%s\\n' "$@" > build-args; python3 tools/fake-build.py "$@"; }}''')
        script(self.root / "tools/fake-build.py", '''
import json, os, pathlib, plistlib, sys
args = sys.argv[1:]
value = lambda flag: args[args.index(flag) + 1]
app = pathlib.Path(value("-derivedDataPath")) / "Build/Products" / (value("-configuration") + "-iphoneos") / os.environ["FAKE_APP"]
app.mkdir(parents=True)
(app / "Info.plist").write_bytes(plistlib.dumps(json.loads(os.environ["FAKE_INFO"])))
''')
        script(self.root / "bin/xcodegen", "exit 0")
        script(self.root / "bin/xcrun", f'''echo "$*" >> called
if [ "$3" = devices ] && [ "$4" = --json-output ]; then
  echo '{{"result": {{"devices": [{{"identifier": "{DEVICE}", "hardwareProperties": {{"reality": "physical", "deviceType": "iPhone"}}}}]}}}}' > "$5"
fi''')

    def install(self, *args, info=OWNER, reply="", app="Banana.app", **extra):
        env = dict(HOME=str(self.root), TMPDIR=str(self.root), FAKE_INFO=json.dumps(info), FAKE_APP=app,
                   PATH=os.pathsep.join([str(self.root / "bin"), str(Path(sys.executable).parent), "/usr/bin", "/bin"]),
                   **extra)
        result = subprocess.run(["sh", "tools/ios-install.sh", *args], cwd=self.root, env=env, input=reply,
                                capture_output=True, text=True, timeout=30)
        return result.returncode, result.stdout + result.stderr

    def build_args(self):
        return (self.root / "build-args").read_text().splitlines()

    def calls(self):
        path = self.root / "called"
        return path.read_text() if path.exists() else ""

    def test_build_only_uses_the_owner_scheme_and_touches_no_device(self):
        code, output = self.install("owner", "--build-only")
        self.assertEqual(code, 0, output)
        args = self.build_args()
        self.assertEqual(args[args.index("-scheme") + 1], "BananaOwnerDevice")
        self.assertEqual(args[args.index("-configuration") + 1], "OwnerDevice")
        self.assertEqual(args[args.index("-destination") + 1], "generic/platform=iOS")
        self.assertEqual(args[args.index("-derivedDataPath") + 1], ".build/ios-owner")
        self.assertEqual(args[-1], "build")
        self.assertNotIn("archive", args)
        self.assertFalse([arg for arg in args if arg.startswith(("BANANA_MODULES", "BANANA_LOCAL_EMAIL", "BANANA_OWNER_MAIL"))])
        self.assertEqual(self.calls(), "")
        self.assertTrue((self.root / ".build/ios-owner/.keep-build").exists())
        self.assertIn("owner device build", output)

    def test_mail_switch_reaches_the_build_and_rejects_other_values(self):
        code, output = self.install("owner", "--build-only", info={**OWNER, "BananaModules": WITHOUT_MAIL},
                                    BANANA_OWNER_MAIL="NO")
        self.assertEqual(code, 0, output)
        self.assertIn("BANANA_OWNER_MAIL=NO", self.build_args())
        (self.root / "build-args").unlink()
        code, output = self.install("owner", "--build-only", BANANA_OWNER_MAIL="maybe")
        self.assertEqual(code, 1)
        self.assertFalse((self.root / "build-args").exists())

    def test_install_over_the_primary_app_needs_a_typed_yes(self):
        for variant in ("owner", "prod"):
            for reply in ("", "y\n", "no\n"):
                with self.subTest(variant=variant, reply=reply):
                    code, output = self.install(variant, reply=reply)
                    self.assertEqual(code, 1)
                    self.assertIn("PRODUCTION", output)
                    self.assertFalse((self.root / "build-args").exists())
                    self.assertNotIn("install app", self.calls())

    def test_confirmed_owner_install_goes_to_the_named_device_without_passing_the_release_check(self):
        code, output = self.install("owner", DEVICE, reply="yes\n")
        self.assertEqual(code, 0, output)
        args = self.build_args()
        self.assertEqual(args[args.index("-destination") + 1], "id=" + DEVICE)
        self.assertIn(f"device install app --device {DEVICE} .build/ios-owner/Build/Products/OwnerDevice-iphoneos/Banana.app",
                      self.calls())

    def test_owner_install_stops_when_the_built_app_is_not_the_owner_variant(self):
        wrong = dict(BananaReleaseChannel="stable", BananaServiceHost=modules.BETA_SERVICE_HOST,
                     BananaModules=WITH_MAIL + " BANANA_FEATURE_WHATSAPP", BananaPrimaryBundleIdentifier="",
                     CFBundleIdentifier=PRIMARY + ".beta")
        for field, value in wrong.items():
            with self.subTest(field=field):
                shutil.rmtree(self.root / ".build", ignore_errors=True)
                code, output = self.install("owner", reply="yes\n", info={**OWNER, field: value})
                self.assertEqual(code, 1, output)
                self.assertNotIn("install app", self.calls())
                self.assertFalse((self.root / ".build/ios-owner/.keep-build").exists())

    def test_owner_install_stops_when_the_release_check_would_accept_the_app(self):
        script(self.root / "tools/check-release.sh", "exit 0")
        code, output = self.install("owner", reply="yes\n")
        self.assertEqual(code, 1)
        self.assertIn("release check accepts", output)
        self.assertNotIn("install app", self.calls())

    def test_prod_still_builds_the_app_store_scheme_and_runs_the_release_check(self):
        script(self.root / "tools/check-release.sh", 'echo "$*" >> validated')
        code, output = self.install("prod", reply="yes\n", info={**OWNER, "BananaReleaseChannel": "appstore"})
        self.assertEqual(code, 0, output)
        args = self.build_args()
        self.assertEqual(args[args.index("-scheme") + 1], "BananaAppStore")
        self.assertEqual(args[args.index("-configuration") + 1], "AppStore")
        self.assertEqual((self.root / "validated").read_text().strip(),
                         ".build/ios-prod/Build/Products/AppStore-iphoneos/Banana.app")
        self.assertFalse((self.root / ".build/ios-prod/.keep-build").exists())

    def test_beta_installs_without_a_prompt_and_keeps_its_build(self):
        info = {**OWNER, "CFBundleIdentifier": PRIMARY + ".beta", "BananaReleaseChannel": "beta"}
        code, output = self.install("beta", info=info, app="Banana Beta.app")
        self.assertEqual(code, 0, output)
        self.assertNotIn("PRODUCTION", output)
        args = self.build_args()
        self.assertEqual(args[args.index("-scheme") + 1], "BananaBeta")
        self.assertEqual(args[args.index("-configuration") + 1], "Release")
        self.assertIn("install app", self.calls())
        self.assertTrue((self.root / ".build/ios-beta/.keep-build").exists())


if __name__ == "__main__":
    unittest.main()
