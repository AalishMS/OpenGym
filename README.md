<h1 align="center">OpenGym</h1>

<p align="center">
  <em>A clean, focused gym tracker for planning workouts, logging lifts, and seeing progress.</em>
</p>

<p align="center">
  <a href="https://github.com/AalishMS/OpenGym/releases/latest"><img src="https://img.shields.io/github/v/release/AalishMS/OpenGym?label=Android%20APK" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/Flutter-Dart%203.13%2B-02569B?logo=flutter&logoColor=white" alt="Flutter, Dart 3.13 or later">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-green" alt="MIT license"></a>
</p>

<p align="center">
  <a href="#download">Download</a> •
  <a href="#screenshots">Screenshots</a> •
  <a href="#features">Features</a> •
  <a href="#development">Development</a>
</p>

<br>

<p align="center">
  <img src="screenshots/home.png" width="240" alt="OpenGym Home with the next workout and colour-coded plans">
  &nbsp;
  <img src="screenshots/workout.png" width="240" alt="OpenGym active workout with previous sets beside the current ones">
  &nbsp;
  <img src="screenshots/statistics.png" width="240" alt="OpenGym statistics with weekly weight lifted and training rhythm">
</p>

OpenGym keeps workout tracking simple. Build training plans, log sets without
breaking your flow, and see how your lifts develop over time. Everything works
offline on your phone; sign in only if you want your training on more than one
device.

---

## Download

