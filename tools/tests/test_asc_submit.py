"""tools/asc-submit.py submits only a manual-release draft that has the named build, once."""
import importlib.util
import os
import tempfile
from pathlib import Path
import unittest
from unittest.mock import Mock, patch


def load():
    spec = importlib.util.spec_from_file_location("asc_submit", Path(__file__).resolve().parents[1] / "asc-submit.py")
    module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
    return {"plan": module.plan, "build_to_attach": module.build_to_attach}

def version(platform, build="83", release="MANUAL", vid="v1"):
    return {"id": vid, "attributes": {"platform": platform, "versionString": "1.0", "appVersionState": "PREPARE_FOR_SUBMISSION", "releaseType": release}, "build": build}


class PlanTests(unittest.TestCase):
    def setUp(self):
        self.plan = load()["plan"]

    def test_submits_the_one_manual_draft_with_the_build(self):
        self.assertEqual(self.plan("IOS", [version("IOS"), version("MAC_OS", vid="v2")], [], "83"), ("submit", "v1", None))

    def test_refuses_another_build_or_automatic_release(self):
        self.assertEqual(self.plan("IOS", [version("IOS", build="82")], [], "83")[0], "stop")
        self.assertEqual(self.plan("IOS", [version("IOS", release="AFTER_APPROVAL")], [], "83")[0], "stop")
        self.assertEqual(self.plan("IOS", [], [], "83")[0], "stop")

    def test_reuses_an_unsubmitted_submission_and_stops_on_a_submitted_one(self):
        ready = {"id": "s1", "attributes": {"platform": "IOS", "state": "READY_FOR_REVIEW"}}
        waiting = {"id": "s2", "attributes": {"platform": "IOS", "state": "WAITING_FOR_REVIEW"}}
        self.assertEqual(self.plan("IOS", [version("IOS")], [ready], "83"), ("submit", "v1", "s1"))
        self.assertEqual(self.plan("IOS", [version("IOS")], [waiting], "83")[0], "stop")
        self.assertEqual(self.plan("IOS", [version("IOS")], [{"id": "s3", "attributes": {"platform": "MAC_OS", "state": "WAITING_FOR_REVIEW"}}], "83"), ("submit", "v1", None))

    def test_resubmits_a_rejected_submission_and_refuses_two_open_ones(self):
        rejected = {"id": "s4", "attributes": {"platform": "IOS", "state": "UNRESOLVED_ISSUES"}}
        ready = {"id": "s1", "attributes": {"platform": "IOS", "state": "READY_FOR_REVIEW"}}
        self.assertEqual(self.plan("IOS", [version("IOS", build="117")], [rejected], "117"), ("resubmit", "v1", "s4"))
        self.assertEqual(self.plan("IOS", [version("IOS", build="116")], [rejected], "117")[0], "stop")
        self.assertEqual(self.plan("IOS", [version("IOS")], [rejected, ready], "83")[0], "stop")

    def test_rejected_version_is_editable_but_reviewed_or_released_version_is_not(self):
        rejected = {"id": "s4", "attributes": {"platform": "MAC_OS", "state": "UNRESOLVED_ISSUES"}}
        for state in ("REJECTED", "METADATA_REJECTED", "DEVELOPER_REJECTED"):
            candidate = version("MAC_OS")
            candidate["attributes"]["appVersionState"] = state
            self.assertEqual(self.plan("MAC_OS", [candidate], [rejected], "83"), ("resubmit", "v1", "s4"))
        for state in ("WAITING_FOR_REVIEW", "IN_REVIEW", "READY_FOR_SALE"):
            candidate = version("MAC_OS")
            candidate["attributes"]["appVersionState"] = state
            self.assertEqual(self.plan("MAC_OS", [candidate], [], "83")[0], "stop")

    def test_attaches_only_the_one_processed_build_for_the_platform(self):
        pick = load()["build_to_attach"]
        builds = [{"id": "i", "platform": "IOS", "state": "VALID", "expired": False, "version": "1.0"},
                  {"id": "m", "platform": "MAC_OS", "state": "PROCESSING", "expired": False, "version": "1.0"}]
        self.assertEqual(pick("IOS", builds, "1.0"), ("attach", "i"))
        self.assertEqual(pick("MAC_OS", builds, "1.0")[0], "stop")
        self.assertEqual(pick("IOS", builds, "1.0.4")[0], "stop")


