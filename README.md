# > OpenGym

**Make every set count.** A free, open-source workout tracker for Android, made
by someone who lifts.

[**Download for Android**](https://github.com/AalishMS/OpenGym/releases/latest) ·
[Website](https://opengymapp.vercel.app/) ·
[Watch the film (32 seconds)](https://opengymapp.vercel.app/#film)

No paywall. No trial, no premium tier, no ads.<br>
No account. Your log is on your phone, and works without a signal.<br>
No rest timer. Nobody opens their phone 50 times in a workout.

<table>
  <tr>
    <td width="33%" valign="top">
      <picture><source media="(prefers-color-scheme: dark)" srcset="screenshots/home_dark.png"><img src="screenshots/home.png" width="260" alt="Home, with the next workout and the plans in the split"></picture><br>
      <strong>Plan your week.</strong> Build your own split or start from a ready-made one. In a training block each week has its own load, sets and target RPE, deload included.
    </td>
    <td width="33%" valign="top">
      <picture><source media="(prefers-color-scheme: dark)" srcset="screenshots/workout_dark.png"><img src="screenshots/workout.png" width="260" alt="A workout in progress, with last time's sets beside the current ones"></picture><br>
      <strong>Whole workout, one screen.</strong> Swipe between plans, scroll through the exercises. Last time's numbers are already in, so if you hit them again, one tap logs the set.
    </td>
    <td width="33%" valign="top">
      <picture><source media="(prefers-color-scheme: dark)" srcset="screenshots/statistics_dark.png"><img src="screenshots/statistics.png" width="260" alt="Statistics, with weekly weight lifted and training rhythm"></picture><br>
      <strong>See if it's working.</strong> Weight lifted each week, every lift over time, and all your PRs. Compare a training block with the one before it.
    </td>
  </tr>
</table>

## Why I built it

I lift, and the trackers I tried had the same problems: too much bloat,
paywalls, and features made by people who don't lift. So I built the one I
wanted. I use it every day, and so do a couple of friends.

The part I like most is the workout screen. Almost everything is on one screen,
and you get to the rest by swiping and scrolling.

<table>
  <tr>
    <td width="50%" valign="top">
      <img src="screenshots/logging.gif" width="300" alt="A workout with its timer running: two sets ticked off with one tap each, then the third raised to 77.5 kg for a personal record"><br>
      <strong>One tap logs a set.</strong> Change the weight and the set ticks off when you close the keypad.
    </td>
    <td width="50%" valign="top">
      <img src="screenshots/coach.gif" width="300" alt="Asking the Coach how the bench press is going, getting an answer with a chart, then tapping a suggested question about the squat"><br>
      <strong>Ask the Coach.</strong> A real answer from Gemini about the sample log, with the waiting cut short. The app draws the chart from the logged numbers.
    </td>
  </tr>
</table>

## What else is in it

- A plate calculator, supersets, and a suggested next weight or reps for each
  exercise
- Swap, skip or postpone an exercise for today without changing the plan
- 100 built-in exercises and 11 ready-made splits, plus your own
- Personal records, and a summary of each workout that you can share as an image
- Sync between devices, and your training
  [in a browser](https://opengymapp.vercel.app/app/), if you sign in
- Export and import of everything as a file
- Light and dark themes, eight accent colors, kilograms or pounds

There is also an optional AI Coach. It answers questions from your own log, and
it can build or change plans, which you review before anything is saved. It runs
on your own Google Gemini key, so your questions, photos, plans and training
history go from your phone to Google under Google's terms. It stays off until
you turn it on. [How the Coach works](docs/coach.md)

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

## Install

[![Latest release](https://img.shields.io/github/v/release/AalishMS/OpenGym?label=latest%20release)](https://github.com/AalishMS/OpenGym/releases/latest)

You need Android 7 or later. Download the `.apk` file from the
[latest release](https://github.com/AalishMS/OpenGym/releases/latest) and open
it on your phone. You may need to allow installs from your browser or file
manager the first time. Skip the `.update` file beside it: the app downloads
that one itself.

OpenGym isn't on the Play Store, so updates are built into the app. It checks
for a new release, downloads it on Wi-Fi, and installs it in place with your
data kept.

Uninstalling the app deletes what is on the phone. If you don't have an account,
use **Settings → Export data** first.

## How it's built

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

The phone is the source of truth. Every change is saved on the device first, in
Hive CE, and no screen waits for the network. If you sign in, the sync service
sends whole rows to Supabase and pulls what your other devices changed. The
newest edit wins, judged on the server's clock, and Row Level Security keeps
each account to its own rows. The Coach has no server: the app calls Gemini
directly with your key.

What keeps it from breaking:

[![CI](https://github.com/AalishMS/OpenGym/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/AalishMS/OpenGym/actions/workflows/ci.yml)

- More than 1,100 tests run on every pull request, and again before a release is
  built.
- The rules for sync conflicts are tested twice from one list of cases: in the
  app, and in SQL against a real Postgres.
- Storage files written by early versions are kept in the repository. A test
  opens them on every change, so an update that can't read an old log fails
  before it ships.
- A release is built only after the tests pass and I approve it. The app then
  checks the checksum and the signing key of every update before installing it.

There have been more than 30 releases since August 2026.

I build OpenGym with AI coding tools. The rules they work under are in
[AGENTS.md](AGENTS.md) and [CLAUDE.md](CLAUDE.md), and the decisions behind the
app are written down in [DESIGN.md](DESIGN.md).

## Build it yourself

You need [Flutter](https://docs.flutter.dev/get-started/install) 3.47 or later.

```bash
git clone https://github.com/AalishMS/OpenGym.git
cd OpenGym
flutter pub get
flutter run
```

[CONTRIBUTING.md](CONTRIBUTING.md) has the commands, the project layout and the
rest of the documentation.

## License

[MIT](LICENSE)
