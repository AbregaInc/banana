#!/usr/bin/env python3
import argparse
from functools import lru_cache
import hashlib
import importlib.util
import io
import json
from pathlib import Path
import re
import shutil
import subprocess
import xml.etree.ElementTree as ET

from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "Brand/BananaMascot.svg"
INK = "#11171B"
PUPIL_OFFSETS = {
    "Center": (0, 0),
    "UpLeft": (-16, -16),
    "Up": (0, -16),
    "UpRight": (16, -16),
    "Left": (-16, 0),
    "Right": (16, 0),
    "DownLeft": (-16, 16),
    "Down": (0, 16),
    "DownRight": (16, 16),
}
BADGES = {"beta": ("BETA", "#FFDC56"), "next": ("NEXT", "#A9EC6B")}
UNRIPE = {
    "#fff044": "#b4ee5c", "#fee637": "#a4e44c", "#fedd29": "#94da3e", "#fdd720": "#88d236",
    "#fdd31b": "#80cc31", "#fed31a": "#7bc82f", "#ffcd13": "#70bf2a", "#fec409": "#64b425",
    "#f9b805": "#56a51f", "#f7b203": "#4f9c1c", "#e89400": "#2f8a12", "#ed9800": "#2f8a12",
    "#ed9200": "#2a8010", "#c27917": "#2f6f14", "#fff285": "#dcffa8", "#995300": "#1f5a0c",
}
CATALOG_INFO = {"author": "xcode", "version": 1}
ET.register_namespace("", "http://www.w3.org/2000/svg")


def gaze_svg(gaze: str, *, rounded: bool = True) -> str:
    root = ET.parse(SOURCE).getroot()
    dx, dy = PUPIL_OFFSETS[gaze]
    root.find(".//*[@id='pupils']").set("transform", f"translate({dx} {dy})")
    if not rounded:
        root.find(".//*[@id='tile']").attrib.pop("rx")
    return ET.tostring(root, encoding="unicode") + "\n"


def unripe(svg: str) -> str:
    for ripe, green in UNRIPE.items():
        svg = svg.replace(ripe, green)
    return svg


def raster(svg: str, size: int) -> Image.Image:
    result = subprocess.run(["rsvg-convert", "--width", str(size), "--height", str(size)],
                            input=svg.encode(), capture_output=True, check=True)
    return Image.open(io.BytesIO(result.stdout)).convert("RGBA")


@lru_cache(maxsize=2 * len(PUPIL_OFFSETS))
def master(gaze: str = "Center", green: bool = False) -> Image.Image:
    svg = gaze_svg(gaze, rounded=False)
    image = raster(unripe(svg) if green else svg, 1024)
    assert image.getextrema()[3] == (255, 255), "Native icon master must be opaque"
    return image.convert("RGB")


def icon(size: int, *, gaze: str = "Center", channel: str = "stable", mac: bool = False) -> Image.Image:
    canvas = master(gaze, channel == "next").copy()
    if channel in BADGES:
        label, color = BADGES[channel]
        draw = ImageDraw.Draw(canvas)
        draw.rounded_rectangle((85, 88, 380, 218), radius=28, fill=INK)
        face = ImageFont.truetype(str(ROOT/"tools/app-store/fonts/IBMPlexMono-700.ttf"), 66)
        draw.text((232, 150), label, font=face, anchor="mm", fill=color)
    if mac:
        mask = Image.new("L", canvas.size, 0)
        ImageDraw.Draw(mask).rounded_rectangle((24, 24, 1000, 1000), radius=204, fill=255)
        canvas.putalpha(mask)
    return canvas.resize((size, size), Image.Resampling.LANCZOS)


def catalog_contents(folder: Path, **contents) -> None:
    folder.mkdir(parents=True, exist_ok=True)
    (folder / "Contents.json").write_text(json.dumps({**contents, "info": CATALOG_INFO}, indent=2) + "\n")


def export_eye_layers(catalog: Path) -> None:
    root = ET.fromstring(gaze_svg("Center", rounded=False))
    artwork = root.find("./{*}g")
    eyes = artwork.find("./{*}g[@clip-path='url(#eyes-clip)']")
    pupils = eyes.find("./{*}g[@id='pupils']")
    eyes.remove(pupils)

    def save_layer(name: str) -> None:
        folder = catalog / f"BananaGaze{name}.imageset"
        catalog_contents(folder, images=[{"filename": "layer.png", "idiom": "universal"}])
        image = raster(ET.tostring(root, encoding="unicode"), 1024)
        image.resize((256, 256), Image.Resampling.LANCZOS).save(folder / "layer.png", optimize=True)

    save_layer("Face")
    root.remove(artwork)
    root.append(pupils)
    save_layer("Pupils")
    root.remove(pupils)
    ET.SubElement(root, "{http://www.w3.org/2000/svg}rect", {
        "width": "100%", "height": "100%", "fill": "white", "clip-path": eyes.attrib["clip-path"],
    })
    save_layer("EyeMask")


