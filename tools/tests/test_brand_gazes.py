import hashlib
import importlib.util
import json
import re
import tempfile
import unittest
from pathlib import Path
import xml.etree.ElementTree as ET

from PIL import Image, ImageChops, ImageStat

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("brand", ROOT / "tools/app-store/brand.py")
brand = importlib.util.module_from_spec(spec)
spec.loader.exec_module(brand)
DIRECTIONS = {
    "UpLeft": (-1, -1), "Up": (0, -1), "UpRight": (1, -1),
    "Left": (-1, 0), "Center": (0, 0), "Right": (1, 0),
    "DownLeft": (-1, 1), "Down": (0, 1), "DownRight": (1, 1),
}


def pupil_offsets(image):
    face = image.convert("RGB").resize((256, 256), Image.Resampling.LANCZOS)
    for box in ((28, 80, 118, 178), (137, 70, 228, 174)):
        red, green, blue = face.crop(box).split()
        pupil = ImageChops.lighter(ImageChops.lighter(red, green), blue).point(lambda value: 255 if value < 100 else 0)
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

    def test_alternate_icons_previews_and_dock_images_agree(self):
        for gaze in DIRECTIONS:
            for channel in ("AppIcons", "BetaAppIcons", "NextAppIcons"):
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

    def test_eye_layers_match_the_svg_at_every_endpoint_and_between_poses(self):
        catalog = ROOT / "Banana/Gaze.xcassets"
        with Image.open(catalog / "BananaGazeFace.imageset/layer.png") as face, \
             Image.open(catalog / "BananaGazePupils.imageset/layer.png") as pupils, \
             Image.open(catalog / "BananaGazeEyeMask.imageset/layer.png") as eye_mask:
            mask = eye_mask.getchannel("A")
            self.assertEqual(face.size, (256, 256))
            self.assertEqual(face.getchannel("A").getextrema(), (255, 255))
            self.assertEqual(mask.getextrema(), (0, 255))
            svg = ET.fromstring(brand.gaze_svg("Center", rounded=False))
            for dx in (-16, -8, 0, 8, 16):
                for dy in (-16, -8, 0, 8, 16):
                    with self.subTest(dx=dx, dy=dy):
                        moved = Image.new("RGBA", face.size)
                        moved.paste(pupils, (dx, dy))
                        moved.putalpha(ImageChops.multiply(moved.getchannel("A"), mask))
                        frame = Image.alpha_composite(face, moved).convert("RGB")
                        svg.find(".//*[@id='pupils']").set("transform", f"translate({dx} {dy})")
                        expected = brand.raster(ET.tostring(svg, encoding="unicode"), 1024)
                        expected = expected.convert("RGB").resize(face.size, Image.Resampling.LANCZOS)
                        self.assertLess(max(ImageStat.Stat(ImageChops.difference(frame, expected)).mean), .2)
                        changes = ImageChops.difference(frame, face.convert("RGB"))
                        changes.paste((0, 0, 0), mask=mask.point(lambda value: 255 if value else 0))
                        self.assertIsNone(changes.getbbox())

    def test_eye_layers_rebuild_byte_for_byte(self):
        with tempfile.TemporaryDirectory() as temp:
            generated = Path(temp)
            brand.export_eye_layers(generated)
            expected = {Path(f"BananaGaze{layer}.imageset") / name
                        for layer in ("Face", "Pupils", "EyeMask") for name in ("layer.png", "Contents.json")}
            self.assertEqual({file.relative_to(generated) for file in generated.glob("*/*")}, expected)
            for relative in expected:
                with self.subTest(layer=relative.parent.name, file=relative.name):
                    published = ROOT / "Banana/Gaze.xcassets" / relative
                    self.assertEqual((generated / relative).read_bytes(), published.read_bytes())

    def test_all_vector_gazes_differ_by_one_translation(self):
        centered = ET.canonicalize(from_file=brand.SOURCE, strip_text=True)
        for gaze, (x, y) in DIRECTIONS.items():
            with self.subTest(gaze=gaze):
                path = brand.SOURCE if gaze == "Center" else ROOT / f"Brand/Gazes/{gaze}.svg"
                published = ET.canonicalize(from_file=path, strip_text=True)
                self.assertEqual(published, ET.canonicalize(brand.gaze_svg(gaze), strip_text=True))
                root = ET.fromstring(published)
                self.assertIsNone(root.find(".//{*}image"))
                self.assertIsNone(root.find(".//{*}feImage"))
                self.assertNotIn("data:", published)
                self.assertTrue(all(node.get("href").startswith("#") for node in root.iter() if node.get("href")))
                pupils = root.find(".//*[@id='pupils']")
                self.assertEqual([eye.get("href") for eye in pupils], ["#pupil", "#pupil"])
                self.assertEqual(pupils.get("transform"), f"translate({16 * x} {16 * y})")
                pupils.set("transform", "translate(0 0)")
                self.assertEqual(ET.canonicalize(ET.tostring(root), strip_text=True), centered)

    def test_only_the_eyes_change_in_the_rendered_icons(self):
        with Image.open(ROOT / "Brand/BananaMascot.png") as centered:
            for gaze in DIRECTIONS.keys() - {"Center"}:
                alternate = ROOT / f"Brand/AppIcons.xcassets/AppIcon{gaze}.appiconset/icon.png"
                with self.subTest(gaze=gaze), Image.open(alternate) as image:
                    diff = ImageChops.difference(centered, image)
                    self.assertIsNotNone(diff.crop((128, 334, 473, 709)).getbbox())
                    self.assertIsNotNone(diff.crop((553, 298, 905, 696)).getbbox())
                    diff.paste(0, (128, 334, 473, 709))
                    diff.paste(0, (553, 298, 905, 696))
                    self.assertIsNone(diff.getbbox())

    def test_both_catchlights_stay_visible_in_every_gaze(self):
        with Image.open(ROOT / "Brand/BananaMascot.png") as centered:
            for gaze, (x, y) in DIRECTIONS.items():
                if gaze == "Center":
                    continue
                path = ROOT / f"Brand/AppIcons.xcassets/AppIcon{gaze}.appiconset/icon.png"
                with self.subTest(gaze=gaze), Image.open(path) as image:
                    for left, top, right, bottom in ((247, 429, 310, 496), (671, 395, 740, 470)):
                        eye = centered.crop((left, top, right, bottom))
                        glint = eye.getchannel("G").point(lambda value: 255 if value > 225 else 0)
                        original = glint.histogram()[255]
                        self.assertGreater(original, 800)
                        dx, dy = 64 * x, 64 * y
                        moved = image.crop((left + dx, top + dy, right + dx, bottom + dy))
                        difference = ImageChops.difference(eye, moved).convert("L")
                        matches = ImageChops.multiply(glint, difference.point(lambda error: 255 if error < 3 else 0))
                        self.assertGreater(matches.histogram()[255] / original, .95)

    def test_public_marks_share_the_centered_svg(self):
        source = brand.SOURCE.read_bytes()
        for path in ("Brand/BananaMark.svg", "Brand/BananaAppIcon.svg", "LandingPage/site/assets/img/banana-mark.svg",
                     "Service/public/app/assets/mark.svg", "AppStore/Generated/brand/BananaAppIcon.svg",
                     "AppStore/Generated/calendar-only/brand/BananaAppIcon.svg"):
            with self.subTest(path=path):
                self.assertEqual((ROOT / path).read_bytes(), source)

    def test_published_pages_reference_the_current_icon_revision(self):
        revision = hashlib.sha256(brand.SOURCE.read_bytes()).hexdigest()[:12]
        for shell, asset in (("LandingPage/site/index.html", "mark-192.webp"),
                             ("LandingPage/templates/editorial.html", "mark-192.webp"),
                             ("Service/src/web/page.js", "mark.svg")):
            with self.subTest(shell=shell):
                page = (ROOT / shell).read_text()
                for name in (asset, "favicon-48.png"):
                    references = re.findall(rf"{re.escape(name)}(\?v=[0-9a-f]+)?", page)
                    self.assertTrue(references)
                    self.assertEqual(set(references), {f"?v={revision}"})

    def test_store_manifests_match_the_exported_icons(self):
        store = ROOT / "AppStore/Generated"
        for package in (store, store / "calendar-only"):
            recorded = json.loads((package / "checksums.json").read_text())
            for name in ("BananaMark.svg", "BananaAppIcon.svg", "BananaAppIconMaster.png", "BananaBetaAppIconMaster.png"):
                with self.subTest(package=package, name=name):
                    path = f"brand/{name}"
                    self.assertEqual(recorded[path], hashlib.sha256((package / path).read_bytes()).hexdigest())

    def test_vector_trace_preserves_the_dimensional_face(self):
        paths = (ROOT / "Brand/BananaMascot.png", ROOT / "Brand/Explorations/BananaDefaultDimensional-v1.png")
        images = []
        for path in paths:
            with Image.open(path) as image:
                images.append(image.convert("RGB").resize((256, 256), Image.Resampling.LANCZOS))
        difference = ImageChops.difference(*images)
        difference.paste(0, (30, 78, 119, 180))
        difference.paste(0, (136, 72, 227, 176))
        self.assertLess(max(ImageStat.Stat(difference).mean), 4)
        for box, channel, cutoff in (((145, 25, 236, 68), "R", 110), ((94, 173, 160, 217), "G", 130)):
            silhouettes = [i.crop(box).getchannel(channel).point(lambda v: 255 if v < cutoff else 0) for i in images]
            overlap = ImageChops.darker(*silhouettes).histogram()[255]
            union = ImageChops.lighter(*silhouettes).histogram()[255]
            self.assertGreater(overlap / union, .95)

    def test_the_direct_build_is_green_in_every_gaze(self):
        catalog = ROOT / "Brand/NextAppIcons.xcassets"
        for name in ["Next", *(DIRECTIONS.keys() - {"Center"})]:
            with self.subTest(name=name), Image.open(catalog / f"AppIcon{name}.appiconset/icon.png") as icon:
                for point in ((40, 512), (512, 60), (984, 512), (512, 960)):
                    red, green, blue = icon.getpixel(point)
                    self.assertGreater(green, red + 40)
                    self.assertGreater(red, blue)
        self.assert_gaze(catalog / "AppIconNext.appiconset/icon.png", "Center")

    def test_beta_badge_is_preserved_for_every_alternate(self):
        for gaze in DIRECTIONS.keys() - {"Center"}:
            path = f"AppIcon{gaze}.appiconset/icon.png"
            with Image.open(ROOT / "Brand/AppIcons.xcassets" / path) as stable, \
                 Image.open(ROOT / "Brand/BetaAppIcons.xcassets" / path) as beta:
                self.assertEqual(ImageChops.difference(stable, beta).getbbox(), (85, 88, 381, 219))
