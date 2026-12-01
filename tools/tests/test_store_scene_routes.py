"""Every launch flag a screenshot scene uses is one the app reads.

A scene whose flag is misspelt, or was renamed in the app, still captures: it shows the plan
instead of the screen the headline describes (the Accounts scene once showed an empty day).
"""
import json
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
FLAVOURS = ROOT / "tools/app-store/flavours"


def app_source() -> str:
    return "\n".join(p.read_text(errors="replace") for p in (ROOT / "Banana").rglob("*.swift"))


class SceneRouteTests(unittest.TestCase):
    def test_every_route_flag_is_read_by_the_app(self):
        source = app_source()
        for flavour in FLAVOURS.glob("*.json"):
            manifest = json.loads(flavour.read_text())
            for key, scenes in manifest.items():
                if not key.endswith("_scenes"):
                    continue
                for scene in scenes:
                    flags = [a for a in scene.get("route", []) if a.startswith("--")]
                    for flag in flags:
                        with self.subTest(flavour=flavour.name, scene=scene["id"], flag=flag):
                            self.assertIn(f'"{flag}"', source, f"{flag} is not read anywhere in Banana/")

    def test_scene_ids_are_unique_per_platform(self):
        for flavour in FLAVOURS.glob("*.json"):
            manifest = json.loads(flavour.read_text())
            for key, scenes in manifest.items():
                if key.endswith("_scenes"):
                    ids = [s["id"] for s in scenes]
                    self.assertEqual(len(ids), len(set(ids)), f"{flavour.name} {key}")


if __name__ == "__main__":
    unittest.main()