def export_gazes() -> None:
    variants = SOURCE.parent / "Gazes"
    variants.mkdir(exist_ok=True)
    marks = ROOT / "Banana/Gaze.xcassets"
    catalog_contents(marks)
    export_eye_layers(marks)
    for gaze in PUPIL_OFFSETS:
        if gaze == "Center":
            continue
        (variants / f"{gaze}.svg").write_text(gaze_svg(gaze))

    for name, channel in (("AppIcons", "stable"), ("BetaAppIcons", "beta"), ("NextAppIcons", "next")):
        catalog = ROOT / "Brand" / f"{name}.xcassets"
        catalog_contents(catalog)
        for gaze in PUPIL_OFFSETS:
            choice = catalog / f"IconChoice{gaze}.imageset"
            catalog_contents(choice, images=[
                {"filename": "preview.png", "idiom": "universal"},
                {"filename": "dock.png", "idiom": "mac"},
            ])
            icon(144, gaze=gaze, channel=channel).save(choice / "preview.png", optimize=True)
            icon(512, gaze=gaze, channel=channel, mac=True).save(choice / "dock.png", optimize=True)
            native = "Next" if gaze == "Center" and channel == "next" else gaze
            if native != "Center":
                alternate = catalog / f"AppIcon{native}.appiconset"
                catalog_contents(alternate, images=[{
                    "filename": "icon.png", "idiom": "universal", "platform": "ios", "size": "1024x1024",
                }])
                icon(1024, gaze=gaze, channel=channel).save(alternate / "icon.png", optimize=True)


def monochrome() -> Image.Image:
    """Separate feature-shaped alpha glyph for red/black and other tinted faces."""
    return raster((ROOT / "Brand/BananaMonochrome.svg").read_text(), 100)


def export_store_brand(store: Path) -> None:
    output = store / "brand"
    output.mkdir(parents=True, exist_ok=True)
    names = ("BananaMark.svg", "BananaAppIcon.svg", "BananaAppIconMaster.png")
    for name in names:
        shutil.copyfile(SOURCE.parent / name, output / name)
    beta_name = "BananaBetaAppIconMaster.png"
    icon(1024, channel="beta").save(output / beta_name, optimize=True)
    manifest = store / "checksums.json"
    if manifest.exists():
        recorded = json.loads(manifest.read_text())
        for name in (*names, beta_name):
            recorded[f"brand/{name}"] = hashlib.sha256((output / name).read_bytes()).hexdigest()
        manifest.write_text(json.dumps(recorded, indent=2) + "\n")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    brand = ROOT/"Brand"
    for name in ("BananaMark.svg", "BananaAppIcon.svg"):
        shutil.copyfile(SOURCE, brand / name)
    raster(SOURCE.read_text(), 1024).save(brand / "BananaMascotReference.png", optimize=True)
    master().save(brand / "BananaMascot.png", optimize=True)
    shutil.copyfile(brand / "BananaMascot.png", brand / "BananaAppIconMaster.png")
    for folder, beta, mac in [("Banana",False,False),("Banana",True,False),
                              ("BananaMac",False,True),("BananaMac",True,True),
                              ("BananaWatch",False,False)]:
        assets = ROOT/folder/"Assets.xcassets"/("AppIconBeta.appiconset" if beta else "AppIcon.appiconset")
        for item in json.loads((assets/"Contents.json").read_text())["images"]:
            if not item.get("filename"): continue
            size = round(float(item["size"].split("x")[0])*float(item.get("scale","1x").removesuffix("x")))
            icon(size, channel="beta" if beta else "stable", mac=mac).save(assets/item["filename"], optimize=True)
    export_gazes()
    marks = ROOT/"Banana/Brand.xcassets/BrandMark.imageset"
    for item in json.loads((marks/"Contents.json").read_text())["images"]:
        size = 112*int(item["scale"].removesuffix("x"))
        icon(size).save(marks/item["filename"], optimize=True)
    widget = ROOT/"BananaWatchWidget/Assets.xcassets"
    glyph = icon(100).convert("RGBA")
    mask = Image.new("L", (100,100), 0)
    ImageDraw.Draw(mask).ellipse((0,0,99,99), fill=255)
    glyph.putalpha(mask)
    glyph.save(widget/"ComplicationIcon.imageset/complication-icon.png", optimize=True)
    old = widget/"BananaMark.symbolset"
    if old.exists(): shutil.rmtree(old)
    template = widget/"BananaMark.imageset"
    template.mkdir(exist_ok=True)
    monochrome().save(template/"mascot-template.png", optimize=True)
    (template/"Contents.json").write_text(json.dumps({"images":[{"filename":"mascot-template.png","idiom":"universal"}],
        "info":{"author":"xcode","version":1},"properties":{"template-rendering-intent":"template"}},indent=2)+"\n")
    store = ROOT / "AppStore/Generated"
    store_packages = (args.output,) if args.output else (store, store / "calendar-only")
    for output in store_packages:
        export_store_brand(output)
    spec = importlib.util.spec_from_file_location("banana_site_brand", ROOT / "LandingPage/build_site.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    module.icons(module.mark())
    module.cloud_brand()
    logo = ET.parse(SOURCE).getroot()
    logo.set("aria-hidden", "true")
    inline_svg = re.sub(r">\s+<", "><", ET.tostring(logo, encoding="unicode"))
    (ROOT / "Service/src/booking/pages/brand.gen.js").write_text(
        "export const LOGO = " + json.dumps(inline_svg) + ";\n"
        + 'export const ICON = `data:image/svg+xml,${encodeURIComponent(LOGO)}`;\n'
    )


if __name__ == "__main__":
    main()
