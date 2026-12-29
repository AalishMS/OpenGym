<h1 align="center">OpenGym</h1>

<p align="center">
  <em>A clean, focused gym tracker for planning workouts, logging lifts, and seeing progress.</em>
</p>

<p align="center">
  <a href="#features">Features</a> •
  <a href="#screenshots">Screenshots</a> •
  <a href="#tech-stack">Tech Stack</a> •
  <a href="#getting-started">Getting Started</a> •
  <a href="#project-structure">Structure</a> •
  <a href="#building">Building</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/Dart-3.13%2B-02569B?logo=flutter&logoColor=white" alt="Dart SDK 3.13 or later">
  <img src="https://img.shields.io/badge/platform-Android-3DDC84?logo=android&logoColor=white" alt="Platform: Android">
  <img src="https://img.shields.io/badge/license-MIT-green" alt="License">
  <img src="https://img.shields.io/badge/state%20management-Provider-blueviolet" alt="Provider">
  <img src="https://img.shields.io/badge/database-Hive%20CE-FFA000?logo=hive&logoColor=white" alt="Hive CE">
</p>

<br>

> **OpenGym** keeps workout tracking simple. Build training plans, log sets
> without breaking your flow, and see how your lifts develop over time. Your
> data stays available on your device, with optional account-based sync when
> you want it on more than one device.

OpenGym covers the essentials without turning every workout into a data-entry
session. Its interface uses calm surfaces, clear hierarchy, and small flashes of
color to make plans and progress easy to recognize. The personality is in the
details, including the familiar `> OpenGym` wordmark; the workout stays at the
center.

See the [illustrated guide](docs/illustrations.md) for offline logging, split
workspaces, and workout progress.

---

## Screenshots

The gallery covers workout planning, logging, history, statistics, and settings.
Every capture comes from the current web build loaded with the app's built-in
sample data (six weeks across two training blocks and four plans); no personal
account data is shown.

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
- **Set logging** tracks weight, reps, optional RPE, and notes, with a compact keypad and previous-session values.
- **Workout timer** supports pause and resume, with Android notification controls.
- **Exercise library** includes built-in and custom exercises with stable identities for tracking progress across renames.

### Review progress

- **History** groups sessions by month, with each workout's block, week, duration and records. A workout opens where it was logged, at its block and week, to review or edit.
- **Overview** charts weekly volume and training days, with exercise filtering and exact weekly totals.
- **Lifts** tracks individual lifts across selectable periods and measures.
- **Blocks** compares workload and strength gains across training blocks.
- **Records** keeps a chronological log of exercise achievements.

### Make it yours

- Light, dark, and system themes with **eight accent colors**.
- Weight display in kilograms or pounds.
- Optional **AI Coach** that has read your training log: ask why a lift has stalled, what to aim for today, or how last month went, with charts drawn from your own numbers. It builds and changes plans down to rep ranges, rest and supersets, and can copy a program from a photo or pasted text. You review every change and apply only what you choose. It runs on your own free Google AI Studio (Gemini) key, kept in your device's secure storage, and needs no account. Your questions, photos, plans and training history go straight from your phone to Google under your key and Google's terms; your chats and what you tell it about yourself stay on the device. See the [Coach documentation](docs/coach.md) for details.

### Keep your data

