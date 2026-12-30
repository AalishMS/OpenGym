<h1 align="center">OpenGym</h1>

<p align="center">
  <em>A free, open-source workout tracker for Android that works without a signal or an account.</em>
</p>

<p align="center">
  <a href="https://github.com/AalishMS/OpenGym/releases/latest"><img src="https://img.shields.io/github/v/release/AalishMS/OpenGym?label=Android%20APK" alt="Latest release"></a>
  <a href="https://github.com/AalishMS/OpenGym/actions/workflows/ci.yml"><img src="https://github.com/AalishMS/OpenGym/actions/workflows/ci.yml/badge.svg?branch=main" alt="CI status"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-green" alt="MIT license"></a>
</p>

<p align="center">
  <a href="#download">Download</a> •
  <a href="#features">Features</a> •
  <a href="#architecture">Architecture</a> •
  <a href="#development">Development</a> •
  <a href="https://opengymapp.vercel.app/">Website</a>
</p>

<p align="center">
  <picture><source media="(prefers-color-scheme: dark)" srcset="screenshots/home_dark.png"><img src="screenshots/home.png" width="240" alt="Home, with the next workout and the plans in the split"></picture>
  &nbsp;
  <picture><source media="(prefers-color-scheme: dark)" srcset="screenshots/workout_dark.png"><img src="screenshots/workout.png" width="240" alt="A workout in progress, with last time's sets beside the current ones"></picture>
  &nbsp;
  <picture><source media="(prefers-color-scheme: dark)" srcset="screenshots/statistics_dark.png"><img src="screenshots/statistics.png" width="240" alt="Statistics, with weekly weight lifted and training rhythm"></picture>
</p>

Plan your training, log sets without breaking your flow, and see how your lifts
develop. Your log lives on your phone. Sign in only if you want it on more than
one device.

## Download