class MacLaunchGateTests(unittest.TestCase):
    def setUp(self):
        """These tests are about what happens once the owner has said to submit (tools/release/approval.py)."""
        directory = tempfile.TemporaryDirectory(); self.addCleanup(directory.cleanup)
        environment = patch.dict(os.environ, {"BANANA_APPROVAL_DIR": directory.name}); environment.start(); self.addCleanup(environment.stop)
        spec = importlib.util.spec_from_file_location("approval", Path(__file__).resolve().parents[1] / "release/approval.py")
        self.approval = importlib.util.module_from_spec(spec); spec.loader.exec_module(self.approval)

    def owner_approves(self, build="123"):
        self.approval.approve("submit", build, "yes submit build 123 for review")

    def module(self):
        spec = importlib.util.spec_from_file_location("asc_submit", Path(__file__).resolve().parents[1] / "asc-submit.py")
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        return module

    def test_missing_mac_launch_proof_stops_before_contacting_apple(self):
        module = self.module()
        self.owner_approves()
        for platforms in ([], ["--platform", "MAC_OS"]):
            with patch("sys.argv", ["asc-submit.py", "123", "--apply", *platforms]), \
                 patch.object(module, "verify_mac_launch", side_effect=ValueError("missing coverage")) as gate, \
                 patch.object(module, "asc_module") as apple:
                with self.assertRaisesRegex(SystemExit, "launch gate"):
                    module.main()
                gate.assert_called_once_with("123")
                apple.assert_not_called()

    def test_ios_submission_draft_attachment_and_read_only_planning_do_not_launch_or_gate(self):
        module = self.module()
        self.owner_approves()
        for flags in (["--apply", "--platform", "IOS"], ["--apply", "--attach"], []):
            with self.subTest(flags=flags), patch("sys.argv", ["asc-submit.py", "123", *flags]), \
                 patch.object(module, "verify_mac_launch") as gate, \
                 patch.object(module, "asc_module", side_effect=RuntimeError("read-only API boundary")):
                with self.assertRaisesRegex(RuntimeError, "API boundary"):
                    module.main()
                gate.assert_not_called()

    def test_resubmission_resolves_the_existing_item_without_adding_a_duplicate(self):
        module = self.module()
        draft = version('MAC_OS', build='123')
        submission = {'id': 's1', 'attributes': {'platform': 'MAC_OS', 'state': 'UNRESOLVED_ISSUES'}}
        item = {'id': 'item1', 'attributes': {'state': 'REJECTED'},
                'relationships': {'appStoreVersion': {'data': {'id': 'v1'}}}}
        for response in ({'data': [item]}, {'error': 500, 'body': 'unavailable'}, {'data': []}):
            with self.subTest(response=response):
                self.owner_approves()
                def get(path, **params):
                    if path == '/v1/apps':
                        return {'data': [{'id': 'app1'}]}
                    if path.endswith('/items'):
                        self.assertIn('appStoreVersion', params['fields[reviewSubmissionItems]'].split(','))
                        return response
                    return {'data': {'attributes': {'state': 'WAITING_FOR_REVIEW',
                                                    'appVersionState': 'WAITING_FOR_REVIEW'}}}
                apple = Mock()
                apple.get.side_effect = get
                success = bool(response.get('data'))
                with patch('sys.argv', ['asc-submit.py', '123', '--platform', 'MAC_OS', '--apply']), \
                     patch.object(module, 'verify_mac_launch'), \
                     patch.object(module, 'asc_module', return_value=apple), \
                     patch.object(module, 'versions_in_preparation', return_value=[draft]), \
                     patch.object(module, 'review_submissions', return_value=[submission]), \
                     patch.object(module, 'send', return_value={}) as send:
                    with self.assertRaises(SystemExit) as exit:
                        module.main()
                    self.assertEqual(exit.exception.code, 0 if success else 1)
                    if success:
                        self.assertEqual([(c.args[0], c.args[1]) for c in send.call_args_list], [
                            ('PATCH', '/v1/reviewSubmissionItems/item1'),
                            ('PATCH', '/v1/reviewSubmissions/s1')])
                        self.assertEqual(send.call_args_list[0].args[2]['data']['attributes'], {'resolved': True})
                    else:
                        send.assert_not_called()


