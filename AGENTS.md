# AGENTS.md - OpenGym Development Guide

OpenGym is an offline-first Flutter gym tracker: workout plans, set logging,
history, records and statistics, with optional account sync.

- **State**: Provider with `ChangeNotifier`, the only app-wide state pattern
- **Local storage**: Hive CE (`hive_ce`, the maintained fork of Hive 2) is the
  source of truth; settings use SharedPreferences. Import
  `package:hive_ce/hive_ce.dart` (and `hive_ce_flutter` for `initFlutter`),
  never `package:hive`
- **Auth and sync**: Supabase (email auth, Postgres with RLS, last-write-wins
  sync)

## Where context lives

Read the one that covers your change before you start:

- `docs/ui-rules.md` - **anything the user sees**: widgets, sheets, headers,
  type, colour, radii, motion and wording. Tests scan the source for these
  rules, so breaking one can fail CI
- `CLAUDE.md` - **anything that stores, syncs or tests data**: startup, safe
  writes, changing a stored model, test helpers. Breaking its rules can lose a
  user's training log
- `DESIGN.md` - the current product, architecture, data lifecycle and visual
  direction. It is long: find the section with `grep -n '^##' DESIGN.md`. Read
  it before structural or data-model changes, and keep it current
- `docs/splits.md` - split workspaces, which scope all plans and sessions
- `docs/exercises.md` - exercise identity, renames and merges
- `docs/statistics-design.md` - the Stats screen
- `docs/coach.md` - the AI Coach: what it is sent and can look up, response
  contract, validation, the direct Gemini call on the user's own key, what it
  remembers, the eval to run after a prompt change, and Gemini terms
- `docs/online_support_verification.md` - manual online-support checks that
  can't be automated
- `docs/releasing.md` - the human release guide: approval, signing setup, CI
  secrets, and how installed copies update. Keep it in step with *Releasing*
  below

Git history records completed work. These documents describe the current state;
they are not changelogs.

## Commands

```bash
flutter run -d <device_id>
flutter analyze                                  # after every change
flutter test test/statistics_analytics_test.dart # one file
flutter test --name="record events"              # tests matching a name
flutter test                                     # everything; CI does this for every PR
dart format --language-version=3.7 <files you edited>
dart run build_runner build                      # after editing a Hive model
supabase/tests/run_sql_tests.sh                  # after editing supabase/; needs Docker
flutter build apk --release
```

- **Analyzer**: CI runs `flutter analyze`, which fails on warnings and infos as
  well as errors. Fix them all
- **Formatting**: the code is in the Dart 3.7 style. Plain `dart format`, or
  formatting a whole directory, rewrites files you didn't touch. A file that
  uses newer syntax (`?value` in a collection) can't be parsed at 3.7; format
  your lines there by hand
- **Generated code**: never edit `*.g.dart` or `lib/hive_registrar.g.dart` (a
  `registerAdapters()` extension). Commit them with the model change, and
  restart the app fully, since hot reload doesn't pick up new adapters
- **Hive compatibility**: never change a `typeId` or a `@HiveField` index.
  `test/hive_fixture_compat_test.dart` reads boxes written by the app on Hive
  2.2.3 (`test/fixtures/hive_2_2_3/`, never regenerate them) and fails if
  existing data stops reading back

## Code style

- Import in the order `dart:`, packages, local files, with a blank line between
  groups. Use relative imports for local files
- Give class fields and return types explicit types. Use `final` by default, and
  `var` only when a variable changes
- Use `double` for weights and `int` for reps and sets
- Constants are camelCase with a `k` prefix (`kDefaultBlockWeeks`)
- Catch errors from async operations, tell the user in a plain SnackBar message,
  and log the cause

## Workflow

1. Work on one task at a time
2. Run `flutter analyze` after each change and fix what it reports before moving
   on
3. Update the document that describes any behaviour you changed
4. Commit when the task is done. Stage files explicitly, never with
   `git commit -am` or `git add -A`

## Releasing

The app self-updates from GitHub Releases, so a release is only installable if
the version is bumped correctly.

```bash
# 1. Bump BOTH parts, then stage pubspec.yaml explicitly
# 2. Tag must equal the pubspec version exactly, with a leading v
git add pubspec.yaml && git commit -m "chore: release 1.0.2+3"
git tag v1.0.2+3 && git push && git push origin v1.0.2+3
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
- Push the new tag by name, not with `--tags`, so stray local tags stay local
- Stage `pubspec.yaml` alone. If the generated plugin registrants under `linux/`,
  `macos/` or `windows/` show up as changed, check that
  `git diff --ignore-all-space --stat` is empty for them, then restore them with
  `git checkout -- linux/ macos/ windows/`
- Every APK must be signed with the same keystore (`android/key.properties`,
  git-ignored; CI signs with the secrets of the `release` environment on
  GitHub). A key change strands every installed copy, and the workflow refuses to
  publish a debug-signed APK
- A release waits for Aalish's approval on GitHub. Pushing the tag runs the
  version check, the tests and the builds; the job that signs and publishes
  starts only once Aalish approves it (Actions, the run, *Review deployments*),
  and takes about a minute. Never approve it for them
- One `.apk` asset, never `--split-per-abi`: app versions up to 1.0.30 take the
  first `.apk` they find, and splitting changes the `versionCode`. The smaller
  build for 64-bit ARM phones ships beside it as `…-arm64.update`
  (`kArm64UpdateSuffix`), which only newer versions look for
- The release must not be a draft or prerelease - the `/releases/latest`
  endpoint the app polls skips both
- The update dialog shows the first four list items of the release body. The
  workflow builds that list from `feat`/`fix`/`perf` commit subjects since the
  previous tag, so write those subjects for users. To write the notes by hand,
  use an annotated tag (`git tag -a v1.0.2+3`): its message, as `- ` lines,
  replaces the generated list
