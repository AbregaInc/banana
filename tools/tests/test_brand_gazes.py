import json
import unittest
from pathlib import Path

from PIL import Image, ImageChops

ROOT = Path(__file__).resolve().parents[2]
DIRECTIONS = {"Center": (0, 0), "UpLeft": (-1, -1), "UpRight": (1, -1),
              "DownLeft": (-1, 1), "DownRight": (1, 1)}


def pupil_offsets(image):
    face = image.convert("RGB").resize((256, 256), Image.Resampling.LANCZOS)
    for box in ((28, 80, 118, 178), (137, 70, 228, 174)):
        red, _, blue = face.crop(box).split()
        pupil = red.point(lambda value: 255 if value < 100 else 0)
        white = blue.point(lambda value: 255 if value > 150 else 0)
        pupil_bounds = pupil.getbbox()
        eye = ImageChops.lighter(white, pupil).getbbox()
        yield tuple((sum(pupil_bounds[axis::2]) - sum(eye[axis::2])) / 2 for axis in (0, 1))


class BrandGazeTests(unittest.TestCase):
    def assert_gaze(self, path, gaze):
        with self.subTest(path=path), Image.open(path) as image:
            for offset in pupil_offsets(image):
                for distance, sign in zip(offset, DIRECTIONS[gaze]):
                    if sign:
                        self.assertGreater(sign * distance, 6)
                    else:
                        self.assertLessEqual(abs(distance), 1)

    def test_primary_icons_look_at_the_viewer(self):
        for path in (
            "Brand/BananaAppIconMaster.png",
            "Banana/Assets.xcassets/AppIcon.appiconset/AppIcon.png",
            "Banana/Assets.xcassets/AppIconBeta.appiconset/AppIconBeta.png",
            "BananaMac/Assets.xcassets/AppIcon.appiconset/icon_512x512.png",
            "BananaMac/Assets.xcassets/AppIconBeta.appiconset/icon_512x512.png",
            "BananaWatch/Assets.xcassets/AppIcon.appiconset/AppIcon.png",
        ):
            self.assert_gaze(ROOT / path, "Center")

    def test_alternate_icons_previews_dock_images_and_ai_glyphs_agree(self):
        for gaze in DIRECTIONS:
            for channel in ("AppIcons", "BetaAppIcons"):
                catalog = ROOT / "Brand" / f"{channel}.xcassets"
                choice = catalog / f"IconChoice{gaze}.imageset"
                self.assert_gaze(choice / "preview.png", gaze)
                self.assert_gaze(choice / "dock.png", gaze)
                with Image.open(choice / "dock.png") as dock:
                    self.assertEqual(dock.getpixel((0, 0))[3], 0)
                if gaze != "Center":
                    alternate = catalog / f"AppIcon{gaze}.appiconset"
                    slot, = json.loads((alternate / "Contents.json").read_text())["images"]
                    self.assertEqual((slot["platform"], slot["idiom"], slot["size"]), ("ios", "universal", "1024x1024"))
                    icon = alternate / slot["filename"]
                    with Image.open(icon) as tile:
                        self.assertEqual((tile.mode, tile.size), ("RGB", (1024, 1024)))
                    self.assert_gaze(icon, gaze)
            if gaze != "Center":
                self.assert_gaze(ROOT / "Banana/Gaze.xcassets" / f"BananaGaze{gaze}.imageset/mark.png", gaze)

    def test_only_the_eyes_change_on_the_original_face(self):
        reference = ROOT / "Brand/Explorations/BananaDefaultDimensional-v1.png"
        with Image.open(reference) as image:
            original = image.convert("RGB").resize((1024, 1024), Image.Resampling.LANCZOS)
        for gaze in DIRECTIONS:
            name = "BananaMascot.png" if gaze == "Center" else f"Gazes/{gaze}.png"
            with self.subTest(gaze=gaze), Image.open(ROOT / "Brand" / name) as master:
                diff = ImageChops.difference(original, master)
                self.assertIsNotNone(diff.getbbox())
                diff.paste(0, (128, 334, 473, 709))
                diff.paste(0, (553, 298, 905, 696))
                self.assertIsNone(diff.getbbox())

    def test_beta_badge_is_preserved_for_every_alternate(self):
        for gaze in DIRECTIONS.keys() - {"Center"}:
            path = f"AppIcon{gaze}.appiconset/icon.png"
            with Image.open(ROOT / "Brand/AppIcons.xcassets" / path) as stable, \
                 Image.open(ROOT / "Brand/BetaAppIcons.xcassets" / path) as beta:
                self.assertEqual(ImageChops.difference(stable, beta).getbbox(), (85, 88, 381, 219))
