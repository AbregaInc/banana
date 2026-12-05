# Banana brand masters

Edit `BananaMascot.svg` to change the face. Its paths and gradients trace the
dimensional logo in `Explorations/`. The default looks straight ahead. Both pupils
and their catchlights share one SVG group, clipped to the eye whites. Each
diagonal translates that group by 16 units on each axis in the 256-unit viewBox.

Run `python3 tools/app-store/brand.py` to rebuild the four SVGs in `Gazes/`, the
native PNGs, website marks, and both App Store brand packages. The exporter uses
librsvg and Pillow. `BananaMascot.png` is the opaque 1024px export of the default.
The app targets include their own `AppIcons.xcassets` or `BetaAppIcons.xcassets`.
The four alternate Home Screen icons and their Settings previews carry the same
badge as the installed app. Mac uses the masked rendition from the same catalog
for its Dock icon and restores the selection on launch. Watch uses the centered
primary icon.

AI controls use the small, full-color marks in `Banana/Gaze.xcassets`. Choose
the control’s corner relative to its content. The mark looks inward and follows
leading and trailing placements in right-to-left layouts.

The website and cloud app share the centered SVG. A 192px WebP is also available
for the website header. Public booking pages embed the SVG for their 16px footer
and use the same vector as their favicon.

## Watch red/black and tinted faces

`BananaMonochrome.svg` is a separate transparent feature glyph: eye whites, negative-space
pupils, one raised eyebrow and a simplified rounded smile. The smile is deliberately
simplified for small one-color use. It is rasterized to a 100px template with transparent
background and pupils. Full-color complications use a separate 100px circular RGBA icon.
`BananaLogo` selects the template for accented/vibrant rendering and explicitly requests
SwiftUI template rendering. The entire icon must never be an opaque mask in tinted mode,
which would turn it into a solid disc. Red/black previews are controlled tint simulations;
physical Night Mode verification still requires the owner's Watch to be reachable.

Apple controls the watch-face accent: we preserve alpha/negative space, not a forced
red color. See Apple's [WidgetRenderingMode](https://developer.apple.com/documentation/widgetkit/widgetrenderingmode) and [accented rendering](https://developer.apple.com/documentation/widgetkit/widgetrenderingmode/accented) documentation.

App Store icons update through uploaded binaries; the app-picker/public icon may retain
the prior icon until Apple processes/releases the new version. Public submission remains
on the owner's hold. Historical screenshots must not be repainted as fake new captures.
