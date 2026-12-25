"""Production permits Email and keeps other optional capabilities out of release artifacts."""
import contextlib
import importlib.util
import io
import os
import plistlib
import shutil
import sys
import subprocess
import tempfile
import unittest
import unittest.mock
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("modules", ROOT / "tools/modules/modules.py")
modules = importlib.util.module_from_spec(spec); spec.loader.exec_module(modules)

CAMERA_IOS = ("Banana uses the camera only when you choose to photograph a meal or a supplement label, "
              "scan a food or supplement barcode, or pair with your Mac by QR code.")
CAMERA_MAC = "Banana uses the camera only when you choose to photograph a meal or a supplement label, or scan a barcode."
NETWORK_IOS = "Banana uses your local network to connect to a Mac for AI and share downloaded podcasts with your devices."
NETWORK_MAC = "Banana uses your local network to share this Mac’s AI model and downloaded podcasts with your devices."


def derived(info, have=frozenset()):
    return modules.derive_info(dict(info), set(have))


class TheFlagTests(unittest.TestCase):
    def test_production_includes_only_the_email_module(self):
        self.assertEqual(modules.xcconfig("BANANA_APP_STORE_MODULES"), "BANANA_MODULE_EMAIL")
        self.assertEqual(modules.carried(modules.xcconfig("BANANA_APP_STORE_MODULES")), {"email"})
        self.assertRegex((ROOT / "Config/Base.xcconfig").read_text(), r"(?m)^BANANA_LOCAL_EMAIL\[config=AppStore\]\s*=\s*YES\s*$")

    def test_the_assistant_stays_on_in_the_app_store_configuration(self):
        self.assertRegex((ROOT / "Config/Base.xcconfig").read_text(), r"(?m)^BANANA_LOCAL_AI\[config=AppStore\]\s*=\s*YES\s*$")

    def test_only_email_is_allowed_for_the_app_store(self):
        self.assertEqual(modules.MAP["appStore"]["allowedModules"], ["email"])

    def test_a_module_that_is_not_allowed_is_refused(self):
        self.assertEqual(modules.refused_for_app_store(set()), [])
        self.assertEqual(modules.refused_for_app_store({"food", "podcasts"}), ["food", "podcasts"])

    def test_generating_with_a_module_turned_on_stops(self):
        writes = []
        with unittest.mock.patch.object(modules, "xcconfig", return_value="BANANA_MODULE_NOTES"), \
             unittest.mock.patch.object(Path, "write_bytes", lambda self, data: writes.append(self)), \
             unittest.mock.patch.object(Path, "write_text", lambda self, data: writes.append(self)), \
             unittest.mock.patch.object(modules, "point_entitlements", lambda: writes.append("pbxproj")):
            with self.assertRaises(SystemExit) as stop:
                modules.generate()
        self.assertIn("notes", str(stop.exception))
        self.assertIn("may not carry", str(stop.exception))
        self.assertEqual(writes, [], "a refused generate must write nothing")

    def test_a_module_allowed_in_modules_json_may_be_generated(self):
        with unittest.mock.patch.dict(modules.MAP["appStore"], {"allowedModules": ["notes"]}):
            self.assertEqual(modules.refused_for_app_store({"notes"}), [])