- **Offline first:** Hive CE stores training data on the device, and an account is optional. Choose *Continue without account* on the sign-in screen to use OpenGym on one device with no network; the choice is remembered. Everything works without an account: splits, ready-made programs and the AI Coach included.
- **Account sync:** Supabase email authentication and account-scoped sync, with offline changes queued for reconnect and last-write-wins conflict resolution. Signing in later from Settings moves what is on the device into the account, splits, active split and Coach key included (the Coach's chats and profile come along too, but stay on the device). An account holds at most five splits; one more stays on the device, unsynced, and the app says which until a split is deleted.
- **Shared devices:** signing out syncs first and then removes the account's data from the device. Changes that could not sync are set aside on the device for that account, never shown to another one, and sync when it signs in there again. The account's Coach key, chats and profile are removed on sign-out.
- **Backup and restore:** export or import training data and settings.
- **Android updates:** signed APK releases with in-app update checks.
- Debug builds offer sample data for exploring the app; loading it replaces workouts in the active split.

See [DESIGN.md](DESIGN.md) for architecture and data lifecycle details, and
[split workspaces](docs/splits.md) for program organization.

---

## Tech Stack

| Technology | Purpose |
|---|---|
| [Flutter](https://flutter.dev) | Cross-platform UI framework |
| [Dart](https://dart.dev) 3.13+ | Programming language |
| [Provider](https://pub.dev/packages/provider) | State management (ChangeNotifier) |
| [Hive CE](https://pub.dev/packages/hive_ce) | Local NoSQL database (the maintained fork of Hive) |
| Flutter canvas | Lightweight dashboard sparkline rendering |
| [Manrope](https://github.com/googlefonts/manrope) and [JetBrains Mono](https://github.com/JetBrains/JetBrainsMono) | App typography, bundled |
| [SharedPreferences](https://pub.dev/packages/shared_preferences) | Settings persistence |
| [Supabase](https://supabase.com) | Auth, Postgres, and RLS for cloud sync |

### Architecture

```
lib/
├── models/        → Hive CE data models (Split, Plan, Session, Exercise, Set)
├── providers/     → ChangeNotifier state management
├── repositories/  → Thin data-access layer
├── services/      → Business logic (HiveService, SyncService, PR Tracking)
├── screens/       → Page-level UI (Home, Workout, History, Stats, etc.)
├── widgets/       → Reusable components, grouped by screen
├── theme/         → Color, typography, spacing, and shape system
├── data/          → Exercise library (100 built-in exercises)
└── utils/         → Animations and helpers
```

---

## Getting Started

### Prerequisites

- [Flutter SDK](https://docs.flutter.dev/get-started/install) with Dart 3.13 or later (Flutter 3.47 or later)
- Dart SDK (included with Flutter)
- Android Studio, Xcode, or VS Code (for your target platform)

### Installation

```bash
# Clone the repository
git clone https://github.com/AalishMS/OpenGym.git
cd OpenGym

# Install dependencies
flutter pub get

# Generate Hive CE adapters
flutter pub run build_runner build --delete-conflicting-outputs

# Run the app
flutter run
```

---

## Building

### Android APK
```bash
flutter build apk --release
```
Local release builds require the signing setup described below.

APK output: `build/app/outputs/flutter-apk/app-release.apk`

That build carries code for three processor types. For a much smaller file for
one phone, add `--target-platform android-arm64`.

### Other platforms
Releases are Android APKs only. Flutter can build OpenGym for iOS
(`flutter build ios --release`) and the web (`flutter build web --release`),
but those builds aren't published, tested, or covered by the self-updater.

---

## Releasing

OpenGym updates itself. Installed copies poll the GitHub Releases API, and when
a newer build is published they offer to download and install it — no app store
involved. Publishing is a tag push; GitHub Actions does the rest.

### Cutting a release

1. Bump `version:` in `pubspec.yaml`. **Always increment the `+build` number** —
   it becomes the Android `versionCode`, it is what the updater compares, and
   Android refuses to install an APK whose versionCode did not increase. A new
   version name with the same build number is an unpublishable release.

   ```yaml
   version: 1.0.1+2
   ```

2. Commit `pubspec.yaml` on its own, then tag with `v` + the exact pubspec
   version and push:

   ```bash
   git add pubspec.yaml && git commit -m "chore: release 1.0.1+2"
   git tag v1.0.1+2 && git push && git push --tags
   ```

   Don't use `git commit -am`. It also commits the generated plugin
   registrants under `linux/`, `macos/`, and `windows/`, which pick up
   line-ending-only changes on every build.

`.github/workflows/release.yml` then verifies the tag matches pubspec (and fails
loudly if not), runs the tests, builds two signed APKs, checks that both are
signed with the release key rather than the debug fallback, and publishes them
as a GitHub Release. Installed apps pick it up on their next check.

| File | For |
|---|---|
| `OpenGym-<tag>.apk` | Any 32- or 64-bit ARM phone. This is the one to install by hand |
| `OpenGym-<tag>-arm64.update` | The app itself, on 64-bit ARM phones. The same version at about half the size. Its name must not end in `.apk`, because versions up to 1.0.30 take the first `.apk` they find |

The run also keeps the debugging symbols as an artifact named `symbols`. Read a
stack trace from a release build with
`flutter symbolize -i trace.txt -d <symbols file>`.

The release body is what the in-app update dialog shows as "What's changed".
It is built from the `feat:`, `fix:`, and `perf:` commit subjects since the
previous tag, or from the tag message if you push an annotated tag
(`git tag -a`). Write it as a `- ` list of user-facing changes.

### How installed copies update

- The app checks at launch and whenever it returns to the front, at most every
  six hours. The prompt opens by itself once per release, then waits three
  days. In between, a dot on Settings shows that an update is waiting. It
  never opens over a running workout.
- With **Download updates on Wi-Fi** on (the default), a new release
  downloads in the background on unmetered networks, so "Update now" installs
  straight away.
- Installs go through a `PackageInstaller` session. On Android 12+, once
  OpenGym has installed itself one time, later updates install without a
  confirmation screen. The app then closes, an "OpenGym updated" notification
  reopens it, and the next launch shows what's new.

An update is only as trustworthy as whoever can publish a GitHub release, so
the updater does not take the release at its word:

- **Source.** The asset link must be an HTTPS `github.com/AalishMS/OpenGym/
  releases/download/…` URL, and every redirect it takes (today to
  `release-assets.githubusercontent.com`, formerly `objects.…`) must stay on
  those GitHub hosts over HTTPS. The redirects are walked before the download
  starts and `UpdateDownloads.kt` repeats the first-URL rule.
- **Checksum.** A release whose asset has no SHA-256 `digest` is refused with a
  message, never installed unchecked. The file is hashed before it is staged
  and again as it is copied into the install session. The digest comes from the
  same API response as the link, so it catches damage, not tampering.
- **Signer.** Before staging, the downloaded APK's signing certificate must
  match the running app's (`PackageManager.getPackageArchiveInfo`, in
  `UpdateInstaller.kt`; a rotated key is accepted only if the APK's lineage
  includes the installed one). A mismatch is refused with a message. This is
  the check that stops a forged release. Android applies the same rule at
  install time, which is why `UPDATE_PACKAGES_WITHOUT_USER_ACTION` stays: a
  foreign key cannot get through silently.

Two things will make a release invisible to the updater, so the workflow avoids
both: marking it as a **draft** or a **prerelease** (the `/releases/latest`
endpoint skips those), and attaching more than one `.apk` (which is why the
arm64 build has another ending). `--split-per-abi` is out for a second reason: it
changes each APK's `versionCode`, so the next release would look older.

### One-time setup

Signing keys are not in the repository. Generate a keystore once and keep it
forever — **every** APK must be signed with the same key, or installed copies
cannot update and the only way forward is uninstall-and-reinstall, which erases
local data.

```bash
keytool -genkeypair -v -keystore android/app/opengym-release.jks -keyalg RSA -keysize 2048 -validity 10000 -alias opengym
```

Then create `android/key.properties` (git-ignored) so local release builds sign:

```properties
storeFile=opengym-release.jks
storePassword=<your keystore password>
keyAlias=opengym
keyPassword=<your key password>
```

Back the `.jks` file and its passwords up somewhere offline. Losing them ends
the update path for every installed copy.

For CI, create an environment named `release` under **Settings → Environments**.
Make yourself a required reviewer, allow only `v*` tags to use it, and add these
four secrets to it. Every release then waits for your approval before it can
read them:

| Secret | Value |
| --- | --- |
| `KEYSTORE_BASE64` | `base64 -w0 android/app/opengym-release.jks` |
| `KEYSTORE_PASSWORD` | the keystore password |
| `KEY_ALIAS` | the key alias (`opengym` above) |
| `KEY_PASSWORD` | the key password |

`android/key.properties`, `*.jks`, and `*.keystore` are git-ignored. Never
commit them, and never paste the base64 anywhere but the secret field.

### Updating from a pre-1.0.1 hand-installed build

Builds distributed before this release were signed with the debug key and used a
different application ID (`com.example.gymapp.offline`). Android treats the new
release as a **different app**, so it installs alongside the old one and starts
empty. Migrating once:

1. In the old app: **Settings → Export data**, and keep the file somewhere safe.
2. Install the new APK, then **Settings → Import data** and pick that file.
3. Uninstall the old app.

Do the export *first*. Uninstalling the old app deletes its local database.

---

## Project Structure

```
OpenGym/
├── lib/
│   ├── main.dart                   # Startup: Hive CE, Supabase, providers
│   ├── app_shell.dart              # Tab layout (Home / History / Stats / Settings)
│   ├── auth/                       # AuthGate: login, recovery, account switching
│   ├── models/                     # Hive CE models + generated *.g.dart adapters
│   ├── providers/                  # ChangeNotifier state (splits, plans, sessions, settings, updates)
│   ├── repositories/               # Thin data-access wrappers
│   ├── services/                   # Hive CE, sync, backup, PR tracking, presets, updates
│   ├── screens/                    # Page-level UI
│   ├── widgets/                    # Reusable UI, grouped by screen
│   │   ├── dashboard/  history/  home/  splits/  statistics/  workout/
│   ├── theme/                      # Colour tones, typography, spacing, radii, breakpoints
│   ├── data/                       # Exercise library, workout presets, plan colours
│   └── utils/                      # Formatting, set history, split identity, routes
├── docs/                           # Splits, presets research, manual verification
├── screenshots/                    # README images
├── test/                           # Unit and widget tests (helpers in test/support/)
└── web/                            # PWA web assets
```

---

## Running Tests

```bash
# Run all tests
flutter test

# Run a specific test file
flutter test test/statistics_analytics_test.dart

# Run tests matching a name
flutter test --name="session calculations"
```

---

## License

Distributed under the **MIT License**. See `LICENSE` for more information.

---

<p align="center">
  Built with Flutter
</p>