**Android 7 or later:** download the `.apk` file from the
[latest release](https://github.com/AalishMS/OpenGym/releases/latest) and open
it on your phone. You may need to allow installs from your browser or file
manager the first time. Skip the `.update` file beside it: the app downloads that
one itself.

After that, OpenGym keeps itself up to date: it checks for new releases, can
download them in the background on Wi-Fi, and installs them in place without
touching your data. Before reinstalling from scratch, use **Settings → Export
data** so you can import your history again.

---

## Screenshots

Captured with the app's built-in sample data: six weeks of an upper/lower split
across two training blocks and four plans. No personal data is shown.

<table>
  <tr>
    <td align="center">
      <strong>Workout plans</strong><br>
      <img src="screenshots/home.png" width="300" alt="OpenGym Home with the next workout and colour-coded plans">
    </td>
    <td align="center">
      <strong>Workout logging</strong><br>
      <img src="screenshots/workout.png" width="300" alt="OpenGym active workout with previous sets beside the current ones">
    </td>
    <td align="center">
      <strong>Fast set entry</strong><br>
      <img src="screenshots/workout_keypad.png" width="300" alt="OpenGym workout keypad for entering a set">
    </td>
  </tr>
  <tr>
    <td align="center">
      <strong>Workout history</strong><br>
      <img src="screenshots/history.png" width="300" alt="OpenGym workout history listing each workout with its block, week, duration and a personal record count">
    </td>
    <td align="center">
      <strong>Statistics overview</strong><br>
      <img src="screenshots/statistics.png" width="300" alt="OpenGym statistics Overview with weekly weight lifted and training rhythm">
    </td>
    <td align="center">
      <strong>Block progress</strong><br>
      <img src="screenshots/statistics_2.png" width="300" alt="OpenGym volume compared across training blocks">
    </td>
  </tr>
  <tr>
    <td align="center">
      <strong>Exercise progress</strong><br>
      <img src="screenshots/statistics_3.png" width="300" alt="OpenGym estimated one-rep max trend for an exercise">
    </td>
    <td align="center">
      <strong>Appearance and preferences</strong><br>
      <img src="screenshots/settings.png" width="300" alt="OpenGym settings grouped into cards for appearance, workout units and data">
    </td>
    <td align="center">
      <strong>Training blocks</strong><br>
      <img src="screenshots/block_menu.png" width="300" alt="OpenGym training block menu for switching, creating and reordering blocks">
    </td>
  </tr>
  <tr>
    <td align="center">
      <strong>Create a block</strong><br>
      <img src="screenshots/block_create.png" width="300" alt="OpenGym create block sheet with name and week count">
    </td>
    <td align="center">
      <strong>Personal records</strong><br>
      <img src="screenshots/statistics_records.png" width="300" alt="OpenGym personal records with weights, reps, and workout dates">
    </td>
    <td></td>
  </tr>
</table>

<details>
<summary><strong>Dark mode</strong></summary>
<br>
<table>
  <tr>
    <td align="center">
      <strong>Plans</strong><br>
      <img src="screenshots/home_dark.png" width="200" alt="OpenGym Home in dark mode">
    </td>
    <td align="center">
      <strong>Workout</strong><br>
      <img src="screenshots/workout_dark.png" width="200" alt="OpenGym active workout screen in dark mode">
    </td>
    <td align="center">
      <strong>Set entry</strong><br>
      <img src="screenshots/workout_keypad_dark.png" width="200" alt="OpenGym workout keypad in dark mode">
    </td>
    <td align="center">
      <strong>History</strong><br>
      <img src="screenshots/history_dark.png" width="200" alt="OpenGym workout history in dark mode">
    </td>
    <td align="center">
      <strong>Statistics</strong><br>
      <img src="screenshots/statistics_dark.png" width="200" alt="OpenGym statistics screen in dark mode">
    </td>
    <td align="center">
      <strong>Personal records</strong><br>
      <img src="screenshots/statistics_records_dark.png" width="200" alt="OpenGym personal records in dark mode">
    </td>
  </tr>
  <tr>
    <td align="center">
      <strong>Training blocks</strong><br>
      <img src="screenshots/block_menu_dark.png" width="200" alt="OpenGym training block menu in dark mode">
    </td>
    <td align="center">
      <strong>Create a block</strong><br>
      <img src="screenshots/block_create_dark.png" width="200" alt="OpenGym create block sheet in dark mode">
    </td>
    <td align="center">
      <strong>Settings</strong><br>
      <img src="screenshots/settings_dark.png" width="200" alt="OpenGym settings grouped into cards, in dark mode">
    </td>
  </tr>
</table>

</details>

---

## Features

### Plan and train

- **Split workspaces** keep separate programs, plans, and workout history.
- **Workout presets** are ready-made splits you can install and customize.
- **Training blocks and weeks** organize progression, with each workout advancing independently and future weeks allocated as needed.
- **Block programs** set the focus, load, sets, and RPE of each week, deloads included. Repeat a block heavier, or review it against the one before.
- **Set logging** tracks weight, reps, optional RPE, and notes, with a compact keypad, previous-session values, and a plate calculator.
- **Supersets and progression** are set per exercise. OpenGym can suggest the next weight or reps, and nothing changes until you apply it.
- **Changes for today** let you swap, skip, or postpone an exercise without touching the plan.
- **Workout timer** supports pause and resume, with Android notification controls.
- **Exercise library** includes built-in and custom exercises with stable identities for tracking progress across renames.

### Review progress

- **Workout summary** leads with your best lift, lists what you achieved, and makes an image to share.
- **History** groups sessions by month, with each workout's block, week, duration and records. A workout opens where it was logged, at its block and week, to review or edit.
- **Overview** charts weekly volume and training days, with exercise filtering and exact weekly totals.
- **Lifts** tracks individual lifts across selectable periods and measures.
- **Blocks** compares workload and strength gains across training blocks.
- **Records** keeps a chronological log of exercise achievements.

### Make it yours

- Light, dark, and system themes with **eight accent colors**.
- A color for each plan, or your accent color in every workout.
- Weight display in kilograms or pounds, and weeks that start on Monday, Sunday, or Saturday.
- Optional **AI Coach**: chat about plans, review proposed changes, and apply only the changes you choose. It runs on your own free Google AI Studio (Gemini) key, kept in your device's secure storage, and needs no account. Your plans and a training summary go straight from your phone to Google under your key and Google's terms. See the [Coach documentation](docs/coach.md) for details.

### Keep your data

- **Offline first:** Hive CE stores training data on the device, and an account is optional. Choose *Continue without account* on the sign-in screen to use OpenGym on one device with no network; the choice is remembered. Everything works without an account: splits, ready-made programs and the AI Coach included.
- **Account sync:** Supabase email authentication and account-scoped sync, with offline changes queued for reconnect and last-write-wins conflict resolution. Signing in later from Settings asks first, then moves what is on the device into the account, splits, active split and Coach key included. An account holds at most five splits; one more stays on the device, unsynced, and the app says which until a split is deleted.
- **Shared devices:** signing out syncs first and then removes the account's data from the device. Changes that could not sync are set aside on the device for that account, never shown to another one, and sync when it signs in there again. The account's Coach key is removed on sign-out.
- **Backup and restore:** export or import training data and settings.
- **Android updates:** signed APK releases with in-app update checks.
- Debug builds offer sample data for exploring the app; loading it replaces workouts in the active split.

---

## Development

### Tech stack

| Technology | Purpose |
|---|---|
| [Flutter](https://flutter.dev) / [Dart](https://dart.dev) 3.13+ (Flutter 3.47+) | Cross-platform UI |
| [Provider](https://pub.dev/packages/provider) | State management (ChangeNotifier) |
| [Hive CE](https://pub.dev/packages/hive_ce) | On-device database, the source of truth (the maintained fork of Hive) |
| [SharedPreferences](https://pub.dev/packages/shared_preferences) | Settings |
| [Supabase](https://supabase.com) | Optional auth, Postgres with RLS, and sync |
| [Manrope](https://github.com/googlefonts/manrope) and [JetBrains Mono](https://github.com/JetBrains/JetBrainsMono) | Typography, bundled |

### Run it

```bash
git clone https://github.com/AalishMS/OpenGym.git
cd OpenGym
flutter pub get
flutter run
```

The checked-in Supabase settings point at the public project and use a
publishable key; Row Level Security is the boundary. Pass
`--dart-define=SUPABASE_URL=` to build an offline-only copy with no sign-in.

After changing a Hive model, regenerate its adapter:

```bash
dart run build_runner build
```

### Build it

```bash
flutter build apk --release
```

The APK is written to `build/app/outputs/flutter-apk/app-release.apk`. It carries
code for three processor types; add `--target-platform android-arm64` for a much
smaller file for one phone. Without the release key it is signed with your debug
key, so it can't update, or be updated by, an official release
([Releasing](docs/releasing.md) has the signing setup).

Releases are Android only. Flutter can also build OpenGym for iOS, the web, and
desktop, but those builds aren't published, tested, or covered by the
self-updater.

### Test

```bash
flutter analyze
flutter test                                      # everything
flutter test test/statistics_analytics_test.dart  # one file
flutter test --name="session calculations"        # by name
```

CI runs the analyzer, the full suite, and the server's SQL tests
(`supabase/tests/run_sql_tests.sh`, needs Docker) on every pull request, and the
suite again before a release build.

### Project layout

```
lib/
├── main.dart          # Startup: Hive CE, Supabase, providers
├── app_shell.dart     # Tabs: Home, History, Stats, Settings
├── auth/              # Sign-in, password recovery, account switching
├── models/            # Hive CE models and generated adapters
├── providers/         # ChangeNotifier state
├── repositories/      # Thin data-access wrappers
├── services/          # Storage, sync, backup, records, coach, updates
├── screens/           # Page-level UI
├── widgets/           # Reusable UI, grouped by screen; motion primitives
├── theme/             # Colour tones, typography, spacing, radii, motion
├── data/              # Exercise library, workout presets, plan colours
└── utils/             # Formatting and helpers
supabase/              # Migrations and server tests
test/                  # Unit and widget tests (helpers in test/support/)
tool/                  # Coach eval harness and a statistics preview target
```

### Documentation

- [DESIGN.md](DESIGN.md) — product direction, architecture, data lifecycle, and visual system
- [Split workspaces](docs/splits.md) — how splits scope plans and history
- [Exercise identity](docs/exercises.md) — the exercise catalog and renames
- [Statistics](docs/statistics-design.md) — the Stats screen's views and charts
- [AI Coach](docs/coach.md) — data sharing, your own Gemini key, and the response contract
- [Workout presets](docs/workout_preset_research.md) — the research behind the built-in programs
- [UI rules](docs/ui-rules.md) — type, colour, motion, and wording
- [Online verification](docs/online_support_verification.md) — manual checks against a live backend
- [Releasing](docs/releasing.md) — versioning, approval, signing, and how self-updates work

---

## License

OpenGym is released under the [MIT License](LICENSE).
