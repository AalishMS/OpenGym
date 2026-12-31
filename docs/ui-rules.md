---
paths:
  - "lib/screens/**/*.dart"
  - "lib/widgets/**/*.dart"
  - "lib/theme/**/*.dart"
  - "lib/auth/**/*.dart"
  - "lib/navigation/**/*.dart"
  - "lib/app_shell.dart"
---

# UI rules

How OpenGym's interface is built: widgets, headers, figures, type, wording,
colour, motion and corner radii. Read this before changing anything the user
sees. `DESIGN.md` (*UI Design*, *Accessibility*, *Motion*) explains the look
behind these rules.

`test/theme_contrast_test.dart`, `test/theme_typography_test.dart` and
`test/motion_test.dart` scan the source for them, so breaking one can fail CI.

## Widgets
- Use `const` constructors where possible
- Extract widgets into separate files under `lib/widgets/`, in the screen's
  subdirectory (`lib/widgets/workout/`, `lib/widgets/home/`, ...)
- Build a form sheet from `lib/widgets/sheet_kit.dart`: `showFormSheet`,
  `SheetFrame` (scrolling header and body, pinned actions), `SheetHeader`,
  `SettingGroup` (a hairline ledger, no card) with `SettingSwitch` and
  `ChoiceRow`, and `SheetActions` (Cancel and the answer). Numbers to tune
  are bare `FigureCell`s, as the set table shows them, or one `SettingFigure`
  on a line of its own; the chosen one docks a `FigureDock` (the keypad's
  pattern) through `SheetFrame.dock`, and back closes the dock first. Not grey
  group cards or round plus and minus steppers. One short description line at
  most; a setting's label says what it does without a subtitle, and a field
  says nothing about its limits until one is broken
