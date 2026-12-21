# AGENTS.md - OpenGym Development Guide

This file provides guidance for AI agents working on the OpenGym Flutter project.

## Project Overview

OpenGym is an offline-first Flutter gym tracker for workout plans, active set
logging, history, records, statistics, and optional account-based sync.

- **Type**: Flutter mobile app (gym tracking)
- **State Management**: Provider with ChangeNotifier
- **Local Storage**: Hive CE (`hive_ce`, the maintained fork of Hive 2) is the
  source of truth; settings use SharedPreferences. Import
  `package:hive_ce/hive_ce.dart` (and `hive_ce_flutter` for `initFlutter`),
  never `package:hive`
- **Auth & Sync**: Supabase (email auth, Postgres with RLS, last-write-wins sync)
- **Architecture**: Clean separation - models, providers, services, screens, widgets, theme

### Where context lives
- `DESIGN.md` - the current product, architecture, data lifecycle, and visual
  direction. Read it before structural changes and keep it current
- `docs/splits.md` - split workspaces, which scope all plans and sessions
- `docs/coach.md` - the AI Coach: context summary, response contract,
  validation, the direct Gemini call on the user's own key, and Gemini terms
- `docs/online_support_verification.md` - manual online-support checks that
  can't be automated
- Git history records completed work. These documents describe the current
  state; they are not changelogs

---

## Build & Development Commands

### Running the App
```bash
flutter run                           # Run on connected device
flutter run -d <device_id>           # Run on specific device
flutter build apk --release           # Build Android APK
flutter build apk --debug             # Build debug APK
```

### Analysis & Linting
```bash
flutter analyze                       # Run static analysis (required after every change)
flutter analyze --no-fatal-warnings  # Run but don't fail on warnings
```

### Testing
```bash
flutter test                          # Run all tests
flutter test test/statistics_analytics_test.dart    # Run single test file
flutter test --name="record events"  # Run tests matching name pattern
flutter test test/statistics_analytics_test.dart --name="session calculations"
```

### Code Generation (Hive Models)
```bash
flutter pub run build_runner build --delete-conflicting-outputs
```
**Required** whenever Hive model files (.dart) are modified. Run `flutter analyze` after.
`hive_ce_generator` also writes `lib/hive_registrar.g.dart` (a `registerAdapters()`
extension); it is generated like the `*.g.dart` adapters, so commit it with them.
Never change a `typeId` or a `@HiveField` index: `test/hive_fixture_compat_test.dart`
reads boxes written by the app on Hive 2.2.3 (`test/fixtures/hive_2_2_3/`, never
regenerate them) and fails if existing data stops reading back.

### Releasing

The app self-updates from GitHub Releases, so a release is only installable if
the version is bumped correctly.

```bash
# 1. Bump BOTH parts, then stage pubspec.yaml explicitly
# 2. Tag must equal the pubspec version exactly, with a leading v
git add pubspec.yaml && git commit -m "chore: release 1.0.2+3"
git tag v1.0.2+3 && git push && git push --tags
```

- **Always increment the `+build` number**, never just the version name. It
  becomes the Android `versionCode`, it is what `UpdateService.isNewer`
  compares, and Android refuses to install an APK whose versionCode is not
  greater than the installed one. `1.0.2+2` after `1.0.1+2` builds and
  publishes fine but no phone can install it
- The build number must strictly increase across *all* releases - it is never
  reset when the version name changes
- The tag must match `version:` in pubspec character for character, `+build`
  included. `.github/workflows/release.yml` fails the build on a mismatch or a
  missing build number, but it cannot detect a reused one
- Never `git commit -am` here - it sweeps the generated plugin registrants'
  line-ending churn into the release commit (see Common Issues)
- Every APK must be signed with the same keystore (`android/key.properties`,
  git-ignored; CI writes it from repository secrets). A key change strands
  every installed copy, and the workflow refuses to publish a debug-signed APK