class DerivedInfoTests(unittest.TestCase):
    def test_the_podcast_audio_service_goes_with_podcasts(self):
        info = {"NSBonjourServices": ["_banana-audio._tcp", "_banana-link._tcp"]}
        self.assertEqual(derived(info)["NSBonjourServices"], ["_banana-link._tcp"])
        self.assertEqual(derived(info, {"podcasts"})["NSBonjourServices"], ["_banana-audio._tcp", "_banana-link._tcp"])

    def test_a_build_left_with_no_service_has_no_key(self):
        self.assertNotIn("NSBonjourServices", derived({"NSBonjourServices": ["_banana-audio._tcp"]}))

    def test_the_camera_string_says_only_what_is_left(self):
        self.assertEqual(derived({"NSCameraUsageDescription": CAMERA_IOS})["NSCameraUsageDescription"],
                         "Banana uses the camera to scan a Desktop Link code and pair with your Mac.")
        self.assertNotIn("NSCameraUsageDescription", derived({"NSCameraUsageDescription": CAMERA_MAC}))

    def test_the_camera_string_is_kept_when_food_is_carried(self):
        self.assertEqual(derived({"NSCameraUsageDescription": CAMERA_IOS}, {"food"})["NSCameraUsageDescription"], CAMERA_IOS)
        self.assertEqual(derived({"NSCameraUsageDescription": CAMERA_MAC}, {"food"})["NSCameraUsageDescription"], CAMERA_MAC)

    def test_the_local_network_string_loses_only_the_podcast_clause(self):
        self.assertEqual(derived({"NSLocalNetworkUsageDescription": NETWORK_IOS})["NSLocalNetworkUsageDescription"],
                         "Banana uses your local network to connect to a Mac for AI.")
        self.assertEqual(derived({"NSLocalNetworkUsageDescription": NETWORK_MAC})["NSLocalNetworkUsageDescription"],
                         "Banana uses your local network to share this Mac’s AI model with your devices.")
        self.assertEqual(derived({"NSLocalNetworkUsageDescription": NETWORK_IOS}, {"podcasts"})["NSLocalNetworkUsageDescription"], NETWORK_IOS)

    def test_a_string_that_never_described_a_module_is_left_alone(self):
        info = {"NSCameraUsageDescription": "Banana uses the camera to pair.", "NSLocalNetworkUsageDescription": "To connect."}
        self.assertEqual(derived(info), info)

    def test_the_full_app_keeps_everything(self):
        info = {"NSBonjourServices": ["_banana-audio._tcp"], "NSCameraUsageDescription": CAMERA_IOS,
                "NSLocalNetworkUsageDescription": NETWORK_IOS}
        self.assertEqual(derived(info, set(modules.MODULES)), info)


class GeneratedFilesTests(unittest.TestCase):
    def test_the_app_store_plists_describe_no_left_out_module(self):
        for name in ("Banana-AppStore-Info.plist", "BananaMac-AppStore-Info.plist"):
            info = plistlib.loads((ROOT / "Config/Generated" / name).read_bytes())
            self.assertNotIn("_banana-audio._tcp", info.get("NSBonjourServices", []), name)
            text = " ".join(str(v) for k, v in info.items() if k.endswith("UsageDescription")).lower()
            for phrase in ("podcast", "meal", "barcode", "supplement", "workout", "health"):
                self.assertNotIn(phrase, text, f"{name} still says {phrase!r}")

    def test_the_mac_app_store_plist_has_no_camera_string(self):
        info = plistlib.loads((ROOT / "Config/Generated/BananaMac-AppStore-Info.plist").read_bytes())
        self.assertNotIn("NSCameraUsageDescription", info)

    def test_the_generated_plists_are_current(self):
        have = modules.carried(modules.xcconfig("BANANA_APP_STORE_MODULES"))
        for source, target in modules.APP_STORE_FILES:
            data = plistlib.loads((ROOT / source).read_bytes())
            expected = modules.derive_entitlements(data, have) if source.endswith(".entitlements") else modules.derive_info(data, have)
            self.assertEqual((ROOT / target).read_bytes(), plistlib.dumps(expected, sort_keys=True),
                             f"{target} is stale: run tools/modules/modules.py generate")