class DraftTests(unittest.TestCase):
    def setUp(self):
        spec = importlib.util.spec_from_file_location("asc_submit", Path(__file__).resolve().parents[1] / "asc-submit.py")
        self.module = importlib.util.module_from_spec(spec); spec.loader.exec_module(self.module)

    def test_a_platform_without_a_draft_gets_one_and_a_draft_of_another_version_stops(self):
        draft_for = self.module.draft_for
        ours = version("IOS")
        self.assertEqual(draft_for("IOS", [version("MAC_OS")], "1.0"), ("create", None))
        self.assertEqual(draft_for("IOS", [ours], "1.0"), ("use", ours))
        self.assertEqual(draft_for("IOS", [ours], "1.1")[0], "stop")
        self.assertEqual(draft_for("IOS", [ours, version("IOS", vid="v3")], "1.0")[0], "stop")

    def apple(self, whats_new):
        apple = Mock()
        apple.get.return_value = {"data": [{"id": "loc", "attributes": {"locale": "en-US", "whatsNew": whats_new}}]}
        return apple

    def test_a_new_draft_is_manual_and_carries_the_notes(self):
        with patch.object(self.module, "asc_module", return_value=self.apple("Last time")), \
             patch.object(self.module, "send", side_effect=[{"data": {"id": "new"}}, {}]) as send:
            self.assertTrue(self.module.prepare("app1", [], ["IOS"], "1.0.10", "Settings from every page.", True))
        created, notes = send.call_args_list
        self.assertEqual(created.args[:2], ("POST", "/v1/appStoreVersions"))
        self.assertEqual(created.args[2]["data"]["attributes"], {"platform": "IOS", "versionString": "1.0.10", "releaseType": "MANUAL"})
        self.assertEqual(notes.args[:2], ("PATCH", "/v1/appStoreVersionLocalizations/loc"))
        self.assertEqual(notes.args[2]["data"]["attributes"], {"whatsNew": "Settings from every page."})

    def test_a_rerun_writes_nothing_already_there_and_a_dry_run_writes_nothing(self):
        draft = version("IOS")
        draft["attributes"]["versionString"] = "1.0.10"
        with patch.object(self.module, "asc_module", return_value=self.apple("Same notes")), \
             patch.object(self.module, "send") as send:
            self.assertTrue(self.module.prepare("app1", [draft], ["IOS"], "1.0.10", "Same notes", True))
            self.assertTrue(self.module.prepare("app1", [], ["IOS"], "1.0.10", "New notes", False))
            self.assertFalse(self.module.prepare("app1", [version("IOS")], ["IOS"], "1.0.10", "New notes", True))
        send.assert_not_called()

    def test_waits_for_processing_and_gives_up_on_failure_or_at_the_deadline(self):
        def build(state, platform="IOS"):
            return {"id": "b", "platform": platform, "version": "1.0.10", "state": state, "expired": False}
        for answers, expected, waits in (([[], [build("PROCESSING")], [build("VALID")]], True, 2),
                                         ([[build("PROCESSING")], [build("FAILED")]], False, 1),
                                         ([[build("PROCESSING")]] * 5, False, 3)):
            with self.subTest(expected=expected, waits=waits):
                now = [0]
                sleep = Mock(side_effect=lambda seconds: now.__setitem__(0, now[0] + seconds))
                with patch.object(self.module, "builds_numbered", side_effect=answers):
                    self.assertEqual(self.module.wait_until_processed("app1", "242", ["IOS"], 3, sleep=sleep, clock=lambda: now[0]), expected)
                self.assertEqual(sleep.call_count, waits)

    def test_ios_submission_and_attachment_require_an_app_store_upload(self):
        apple = Mock()
        apple.require_ios_upload.side_effect = ValueError("TestFlight receipt")
        for args in ([], ["--attach"]):
            with patch("sys.argv", ["asc-submit.py", "123", "--platform", "IOS", "--apply", *args]), \
                 patch.object(self.module, "owner_approval"), patch.object(self.module, "asc_module", return_value=apple), \
                 patch.object(self.module, "send") as send, self.assertRaisesRegex(SystemExit, "TestFlight receipt"):
                self.module.main()
            send.assert_not_called()
        apple.require_ios_upload.assert_called_with("123", "appstore", None)

    def test_one_apply_prepares_waits_selects_and_submits_in_that_order(self):
        directory = tempfile.TemporaryDirectory(); self.addCleanup(directory.cleanup)
        notes = Path(directory.name) / "whats-new.txt"
        notes.write_text("Settings from every page.\n")
        approval = Mock()
        calls = []
        def record(name, result):
            return lambda *args, **kwargs: calls.append(name) or result
        apple = Mock()
        apple.get.return_value = {"data": [{"id": "app1"}]}
        with patch("sys.argv", ["asc-submit.py", "242", "--platform", "IOS", "--version", "1.0.10",
                                "--whats-new", str(notes), "--wait", "30", "--apply"]), \
             patch.object(self.module, "owner_approval", return_value=approval), \
             patch.object(self.module, "verify_mac_launch") as gate, \
             patch.object(self.module, "asc_module", return_value=apple), \
             patch.object(self.module, "versions_in_preparation", return_value=[]), \
             patch.object(self.module, "review_submissions", return_value=[]), \
             patch.object(self.module, "prepare", side_effect=record("prepare", True)) as prepare, \
             patch.object(self.module, "wait_until_processed", side_effect=record("wait", True)) as wait, \
             patch.object(self.module, "attach", side_effect=record("attach", True)), \
             patch.object(self.module, "submit", side_effect=record("submit", True)):
            with self.assertRaises(SystemExit) as exit:
                self.module.main()
        self.assertEqual(exit.exception.code, 0)
        self.assertEqual(calls, ["prepare", "wait", "attach", "submit"])
        self.assertEqual(prepare.call_args.args[3:], ("1.0.10", "Settings from every page.", True))
        self.assertEqual(wait.call_args.args[1:], ("242", ["IOS"], 30))
        approval.require.assert_called_once_with("submit", "242")
        approval.consume.assert_called_once_with("submit", "242")
        gate.assert_not_called()


if __name__ == "__main__":
    unittest.main()