- One universal APK, never `--split-per-abi`: the updater picks the first
  `.apk` asset it finds, so multiple assets could hand out the wrong ABI
- The release must not be a draft or prerelease - the `/releases/latest`
  endpoint the app polls skips both
- The update dialog shows the first four list items of the release body. The
  workflow builds that list from `feat`/`fix`/`perf` commit subjects since the
  previous tag, so write those subjects for users. To write the notes by hand,
  use an annotated tag (`git tag -a v1.0.2+3`): its message, as `- ` lines,
  replaces the generated list


---

## Code Style Guidelines

### General Principles
- Fix all analyzer errors before committing/moving on
- Warnings are acceptable but should be minimized
- Always run `flutter analyze` after making changes

### Imports
```dart
// Order: dart: packages, pub packages, local imports
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/workout_plan.dart';
import '../services/hive_service.dart';
```
- Use relative imports for local files
- Group imports by type with blank lines between groups

### Naming Conventions
- **Files**: snake_case (e.g., `workout_plan.dart`, `workout_screen.dart`)
- **Classes**: PascalCase (e.g., `WorkoutPlan`, `WorkoutScreen`)
- **Methods/Variables**: camelCase (e.g., `loadPlans()`, `_plans`)
- **Constants**: camelCase with k prefix (e.g., `kDefaultReps`)
- **Private members**: prefix with underscore (e.g., `_plans`)

### Types
- Use explicit types for class fields and return types
- Use `final` by default, `var` only when mutation needed
- Use `double` for weights, `int` for reps/sets

