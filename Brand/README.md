# Banana brand masters

Edit `BananaMascot.svg` to change the face. Its paths and gradients trace the
dimensional logo in `Explorations/`. The default looks straight ahead. Both pupils
and their catchlights share one SVG group, clipped to the eye whites. A straight
gaze moves that group 16 units along one axis of the 256-unit viewBox. A diagonal
gaze moves it 16 units on both axes.

Run `python3 tools/app-store/brand.py` to rebuild the eight SVGs in `Gazes/`, the
native PNGs, website marks, and both App Store brand packages. The exporter uses
librsvg and Pillow. `BananaMascot.png` is the opaque 1024px export of the default.
The app targets include their own `AppIcons.xcassets`, `BetaAppIcons.xcassets` or, for Banana Next,
the green `NextAppIcons.xcassets`.
The eight alternate Home Screen icons and their Settings previews carry the same
badge as the installed app. Mac uses the masked rendition from the same catalog
for its Dock icon and restores the selection on launch. Watch uses the centered
primary icon.

AI controls use three layers in `Banana/Gaze.xcassets`. The exporter takes the
stationary face, the pupils with their catchlights, and the eye mask from the same
SVG. SwiftUI moves the pupil layer for 200 ms and clips it to the eye whites.
A new target takes over from the current position. Reduce Motion applies the
new position immediately. The face keeps the brand mark’s continuous rounded
rectangle at every size.

Pass the control’s placement relative to its active content to `BananaAIIcon`. A mark
beside a label looks along the row. A corner control looks diagonally inward.
When the chat composer or wide search field gains focus, its button turns toward
the field. Calendar fill-in looks up while reading the event title. The Mail footer
faces straight up in the middle third of the draft and diagonally inward at the sides.
Leading and trailing placements follow the reading direction. The icon picker
keeps each gaze in its physical compass position in either reading direction.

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
