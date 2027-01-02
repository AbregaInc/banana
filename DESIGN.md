# Banana Design Contract

Living UI and UX rules for Banana across macOS, iPadOS, and iOS. Pair with
[docs/design/DESIGN-SYSTEM.md](docs/design/DESIGN-SYSTEM.md) (`Shared/BananaDesign.swift` tokens)
and [docs/design/UX-PRINCIPLES.md](docs/design/UX-PRINCIPLES.md).

## 1. Platform Native — macOS, iPadOS & iOS Assembly

- **Use the desktop canvas.** Top-level macOS modules (`Notes`, `Podcasts`, `Workouts`, `Food`,
  `Taken`, `Routines`, `Review`) use native 2-pane `WorkspaceColumns` (`HSplitView`) with a
  280–360 pt sidebar and a full detail canvas—never a narrow centered iPad column floating in empty
  window space.
- **No stretched single-column iPhone lists.** Wide metric or summary panes (such as `Review` and
  `Sleep`) use balanced multi-column grids or structured tables so labels, values, and sparklines
  stay visually paired without a blank chasm down the middle.
- **No iOS push chevrons (`>`) on macOS rows.** Desktop split-view rows select in place with an
  inset rounded accent pill (`DS.Palette.accent.opacity(dark ? 0.24 : 0.14)`). Never put trailing
  `>` disclosure indicators on desktop list rows or in-place accordions.
- **Native iPad split-view sidebars & auto-selection.** Single-line navigation sidebars
  (`Settings`) use `List(selection:)` with `.listStyle(.sidebar)`. Rich multi-line or badged
  sidebars (`Mail`, `Notes`, `Library`) use `ScrollView` + `LazyVStack` on `systemGroupedBackground`
  with elevated 4-corner rounded selection pills (`secondarySystemGroupedBackground` in Light Mode /
  `tertiarySystemGroupedBackground` in Dark Mode)—never `.listStyle(.plain)` + `.tint(.gray)`,
  manual `.listRowBackground(Color)` inside `.insetGrouped` (which chops bottom corners at 90°), or
  solid `#0088FF` selection fills that collapse secondary/badge contrast below `2:1`. Auto-select the
  first item on initial load via `.onChange(of: items.first?.id, initial: true)` so detail panes
  never open blank.
- **Preserve `.insetGrouped` margins in split views.** `ReadableColumn` only overrides horizontal
  `.contentMargins` when `margin > DS.Space.l`; never apply a smaller custom margin (`0–11 pt`)
  that clips grouped card corners against the split divider.
- **Persistent split views auto-save live.** Master-detail editors (`Taken`, `Routines`, `Notes`)
  apply valid edits live with Undo and place `Delete` in the detail header or overflow menu.
  Never graft a modal `Cancel` / `Save` footer bar onto a persistent split-view pane, and never
  misalign bottom hairlines across the split seam.
- **Keep desktop pickers compact.** On macOS, constrain color swatches (`22 pt`, fixed spacing) and
  icon grids (`34×32 pt` fixed tiles) inside `LabeledContent`—never stretch them across a 650 pt
  detail pane.
- **Preserve window titles & geometry.** Detail panes inside `WorkspaceColumns` must not overwrite
  the main window title with a record date or sub-item title. The macOS main scene uses a stable
  single-window identifier (`Window("Banana", id: "main")` with `.restorationBehavior(.automatic)`),
  `applicationSupportsSecureRestorableState`, `NSQuitAlwaysKeepsWindows` registered by default, and
  `MacWindowRestorationController` (`MacWindowGeometry`) so display, Mission Control Space, zoom,
  full-screen, size, and position persist across quits, restarts, and Sparkle updates without
  touching deterministic test launches.
- **Isolate destructive actions.** Never bundle a destructive trash button inside the same toolbar
  pill next to routine actions; place it in `MoreMenu` (`PageMenu`), a context menu, or the
  isolated leading edge of a modal footer.

## 2. Modals, Sheets & Forms

