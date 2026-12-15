import contextlib
import importlib.util
import io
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


def build(platform, number="231", app="beta", version="1.0.8", state="VALID", expired=False):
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
        self.apps = {asc.BUNDLE_ID: "primary", asc.BETA_BUNDLE_ID: "beta"}
        self.builds = {"primary": [build("IOS", number="217", app="primary")],
                       "beta": [build("IOS"), build("MAC_OS")]}
        self.approval = Mock()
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
        if path == "/v1/apps/beta/betaGroups":
            return {"data": [self.group]}
        self.fail(f"Unexpected request to {path}")

    def publish(self, *args):
        with patch.object(sys, "argv", ["asc-public-beta.py", "231", *args]):
            beta.main()

    def test_primary_is_default_and_beta_has_its_own_identity(self):
        self.assertEqual(asc.app_for_bundle(), "primary")
        self.assertEqual(asc.BETA_BUNDLE_ID, asc.BUNDLE_ID + ".beta")
        self.assertEqual(asc.app_for_bundle(asc.BETA_BUNDLE_ID), "beta")

    def test_status_and_release_plan_count_both_apps_including_old_primary_uploads(self):
        for app in ("primary", "beta"):
            with self.subTest(highest=app):
                self.builds[app].append(build("IOS", number="241", app=app, expired=True))
                with patch.object(status, "_load_asc", return_value=asc):
                    seen = status.apple()
                self.assertEqual(status.next_build_number([], seen)[0], 242)
                self.assertEqual(seen, asc.uploaded_build_numbers())
                self.builds[app].pop()
        output = self.output.getvalue()
        for text in ("Beta TestFlight", "Primary", "READY_FOR_SALE"):
            self.assertIn(text, output)

    def test_older_upload_pages_stay_scoped_to_the_original_app(self):
        first = page(self.builds["primary"])
        first["links"] = {"next": "/v1/builds?cursor=more"}
        self.get.side_effect = [first, page([build("IOS", number="239", app="primary")])]
        self.assertEqual(asc.build_numbers(asc.app_builds("primary")), [217, 239])
        last = self.get.call_args.kwargs
        self.assertEqual(last["cursor"], "more")
        self.assertEqual(last["filter[app]"], "primary")

    def test_absent_beta_record_is_informational_but_never_falls_back_to_primary(self):
        del self.apps[asc.BETA_BUNDLE_ID]
        with patch.object(status, "_load_asc", return_value=asc):
            self.assertEqual(status.apple(), [217])
        self.assertIn("no .beta app record", self.output.getvalue())
        self.assertEqual(asc.uploaded_build_numbers(), [217])
        with self.assertRaisesRegex(SystemExit, "separate .beta"):
            self.publish("--apply")
        self.send.assert_not_called()

    def test_apple_errors_are_visible_and_distinct_from_a_missing_app(self):
        self.get.side_effect = lambda path, **params: (
            {"error": 403, "body": "permission denied"}
            if params.get("filter[bundleId]") == asc.BETA_BUNDLE_ID else self.reply(path, **params))
        with patch.object(status, "_load_asc", return_value=asc):
            self.assertEqual(status.apple(), [217])
        self.assertIn("403", self.output.getvalue())
        self.assertNotIn("no .beta app record", self.output.getvalue())
        with self.assertRaisesRegex(ValueError, "permission denied"):
            asc.uploaded_build_numbers()

    def test_no_distribution_before_approval(self):
        self.approval.require.side_effect = SystemExit(3)
        with self.assertRaises(SystemExit):
            self.publish("--apply")
        self.get.assert_not_called()
        self.send.assert_not_called()

    def test_public_beta_requires_exact_app_and_external_group(self):
        self.get.side_effect = None
        primary = {"id": "primary", "attributes": {"bundleId": asc.BUNDLE_ID}}
        for matches in ([primary], [primary, primary]):
            self.get.return_value = {"data": matches}
            with self.assertRaisesRegex(SystemExit, "exact bundle"):
                self.publish("--apply")
        self.get.side_effect = self.reply
        self.group["attributes"]["isInternalGroup"] = True
        with self.assertRaisesRegex(SystemExit, "external"):
            self.publish("--apply")
        self.send.assert_not_called()

    def test_invalid_or_incomplete_build_sets_stop_before_the_first_write(self):
        ios = build("IOS")
        for rows in ([ios, ios, build("MAC_OS")], [ios, build("MAC_OS", expired=True)], [ios, build("MAC_OS", state="INVALID")],
                     [ios, build("MAC_OS", app="primary")], [ios, build("MAC_OS", number="230")],
                     [ios, build("MAC_OS", version="1.0.7")]):
            with self.subTest(builds=rows):
                self.builds["beta"] = rows
                with self.assertRaises(SystemExit) as error:
                    self.publish("--apply")
                self.assertNotIn("wait until Apple", str(error.exception))
                self.send.assert_not_called()
                self.approval.consume.assert_not_called()

    def test_release_wrapper_retries_missing_or_processing_platforms(self):
        ios, mac = build("IOS"), build("MAC_OS")
        for rows in ([], [ios], [mac], [ios, build("MAC_OS", state="PROCESSING")],
                     [build("IOS", state="PROCESSING"), mac]):
            with self.subTest(builds=rows):
                self.builds["beta"] = rows
                with self.assertRaisesRegex(SystemExit, "wait until Apple"):
                    self.publish()
                self.send.assert_not_called()
                self.approval.consume.assert_not_called()

    def test_dry_run_and_explicit_single_platform(self):
        self.builds["beta"] = [build("IOS")]
        self.publish("--platform", "IOS")
        self.send.assert_not_called()
        self.approval.consume.assert_not_called()
        self.publish("--platform", "IOS", "--apply", "--no-submit")
        self.send.assert_called_once_with("POST", "/v1/betaGroups/public/relationships/builds",
                                          {"data": [{"type": "builds", "id": "beta-IOS-231"}]})

    def test_publish_and_submit_only_both_beta_builds(self):
        self.publish("--apply")
        self.approval.require.assert_called_once_with("beta", "231", bind_revision=True)
        self.approval.consume.assert_called_once_with("beta", "231")
        expected = []
        for platform in ("IOS", "MAC_OS"):
            link = {"type": "builds", "id": f"beta-{platform}-231"}
            expected.append(call("POST", "/v1/betaGroups/public/relationships/builds", {"data": [link]}))
            expected.append(call("POST", "/v1/betaAppReviewSubmissions", {
                "data": {"type": "betaAppReviewSubmissions", "relationships": {"build": {"data": link}}}}))
        self.assertEqual(self.send.call_args_list, expected)
        self.assertEqual(self.get.call_args_list[0].kwargs["filter[bundleId]"], asc.BETA_BUNDLE_ID)
        self.assertEqual(self.get.call_args_list[-1].kwargs["filter[app]"], "beta")


if __name__ == "__main__":
    unittest.main()