**Android 7 or later:** download the `.apk` file from the
[latest release](https://github.com/AalishMS/OpenGym/releases/latest) and open
it on your phone. You may need to allow installs from your browser or file
manager the first time. Skip the `.update` file beside it: the app downloads
that one itself.

After that, OpenGym checks for new releases and offers to install them, keeping
your data. Uninstalling the app deletes what is on the phone, so use
**Settings → Export data** first if you don't have an account.

With an account, you can also open your training
[in a browser](https://opengymapp.vercel.app/app/).

## Features

**Plan**

- **Splits** keep separate programs, each with its own plans, history and
  records. Start from one of 11 ready-made splits or build your own.
- **Training blocks** set the load, sets and target RPE of each week, deloads
  included. Repeat a block heavier, or compare it with the one before.
- **100 built-in exercises**, plus your own. Renaming one keeps its history.

**Train**

- **Fast logging** of weight, reps, optional RPE and notes, with last time's
  numbers beside each set and a plate calculator.
- **Supersets and progression** per exercise. OpenGym can suggest the next
  weight or reps, and nothing changes until you apply it.
- **Changes for today**: swap, skip or postpone an exercise without touching
  the plan.
- **Workout timer** with pause and resume, also from the Android notification.

**Review**

- **Statistics** for weekly volume, single lifts and whole training blocks.
- **Personal records**, and a summary of each workout that you can share as an
  image.
- **History** by month. Any workout can be reopened and corrected.

**AI Coach (optional)**

- Ask why a lift has stalled or what to aim for today. It answers from your own
  log, with charts.
- It can build and change plans, or copy a program from a photo or pasted text.
  You review every change and apply only what you choose.
- It runs on your own Google AI Studio (Gemini) key. Your questions, photos,
  plans and training history go straight from your phone to Google under
  Google's terms. Chats are kept only on your device.
  [How the Coach works](docs/coach.md)

**Your data**

- Everything except sync and the Coach works offline, and only sync needs an
  account.
- Export and import your training as a file at any time.
- Light, dark and system themes, eight accent colors, and kilograms or pounds.

<details>
<summary><strong>More screenshots</strong></summary>
<br>

<table>
  <tr>
    <td align="center"><strong>Set entry</strong><br><picture><source media="(prefers-color-scheme: dark)" srcset="screenshots/workout_keypad_dark.png"><img src="screenshots/workout_keypad.png" width="200" alt="The keypad for entering a set"></picture></td>
    <td align="center"><strong>History</strong><br><picture><source media="(prefers-color-scheme: dark)" srcset="screenshots/history_dark.png"><img src="screenshots/history.png" width="200" alt="Workout history, with the block, week, duration and records of each workout"></picture></td>
    <td align="center"><strong>Personal records</strong><br><picture><source media="(prefers-color-scheme: dark)" srcset="screenshots/statistics_records_dark.png"><img src="screenshots/statistics_records.png" width="200" alt="Personal records with weights, reps and dates"></picture></td>
    <td align="center"><strong>Lift progress</strong><br><img src="screenshots/statistics_3.png" width="200" alt="Estimated one-rep max of one exercise over time"></td>
  </tr>
  <tr>
    <td align="center"><strong>Block comparison</strong><br><img src="screenshots/statistics_2.png" width="200" alt="Training volume compared across blocks"></td>
    <td align="center"><strong>Training blocks</strong><br><picture><source media="(prefers-color-scheme: dark)" srcset="screenshots/block_menu_dark.png"><img src="screenshots/block_menu.png" width="200" alt="The menu for switching, creating and reordering training blocks"></picture></td>
    <td align="center"><strong>New block</strong><br><picture><source media="(prefers-color-scheme: dark)" srcset="screenshots/block_create_dark.png"><img src="screenshots/block_create.png" width="200" alt="The sheet for creating a block, with its name and number of weeks"></picture></td>
    <td align="center"><strong>Settings</strong><br><picture><source media="(prefers-color-scheme: dark)" srcset="screenshots/settings_dark.png"><img src="screenshots/settings.png" width="200" alt="Settings for appearance, workout units and data"></picture></td>
  </tr>
</table>

</details>

Screenshots use the app's built-in sample data.

## Architecture

```mermaid
flowchart LR
    ui["Screens and widgets"]
    state["Providers<br/>(ChangeNotifier)"]
    services["Services<br/>(blocks, records,<br/>backup)"]
    coach["AI Coach<br/>(optional)"]
    updater["Updater<br/>(Android)"]
    hive[("Hive CE<br/>(plans, sessions,<br/>blocks)")]
    sync["SyncService<br/>(last write wins)"]
    supabase[("Supabase<br/>(Postgres, RLS,<br/>auth)")]
    gemini["Gemini API"]
    releases["GitHub Releases"]
    web["Web app"]

    ui --> state
    state --> services
    state --> coach
    state --> updater
    services <--> hive
    coach <--> hive
    hive <--> sync
    sync <-->|when signed in| supabase
    web <--> supabase
    coach -->|your own key| gemini
    updater -->|update checks| releases
```

- **The phone is the source of truth.** Every change is saved to Hive CE first,
  and the UI never waits for the network. Without an account, the sync part
  simply doesn't run.
- **Sync** sends whole rows to Supabase and pulls what other devices changed.
  The newest edit wins, judged on the server's clock, and deletes travel as
  markers so they reach every device. Row Level Security keeps each account to
  its own rows.
- **The Coach has no server of ours.** The app calls Gemini directly, and the
  key stays in the phone's secure storage.
- **Updates** come from GitHub Releases. The app refuses a download that fails
  its checksum or is signed with a different key.

[DESIGN.md](DESIGN.md) covers all of this in depth.

## Development

You need [Flutter](https://docs.flutter.dev/get-started/install) 3.47 or later,
which includes Dart 3.13.

```bash
git clone https://github.com/AalishMS/OpenGym.git
cd OpenGym
flutter pub get
flutter run
```

The checked-in Supabase settings point at the live project and use a publishable
key. Pass `--dart-define=SUPABASE_URL=` to build an offline-only copy with no
sign-in. Debug builds can load sample data from Settings; it replaces the
workouts in the active split.

| Task | Command |
| --- | --- |
| Check the code | `flutter analyze` |
| Run all tests | `flutter test` |
| Run one file | `flutter test test/statistics_analytics_test.dart` |
| Test the server's SQL (needs Docker) | `supabase/tests/run_sql_tests.sh` |
| Regenerate adapters after changing a Hive model | `dart run build_runner build` |
| Build an APK | `flutter build apk --release` |

CI runs the analyzer and both test suites on every pull request. An APK you
build yourself is signed with your debug key, so it can't update an official
install or be updated by one. Releases are Android only. The iOS and desktop
targets aren't published or tested.

### Project layout

```text
lib/
├── main.dart        Startup
├── app_shell.dart   Tabs: Home, History, Stats, Settings
├── auth/            Sign-in, recovery, account switching
├── models/          Hive models and generated adapters
├── navigation/      Opening workouts, tab swipes
├── providers/       App state (ChangeNotifier)
├── repositories/    Splits and training blocks
├── services/        Storage, sync, backup, statistics, Coach, updates
├── screens/         Pages
├── widgets/         Reusable UI, grouped by screen
├── theme/           Color, type, spacing, motion
├── data/            Exercise library and ready-made splits
└── utils/           Formatting and helpers
supabase/            Migrations and SQL tests
test/                Unit and widget tests
tool/                Coach evaluation and preview targets
```

### Documentation

| Document | Covers |
| --- | --- |
| [DESIGN.md](DESIGN.md) | Product, architecture, data lifecycle, visual direction |
| [AGENTS.md](AGENTS.md) | Code style and workflow. Read it before contributing |
| [Splits](docs/splits.md) | How splits scope plans and history |
| [Exercises](docs/exercises.md) | Exercise identity, renames and merges |
| [Statistics](docs/statistics-design.md) | The Stats screen |
| [AI Coach](docs/coach.md) | What is sent, how answers are checked |
| [UI rules](docs/ui-rules.md) | Type, color, motion and wording |
| [Releasing](docs/releasing.md) | Versioning, signing and self-updates |

## License

[MIT](LICENSE)