class ReleaseCheckTests(unittest.TestCase):
    def check_app(self, info, files=None):
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory) / "Banana.app"; app.mkdir()
            (app / "Info.plist").write_bytes(plistlib.dumps({"CFBundleExecutable": "Banana", **info}))
            (app / "Banana").write_bytes(b"not a binary")
            for name, content in (files or {}).items():
                (app / name).write_bytes(content)
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                return modules.check(app), output.getvalue()

    def test_production_email_checks_the_host_marker_and_privacy(self):
        info = dict(CFBundleIdentifier="org.example.banana", BananaPrimaryBundleIdentifier="org.example.banana",
                    BananaModules="BANANA_MODULE_EMAIL", BananaServiceHost="api.bananatheapp.com")
        privacy = (ROOT / modules.PRIVACY_MANIFEST[1]).read_bytes()
        files = {"banana-local-features.txt": b"AI\nEMAIL\n", "PrivacyInfo.xcprivacy": privacy}
        for channel in ("stable", "appstore"):
            info["BananaReleaseChannel"] = channel
            with self.subTest(channel=channel):
                self.assertEqual(self.check_app(info, files)[0], 0)
                for key, bad in (("BananaServiceHost", "beta-api.bananatheapp.com"),
                                 ("BananaPrimaryBundleIdentifier", ""),
                                 ("BananaModules", "BANANA_MODULE_EMAIL BANANA_FEATURE_VOICE")):
                    self.assertEqual(self.check_app({**info, key: bad}, files)[0], 1)
                self.assertEqual(self.check_app(info, {**files, "banana-local-features.txt": b"AI\n"})[0], 1)
                self.assertEqual(self.check_app(info, {**files, "PrivacyInfo.xcprivacy": plistlib.dumps({})})[0], 1)

    def test_an_app_store_archive_that_carries_an_unapproved_module_is_refused(self):
        status, output = self.check_app({"BananaModules": "BANANA_MODULE_PODCASTS", "BananaReleaseChannel": "appstore"})
        self.assertEqual(status, 1)
        self.assertIn("podcasts", output)
        self.assertIn("allowedModules", output)

    def test_local_messaging_is_refused_on_every_release_channel(self):
        for channel in ("beta", "stable", "testflight", "appstore"):
            with self.subTest(channel=channel):
                status, output = self.check_app({"BananaModules": "BANANA_FEATURE_IMESSAGE", "BananaReleaseChannel": channel})
                self.assertEqual(status, 1)
                self.assertIn("local-only", output)

    def test_whatsapp_feature_is_allowed_only_on_beta(self):
        status, output = self.check_app({"BananaModules": "BANANA_FEATURE_WHATSAPP", "BananaReleaseChannel": "beta"})
        self.assertEqual(status, 0, output)
        for channel in ("stable", "testflight", "appstore"):
            with self.subTest(channel=channel):
                status, output = self.check_app({"BananaModules": "BANANA_FEATURE_WHATSAPP", "BananaReleaseChannel": channel})
                self.assertEqual(status, 1)
                self.assertIn("beta-only", output)

    def test_voice_feature_is_allowed_only_on_beta_and_stripped_in_prod(self):
        status, output = self.check_app({"BananaModules": "BANANA_FEATURE_VOICE", "BananaReleaseChannel": "beta"})
        self.assertEqual(status, 0, output)
        for channel in ("stable", "testflight", "appstore"):
            with self.subTest(channel=channel):
                status, output = self.check_app({"BananaModules": "BANANA_FEATURE_VOICE", "BananaReleaseChannel": channel})
                self.assertEqual(status, 1)
                self.assertIn("beta-only", output)
        for name in ("Banana-AppStore-Info.plist", "BananaMac-AppStore-Info.plist", "BananaMacDirect-Stable-Info.plist"):
            info = plistlib.loads((ROOT / "Config/Generated" / name).read_bytes())
            self.assertNotIn("NSMicrophoneUsageDescription", info, name)
            self.assertNotIn("NSAudioCaptureUsageDescription", info, name)
        for name in ("BananaMac-AppStore.entitlements", "BananaMacDirect-Stable.entitlements"):
            entitlements = plistlib.loads((ROOT / "Config/Generated" / name).read_bytes())
            self.assertNotIn("com.apple.security.device.audio-input", entitlements, name)

    def test_local_beta_helper_refuses_archive_and_distribution_targets(self):
        with tempfile.TemporaryDirectory() as directory:
            for target, config, action, channel in (("BananaMacLocalBeta", "Debug", "install", "beta"),
                                                    ("BananaMacLocalBeta", "Release", "build", "beta"),
                                                    ("BananaMacBetaDirect", "Debug", "build", "beta"),
                                                    ("BananaMacDirect", "Release", "install", "stable"),
                                                    ("BananaMacBetaDirect", "Release", "install", "stable")):
                with self.subTest(target=target, config=config, action=action, channel=channel):
                    process = subprocess.run(["sh", ROOT / "tools/whatsapp/embed.sh"], capture_output=True,
                                             env={"TARGET_BUILD_DIR": directory, "CONTENTS_FOLDER_PATH": "Contents",
                                                  "BANANA_MODULES": "BANANA_FEATURE_WHATSAPP", "TARGET_NAME": target,
                                                  "CONFIGURATION": config, "ACTION": action,
                                                  "BANANA_RELEASE_CHANNEL": channel})
                    self.assertEqual(process.returncode, 1)

    @unittest.skipUnless(sys.platform == "darwin", "requires macOS code signing")
    def test_whatsapp_helper_inherits_only_a_sandboxed_host(self):
        with tempfile.TemporaryDirectory() as directory:
            helper = Path(directory) / "helper"
            for host, enabled, expected in (("BananaMacDirect", "NO", True),
                                            ("BananaMacBeta", "NO", False),
                                            ("BananaMacBeta", "YES", True)):
                with self.subTest(host=host, enabled=enabled):
                    shutil.copy("/usr/bin/true", helper)
                    subprocess.run(["sh", ROOT / "tools/whatsapp/sign-helper.sh", helper], check=True,
                                   capture_output=True, env={**os.environ, "SRCROOT": str(ROOT),
                                   "CODE_SIGN_ENTITLEMENTS": f"BananaMac/{host}.entitlements",
                                   "ENABLE_APP_SANDBOX": enabled, "EXPANDED_CODE_SIGN_IDENTITY": "-"})
                    output = subprocess.check_output(["codesign", "-d", "--entitlements", ":-", helper],
                                                     stderr=subprocess.DEVNULL)
                    entitlements = plistlib.loads(output) if output else {}
                    self.assertEqual(bool(entitlements.get("com.apple.security.inherit")), expected)
                    self.assertEqual(bool(entitlements.get("com.apple.security.app-sandbox")), expected)

    def test_undeclared_messaging_payload_is_refused(self):
        for name, files in (("wacli", {"wacli": b"helper"}),
                            ("import-desktop-text.py", {"import-desktop-text.py": b"script"}),
                            ("IMessageHost", {"Banana": bytes.fromhex("cffaedfe") + b"IMessageHost"})):
            with self.subTest(name=name):
                status, output = self.check_app({"BananaModules": "BANANA_MODULE_EMAIL",
                                                 "BananaReleaseChannel": "beta"}, files)
                self.assertEqual(status, 1)
                self.assertIn(name, output)

    def test_a_stable_archive_may_carry_modules(self):
        status, output = self.check_app({"BananaModules": "BANANA_MODULE_PODCASTS", "BananaReleaseChannel": "testflight"})
        self.assertNotIn("allowedModules", output)

    def test_an_archive_with_a_left_out_modules_bonjour_service_is_refused(self):
        status, output = self.check_app({"BananaModules": "", "NSBonjourServices": ["_banana-audio._tcp"]})
        self.assertEqual(status, 1)
        self.assertIn("Bonjour service _banana-audio._tcp", output)

    def test_an_archive_whose_purpose_string_still_describes_a_left_out_module_is_refused(self):
        status, output = self.check_app({"BananaModules": "", "NSCameraUsageDescription": CAMERA_IOS})
        self.assertEqual(status, 1)
        self.assertIn("NSCameraUsageDescription still describes food", output)
        status, output = self.check_app({"BananaModules": "", "NSLocalNetworkUsageDescription": NETWORK_IOS})
        self.assertEqual(status, 1)
        self.assertIn("NSLocalNetworkUsageDescription still describes podcasts", output)

    def test_a_clean_calendar_and_assistant_archive_passes(self):
        status, output = self.check_app({
            "BananaModules": "", "BananaReleaseChannel": "appstore",
            "NSBonjourServices": ["_banana-link._tcp"],
            "NSCameraUsageDescription": "Banana uses the camera to scan a Desktop Link code and pair with your Mac.",
            "NSLocalNetworkUsageDescription": "Banana uses your local network to connect to a Mac for AI."})
        self.assertEqual(status, 0, output)


if __name__ == "__main__":
    unittest.main()