- **Unified macOS sheet chrome.** Modal sheets use a consistent 48 pt header (`DS.Space.xl`
  `24 pt` horizontal grid), hairline `Divider()`, grouped form or canvas aligned flush to `24 pt`,
  and `MacSheetFooter` with optional destructive action on the leading edge and `Cancel` (`Esc`) +
  primary action (`⌘↩`) on the trailing edge.
- **iPad page sheets & aligned footers.** Modal forms and detail sheets on iPad use
  `.ipadPageSheet()` (`.presentationSizing(.page)`). Constrain bottom action bars (such as `Copy` /
  `Share` in `AvailabilitySheet`) with `.frame(maxWidth: LayoutClass.readableWidth)` *before*
  `.padding(.horizontal, DS.Space.l)` so buttons align pixel-flush with the `720 pt` cards above.
- **iOS 26 sheet confirmation pills (`SheetConfirmStyle`).** Enabled confirmation actions use
  `.buttonStyle(.borderedProminent)` tinted with `DS.Palette.accent`. Disabled confirmation actions
  use `.buttonStyle(.plain)` + `.foregroundStyle(.primary)` + `.padding(.horizontal, 10)`—never
  `.buttonStyle(.bordered)` (which draws a concentric double capsule inside the iOS 26 Liquid Glass
  platter) and never `.foregroundStyle(.secondary)` (which double-dims text to `1.14:1`), while
  preserving horizontal capsule width so `"Save"` never collapses into a pinched circle.
- **Uniform iOS `Form` picker rhythm.** `DateField`, `TimeField`, and `MomentField` apply
  `.listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))` on iOS so date/time
  rows match adjacent `50–52 pt` rows instead of bloating to `64–66 pt`. Attach `.listRowInsets`
  *outside* wrappers like `.onScrollVisibilityChange` or `.disabled` that otherwise swallow inner
  inset preferences.
- **Unboxed iOS `Form` headers.** Never put unboxed header text inside a
  `.listRowBackground(Color.clear)` `Form` row where `.insetGrouped` cell corner masks clip corners;
  use a `Section` `header:` with `.textCase(nil)`.
- **Never mutate persisted defaults on Cancel.** Bind modal form controls to local `@State` seeded
  from saved defaults and persist back to `UserDefaults` only inside `save()`.
- **Unsaved draft guard.** Any sheet where a person types freeform content or configures a record
  guards dismissal via `.unsavedDraftGuard` and disables `Save` when required fields are blank or
  invalid.
- **Natural cognitive field order (1:1 Create & Edit parity).**
  - Calendar events (`New Event` and `Edit Event`): `Event` (`Title`, `Location`, `Meet`) → `When`
    (`All-day`, `Starts`, `Ends`, `Duration`, `Repeat`) → `Guests` → `Details` (`Calendar`,
    `Alert`, `Show as`) → `Notes`. Use middle dot (`·`) consistently for calendar/account labels.
  - Reminders: `Reminder` (`Title`) → `When` (`Date` first, then `Specific time` directly above
    `Time` and `Block time`, then `Repeat`) → `Details` (`List`, `Priority`) → `Notes`.
  - Cause before effect inside compound editors (e.g., `Portion` → `Serving` → `Calories` →
    `Macros` in `Edit Meal`).
  - Keep disclosure indicators (`⌃` expanded / `⌄` collapsed) and guest dismiss controls
    (`PaletteDismissIcon`) trailing-aligned (`alignment: .trailing`) to the card's right margin
    while preserving `44 pt` tap height, and keep attendee RSVP icons column-aligned across rows.
  - Separate sibling expandable items into distinct grouped cards so child rows never visually
    blend into the next item or list actions.

## 3. Shared Controls, Contrast & Layout Invariants

- **Date & time entry.** Always use `DateField`, `MomentField`, and `TimeField`
  (`Banana/Views/Controls.swift`). On macOS, `DateField` and `MomentField` use `MacDatePickerButton`
  matched in height (`24 pt`), transparent card-matched surface fill, and hairline stroke to the
  adjacent time `DatePicker`, opening the frameless `MacMonthCalendar` popover
  (`MacDatePopoverContent`) with a single `Today` action and a solid accent circle on the selected
  day—never a nested-bezel `.graphical` `NSDatePicker`.
