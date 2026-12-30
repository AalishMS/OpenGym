# Contributing

Read [AGENTS.md](AGENTS.md) first. It holds the code style and the workflow, and
it points to the document that covers each part of the app.

## Run it

You need [Flutter](https://docs.flutter.dev/get-started/install) 3.47 or later,
which includes Dart 3.13.

```bash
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

## Project layout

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

## Documentation

| Document | Covers |
| --- | --- |
| [DESIGN.md](DESIGN.md) | Product, architecture, data lifecycle, visual direction |
| [CLAUDE.md](CLAUDE.md) | How data is written and synced, and the mistakes that lose it |
| [Splits](docs/splits.md) | How splits scope plans and history |
| [Exercises](docs/exercises.md) | Exercise identity, renames and merges |
| [Statistics](docs/statistics-design.md) | The Stats screen |
| [AI Coach](docs/coach.md) | What is sent, how answers are checked |
| [UI rules](docs/ui-rules.md) | Type, color, motion and wording |
| [Releasing](docs/releasing.md) | Versioning, signing and self-updates |
