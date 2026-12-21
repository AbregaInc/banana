import contextlib
import importlib.util
import io
import json
import tempfile
from pathlib import Path
import sys
import unittest
from unittest.mock import Mock, call, patch


def load(source):
    path = Path(__file__).resolve().parents[1] / source
    spec = importlib.util.spec_from_file_location(path.stem, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


beta = load("asc-public-beta.py")
status = load("release/status.py")
asc = beta.asc


def build(platform, number="231", app="primary", version="1.0.8", state="VALID", expired=False):
    key = f"{app}-{platform}-{number}"
    row = {"id": key, "attributes": {"version": number, "processingState": state, "expired": expired},
           "relationships": {"app": {"data": {"id": app}}, "preReleaseVersion": {"data": {"id": key}}}}
    release = {"id": key, "type": "preReleaseVersions", "attributes": {"platform": platform, "version": version}}
    return row, release


def page(builds):
    return {"data": [row for row, _ in builds], "included": [version for _, version in builds]}


class ChannelTests(unittest.TestCase):
    def setUp(self):
        self.group = {"id": "public", "attributes": {"name": beta.GROUP, "isInternalGroup": False}}
        self.apps = {asc.BUNDLE_ID: "primary"}
        self.builds = {"primary": [build("IOS"), build("MAC_OS")]}
        self.approval = Mock()
        self.approval.revision.return_value = "a" * 40
        self.directory = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.object(asc, "RELEASES", self.directory))
        self.upload = self.directory / "beta-231/ios-upload.json"
        self.upload.parent.mkdir()
        self.receipt = dict(platform="ios", build="231", version="1.0.8", action="upload", revision="a" * 40,
                            environment="beta", channel="testflight", bundle=asc.BUNDLE_ID)
        self.upload.write_text(json.dumps(self.receipt))
        self.output = io.StringIO()
        self.enterContext(contextlib.redirect_stdout(self.output))
        self.enterContext(patch.object(beta, "owner_approval", return_value=self.approval))
        self.send = self.enterContext(patch.object(beta, "send", return_value={}))
        self.get = self.enterContext(patch.object(asc, "get", side_effect=self.reply))

    def reply(self, path, **params):
        if path == "/v1/apps":
            bundle = params["filter[bundleId]"]
            if bundle not in self.apps:
                return {"data": []}
            return {"data": [{"id": self.apps[bundle], "attributes": {"bundleId": bundle}}]}
        if path == "/v1/builds":
            return page(self.builds[params["filter[app]"]])
        if path == "/v1/apps/primary/appStoreVersions":
            return {"data": [{"attributes": {"platform": "IOS", "versionString": "1.0.2", "appStoreState": "READY_FOR_SALE"}}]}
        if path == "/v1/apps/primary/betaGroups":
            return {"data": [self.group]}
        self.fail(f"Unexpected request to {path}")

    def publish(self, *args):
        with patch.object(sys, "argv", ["asc-public-beta.py", "231", *args]):
            beta.main()

    def test_status_and_plan_share_the_primary_app_history(self):
        self.builds["primary"].append(build("IOS", number="241", expired=True))
        with patch.object(status, "_load_asc", return_value=asc):
            seen = status.apple()
        self.assertEqual(status.next_build_number([], seen)[0], 242)
        self.assertEqual(seen, asc.uploaded_build_numbers())
        self.assertIn("READY_FOR_SALE", self.output.getvalue())
        self.assertNotIn("no .beta app record", self.output.getvalue())
        self.assertEqual({c.kwargs["filter[bundleId]"] for c in self.get.call_args_list
                          if c.args[0] == "/v1/apps"}, {asc.BUNDLE_ID})

    def test_older_upload_pages_stay_scoped_to_the_original_app(self):
        first = page(self.builds["primary"])
        first["links"] = {"next": "/v1/builds?cursor=more"}
        self.get.side_effect = [first, page([build("IOS", number="239", app="primary")])]
        self.assertEqual(asc.build_numbers(asc.app_builds("primary")), [231, 231, 239])
        last = self.get.call_args.kwargs
        self.assertEqual(last["cursor"], "more")
        self.assertEqual(last["filter[app]"], "primary")

    def test_missing_primary_or_apple_error_stops_before_writes(self):
        for result, message in (({"data": []}, "No primary"), ({"error": 403, "body": "denied"}, "403")):
            self.get.side_effect = None
            self.get.return_value = result
            with patch.object(status, "_load_asc", return_value=asc):
                self.assertEqual(status.apple(), [])
            self.assertIn(message, self.output.getvalue())
            with self.assertRaisesRegex(ValueError, message):
                asc.uploaded_build_numbers()
            with self.assertRaisesRegex(SystemExit, message):
                self.publish("--apply")
        self.send.assert_not_called()

    def test_shared_app_does_not_make_app_store_builds_distributable_as_betas(self):
        self.upload.unlink()
        with self.assertRaisesRegex(SystemExit, "Missing"):
            self.publish("--apply")
        for key, value in dict(platform="mac", version="1.0.9", channel="appstore", environment="production",
                               action="prepare", build="230", revision="b" * 40, bundle=asc.BUNDLE_ID + ".beta").items():
            with self.subTest(field=key):
                self.upload.write_text(json.dumps({**self.receipt, key: value}))
                with self.assertRaisesRegex(SystemExit, "Wrong"):
                    self.publish("--apply", "--review-notes", __file__)
        self.send.assert_not_called()
        self.approval.consume.assert_not_called()

    def test_app_store_requires_its_own_upload_receipt(self):
        path = self.directory / "stable-231/ios-upload.json"
        path.parent.mkdir()
        path.write_text(self.upload.read_text())
        with self.assertRaisesRegex(ValueError, "Wrong"):
            asc.require_ios_upload("231", "appstore")
        store = dict(self.receipt, channel="appstore", environment="production")
        path.write_text(json.dumps(store))
        self.assertEqual(asc.require_ios_upload("231", "appstore", "1.0.8"), store)

    def test_no_distribution_before_approval(self):
        self.approval.require.side_effect = SystemExit(3)
        with self.assertRaises(SystemExit):
            self.publish("--apply")
        self.get.assert_not_called()
        self.send.assert_not_called()

    def test_public_beta_requires_exact_app_and_external_group(self):
        self.get.side_effect = None
        primary = {"id": "primary", "attributes": {"bundleId": asc.BUNDLE_ID}}
        for matches in ([{"id": "other", "attributes": {"bundleId": asc.BUNDLE_ID + ".beta"}}], [primary, primary]):
            self.get.return_value = {"data": matches}
            with self.assertRaisesRegex(SystemExit, "exact bundle"):
                self.publish("--apply")
        self.get.side_effect = self.reply
        self.group["attributes"]["isInternalGroup"] = True
        with self.assertRaisesRegex(SystemExit, "external"):
            self.publish("--apply")
        self.send.assert_not_called()

    def test_invalid_or_mismatched_ios_build_stops_before_the_first_write(self):
        ios = build("IOS")
        for rows in ([ios, ios], [build("IOS", expired=True)], [build("IOS", state="INVALID")],
                     [build("IOS", app="other")], [build("IOS", number="230")], [build("IOS", version="1.0.7")]):
            with self.subTest(builds=rows):
                self.builds["primary"] = rows
                with self.assertRaises(SystemExit) as error:
                    self.publish("--apply")
                self.assertNotIn("wait until Apple", str(error.exception))
                self.send.assert_not_called()

    def test_waits_for_ios_only(self):
        for rows in ([], [build("MAC_OS")], [build("IOS", state="PROCESSING")]):
            self.builds["primary"] = rows
            with self.assertRaisesRegex(SystemExit, "wait until Apple"):
                self.publish()
        self.send.assert_not_called()
        self.approval.consume.assert_not_called()

    def test_rejects_explicit_mac_distribution(self):
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            self.publish("--apply", "--platform", "MAC_OS")
        self.send.assert_not_called()

    def test_dry_run_and_explicit_single_platform(self):
        self.builds["primary"] = [build("IOS")]
        self.publish("--platform", "IOS")
        self.send.assert_not_called()
        self.approval.consume.assert_not_called()
        self.publish("--platform", "IOS", "--apply", "--no-submit")
        self.send.assert_called_once_with("POST", "/v1/betaGroups/public/relationships/builds",
                                          {"data": [{"type": "builds", "id": "primary-IOS-231"}]})

    def test_public_release_only_submits_the_primary_ios_beta(self):
        self.publish("--apply")
        self.approval.require.assert_called_once_with("beta", "231", bind_revision=True)
        self.approval.consume.assert_called_once_with("beta", "231")
        link = {"type": "builds", "id": "primary-IOS-231"}
        self.assertEqual(self.send.call_args_list, [
            call("POST", "/v1/betaGroups/public/relationships/builds", {"data": [link]}),
            call("POST", "/v1/betaAppReviewSubmissions", {
                "data": {"type": "betaAppReviewSubmissions", "relationships": {"build": {"data": link}}}})])
        self.assertEqual(self.get.call_args_list[0].kwargs["filter[bundleId]"], asc.BUNDLE_ID)
        self.assertEqual(self.get.call_args_list[-1].kwargs["filter[app]"], "primary")


if __name__ == "__main__":
    unittest.main()