- **Editable inputs & macOS `.plain` placeholders.** Desktop form fields use `.roundedBorder` bezels
  with leading-aligned text (`.multilineTextAlignment(.leading)`), never borderless floating values
  across a wide pane and never decorative pencil icons. Because macOS SwiftUI renders `.plain`
  `TextField` placeholders in near-primary ink (`14–17:1`), borderless/search fields use a
  `ZStack(alignment: .leading)` with a `DS.Palette.quietText` overlay above an empty-label
  `TextField("", text: ...)` + `.accessibilityLabel(...)`.
- **WCAG AA primary CTAs, badges, dismiss icons & secondary ink.**
  - `AppButtonStyle(.primary)` on iOS resolves fills and foregrounds through `DS.FilledControl(...)`
    so primary buttons clear `>= 4.7:1` in Light and Dark Mode instead of dropping to `3.2–3.5:1`
    on raw accent blue.
  - Adaptive semantic tokens (`DS.Palette.success`, `DS.Palette.warning`, `DS.Palette.danger`,
    `DS.Palette.link`) and `DS.FilledControl(...)` guarantee `>= 4.7:1` text/glyph and fill contrast
    in Light and Dark Mode—never white on yellow (`1.41:1`), never washed-out Light red (`3.57:1`),
    and never Dark Mode cutouts.
  - Clear/remove `×` buttons use `PaletteDismissIcon` (`>= 4.8:1` Light & Dark, zero cutouts).
  - Use `DS.Palette.quietText` (`>= 4.8:1` Light & Dark) for subtitles, captions, search icons, and
    info controls where `.secondary` or `.secondaryLabel` drops below `4.5:1`.
  - Use `RowChevron` (`Color(uiColor: .tertiaryLabel)` on iOS) so `List` button rows never bleed
    pale accent-blue onto disclosure chevrons.
  - Form action links (`Add Google Meet`, `Look up by name…`, `Add item`) use
    `Color(nsColor: .linkColor)` on macOS, and `.iconButton()` uses `.buttonStyle(.plain)` so
    neutral glyphs never wash out in accent blue.
- **macOS Plan top bar (`MacPeriodPagingControls`, `MacPlanModeSwitch`).** Leading navigation
  pairs a single-line bold temporal anchor (opening `MacDatePopoverContent` on click or `G`) with
  a unified `36 pt` Liquid Glass `[ ‹ | Today | › ]` capsule (`Color.primary.opacity(0.05)` under
  `.glassEffect(.regular.interactive(), in: .capsule)`, matching `ShellField`) where `Today` uses
  `DS.Palette.quietText` on today (always enabled in Plan to scroll to now) and `DS.Palette.link`
  with an SF Symbol directional arrow when off-today. `WeatherChip` stays in one permanent
  `plannerStatus` slot and never swaps with `Today`. Trailing controls pair a `36 pt`
  `[ Day | Week ⌄ ]` segmented pill (1-click Day/Week switch, active `Week ⌄` menu for `3 Days` /
  `5 Days` / `Week`, collapsing cleanly to a single `36 pt` `Week ⌄` pill on narrow windows) with
  `MoreMenu` and Details.
