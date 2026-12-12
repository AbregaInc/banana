from copy import deepcopy
from hashlib import sha1, sha256
from io import BytesIO
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from PIL import Image

import bench
import fetch
from fixtures import PAGES, SIZE
import query
import report


class SelectionTests(unittest.TestCase):
    def test_only_a_bounded_point_or_a_single_positive_box_is_accepted(self):
        self.assertEqual(bench.parse_point("[500,500]"), ([640, 400], "point"))
        self.assertEqual(bench.parse_point("[0,0,1000,1000]"), ([640, 400], "point"))
        self.assertEqual(bench.parse_point("[1000,1000]"), ([1279, 799], "point"))
        self.assertEqual(bench.parse_point(" None "), (None, "abstain"))
        for value in ("", "null", "NaN", "true", "[1.2,2]", "[500, false]", "[1001, 2]",
                      "[-1,2]", "[[1,2]]", "[3,2,3,5]", "[1,2] [3,4]", "click [1,2]"):
            self.assertEqual(bench.parse_point(value), (None, "invalid"))

    def test_negative_cases_require_explicit_abstention(self):
        for point, kind in (([1, 2], "point"), (None, "invalid")):
            self.assertFalse(bench.score([], None, point, kind)["passed"])
        self.assertTrue(bench.score([], None, None, "abstain")["passed"])

    def test_references_require_tree_and_control_agreement(self):
        box = dict(x=1, y=2, width=10, height=10)
        frame = dict(tree='- button "Open" [disabled]', controls=[
            dict(key="open", name="Open", box=box, disabled=True)])
        self.assertEqual(bench.indexed_tree(frame), '- button B1 "Open" [disabled]')
        self.assertEqual(bench.parse_reference("B1", frame), ([6, 7], "reference"))
        for value in ("B0", "B2", "B1 B2"):
            self.assertEqual(bench.parse_reference(value, frame), (None, "invalid"))
        self.assertFalse(bench.score(frame["controls"], "open", [6, 7], "reference")["passed"])
        frame["tree"] = '- button "Open"'
        with self.assertRaises(ValueError):
            bench.indexed_tree(frame)
        with self.assertRaises(ValueError):
            bench.score(frame["controls"] * 2, "open", [6, 7], "point")

    def test_layout_replay_and_agreement_do_not_use_the_answer_to_choose(self):
        row = dict(frame="test-0", index=2, point=[5, 5], expected="a", selected="a",
                   kind="point", passed=True, disabled=False)
        a = dict(key="a", disabled=False, box=dict(x=30, y=30, width=10, height=10))
        self.assertEqual(report.stale_points([row], {"test-1": dict(controls=[a])})["miss_after_relayout"], 1)
        rows = [row, dict(row, passed=False, expected=None), dict(row, disabled=True)]
        self.assertEqual(report.agreement(rows, rows), dict(correct=1, incorrect=1, withheld=1))
        with self.assertRaises(ValueError):
            report.agreement([row], [dict(row, index=1)])

    def test_aggregate_preserves_failures_and_rejects_protocol_drift(self):
        directory = self.enterContext(TemporaryDirectory())
        folder = Path(directory)
        data = BytesIO()
        Image.new("RGB", SIZE).save(data, "PNG")
        frames = {}
        for name, spec in PAGES.items():
            for variant in range(2):
                frame = f"{name}-{variant}"
                path = folder / f"{frame}.png"
                path.write_bytes(data.getvalue())
                controls = [dict(key=k, name=k, disabled=False, box=dict(x=0, y=0, width=1, height=1))
                            for _, k in spec["tasks"] if k]
                tree = "\n".join(f'- button "{c["key"]}"' for c in controls)
                frames[frame] = dict(image=sha256(data.getvalue()).hexdigest(), controls=controls, tree=tree)
        (folder / "frames.json").write_text(json.dumps(frames))
        with patch("builtins.print"):
            result = bench.evaluate(folder, lambda *_: (None, "abstain", "private"))
        run = dict(result, version=1, adapter="holo", model=fetch.MODELS["holo"],
                   platform="test", load_ms=5, peak_mlx_bytes=10)
        saved = report.aggregate([run], frames)
        self.assertNotIn("private", json.dumps(saved))
        self.assertEqual(run["summary"]["abstentions"], 12)
        self.assertEqual(len(saved["runs"]["holo"]["failed_rows"]), 24)
        for change in (dict(fixture_sha256="bad"), dict(rows=run["rows"][1:]), dict(version=2),
                       dict(summary={}), dict(model=["other", "rev"])):
            with self.assertRaises(ValueError):
                report.aggregate([dict(run, **change)], frames)
        copy = deepcopy(run)
        copy["rows"][0]["passed"] = True
        outside = deepcopy(run)
        outside["rows"][0].update(kind="point", point=[-1, 0])
        for cases in ([copy], [run, run], [outside]):
            with self.assertRaises(ValueError):
                report.aggregate(cases, frames)
        path.write_bytes(b"changed")
        with patch("builtins.print"), self.assertRaisesRegex(ValueError, "Changed image"):
            bench.evaluate(folder, lambda *_: (None, "invalid", ""))


