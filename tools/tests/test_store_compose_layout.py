"""In the headline-only layout every picture on a platform is the same box.

Different crops, panel widths and alignments used to give each frame a picture of its own height
and position; a phrase-only frame set is read as a series, so the pictures must line up.
"""
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
COMPOSE = ROOT / "tools/app-store/compose.py"


def manifest(scenes, platform):
    base = json.loads((ROOT / "tools/app-store/manifest.json").read_text())
    base["capture"]["headline_only"] = True
    for key in [k for k in base if k.endswith("_scenes")]:
        del base[key]
    base[f"{platform}_scenes"] = scenes
    return base


def scene(index, **kw):
    return {"id": f"s{index}", "mode": "feature", "headline": "A phrase\nof words", "background": "ivory",
            "foreground": "ink", "accent": "yellow", **kw}


def run(platform, scenes, raw_size):
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        (tmp / "m.json").write_text(json.dumps(manifest(scenes, platform)))
        raw = tmp / "raw.png"
        Image.new("RGB", raw_size, (250, 250, 250)).save(raw)
        out = []
        for s in scenes:
            dest = tmp / f"{s['id']}.png"
            subprocess.run([sys.executable, str(COMPOSE), "--platform", platform, "--manifest", str(tmp / "m.json"),
                            "--raw", str(raw), "--output", str(dest), "--scene", s["id"]], check=True)
            out.append(Image.open(dest).convert("RGB"))
        return out


def picture_rows(image, x):
    """The rows at column x that are the picture's dark border (not the page or the colour block)."""
    return [y for y in range(image.height) if sum(image.getpixel((x, y))) < 200]


class HeadlineOnlyLayoutTests(unittest.TestCase):
    def test_every_iphone_picture_has_the_same_top_and_bottom(self):
        scenes = [scene(0, crop=[0, 0.06, 1, 0.795], align="right"),
                  scene(1, crop=[0, 0.065, 1, 0.595], align="left"),
                  scene(2, crop=[0, 0.06, 1, 0.885], panel_width=1000, align="right"),
                  scene(3, crop=[0, 0.075, 1, 0.8]),
                  scene(4, crop=[0, 0.06, 1, 0.5], stack={"top": 0.5, "from": "raw", "from_top": 0.6})]
        boxes = []
        for image in run("iphone", scenes, (1320, 2868)):
            # The border runs down the picture's left edge, 100 px in from the frame's.
            rows = picture_rows(image, 104)
            boxes.append((rows[0], rows[-1], min(x for x in range(image.width) if sum(image.getpixel((x, 1500))) < 200)))
        self.assertEqual(len(set(boxes)), 1, boxes)

    def test_every_ipad_picture_is_the_same_height(self):
        scenes = [scene(0, crop=[0, 0.021, 1, 0.979]), scene(1, crop=[0, 0.1, 1, 0.5]), scene(2, crop=[0, 0, 1, 1])]
        heights = set()
        for image in run("ipad", scenes, (2752, 2064)):
            rows = picture_rows(image, 905)
            heights.add((rows[0], rows[-1]))
        self.assertEqual(len(heights), 1, heights)


if __name__ == "__main__":
    unittest.main()