### Widgets
- Use `const` constructors where possible
- Extract widgets into separate files in `lib/widgets/workout/` subdirectory
- Build a form sheet from `lib/widgets/sheet_kit.dart`: `showFormSheet`,
  `SheetFrame` (scrolling header and body, pinned actions), `SheetHeader`,
  `SettingGroup` (a hairline ledger, no card) with `SettingSwitch` and
  `ChoiceRow`, and `SheetActions` (Cancel and the answer). Numbers to tune
  are bare `FigureCell`s, as the set table shows them; the chosen one docks a
  `FigureDock` (the keypad's pattern) through `SheetFrame.dock`, and back
  closes the dock first. Not grey group cards or round plus and minus
  steppers. One short description line at most; a setting's label says what
  it does without a subtitle
- Follow the clean, approachable product direction in `DESIGN.md`
- Prioritize readable hierarchy and familiar controls for a broad gym audience
- Keep personality restrained: use plan markers, accent details, and data
  emphasis instead of decorative themes

### Headers and back
- Every screen except Home uses `AppHeader` (`lib/widgets/app_header.dart`), a
  thin `AppBar` wrapper. The look lives in `AppBarTheme`: page-colour ground,
  permanent bottom hairline, no tint on scroll, neutral icons, accent actions.
  Don't set `backgroundColor`, `surfaceTintColor` or a title colour per screen
- Every back control is `AppBackButton`: `LucideIcons.arrowLeft` in
  `textPrimaryColor`, tooltip *Back*. Pass `onPressed` for a custom leave flow
  (unsaved changes, an in-sheet step back) and `enabled: false` while saving.
  Implied back buttons get the same arrow from `backButtonIconBuilder`
- A plan's colour dresses its own day. Push the workout and its summary
  inside `PlanTheme` (`lib/widgets/plan_theme.dart`), which rebuilds the
  theme from the plan's hue; inside it `accentColor(context)` and the other
  accent helpers already return the plan's colour, so screens and dialogs
  under it need no plan-specific code. Wrap the route, never a screen's own
  body. Something that moves between two plans with the finger (the accented
  parts of the workout pager's header) wears `CarriedPlanTheme`, which
  blends their themes; wrap a button or a mark in it, never a screen, since
  everything under it that reads the theme rebuilds every frame. Everywhere
  else the accent is the app's. Home shows a plan's colour
  only in the number beside each plan; History keeps the short plan bar
  on each row and its PR count in accent ink

### Figures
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

### Type sizes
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

### Interface Copy
Action labels should say what happens in familiar, concise language:

- Use sentence case such as `Save`, `Cancel`, `New plan`, and `Add set`
- Preserve the `> OpenGym` wordmark as the brand signature, but do not repeat
  the `>` symbol across unrelated labels or controls
- Do not add square brackets or all-uppercase styling to general interface copy
- Prefer a clear word or a familiar icon with an accessible label over an
  unexplained glyph
- Use `Delete` unless space forces a shorter label, and keep destructive actions
  visually distinct

### Theme & Colors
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

### Motion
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

### Corner Radii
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

### Error Handling
- Use try-catch for async operations
- Show user-friendly SnackBar messages for errors
- Log errors appropriately

---

## Key Files & Structure

```
lib/
├── main.dart                   # App entry point: Hive + Supabase init, providers
├── app_shell.dart              # Tab layout (Home / History / Stats / Settings)
├── auth/                       # AuthGate: login, password recovery, account switching
├── models/                     # Hive models (split, workout_plan, workout_session, ...)
│   └── *.g.dart                # Generated adapters (do not edit)
├── hive_registrar.g.dart       # Generated registerAdapters() (do not edit)
├── providers/                  # State management (ChangeNotifier)
├── repositories/               # Thin data-access wrappers (SplitRepository)
├── services/                   # Business logic (HiveService, SyncService, BackupService, ...)
├── screens/                    # UI screens
├── widgets/                    # Reusable widgets, one subdirectory per screen
│   ├── motion/                 # Motion primitives, showAppDialog / showAppSheet
│   └── workout/                # Workout screen sub-widgets
├── theme/                      # Tones, typography, spacing, radii, breakpoints
├── data/                       # Static data (exercise library, workout presets, plan colours)
└── utils/                      # Utilities (formatting, set history, split identity)
```

---

## Provider Pattern

Providers extend `ChangeNotifier` and use `notifyListeners()`:
```dart
class MyProvider with ChangeNotifier {
  List<MyModel> _items = [];

  List<MyModel> get items => _items;

  void loadItems() {
    _items = HiveService.getItems();
    notifyListeners();
  }
}
```

Access in widgets:
```dart
final provider = context.watch<MyProvider>();
final items = context.read<MyProvider>().items;
```

---

## Hive Models

Models use annotations and generate adapters:
```dart
@HiveType(typeId: 0)
class MyModel extends HiveObject {
  @HiveField(0)
  final String field;

  MyModel({required this.field});
}
```

**Important**: After modifying models, regenerate adapters and analyze.

---

## Workflow Rules

1. Read `DESIGN.md` before architectural or data-model changes
2. Run `flutter analyze` after every file change
3. Fix all errors before proceeding
4. Work one task at a time, verify compile before continuing
5. Full restart required after Hive model changes (not just hot reload)
6. Commit changes after task completion

---

## Common Issues

- **Gesture conflicts**: Use angle-based disambiguation for horizontal vs vertical swipe
- **Week tab scroll**: Use `ScrollController` with `addPostFrameCallback` for initial position
- **Model changes**: Always run `build_runner` then `flutter analyze`
- **Generated plugin registrants**: the five files under `linux/flutter/`,
  `macos/Flutter/`, and `windows/flutter/` re-dirty themselves with
  whitespace-only (LF vs CRLF) diffs on every `pub get`, `analyze`, or build.
  They abort `git pull` and break `git stash pop`. Confirm the diff is empty
  under `git diff --ignore-all-space --stat`, then
  `git checkout -- linux/ macos/ windows/` and continue - Flutter regenerates
  them on the next build. Stage files explicitly rather than using
  `git commit -am`, and don't use `git stash` to get a clean analyzer baseline