class QueryTests(unittest.TestCase):
    def setUp(self):
        self.action = dict(name="View", box=dict(x=20, y=30, width=10, height=20), disabled=False)
        self.entries = [("View", {"Title": "North", "Room": "Blue"}, self.action),
                        ("View", {"Title": "North", "Room": "Red"}, dict(self.action, disabled=True))]

    def resolve(self, target, **fields):
        filters = [dict(field=k, value=v) for k, v in fields.items()]
        return query.resolve(json.dumps(dict(action="View", filters=filters)), self.entries, target)

    def test_actions_and_field_names_are_the_only_model_context(self):
        prompt = query.instruction(self.entries, "View")
        for word in ["North", "Blue", "Red", "disabled", "box"]:
            self.assertNotIn(word, prompt)
        for word in ["Title", "Room", "View"]:
            self.assertIn(word, prompt)

    def test_requires_a_unique_enabled_record_including_disabled_duplicates(self):
        self.assertEqual(self.resolve("View North in BLUE", Title="North", Room="Blue"), ([25, 40], "reference"))
        for result in [self.resolve("View North"), self.resolve("View North", Title="North"),
                       self.resolve("View Red", Room="Red"), self.resolve("View North", Room="Blue"),
                       self.resolve("View bluebird", Room="Blue"), self.resolve("Review Blue", Room="Blue"),
                       self.resolve("View Blue", Missing="Blue"), self.resolve("View Gold", Room="Gold")]:
            self.assertEqual(result, (None, "abstain"))
        for raw in ["{}", "[]", "3", '{"action":"View","action":"View","filters":[]}',
                    '{"action":"View","filters":[{"field":"Room","value":true}]}']:
            self.assertEqual(query.resolve(raw, self.entries, "View"), (None, "invalid"))

    def test_catalog_binds_to_display_order_and_excludes_footer(self):
        spec = dict(action="Add", columns=["Name"], rows=[("First", "View"), ("Second", "View")])
        controls = [dict(self.action, name=name) for name in ["Add", "View", "View", "Remove"]]
        entries = query.catalog(spec, True, controls)
        self.assertEqual([label for label, _, _ in entries], ["Add", "View", "View"])
        self.assertEqual(entries[1][1], {"Name": "Second"})
        with self.assertRaises(ValueError):
            query.catalog(spec, False, controls[::-1])


class FetchTests(unittest.TestCase):
    def test_pinned_file_rejects_corruption_and_path_escape(self):
        folder = Path(self.enterContext(TemporaryDirectory()))
        record = dict(rfilename="processor/config.json", size=2, blobId=sha1(b"blob 2\0{}").hexdigest())
        with patch.object(fetch, "get", return_value=b"{}") as get:
            fetch.fetch_file("test/", folder, record)
            fetch.fetch_file("test/", folder, record)
            get.assert_called_once()
            for path in ("../out", "/out"):
                with self.assertRaises(ValueError):
                    fetch.fetch_file("test/", folder, dict(record, rfilename=path))
            (folder / record["rfilename"]).write_bytes(b"[]")
            with self.assertRaises(ValueError):
                fetch.fetch_file("test/", folder, record)
            with self.assertRaises(ValueError):
                fetch.fetch_file("test/", folder, dict(record, rfilename="weight", lfs={"sha256": "bad"}))
            self.assertFalse((folder / "weight").exists())

    def test_runtime_download_is_pinned(self):
        folder = Path(self.enterContext(TemporaryDirectory()))
        with patch.object(fetch, "get", return_value=b"unknown"):
            for key in ("dexter", "mage"):
                with self.assertRaises(ValueError):
                    fetch.runtime(key, folder)