- A menu that rises from the foot of the screen (a plan's, a week's, an
  exercise's) is an `ActionSheet` (`lib/widgets/action_sheet.dart`)
- Ask before a delete, clear or discard with `showConfirmDialog`
  (`lib/widgets/confirm_dialog.dart`), or with `PersistenceDialog` when the
  answer runs work that can fail. The title is a short question in the usual
  ink (*Delete week?*), the message says what goes and what stays, and the
  button names what it does, never *OK* or *Yes*. `destructive: true` puts that
  one label in error ink on the neutral ground; nothing is filled with red.
  Three answers or more stack in `StackedAnswers`, the default first and
  *Cancel* last
- A screen or view with nothing to show yet is an `EmptyState`
  (`lib/widgets/empty_state.dart`): a quiet icon, what is missing, one line on
  what fills it and, where there is something to do about it, the buttons for
  it. A control with nothing to act on, such as a search field, stays away too
- Icons are `LucideIcons`, never Material's `Icons`: the two are drawn at
  different weights
- A row's menu opens from `LucideIcons.ellipsis` (`…`) in secondary ink, and a
  header's from `LucideIcons.ellipsisVertical` (`⋮`). Always give a
  `PopupMenuButton` its `icon`; without one it draws Material's own dots
- Follow the clean, approachable product direction in `DESIGN.md`
- Prioritize readable hierarchy and familiar controls for a broad gym audience
- Keep personality restrained: use plan markers, accent details, and data
  emphasis instead of decorative themes

## Headers and back
- Every screen except Home uses `AppHeader` (`lib/widgets/app_header.dart`), a
  thin `AppBar` wrapper. The look lives in `AppBarTheme`: page-colour ground,
  permanent bottom hairline, no tint on scroll, neutral icons, accent actions.
  Don't set `backgroundColor`, `surfaceTintColor` or a title colour per screen
- Every back control is `AppBackButton`: `LucideIcons.arrowLeft` in
  `textPrimaryColor`, tooltip *Back*. Pass `onPressed` for a custom leave flow
  (unsaved changes, an in-sheet step back) and `enabled: false` while saving.
  Implied back buttons get the same arrow from `backButtonIconBuilder`
- A plan's colour dresses its own day once *Plan colors in workouts* is on
  in Settings. It is off by default, and a workout then keeps the app's
  accent. Push the workout and its summary inside `PlanTheme`
  (`lib/widgets/plan_theme.dart`), which rebuilds the theme from the plan's
  hue when the setting is on; inside it `accentColor(context)` and the other
  accent helpers already return the right colour either way, so screens and
  dialogs under it need no plan-specific code. Never paint a plan's colour
  in a workout past it. Wrap the route, never a screen's own
  body. Something that moves between two plans with the finger (the accented
  parts of the workout pager's header) wears `CarriedPlanTheme`, which
  blends their themes; wrap a button or a mark in it, never a screen, since
  everything under it that reads the theme rebuilds every frame. Everywhere
  else the accent is the app's. Home shows a plan's colour
  only in the number beside each plan; History keeps the short plan bar
  on each row and its record count in accent ink

## Figures
- Numbers that line up or change in place use `AppTypography.figures(...)`:
  Manrope with `FontFeature.tabularFigures()`, same signature as
  `trainingData`. Don't reach for JetBrains Mono for alignment; Stats and
  Settings are source-scanned for it in `test/theme_typography_test.dart`
- A figure read on its own (a readout with its own label, about 20px and up:
  Stats' headline and its rows of totals, a Dashboard tile, the workout
  summary) uses `AppTypography.headlineFigures(...)` instead: the same Manrope
  and signature with proportional figures. Tabular digits are for columns,
  axes, entry fields, counters that change in place and numbers compared
  digit by digit; at readout size a tabular `1` stands apart (`153 kg` reads
  `1 53 kg`). Stats, the Dashboard and the workout summary are source-scanned
  for a `figures` call of 20px or more

## Type sizes
- A size comes from a text-theme role (`textTheme.bodySmall`) or from
  `AppFontSize` (`lib/theme/app_typography.dart`), never a number literal.
  The scale has one step per role, named after it, plus `readout` (40) and
  `readoutLarge` (52) for headline readouts. `figures`, `headlineFigures`,
  `trainingData` and `AppWordmark` take a step: `fontSize: AppFontSize.labelSmall`.
  Where two roles share a size (12, 14), name the one that matches the
  neighbouring text. A role resized to another role's size usually wanted
  that role. There are no sizes between the steps. A source scan in
  `test/theme_typography_test.dart` fails on a `fontSize:` that contains a
  number, ternaries included

## Interface Copy
Action labels should say what happens in familiar, concise language:

- Use sentence case such as `Save`, `Cancel`, `New plan`, and `Add set`
- Preserve the `> OpenGym` wordmark as the brand signature, but do not repeat
  the `>` symbol across unrelated labels or controls
- Do not add square brackets or all-uppercase styling to general interface copy
- Prefer a clear word or a familiar icon with an accessible label over an
  unexplained glyph
- Use `Delete` unless space forces a shorter label, and keep destructive actions
  visually distinct
- One name for one thing. A best that was beaten is a *record*, marked with
  `LucideIcons.trophy`: not a PR, personal best or personal record. Weight ×
  reps is *volume*, in the user's own unit through `formatExactVolume`: not
  weight lifted, and never tonnes

## Theme & Colors
- Use theme-aware color functions from `app_theme.dart`:
  - `backgroundColor(context)` - the page
  - `surfaceColor(context)` - a *raised* ground: sheets, dialogs, menus, and
    the few cards that stand forward. Lighter than the page in both modes
    (white in light mode). For a card on the page use `RaisedCard` /
    `raisedDecoration` (`lib/widgets/raised_card.dart`), which add the edge
  - `controlFillColor(context)` - the ground of a control: fields, steppers,
    chips, segment tracks, secondary buttons, keypad keys
  - `hairlineColor(context)` - dividers, ledger and header rules, card edges
  - `selectedGroundColor(context)` - a chosen tile or row among filled ones,
    paired with an accent edge (the accent wash in dark mode, white in light)
  - `borderColor(context)` - 3:1, only for the edge of an *unfilled* control
    (unselected radio, off switch, empty week bar). Never round a container
  - `raisedShadow(context)` - the soft shadow a raised card casts in light
    mode; empty in dark mode
  - `textPrimaryColor(context)` - main text
  - `textSecondaryColor(context)` - secondary text
  - `accentColor(context)` - the accent as **ink**: text, icons, hairlines
  - `accentFillColor(context)` - the accent as a **ground**: anything with a
    label or glyph painted on top of it
  - `accentMutedColor(context)` / `accentDimColor(context)` - the two opaque
    washes between the background and the fill, for ramps like the heatmap
  - `onAccentColor(context)` - text/icons drawn *on* `accentFillColor`
  - `accentOnMutedColor(context)` - accent ink on the `accentMuted` wash: the
    label of a tonal button (`AppButton.tonal`, `tonalButtonStyle`)
  - `onAccentSoftColor(context)` - the quieter second line on
    `accentFillColor`: a block painted in the accent or, under `PlanTheme`,
    in a plan's colour (the workout summary's)
  - `onColor(ground)` - text/icons drawn on any other coloured ground
- Every one of these is *solved* against the real ground for a WCAG target, per
  accent and per mode - see `lib/theme/tones.dart`. Never reintroduce a
  hand-picked hex: a hex cannot be checked, only a relationship can
- **Elevation reads as light.** A raised surface is lighter than the page in
  both modes - never darker. Light mode once stepped cards *down* to `#E3E3E3`
  with a 1.9:1 outline, which made every sheet, dialog, field and tile a grey
  slab. The lift is a small perceptual step (OKLab lightness), not a contrast
  ratio: WCAG's `+0.05` term dominates near black, so the same ratio buys dark
  mode ~2.4x the step, which is how a "quiet" card once came out `#2F2F2F`.
  Because the step is small, a raised card on the page always has an edge as
  well: a shadow in light mode, a hairline in dark mode. Only a control's fill
  sits darker than the page. Contrast ratios stay the metric for anything that
  has to be **read** - ink is solved against the hardest of page, surface and
  control fill (`hardestGroundFor`)
- **Controls are fills, not outlines.** Text fields are filled and ring only for
  focus or an error (`RingInputBorder`, from the theme - don't override
  `border:` per field); secondary buttons are filled neutrals; selection in a
  menu is a check and weight, not a wash. Don't draw `Border.all` round a
  container to separate it: use a hairline rule, or raise it
- Dark mode is meant to read as **black**, not as a tinted charcoal: the neutral
  seed is achromatic on purpose, so the accent is the only thing carrying a hue.
  Don't give the neutrals a cool or warm cast
- Never hardcode colors like `Colors.white` or `Colors.black` for UI
- **`accent` is ink, `accentFill` is a ground - never swap them.** They are
  solved against different targets, so `accent` is the darker of the two in
  light mode. Painting `onAccentColor` on `accentColor` scores 3.63:1 on every
  accent, which is how 23 filled buttons and snackbars ended up failing AA
- Anything drawn on a coloured ground asks for its foreground:
  - accent ground (filled button, selected chip/tab, accent snackbar) →
    `accentFillColor(context)` for the ground, `onAccentColor(context)` on it
  - any other coloured ground (a plan's colour, `errorColor(context)`, an RPE
    swatch, a palette chip) → `onColor(thatGround)`
  - `onColor` is the single place in the app allowed to name black or white;
    a literal `Colors.black` foreground is a bug waiting for a dark accent
  - exception: alpha-only `ShaderMask` stops under `BlendMode.dstIn`, where
    black/white mean opaque/transparent rather than a colour — comment those
- Use `accent.withAlpha(value)` for splash/highlight effects. A translucent
  wash is fine as a *tint*; it is not fine as a step in a ramp that carries
  meaning, because it composites differently on a card than on the page - use
  the opaque `accentMuted`/`accentDim`/`accentFill` steps there
- `test/theme_contrast_test.dart` enforces all of the above for every accent in
  both modes, including a source scan for the ink/ground swap. If it fails, the
  colour is wrong - don't relax the target

## Motion
- Motion has four jobs: continuity, feedback, change and first arrival. If you
  can't say in one sentence which one a motion does, leave it out. DESIGN.md's
  Motion section has the rules and the list of what does not animate
- Build from the primitives in `lib/widgets/motion/` before writing motion by
  hand. Each one handles reduced motion itself:
  - `PressScale` - a tappable card or tile gives under the finger. Pass its
    `onHighlightChanged` to the object's own `InkWell`. `RaisedCard` already
    applies it. Not for rows, text buttons or icon buttons; ink is their
    response
  - `PressGive` - a filled button or keypad key gives the moment a finger
    lands and springs back. It watches the pointer only, so wrap any button;
    `AppButton` already applies it to every kind but text. Pass
    `enabled: false` while the child is disabled
  - `Entrance` - content new to the screen fades and lifts in once, with
    `index` to stagger a small batch. It never replays; pass `animate: false`
    for content that was already there
  - `Collapsible` - a region that folds open and closed, and leaves the tree
    once closed so tests and screen readers don't find hidden controls. It is
    inert from the moment it starts to close (no taps, focus or semantics), so
    don't wrap it in `IgnorePointer`/`ExcludeFocus`/`ExcludeSemantics`.
    `initiallyOpen: true, open: false` folds something that has just gone out
    of its place and reports `onClosed`
  - `StateSwitcher` - one keyed state crosses to the next in place (loading to
    content, one label for another), optionally easing its size
  - `PageSwitcher` - one keyed page trades places with the next along a
    horizontal axis, `forward` going deeper. `PageSwitchTransition` is the
    same trade on your own animation, for two pages that both stay alive.
    Never give both pages one `ScrollController`: both are attached while
    they cross, and a controller with two positions throws (the desktop
    scrollbar reads it). Give each copy its own with `OwnScrollController`
    (`lib/widgets/own_scroll_controller.dart`), which hands the screen the
    newest; the same goes for a list that crosses with itself in a
    `StateSwitcher`. Build pages outside anything that rebuilds per frame.
    Its fade intervals (`PageSwitchTransition.leavingFade`, `.arrivingFade`)
    are public for a trade driven another way. The workout's plans are not
    a trade but a pager (`PlanPager`): the logs sit side by side and move
    with the finger
  - `SurfaceFade` - a whole surface replaced by another fades in from
    `SurfaceFade.floor` when its `identity` changes: main tabs, Home's
    content, the auth gate. It skips muted tickers, reduced motion and a
    first load from a null identity
  - `PatientProgress` - a progress indicator that shows only after
    `AppMotion.patience`, faded in place or with `fold` opened as a region.
    Pass the progress while work runs and null when it is done
  - `RollingFigure` (`lib/widgets/rolling_figure.dart`) - a headline number
    that changed
- Open every dialog with `showAppDialog` and every modal sheet with
  `showAppSheet` (`lib/widgets/motion/app_modals.dart`); a sheet pushed as its
  own route passes `appSheetAnimationStyle(context)`. Same arguments as
  `showDialog`/`showModalBottomSheet`. `test/motion_test.dart` fails on a direct
  call
- Push pages with `MaterialPageRoute`. `buildTheme` sets each platform's
  transition, which carries Android's predictive back and iOS's edge swipe;
  don't write a `PageRouteBuilder` for an ordinary push
- Motion written by hand uses the tokens in `lib/theme/motion.dart`:
  `AppMotion.press` (90ms, a press landing), `.quick` (150ms flips), `.standard` (220ms regions), `.enter`
  (280ms arrivals), `.long` (400ms large moves), `.stagger` (40ms),
  `.patience` (300ms before a progress indicator shows), distances `.lift`
  (8), `.shift` (24) and `.scale` (0.97), and the `.settle` spring for
  gesture-driven settles. Arrive on `AppMotion.curve`;
  settle on `AppMotion.spring` (a slight overshoot) only for something the
  user did or earned, never for a value read while it moves; leave by passing
  `AppMotion.exit` as the reverse curve; something already on screen
  travelling to another place on screen moves on `AppMotion.move`. Under
  reduced motion, jump a `PageController` or scroll position rather than
  animating it over zero time, which asserts. Wrap durations in
  `AppMotion.of(context, …)` so reduced motion makes them immediate, except
  on `AnimatedSize`, which asserts at zero duration: leave it out of the tree
  under reduced motion
- A change made while the screen is covered (a pushed page, another tab)
  lands at rest: check `TickerMode.valuesOf(context).enabled` before
  animating it
- Animate opacity and transforms, not the layout of large subtrees. Content
  is in the tree, tappable and announced from its first frame, and nothing
  waits for an animation. Nothing loops (it hangs `pumpAndSettle`) except a
  progress indicator during real work and the keypad's caret; dispose
  controllers
- Haptics go through `lib/utils/haptics.dart` (`selection`, `lift`,
  `confirm`, `celebrate`), never `HapticFeedback` directly; the keypad keeps
  its own key clicks

## Corner Radii
- Use the tokens from `lib/theme/radii.dart`, never a literal `BorderRadius`:
  - `AppRadius.dialog` - dialogs and anything else over a scrim (sheets use
    `AppRadius.sheet`, the same radius on the top corners)
  - `AppRadius.card` - cards, panels, bordered content boxes
  - `AppRadius.pill` - fully round: header actions, filter and week pills
  - `AppRadius.button` / `.field` - buttons, full-width tap targets, inputs
  - `AppRadius.chip` / `.control` - pills, tabs, steppers, small selectables
  - `AppRadius.badge` - index pills, swatches, anything under ~24px
  - `AppRadius.micro` - heatmap cells, drag handles, chart bar caps
  - `AppRadius.sheet` / `.cardTop` / `.cardBottom` / `.leftCap` / `.rightCap` -
    partial rounding for sheets, card headers/footers, joined segments
- Never leave a full-perimeter `BoxDecoration` (one with `Border.all`) unrounded
- Single-edge `Border(top:/bottom:/left:/right:)` decorations are hairline rules,
  not boxes - leave them square
- Any `InkWell` wrapping a rounded box needs the same token on its own
  `borderRadius:`, or the splash squares off the corner on press

## Gestures and scrolling

- **Gesture conflicts**: Use angle-based disambiguation for horizontal vs vertical swipe
- **Week tab scroll**: Use `ScrollController` with `addPostFrameCallback` for initial position