- **iOS 26 toolbar & shell chrome.** Plain non-interactive titles (`ShellPageTitle`, `Workouts`,
  and iPad `Food`) apply `.sharedBackgroundVisibility(.hidden)` so they never receive clickable
  glass pills or dropdown chevrons. `Workouts` and `Food` sit directly in the shell switcher
  (`ShellPage`)—never nested under a `"Body"` dropdown-inside-a-switcher. On iPhone `Food` /
  `Taken`, use the compact `44 pt` Liquid Glass `[ Food | Taken • ]` segmented pill
  (`FoodTakenSwitch`) with `.fixedSize()` in `.topBarLeading` + `.sharedBackgroundVisibility(.hidden)`.
  Floating switcher popovers and drawers use `.regularMaterial` with a `0.5 pt` hairline border,
  full-screen scrims (no mid-row cutoff seams), `DS.Palette.link` active icons paired with primary
  active labels, and `#C7242B` white-numeral notification badges (`5.65:1` Light & Dark).
  Interactive top-bar actions (`MoreMenu`, `MobileCalendarOverflowButton`) use uniform `44×44`
  `.glassEffect(.regular.interactive(), in: .circle)` monochrome `.primary` chrome. `DateLine`
  places paired neutral `<` `>` steppers on the trailing edge.
- **Timelines & metric formatting.** `PlanPeriodMenu` passes `fills: true` so wide date ranges never
  stretch compact week grids past screen width. Mobile timelines keep `mobileTileWidth >= 78 pt`,
  legible hour/half-hour/column gridlines, and a continuous current-time rule at `zIndex(10)` above
  events. `StatValue.split` keeps compound durations (`"5h 15m"`, `"6h 49m"`) unsplit bold while
  splitting numeric+unit pairs (`"56.10 mi"`) into primary figure + subordinate unit.
- **Mail & message layout.** Never use `ScrollPosition(idType:)` + `.scrollTargetLayout()` on
  padded message stacks (snaps past subject and leading margins on mount); use
  `ScrollPosition(edge: .top)` + `ScrollViewReader`. Keep `MailMessageCard` headers top-aligned
  without artificial `44 pt` height stretch on single-line sender names, suppress `MailRowCursor`
  in compact width, and keep toolbar actions monochrome `.primary` ink with low-frequency actions
  grouped under trailing `•••`.
- **Split-view sidebar lists (macOS).** Use `ScrollView` + `LazyVStack` with inset rounded
  selection pills and adaptive sidebar surface
  (`colorScheme == .dark ? Color.white.opacity(0.055) : Color.black.opacity(0.03)`) rather than
  `.listStyle(.sidebar)` + `.scrollContentBackground(.hidden)`.
- **Menus & account/source selectors.** Use native `Toggle` items inside `Menu` so macOS draws
  selection checkmarks in the native left state gutter rather than overwriting SF Symbols with
  `"checkmark"`. Group heterogeneous sources under real non-clickable `Section("Email")` /
  `Section("Messaging")` headers, hide redundant `"All Email"` when only one account exists, place
  a `Divider()` before management actions (`Add Google Account…`, `Link WhatsApp…`), and never
  wrap a single action inside a nested submenu.
- **Empty & unknown values.** Never render double dashes (`— —`) or dangling comparison dashes;
  omit delta badges when no comparison exists.

## 4. Copy Restraint

- **Cut micro-copy nonsense.** No explanatory footers ("Rings once on your iPhone…", "Starts by
  itself.", "People you meet most come first.", "Free calming feeds…"), no apologetic disclaimers,
  and no fake System Settings toggle mockups ("Turn on Banana in Microphone").
- Only keep short, truthful status notices when an action has an immediate external consequence
  (such as emailing guests when saving a guest list change) or an error needs recovery.

## 5. Verification Bar

- Inspect every touched surface visually in **both Light and Dark Mode** at real window/device
  sizes across macOS, iPadOS, and iOS—never judge from code alone.
- Verify **interactive states**, not just resting screens: opened date popovers, expanded cards,
  scrolled guest sections, validation/disabled states, empty states, and live edits.
- Run `python3 tools/source_rules.py`, relevant unit tests, and clean disposable builds with
  `sh tools/clean-builds.sh` before finishing.

### WhatsApp

Use the shared WhatsApp theme for bubble fills, sender accents, run spacing and receipt metadata. Group adjacent messages only when the conversation, speaker, direction, day and time window agree. Keep pictures edge to edge and retain transparent sticker edges. Use the same leading sender rail as email at accessibility sizes and identify WhatsApp with an inline glyph. The chat title opens Chat Info, and split view places it in Details.
