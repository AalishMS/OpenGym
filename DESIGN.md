# OpenGym Design

## Purpose

OpenGym is an offline-first workout tracking app. It lets users create workout
plans, log sets, reps, weights, RPE, and notes, review workout history, track
records, and sync data across devices when signed in.

The app favors fast local use in the gym over server-first workflows. Local Hive CE
storage is the primary runtime data source; Supabase is used for account-based
backup and cross-device sync.

OpenGym is made for anyone who wants a dependable record of their training. It
should feel clear on first use and efficient on the hundredth workout. The app's
identity comes from its measured use of color, compact training data, and a few
recognizable details rather than a theme that users need to understand. The
`> OpenGym` wordmark remains a deliberate link to the app's original character.

## Product Principles

- Offline use must remain reliable.
- Logging a workout should require minimal navigation and minimal typing.
- Data ownership stays local first, with explicit export/import support.
- A new user should understand the main actions without learning a visual motif.
- Training information leads. Colour is spent where it means something: each
  plan has a colour, and on Home only the number beside each plan takes it.
  A workout keeps the app's accent unless *Plan colors in workouts* is turned
  on in Settings; then the plan's colour dresses its workout and its summary,
  so a training day looks like itself. Home
  leads with the next workout and one loud control, *Start workout*;
  everything below it is a glance, not a report.
- The app answers the hand. A button gives under the finger, a step key moves
  the number, and a finished workout lands. Using it should feel good, not
  only correct.
- Sync must be resilient: failed network work should retry later, not block local
  training logs.

## Technology Stack

| Area | Choice |
| --- | --- |
| App framework | Flutter |
| Language | Dart |
| State management | Provider with `ChangeNotifier` |
| Local storage | Hive CE (`hive_ce`) |
| Settings storage | SharedPreferences |
| Charts | Flutter canvas and custom chart widgets |
| Auth and cloud sync | Supabase |
| Typography | Manrope and JetBrains Mono, bundled in `assets/fonts/` and declared in `pubspec.yaml`, so the engine has them before the first frame. JetBrains Mono ships only its SemiBold, the one weight the app draws |

## Runtime Architecture

```text
main.dart
  -> HiveService.init() + SupabaseService.init()   (in parallel)
  -> AdoptLocalData.prepareLocal()                 (owner handover + recovery/normalization)
  -> MultiProvider
  -> IntroScreen (first run) or AuthGate
  -> AppShell
  -> Home / History / Stats / Settings
```

`AuthGate` wraps the app Navigator through `MaterialApp.builder`, so login and
password-recovery UI can appear above pushed routes. When the signed-in account
changes, the navigator key is replaced so the previous user's route stack is
discarded. `AdoptLocalData` decides whose data the on-device cache holds: an
account signing in adopts data made without one, and on a shared device one
account's cache is never shown to the next (see
[Accounts On This Device](#accounts-on-this-device)).

Each surface the gate puts in place of another (login, password recovery,
the app once `AuthenticatedHome` has prepared its data, or the preparation
failure) fades in on the page colour from partial opacity over
`AppMotion.quick` (`SurfaceFade`). What it replaces is removed at once rather
than kept beside it, so a sign-out never leaves the previous account's
screens, routes or focus on show. The app is uncovered the same way when
password recovery finishes; arriving from login or the sign-in check, it fades
in once, through `AuthenticatedHome`. The sign-in check and data preparation
usually finish within a frame or two, so their spinners stay unpainted for
`AppMotion.patience` (300ms) and then fade in over `quick`, only for a wait
that is real (`PatientProgress`); screen readers hear the progress label from
the start.

Until the first frame Android shows its launch screen: the app's icon on the
page colour, so nothing flashes when the app takes over. The system draws it
before any of the app's code runs, so the app leaves word beforehand: whenever
the theme setting is read or changed, `LaunchTheme` passes light, dark or
system to Android, which keeps it between launches. From Android 12 the launch
screen therefore matches the app even on a phone in the other mode; before
that it can only follow the phone.

The login screen has four modes (sign in, create account, reset email, new
password). Sign in and create account also offer *Continue without account*,
which opens the app on this device alone: a full-width secondary button
directly under the primary one, with a quiet line saying the plans and
workouts stay on this device and an account can be added later in Settings.
The text links (*Forgot password?*, the mode switch) sit centred under the
buttons. Switching between modes crosses
the heading and its line, the primary button's label and the mode link in
place; fields and links that come and go fold open and closed, and one on
its way out gives up focus at once. The error or confirmation line folds open beneath the fields and, when
a new attempt clears it, folds away still reading what it said. While
signing in, the button's label crosses to its progress indicator.

The app is split into small layers:

| Layer | Location | Responsibility |
| --- | --- | --- |
| Models | `lib/models/` | Hive objects and JSON serialization |
| Providers | `lib/providers/` | UI-facing state and `notifyListeners()` |
| Repositories | `lib/repositories/` | Thin split and training-structure data access |
| Services | `lib/services/` | Storage, sync, backup, statistics and records, seeding |
| Screens | `lib/screens/` | Page-level UI |
| Widgets | `lib/widgets/` | Reusable UI components |
| Theme | `lib/theme/` | Colors, typography, spacing, breakpoints, corner radii, theme helpers |

## State Management

Provider is the only app-wide state pattern.

| Provider | State |
| --- | --- |
| `SplitProvider` | Available splits, the active split, split CRUD and preset installs |
| `WorkoutPlanProvider` | Workout plan list and plan CRUD for the active split |
| `WorkoutSessionProvider` | Completed-session list and session mutations for the active split; the list is kept incrementally (see Logging cost) |
| `TrainingBlockProvider` | Split structure, per-plan progress and session indexes |
| `SettingsProvider` | Theme mode, accent color, plan colors in workouts, units, week start, Coach |
| `UpdateProvider` | Self-update from GitHub Releases: checks at launch and on resume, Wi-Fi prefetch, snoozed prompt, session install; takes the smaller arm64 build where the phone runs it; refuses non-GitHub sources, missing checksums and APKs signed by another key |

Providers mutate data through `HiveService` (`SplitProvider` goes through
`SplitRepository`), reload local state, notify listeners, and schedule sync
where needed. The plan and session providers take
`SplitProvider` in their constructors and reload when the active split changes.
See [docs/splits.md](docs/splits.md).

### Logging cost

Logging a set costs the same with 2,000 workouts of history as with 20. A set
autosaves the workout's draft, and nothing a draft write does reads the
history:

- `WorkoutSessionProvider.sessions` holds the active split's completed
  workouts, newest first, and is a *new* list whenever its contents change and
  the same list otherwise. `upsertSession` and `deleteSession` replace, insert
  or remove the one row (binary search for the slot, no reload, no sort). A
  draft is not in the list, so autosaving one leaves it alone. `loadSessions()`
  is still the full reload, for what changes many rows or which rows belong:
  a split change, a sync pull, a restore, an account switch, deleting a plan
  week. Readers compare `sessions` by identity to learn that something they
  show changed.
- `LiveSessionIndex` (`HiveService.liveSessionIndex()`) is the one place that
  knows which workout is live. It scans the sessions box once, then follows the
  box's change events a row at a time and keeps only the unfinished drafts.
  Home and the resume strip read it; `LiveSessions` is the one definition of
  "live" (the running timer, else a paused workout from the last 12 hours) that
  it and `HiveService.getLiveSession` / `getRunningSession` (full reads, for a
  decision such as starting a timer) share. `underway` is wider: the live
  workout, else the one whose sets were last marked done without the timer,
  for 12 hours after its last change. Home and the Coach read that one, and the
  resume strip and the one-timer rule stay with `live`. Its `ref` notifies only
  when the workout `underway` becomes another one, so Home does not rebuild for
  each set.
- Screens select what they read (`context.select` on `sessions` and
  `activeSplitId`), never watch the whole provider, and derive their summaries
  once per change with `Memo` (`lib/utils/memo.dart`): History's journal,
  Home's plan statistics and week snapshot, the Dashboard's figures. Stats'
  own memos key on the same list.
- The workout screen's `TrainingBlockProvider` takes a saved draft in one row
  at a time. `WorkoutSessionProvider.changedDraft` names the workout while
  listeners hear that only a draft was saved, and `adoptDraft` puts it in the
  store without reading the history or telling anyone: blocks, weeks and
  progress are as they were. A row that is new, finished, deleted or in
  another week takes a full `reload`. Other open workouts are told with
  `draftSaved`, so a timer paused from its notification still shows.
  A workout whose split is no longer the active one reads a store of its own
  (see *A workout changed or left elsewhere*), and a set is taken in there the
  same way.
- `TabGate` (`lib/widgets/tab_gate.dart`) keeps a tab nobody can see from
  rebuilding. The shell passes each tab `active`; a tab is in view when it is
  active and no pushed route (the workout screen) covers it. Out of view it
  returns what it last built, and the framework skips the subtree; the moment
  it is seen again it builds from the data as it stands, so nothing shows
  stale. Home passes its plans and split as a `revision` so those still land
  at once. History, Stats and the Dashboard are lazy: nothing of them is built
  until they are first opened, so the app starts without reading the history
  for tabs nobody asked for (the Dashboard is never built on a phone).

`test/logging_rebuilds_test.dart`, `test/session_provider_incremental_test.dart`
and `test/set_cost_with_training_store_test.dart` count `HiveService.sessionScans`,
the provider's `fullReloads` and the widgets that rebuild, not time.

The workout screen is the one screen with state of its own beyond these.
Each open workout owns a `WorkoutController` (`lib/providers/`), a
`ChangeNotifier` that is not provided app-wide. It holds the plan's training
weeks and the one on screen, each visited week's workout as a draft, the
autosave and its draft guard (structure and session changes from elsewhere
wait while edits are unsaved or a save, timer or logging action is in
flight), the session clock, and every write the screen makes; its timer and
logging actions and its block and week actions live in two part files. It
leans on small services: `WorkoutSessionEdits` (pure exercise and set
edits), `LiveRecordTracker` (live record marks and their haptic) and
`RunningTimerConflicts` (another workout's running timer). The screen itself
reads the controller and sends it intents. It keeps the UI flows (dialogs,
sheets, snackbars, navigation), with the exercise, day and block-and-week
flows in State mixins (`WorkoutExerciseActions`, `WorkoutDayActions`,
`WorkoutWeekActions`). The screen is a pager over the split's plans
(`WorkoutScreen`): it owns the header, the plan tabs and the week bar, and
each plan's workout is a `WorkoutPlanPage` with its own controller, built
before it is seen as the neighbour a swipe brings in and kept for the life
of the screen, so a plan swiped away keeps its edits, scroll position and
any save still running. The header asks the page on show for what it shows
and does. Pages compose widgets from `lib/widgets/workout/`: the header
pieces, `WorkoutExerciseList`, the save status lines,
`TrainingBoundaryPrompt` and the pager (`plan_pager.dart`).

On Android, the activity requests the display's highest supported refresh rate
whenever it resumes, without changing the display resolution. This is automatic
and has no user setting; Android display settings and power-saving policies can
limit the actual rate. Legacy refresh-rate preferences in storage or backups are
ignored.

## Data Model

The core model is intentionally small.

| Model | Purpose |
| --- | --- |
| `Set` | One set row: reps, weight, optional RPE, optional note, and `done` (null on legacy logs, which count as performed; false pending; true performed) |
| `ExerciseDefinition` | Account-wide movement identity, library name, search aliases and optional merge redirect |
| `Exercise` | One logged occurrence with an exercise ID, name snapshot and list of sets, plus rows left unperformed, superset letter, load type and today-only adjustments |
| `SetTemplate` | One target set in a plan: reps, weight, optional RPE and optional rep range |
| `ExerciseTemplate` | Plan occurrence with an exercise ID, name snapshot, targets and optional guidance: preset prescription, effort, rest, superset letter, progression rule and load type |
| `WorkoutPlan` | Named plan with exercises, optional color, explicit order, `splitId`, and each block's week program (`blockPrograms`) |
| `WorkoutSession` | Draft/log with stable ID, date, exercises, timer, `trainingWeekId`, retained week label and optional completion evidence |
| `TrainingBlock` | Split-wide named block with explicit order and intended week count |
| `TrainingWeek` | Durable slot allocated when needed; labels are not identity |
| `WorkoutProgress` | A plan’s active week, available week IDs, ready/boundary state and revision |
| `Split` | An independent training workspace that owns plans and sessions |
| `SplitPreference` | The account's active split, keyed by user ID |

Splits, plans, sessions, blocks, weeks and progress carry sync metadata. `SplitPreference` keeps
only `updatedAt` and `dirty`: it is keyed by `userId` and is never deleted.

| Field | Purpose |
| --- | --- |
| `id` | Stable local and remote record identity |
| `userId` | Supabase owner when synced |
| `updatedAt` | When the row was last edited, on the server's clock (`SyncClock`) |
| `deletedAt` | Tombstone for soft deletes |
| `dirty` | Marks local changes that still need to be pushed |

Hive CE adapters are generated in `*.g.dart` (and `lib/hive_registrar.g.dart`);
those files are not edited by hand.
Plans are shared prescription templates across all blocks. A saved destination
always wins over initialization. A week with no saved data starts from the
plan's most recent logged workout before it (`WorkoutSessionInitializer`,
`lastSession`): the same exercises in the same order, including any added,
removed, replaced or reordered in that workout. The very first week of a plan,
with nothing logged before it, takes the plan as it is. Plan edits made since
that workout still arrive, because every workout records the plan lineup it was
built from (`WorkoutSession.planExerciseIds`, canonical IDs in plan order): an
exercise the plan gained since is inserted after its nearest plan neighbour
still in the lineup (wherever the workout moved that neighbour), one it lost
since is dropped, and if the plan's own order changed since, the plan's
order wins while the workout's own additions stay after the exercise they
followed. Changes the plan did not touch keep the workout's version, so an
exercise removed in the workout stays removed. A workout written before
lineups were recorded cannot tell the two apart, so its own lineup carries
over as it is; only if the plan was saved after that workout
(`plan.updatedAt` later than the log's) does an exercise the plan alone has
count as added since, which keeps a plan edit from being left out of every
later week. Exercises match by
canonical ID and occurrence. The plan's guidance note wins where it has one; an
exercise it gives none for keeps its note. Set values come from the inheritance
source: Week 1 of a later block copies Week 1 of the immediately preceding live
block for the same plan, and every later week copies the preceding supplied
week's completed values within its own block. An exercise that source lacks
takes the plan's targets, or, if the plan does not have it, the last workout's
sets. Values, RPE and set count are deep-copied; past set notes are not
inherited. Untouched previews never create logs. Previous-set references
follow earlier structural slots, latest first, except in Week 1 of a block:
there Previous reads the workout the rows are built from (the last block's
Week 1, or the repeated block's), so the deload or peak a block ended on is
never the baseline for the next. A movement that workout lacks, or a Week 1
with no such workout, falls back to the latest earlier slot. Plan-editor Last
and analytics remain date-based. Saved drafts and logs are never changed. Discarding a draft
rebuilds the week exactly as a fresh open would. Older backups may still carry
an `autoFillLast` setting; import ignores it. The logger builds new
weeks from the plan as currently saved, not the copy it was opened with.

### Exercise identity

Occurrences are identified by their stable catalog `exerciseId`, never by the
name snapshot they carry (see [exercise identity](docs/exercises.md)). Plan
templates, workout initialization, Previous values, history, Stats, records and
timed measurement all resolve `ExerciseCatalog.identity(name, exerciseId)`, so
an occurrence keeps its history whatever it is called. A movement has one name,
its catalog name: plans, workouts, history, Home and Stats show
`ExerciseCatalog.label(name, exerciseId)`, and the stored snapshot is only the
fallback for a movement the catalog does not know yet.

The workout's exercise menu holds what helps with the sets (*Exercise note*,
*Plate calculator* except on a timed exercise, *Ask the Coach*), then, in a
draft, [today's changes](#today-only-changes), then *Edit exercise*. That opens
a sheet with what outlasts today: *Replace from now on* (drafts only), *Load
type* with its current value, *Rename everywhere*, *Move up* and *Move down*,
and *Delete exercise* under a rule. One menu once held all of it, up to 14 rows
with *Swap*, *Rename* and *Replace* among them, too alike to tell apart mid-set.

A popup menu's rows lead with a Lucide icon in the accent (`MenuActionLabel`),
as in the block menu and the workout actions menu (Discard workout, or Edit date
and duration and Delete workout). A menu that rises from the foot of the screen
(`ActionSheet`: a plan's, a week's, an exercise's) keeps its rows in primary
ink, so a plan's colour bar is the only accent in it. In both, a hairline rule
sets the destructive row apart, which takes the error colour for its icon and
label. The note box keeps what was typed on Save, Back and a tap outside; only
Cancel drops it.

- *Rename everywhere* opens the one rename dialog, shared with Settings →
  Manage exercises (`showExerciseRenameDialog`). It renames the movement for
  the whole account, bundled movements included, by writing one catalog row
  (`ExerciseRenameService.rename`): the ID is kept and no plan or workout is
  rewritten, so history, Previous values, records and measurement stay
  together, and the new name shows everywhere at once. It saves names without
  surrounding or repeated whitespace, and keeps the old name as a search
  alias. The dialog says the name changes everywhere and how many plans and
  workouts use the movement. When the typed name already belongs to another
  movement, the two are the same movement: the dialog says so, explains that
  merging combines their history and can't be undone, and its action becomes
  *Merge* (`ExerciseRenameService.merge`), which redirects this movement into
  that one. A merge can't be undone, so the keyboard's own action only ever
  renames; merging takes the *Merge* button. The dialog follows the catalog
  while it is open (a sync can give the typed name to another movement), and
  the button only ever does what it said when pressed: if that changed, the
  dialog redraws and waits. If the movement being renamed has itself been
  merged into another meanwhile, the dialog says so and offers nothing,
  because the catalog follows redirects and would change that other movement
  instead. `ExerciseRenameService.rename` and `.merge` check the same thing
  under the sync gate and throw `ExerciseChangedException`, which the merge
  confirmation in Manage exercises reports as a change on another device. A bundled hold and a bundled lift are never
  merged, in either direction, because a merged movement is measured like
  its target and logged reps would be read as seconds
  (`ExerciseCatalog.canMerge`); the note says why and there is nothing to
  press. A custom movement has no kind of its own, so it may still join a
  hold, with a line saying its reps will be read as seconds. When the typed name is an alias
  or former name of the other movement, the note says which movement it
  belongs to. There is no "this workout only" rename; a different movement is
  *Swap for today* or *Replace from now on*.
- *Replace from now on* opens the library in single-choice mode and swaps the
  chosen movement, with its catalog ID, into this workout. It keeps the
  set count. Weight and reps come from that movement's latest logged
  performance in the split, or weight 0 with the same reps when there is none.
  RPE, set notes and the exercise note are cleared. Movements already in the
  workout show as *Added* and can't be chosen. Like any lineup change, the
  next week carries the replacement over. The plan is not changed by it:
  once the swap is saved, *Also change the plan?* offers *Keep plan* or
  *Change plan*. *Change plan* makes the same swap in the plan
  (`PlanExerciseSwap`): the replacement takes the replaced exercise's place,
  set count and effort targets, reps and weight follow the workout's rule
  (the replacement's latest logged sets, or the same reps with no weight
  target), and the guidance note is cleared. The draft's recorded lineup
  gets the same swap, so the next week does not read it as a plan edit made
  since. Nothing is asked when the plan has no such exercise to swap (it was
  added in a workout) or already lists the replacement. The plan is read and
  written under the sync gate, from storage only: a plan deleted while the
  question was open is left deleted and the dialog reports the failure. Adding, deleting and
  reordering in a workout never change the plan.
- *Delete exercise* removes the exercise and its sets from the workout. In
  the week being trained now the confirmation adds that next week will start
  without it too, since the plan still lists it.
- Built-in movements carry a kind in `ExerciseLibrary` (weighted, bodyweight
  or timed), keyed by their permanent ID. `ExerciseCatalog.kindOf`/`isTimed`
  resolve an occurrence's canonical ID, so a renamed hold still stores
  seconds, a merge into a hold follows the hold, and a custom movement is
  weighted whatever it is called.

### Records

Records are derived, never stored, and have one definition:
`StatisticsAnalyticsService.recordEvents`. A record is a lift that beat an
earlier best of its own in a workout, in weight, estimated 1RM, reps or hold
time, and it is one record however many of those it beat. The trophies in a
log, its summary, History's record count, Stats (Records and each block's
Records figure) and the Dashboard all read it, so they cannot disagree.

- Only completed, live workouts in the split count, in date order, and only
  sets with reps above zero. Lifts match by canonical catalog ID; a movement
  logged twice in one workout is one lift there.
- The first workout with performed sets of a lift sets its baselines and is
  never a record, not even between its own sets. Records start from the second
  workout with that lift.
- Each later workout is compared with the workouts before it, not with its own
  sets, so it breaks each record at most once. Its best set is a *heaviest
  weight* or *estimated 1RM* record when it beats the previous best. An
  estimated 1RM needs an earlier one to beat. A gain under 0.001 kg is not one:
  a weight changed from pounds and back differs that little without anything
  heavier being lifted.
- More weight × reps than before is not a record by itself: 70 kg × 8 after
  100 kg × 5 is more volume in one set, but the easier set of the two.
- **Estimated 1RM.** Trends and records share the formula but not the rep
  range. Epley (`weight × (1 + reps/30)`) is used as-is for 1–12 reps. Epley
  and its relatives overestimate as reps climb, since a long set is limited by
  endurance as much as strength, so a trend reads a set of 13–20 reps as if it
  were 12 reps (the estimate stops rising rather than inflating), and a set of
  more than 20 reps counts for volume only there (`kEpleyMaxReps`,
  `kEstimateMaxReps`). Trends, block gains and the Coach's estimates
  use this (`estimatedOneRepMax`). Stats shows an estimate, and a change in
  one, to one decimal at most in either unit (`formatEstimatedWeight`), since
  it is a calculation rather than a load on the bar; a weight that was lifted
  keeps its logged value (`formatLiftedWeight`, quarter pounds in pounds).
  **A record counts a set of more than 12 reps as its first 12, at any length**
  (`recordOneRepMax`): whoever lifts 70 kg 25 times has also lifted it 12 times,
  so one more rep never loses a record. The long set raises the bar for later
  workouts just the same, or repeating it would be a record every time.
- A set of N reps at weight W is an *N-rep best* when W beats the heaviest
  weight previously lifted for N or more reps, and no other set in the workout
  matched it with as many reps and as much weight. 70 kg × 5 after 70 kg × 8 is
  not a record; 75 kg × 5 is. With no earlier set of N or more reps there is
  no such best to beat, and *most reps* judges the set instead.
- A weighted set is a *most reps* record when it has more reps than the lift's
  longest earlier weighted set, at no less than the heaviest weight lifted for
  that rep count. 70 kg × 13 after 70 kg × 12 is one; 40 kg × 14 after
  70 kg × 13 is not, being the easier set. The longest set that qualifies
  takes it (then the heavier, then the first logged), so 60 kg × 20 in the same
  workout doesn't hide the 70 kg × 13.
- Rep bests and estimated 1RM come only from weighted sets (weight above 0),
  so the first loaded set after bodyweight-only workouts sets their baseline.
  Heaviest weight treats earlier performed bodyweight sets as a
  baseline of 0, so the first added load after them is a record, as the live
  mark has always shown. A set at weight 0 with reps is a bodyweight set
  (decided by the data, for library and custom lifts alike); its best is also
  *most reps*, against the most reps in an earlier bodyweight set.
- **Assisted lifts.** Assistance (an assisted pull-up on a counterweight) is a
  negative weight in kg. Choose *Assisted* under *Load type* and enter a
  positive amount of help. For example, 20 kg of help is stored as -20 kg. Less assistance at the same reps is
  progress, everywhere:
  - Trends: a lift whose sets are assisted or bodyweight (and at least one
    assisted) shows its **least assistance** in a workout under every
    weight-based measure, lower being better (`ProgressFallback.assistance`,
    `ExerciseProgress.lowerIsBetter`); at equal assistance the set with more
    reps wins. A move to no help reads `Bodyweight`. Reps and sets still count
    every set. When the same lift also has loaded sets, the two are not
    comparable, so the weight-based measures keep the loaded sets only.
  - Records: an assisted set is an N-rep best when its weight (-10 beats -20)
    beats the best for N or more reps. Once the lift has assisted history,
    every earlier unassisted set counts too, bodyweight or weighted, so going
    back to assistance never breaks a record. By then a set with more reps
    than any of those, and no more help than the longest of them, is a *most
    reps* record: -20 kg × 9 after -20 kg × 8, but not -25 kg × 10. A workout
    that already earned *most reps* at bodyweight doesn't list it again.
    Assisted sets never earn heaviest weight or estimated 1RM, and never count
    towards the bodyweight *most reps*.
  - Volume treats assistance as no load: it adds 0, never a negative amount.
  - Display: assistance is never shown as a minus sign: `20 kg assist`
    (`formatAssistance`). Storage stays kg and conversion stays in
    `weight_units.dart`.
- A timed lift (Plank, Side Plank) stores seconds in `reps`: it counts as sets
  but stays out of rep totals (`StatisticsAnalyticsService.totalsOf`, which
  every total reads), volume load, estimated 1RM and block gains, and
  only earns *longest hold*. Volume load stays weight × reps, so bodyweight
  sets add 0.
- Each best carries the value it beat and the exercise and set index of the set
  that beat it. A record is known by the one most people recognise first
  (`RecordEvent.leading`): heaviest weight, then most reps at bodyweight,
  longest hold, estimated 1RM, most reps with weight or assistance, and rep
  best. That set wears the trophy in the log and stands for the record in Stats,
  on the Dashboard and at the head of the summary. When two sets of a workout
  tie, 70 kg × 12 and × 13 for their estimated 1RM, it is the one with more
  reps, then the first. A set note that says "PR" is only a note.
- The trophies in a log and in the Edit workout screen (`LiveRecordTracker`)
  are judged with `StatisticsAnalyticsService.recordJudge` against the split's
  other logs; a logged workout being edited compares only with earlier ones.
  One set per lift is marked, never on the lift's first workout.
- `WorkoutCompletionService` judges the just-logged workout with the same rules
  and returns the `records` its summary shows.

Exercise definitions are shared across splits within one account. Bundled IDs
are permanent; custom entries are reusable offline. Names and reviewed aliases
support search, while statistics, records, initialization and previous sets use
IDs. Legacy names migrate conservatively with the same recoverable graph flow.
Settings → Manage exercises lists the movements the account trains (custom or
used in a plan or workout) first, each with how many workouts and plans use
it, and offers the shared rename dialog for any movement and a confirmed merge
into another. Merges retain original logs and resolve redirects instead of
deleting sets.
See [exercise identity](docs/exercises.md) for migration, conflict, and backup
behavior.

## Training blocks and progress

Blocks and durable week IDs are shared within a split; available week tabs and
active progress belong to each workout. Creating a four-week block stores an
intended length of four but allocates only Week 1. Completing Push Week 1
allocates/reuses Week 2 and reveals it only for Push; Pull keeps its current
week and values. Available IDs persist across blocks, restarts and history
editing. Existing pre-created rows remain stored, while unused future tabs are
hidden separately for each plan.

Logging an active week advances automatically while its number is below the
intended length. Completing the intended final week records a pending boundary
without allocating another week. On the next ordinary entry, choose Add week,
Move to the next block, or Create block when none follows. The choices are
option cards in a sheet, each with a line saying what it does; the natural next
step (Add week, or a week that already exists) carries the accent. Dismissal
preserves the completed result, and a *Block complete* notice above the log
offers Choose next week. The strip's Add week control also gains an accent
ground at that point. Add week extends the shared
intended length by one and moves/reveals only the choosing workout. Browsing,
time, draft discard and another plan's completion never advance progress.

New and duplicated plans and Coach additions visibly choose a starting slot,
defaulting to Week 1 of the first block. The plan editor shows it as a
*Starting week* pill under the name, and Coach as a one-line *Starts at* row.
A split's first plan in the editor is the exception: with no other plan, no
logged workout and a single block, it starts at Week 1 of that block without
the pill, so blocks and weeks wait until the user has met them. The pill and
the row open one bottom sheet: each block is a selectable row on the sheet (not a
tile in it), and the chosen block expands to show its weeks as pills, so block
and week read as one decision. Pickers include intended future week
numbers without allocating them; saving the new plan allocates/reuses only its
chosen slot. Existing plan edits retain progress. Create block accepts an
intended length of 1–52 weeks (four by default, the same default presets use for
Block 1) and a 1–40 character trimmed name; explicit extensions can go beyond
52. Blocks can be renamed, extended, shortened, deleted and reordered. Edit
block can shorten a block to the highest week anything has reached (an
allocated week row, a plan's active or available week, or a session's week) and
never allocates week rows; weeks and logged workouts always stay in the block.
When every week has been reached the minus is disabled with an explanation.
*Delete block* sits apart from Cancel and Save in the error colour: it is
disabled, with the reason beneath it, for a split's last block, a block with
logged workouts, or a block a plan is positioned in, and otherwise confirms
(*Delete {name}?*, Cancel / Delete) before tombstoning the block and its weeks.
Failures after confirming show in the form's error line and keep it open. For
a signed-in account both shortening and deleting appear only after the server
accepts training schema 4 (`TrainingBlockRepository.lifecycleAvailable`);
without it the old grow-only rule holds and Delete block is absent. Delete needs
a connection. When the sheet's starting week no longer exists after a shorten or
delete, the selection moves to the block's last remaining week, or to the first
remaining block's first week.

Blocks are managed in the plan editor as well as the workout screen. In a new
plan, the starting-week sheet has *Create block* and a per-block *Edit block*
button (Home's *Duplicate plan* sheet offers the same through
`TrainingBlockActions`, shared by both screens); a block created there is selected at Week 1 so a later planned week can
still be chosen before *Use this week*. Editing an existing plan shows a
*Training block* pill under the name (e.g. `Strength · Week 2 of 4`) that opens
the same sheet in a management mode: blocks with their lengths, the plan's
current block marked with a check, Edit block and Create block, and a Done
button. Nothing is picked there, so the other rows carry no empty radio ring,
and tapping a row edits that block.
Create block and Edit block open inside that sheet, replacing the block list
until Cancel or Back returns to it, so only one layer is ever open: the two
trade places in a quick cross while the sheet eases to the new height, and
while picking, the chosen block's weeks fold open beneath it as the last
block's fold away. From the
workout's block menu they, and Reorder blocks, open as a bottom sheet of their
own. The form shows the length as one bare figure (`SettingFigure`). Choosing it
docks the tuner in place of Cancel and Save: −1 and +1 step it, and the number
there can be typed over. The length is always one the block can have, so it has
no error to show. A week track beneath the figure shows the weeks already
reached, which can't be removed, in the accent and the planned ones in its quiet
wash. *Repeat block* sets its starting load the same way. The form cannot
move the plan to another block or week. Block changes save immediately and are
shared by every workout in the split, so they are outside the editor's
Save/Discard. Extending a block while a workout waits at its boundary needs no
repair: progress stays *awaiting boundary*, the sheet then offers *Continue to
Week N* in place of Add week, and that allocates the next week of the same
block.

A sync can bring another device's version of a plan while it is being changed
here. A colour change and a reorder write that one thing onto the plan as
stored, and only on the plans it changes. The editor saves its name, colour
and exercises the same way, but first compares them with what it opened: if
another device changed them it asks (*Keep editing* or *Save mine*), and if
the plan was deleted it offers the edit as a new plan, since a deletion
stands (`WorkoutPlanProvider.saveEdit`, `PlanChangedElsewhere`).

Holding a week tab opens a sheet with *Delete week*. It deletes that week for
the open workout only: its logs and drafts there are tombstoned and the tab is
no longer supplied, while the shared week row stays for the split's other
workouts. Logged or edited weeks confirm first; an empty one goes without a
dialog. A workout's only reached week can't be deleted. Deleting the active
week moves progress to the nearest earlier reached week (else the nearest
later one) at a fresh revision, so a completed slot shows *Continue* and
reaching the deleted number again reuses the same week ID. Deleting a block
the workout is viewing (not the one its progress is in, which is protected)
returns the screen to the workout's active week. Long-pressing a logged week
also offers *Repeat week*. It starts a new
pending session in the same slot or reopens its draft. The earlier workout
remains in History and finishing a repeat does not advance the plan again.

The workout's bottom navigation always fills the available width. The selected
week's block name stays at the left and Add week (+) stays at the right; only
that block's week tabs scroll between them. The selected week keeps its accent
underline and scrolls into view; a reload that brings the same weeks leaves the
row where it was scrolled. Choosing another week in the row carries the
underline to it, and the log slides over to the next week's (see Motion). The week the workout is training now carries a small
accent dot before its label, so it reads apart from a week that is only being
browsed. The block name sits on a quiet ground, since a
ground means tappable, and opens a compact menu above it, shaped like the
split switcher. It lists every block in saved order with its intended length,
marks the current one with a radio-style check, and then shows Create block,
Edit block (rename and add weeks) and Reorder blocks under a rule. Reorder is
disabled until there are two blocks. The block list scrolls while the commands
stay pinned, unless
the text is too large for both to fit; then the whole menu scrolls. It closes
on selection, outside tap or Back. There is no separate block overflow menu or
collapse state.
Switching blocks restores the last week viewed in that block during this screen
visit, or its first supplied week on the first visit. Navigation saves pending
edits before changing selection. The plus control always responds. Before the
active block's final week is logged it adds nothing and says what unlocks the
next week (*Week 2 of 4 in Build. Log Week 2 to unlock Week 3.*), with a
*Go to Week n* action when another week is on screen. Once the final week is
logged it carries the accent and opens the same boundary sheet, first moving to
that finished week if another one is selected. Deleting the selected week
follows progress to the active week, since a block left with no reached weeks
still lists its first week as a browsing entry. Creating a block opens its first week for browsing without moving active
progress. Only an explicit boundary choice moves into another block.

A completed session carries revision-bound completion evidence with a fixed
commit time and resulting revision. Recovery applies it only to the exact
expected progress state, so interruption between the log and progress writes
cannot log twice or advance an unrelated later visit. An already-started
nonactive draft can finish by exact session ID without advancing progress.
Completed logs stay editable in place in the logger, the same way a draft is:
sets, RPE, notes, exercises and their order autosave, and the workout menu
corrects the start date/time and duration or deletes the log (back to where
it was opened from; progress stays where it is). Edits keep the log completed,
its plan, week and completion evidence, and never move progress. This is also
where History opens a log: there is no separate details page. A log whose plan
or week is gone has no logger to open in, so it opens in the Edit workout
screen, which saves on Save and can delete it. Live record marks on a
log compare only against workouts logged before it, and edits never buzz.
Session writes resolve the current label from the durable week ID, so a
structural rebase cannot make an in-progress edit restore an obsolete label.

## Logging a workout

These behaviours are all stored inside the plan and session JSON, which sync
as `data` blobs and back up as they are, so none needs a server column or a
new backup version. New keys are written only when they carry something, so a
legacy row round-trips unchanged.

### Performed and pending rows

A row the app fills in (plan targets, last week's values) is *pending*
(`Set.done == false`) and does not count until the lifter marks it done. Its
values read exactly as a done row's, in primary ink and bold: the target for
the set about to be lifted is the most legible thing on screen, and Previous,
beside it, is already the quiet record. The set number of a live row carries
done or not done alone, and is the control that changes it
(`SetDoneToggle`): a quiet number while pending, the number in accent ink and
bold for the workout's next set (the only mark of *next*, in weight as well
as colour), and an accent check in the number's place once done. Nothing is
drawn round it, no ring, disc or box, and the rows have no column after
their figures. Tap the check to undo a single set.

The keypad's *Next* goes across the set and then to the next one's weight. It
stops at RPE only for a lifter who rates, which last time's log or any rating
in the table says; for anyone else it would be one more tap on every set.

Most sets need no tap of their own. Entering a set's figures is doing it:
a waiting row whose weight, reps or RPE the lifter changes on the keypad is
marked done once the keys leave it, for another set (Next, or a tap on
another cell) or by closing (`SetEntryTable.onEntered`,
`WorkoutController.enterSet`). Moving from a row's weight to its reps is not
leaving it, and the Plates key steps aside without leaving it, so nothing
lands mid-entry and a record waits until the row is finished. Scrolling the
row out of the list leaves it too. When the app itself leaves the screen, what
has been typed so far is saved but not marked done: Android may end the app
there, and the keys are still open if the lifter comes back. Opening a set
to read or plan it, passing through it with Next, and filling it with *Copy
to set N* mark nothing. A row with no reps is left waiting without a word.
And a set marked done, by any of these, says the lifter is past the sets
before it: the exercise's earlier rows still waiting with values are marked
done too, as planned (`WorkoutSessionEdits.withSetDone`), while taking a set
back is that set alone. So a lifter who does what the plan says touches only
the sets that went differently, or the last one. Under the table, beside
*Add set*, *Set 3 done* marks the exercise's first waiting set: the large
target for a set just finished. It is the filled button only on the exercise
the workout is up to and tonal on the others, so one filled button says where
the lifter is, and it goes once no set waits. A set marked done gives a
selection haptic. *Mark all sets done*, in the exercise's
*…* menu while it has filled-in pending rows, marks every one of them, with an
Undo. Ticks appear only on a workout that can be logged now (Start or Finish
is available, `WorkoutController.canUseTimer`): a week another block or a
later week holds shows its rows without them, as it shows no today-only
changes. Rows with `done == null` are logs from before this existed and count
as performed. Live record marks judge `WorkoutToday.performedView`, where
pending rows weigh nothing.

A row filled in at 0 in a weighted exercise has no weight yet
(`WorkoutToday.missingWeights`): a new exercise starts that way, and logging it
unread would store 0 kg. Its weight cell shows a quiet "–", and it is never
logged without asking. Its number, *Set 3 done*, *Mark all sets done* and a
Finish that would log it all open the keypad on its weight instead; entering
other figures, or marking a later set done, leaves it waiting. A typed 0 is a
weight. Once a set of the exercise is done at 0, in this workout or in the log
Previous comes from, 0 is how this lifter logs it and no set is asked about, so
a bodyweight exercise of their own, which the app takes for a weighted one, is
asked about once. Added load, assistance and holds never are: 0 is bodyweight
there. An unfinished workout in History's editor follows the same rule, and
its Finish names the exercise instead of opening the keypad. Nothing about
this is stored.

The timer is optional. Finish waits for Start or for the first set marked
done (`WorkoutToday.isBegun`), and a workout whose timer never ran is logged
with no duration rather than an invented one: the confirm, the summary and
History leave the figure out. Its first set dates it, as Start dates a timed
one, so a draft opened days earlier is logged on the day it was done. *Start
workout* on Home opens the workout and starts its clock, by the same path as
the header's *Start*, including its question when another workout's timer is
running; opening a plan from its row only shows it.

Finish (from the screen or the timer notification) asks for confirmation.
It closes the keypad first, so a set still in it is entered before the sets
are counted. A lifter who ticked nothing, or ticked every filled-in row, gets the plain
confirm (*Log workout?*, *Duration 42:10 · 13 sets.*, *Cancel* and *Log
workout*), which logs every filled-in row. Only a mix asks which: *8 of 13
sets are marked done. Sets you leave out stay planned for next time.* The
filled default is *Log 8 sets*, the ticked rows only, because logging sets
that were not done would corrupt records and statistics, while a missed set
shows at once on the summary; *Log all 13* confirms every filled row first.
The three answers stack full width: the filled default, *Log all 13* as a
neutral button, then *Cancel*. An exercise moved to later
that still has rows not done adds one line (*Left for later: …*). A workout
with nothing performed or filled in is refused (*Nothing to log yet*), so no
empty log is written. `WorkoutToday.finalize`
moves every row not logged (empty rows, rows left pending, the pending rows of
an exercise skipped today) to `Exercise.unperformed`; a row marked done is
always logged, even in a skipped exercise. Statistics, records and history
read only `sets`; the next week restores omitted rows at their original
indexes (`omittedRows`), all pending, so a short day does not shrink next
week's prescription. Previous lines up with those indexes too
(`WorkoutToday.alignPrevious`): a row left out last time has no Previous, and
the rows after it compare with their own sets. A completed log shows an
exercise with nothing logged as *Not logged. 3 sets stay planned for next
time.* A set added to a completed log later (on the workout screen or in
History) is performed; when the log left rows for next time, it is the first
of them done late (`WorkoutToday.withLoggedSet`), so it leaves `unperformed`
and next week keeps the plan's count rather than gaining a set.

### A workout changed or left elsewhere

- **Deleted on another device.** The workout screen says *This workout was
  deleted on another device.* once and closes, instead of taking sets that have
  nowhere to go.
- **The timer is saved as it changes**, on the screen or from its notification,
  so saving a set keeps the stored timer rather than the screen's older copy.
- **Another split becomes the active one** (a new split applied from the Coach
  over the workout, or a sync). The open workout stays in its own split: its
  `WorkoutController` moves from the app's shared `TrainingBlockProvider`,
  which follows the active split, to a store of its own, and back once its
  split is active again. The move is made at once; only reading the structure
  again waits for unsaved edits. The tabs and the swipe keep to the workout's
  split too.
- **Its plan is deleted.** Deleting a plan with a workout in progress says how
  many sets are marked done and asks: *Finish and delete plan* logs those sets,
  *Discard and delete plan* deletes the workout, *Cancel* keeps both. With
  nothing marked done, deleting the plan discards the workout and says so.
  `UnfinishedWorkouts` does it, workout first, so an interruption never leaves
  the workout without its plan.
- **Its plan is already gone** (deleted on another device, or by an older
  version). There is no workout screen to open, so the resume strip opens
  History's editor, which says *This workout is not in History yet.* with
  *Finish*, and offers *Discard workout* in its menu. Such a workout stays on
  the strip past the usual 12 hours, until one of the two is chosen.

### Today-only changes

Recorded in `Exercise.adjustments` (`TodayAdjustments`): *Do later* moves an
exercise to the end and remembers where it was, *Skip today* hides its table
(undoable) and logs none of its rows, *Swap for today* replaces it with an
alternative from the preset substitution map or earlier swaps in the split
(or any exercise; with no usual alternative the exercise search opens
straight away) and keeps the original, *Break superset today* unlinks it.
A set marked done is never thrown away by a menu action: once a row of an
exercise is done, its menu no longer offers *Skip today* or *Swap for today*
(the lifter finishes it by leaving the other rows unticked), and *Replace from
now on* changes nothing and says *Bench Press has sets marked done. Untick
them to replace it.* `WorkoutSessionEdits` refuses the same three edits for
any caller. A swapped-in or replacement exercise takes the lifter's latest
logged sets of the new movement in the split; with none it gets the same
number of empty rows, so nothing is logged until values are entered, and
seconds never become reps. Replacing an exercise that was swapped in or moved
for today keeps that, so the plan's exercise still comes back in its place.
A swapped or skipped exercise says so in one quiet line under its name, like
the guidance line (*Swapped in for Bench Press today*, *Skipped today*), with *Undo* in accent ink at its right; there is no ground behind
it. A skipped exercise's name turns to secondary ink. The other changes offer
Undo in a snackbar for five seconds; it is withdrawn when the workout is
logged or the screen goes, and an Undo that arrives after the workout was
logged or replaced changes nothing (`WorkoutController.undo`). Taking a swap
back from its line gets the same snackbar (*Bench Press is back*), since sets
done on the stand-in go with it. A log keeps only what the next workout needs
to undo the day: `swappedFrom`, `deferredFrom` and `omittedRows`. The skip,
the broken superset and the answer to the suggestion are dropped at Finish,
and a log never reads as skipped, so its sets, and any added to it later,
always show. `WorkoutToday.restore` undoes the rest on the source sessions
before the next week is built, so the plan's lineup always comes back.
Replace, Move and Delete stay permanent.

### Guidance, load types and progression

Installing a preset keeps its rep ranges (`SetTemplate.repsMin/Max`), its
written prescription including mixed sets, effort (`RIR n`), rest and
superset pairings; the plan editor and the workout show them as one line in
the app's own signs, with reps in reserve as the RPE the set table logs
(`3 × 8–12 · RPE 8 · Rest 2–3 min`, `lib/utils/target_format.dart`). The stored
text stays as written, which is what backups and the Coach read.

Each plan exercise has *Exercise options*, a form sheet. *Progression* is a
row with the chosen model in an accent dropdown, Stats' range control, whose
menu says what each model does (a timed exercise adds one quiet line, *Adds 5 s
instead of load*). The model's own numbers (rep
range, total, back-off, and the step shown in the user's unit, stored in kg)
sit beneath as a row of bare figures under quiet heads, the set table's look.
Tapping one marks it, its figure in accent ink on the accent wash
(`accentOnMutedColor`, which holds 4.5:1 at this size), and docks a tuner where Cancel and Done were, the
workout keypad's pattern: its name, the value large, and keys that step it;
the check or back closes it. A chosen figure scrolls clear of the tuner
rising under it. Then hairline rules, *Load type* as a labelled
segmented control and *Superset with next*. Load types (`LoadMode`) are weight, added load (bodyweight
lifts) and assisted. The entry column shows a positive number labelled
`+kg`/`Assist`; storage keeps the existing convention (added load positive,
assistance negative kg), so analytics are unchanged. The next week takes the
load type its rows were logged with, so a type changed in the workout carries
on with its numbers. Once the plan is saved after that, the plan's type wins,
except where it would read loads as help: rows stored as assistance always read
as assisted, and loads never do. A replacement starts with no load type of its
own, since the old one's says nothing about it.

Progression (`LoadProgression.suggest`) is offline and manual by default:
double progression (reps up the range, then load), linear (load each
session), total reps, and top set with back-offs. It compares against the
logged workout today's rows were built from (the week before, the repeated
block's Week 1, or a repeated week's own log), the same listing of a lift
listed twice, and offers a target with its reason; *Apply* writes it to
pending rows only and *Keep today* records the choice. The suggestion
is a raised rounded panel (`raisedDecoration`), the look of the workout's
other prompts with actions such as the gestures hint: a trend mark, *Suggested*
in accent ink before the target, the reason on one quiet line, and *Keep
today* (text) and *Apply* (tonal) at its right. Timed lifts add
seconds, assisted lifts reduce assistance. A set without a rep range holds
its own reps at both ends, so double progression then works like linear and
the total-reps target defaults to the plan's own total. The plan editor lets
the lifter choose a rep range, total target or back-off percentage for the
relevant rule. A deload or explicit weekly load adjustment takes precedence,
and nothing is suggested when the compared workout was a deload or the
program scaled its loads to reach today's.

### Supersets

Exercises sharing a `supersetGroup` letter form a run. The workout labels
each (*Superset A · 1 of 2 · Round 2 of 3*), the next set goes round by round,
confirming a set moves to the partner's next row, and the last exercise of a
round says to rest. There is no countdown.

### Summary achievements

`summaryAchievements` builds the summary's *Achievements* list from the record
events (`StatisticsAnalyticsService.recordJudge`) plus a first unassisted set,
round-number loads (`First +40 kg` for load added to bodyweight), a higher
top load after five matching workouts when it is not already a new heaviest
weight, more total reps at matching loads or the same work at lower effort
(every set rated both times) than the plan's last workout, and split
workout-count milestones.
Achievements about the same set share one row: the strongest leads with the
set beneath it and the others after it in accent ink, so a set is named
once. The list says only what the page has not: the headline's own
achievement leaves it (the rest for that set stay as titles, `First 100 kg ·
New 3-rep best`), and a rep gain the lift's *vs last time* already shows is
dropped; with nothing left the section goes. A set's figures never break
across lines. When there are achievements, *Share* first opens a *Share
workout* sheet to choose the headline of the share image, or none, each
choice naming its lift and set; without a choice the strongest leads, and
with none the summary is as before.

### Block programs

A block can carry a week-by-week program per plan, stored in
`WorkoutPlan.blockPrograms[blockId]` (`BlockProgram`): per week a focus,
working-set count, load against the block's start and target RPE. The block
menu's *Program weeks* sheet (`<block> program`) is the program as a table,
the set table's idiom: a row per week under quiet column heads (*Week*,
*Focus*, *Load*, *Sets*, *RPE*), every value a bare figure. The load is a
signed percentage against the block's start, `0%` and a dash for the plan's
own set count stay quiet, and the RPE is `@8` in its effort colour, so build,
peak and deload read down the columns. The week shown on the workout (else the
plan's active week, else Week 1) has its number in accent ink. Tapping a
figure marks it in the accent wash and docks a tuner in place of Cancel and
Save, the keypad's pattern: *Week 3 · Load*, the value large, and keys that
step it (load in 2.5% steps, sets and RPE by one, each with a key to clear
it). A week on the plan's own set count steps from the count most of the
plan's exercises use, and one with no RPE target from 7; the key for the
choice already made stays drawn as chosen. The focus is typed in the tuner,
over the keypad's accent underline, with *Build*, *Peak* and *Deload* as
keys, *Deload* setting the deload week's sets, load and RPE in one tap. The
check or back closes the tuner before back closes the sheet. *Auto-fill* in
the header builds the weeks up and deloads the last, and turns into *Undo*
until the next edit; *All plans in this split* sits under the table. It saves for this plan or every plan in the
split. When a fresh week
is built, `BlockProgramApplier` scales the pending loads by the ratio of this
week's load to the source week's. Adjusted weights round to the exercise's
progression step, else the default step (2.5 kg or 5 lb). A load too light for
its step stays as it is: a heavier week is never lighter than the one before, a
lighter one never heavier, and no load rounds to nothing. A row still at the
load the program gave it is worked out from the block's first logged week, so
rounding does not build up week on week. A week with no workout to copy, such as
Week 1, scales the plan's own targets, and leaves an exercise whose rows came
from anywhere else. Bodyweight (added load included),
assisted and timed loads stay unchanged. The program also sets the working
set count. A week after an override returns to the plan's count, the sets it
left out coming back from the plan's own targets at this week's load. Saved drafts and logs are never changed, and
each plan still moves through weeks on its own, with weeks allocated lazily.
*Repeat block* creates a new block of the same length whose programs record
`repeatOf` and start a chosen percentage heavier, under the next name in a
series (`Strength 3` after `Strength 2`). *Review block* compares
each week with the same week of the block it repeats (else the block before
it), headed `Upper A vs Hypertrophy`, as Stats draws volume: under *Volume
each week*, a bar per week on one scale with its maximum labelled and two
gridlines, this block's bar in the accent fill standing in the compared block's
wider bar in the muted wash, and a square legend naming the two once. Bars
narrow with the column on a long block and the week numbers thin out, keeping
the first and last. Below, the weeks read as History's ledger: *Week 1* and its
focus in a left column, then the volume with its change in quiet ink
(less volume in a strength block is not a failure), the sets and the compared
volume, and one quiet line listing only the lifts unchanged, lower or
skipped. On the right, in accent ink as History marks records, the lifts with
a higher estimated max (`1 of 2`, *stronger* under it), quiet and without the
trend mark when none was. A week after this block's latest log reads *To
come*; one skipped before it reads *Not logged*. Each week
is read aloud as one sentence. The latest log represents a week with more
than one workout for a plan.

## Local Persistence

`HiveService` owns plans, sessions, splits and preferences plus typed
`training_blocks`, `training_weeks` and `workout_progress` boxes. A small
`training_operations` box holds fixed structural recovery intents. The dynamic
`exercise_definitions` box stores account-wide custom movements and redirects. Browser-only
`training_recovery_snapshots` holds safety/replacement JSON artifacts in
IndexedDB; native targets retain flushed files with atomic pending-file rename.
The Coach's `coach_memory` box holds its profile and chats as JSON text. It opens
with the Coach rather than at startup, and is neither synced nor backed up.
These artifacts are separate from the live graph and operation intents. UI reads
hide tombstones; raw reads retain them for synchronization. How far each
migration, adoption and recovery got is kept in one record,
`RecoveryLedger`; see
[Migrations And Recovery On This Device](#migrations-and-recovery-on-this-device).

Normalization durably writes an owner-scoped safety artifact before changing links.
It runs at every launch and once or twice in every sync, and almost always finds nothing
to do, so a settled pass only reads: `prepareGraph` returns a row it left alone as
the same object, only rows that differ are compared and written, and with none
there is no journal phase, no flush and no preference write. Keep it that way: a
step that copies every row makes each sync as slow as the history is long. Legacy
weeks use deterministic split/number IDs inside one Block 1, preserving gaps,
all session IDs/values/timers, and orphan history. Explicit new structure uses
UUID4. Empty splits receive Block 1 / Week 1; a new split's Block 1 has an
intended length of four weeks (`kDefaultBlockWeeks`), whether it comes from a
custom split, a first plan, or the Coach. The default split's bootstrap Block 1
is derived at one week before it has any plan, so the split's first plan raises
it: a split still as its bootstrap left it (no plan, session or progress,
tombstones included, and one block with no duration clock and a neutral edit
stamp) gets its block raised to four weeks when the plan editor or the Coach
saves into it, and to the preset's own length when a preset does
(`TrainingBlockGraph.withInitialBlockLength`, a length
changed on this device with its own clock, so sync sends it). The first logged
workout then moves on to Week 2 rather than to a boundary. It is grow-only: a
split that already had a plan keeps its one-week Block 1, and a block the user
renamed or resized first keeps what they chose. A one-week bootstrap and a
four-week Block 1 both count as untouched for reuse (the check looks at ids,
names, position and edit stamps, not at the length).
New-structure blocks get random ids, so two devices' bootstraps never merge;
a legacy block's deterministic id merges by maximum length. Bootstrap metadata has a neutral
edit timestamp and cannot overwrite real structure/progress edits. Late legacy
rows reserve their original labels; colliding new weeks rebase under the same
ID with a journaled label update to linked session snapshots.

Replacement operations validate the full graph before writing, save an
owner-scoped safety graph and fixed desired graph through the platform snapshot
store, then roll forward after
interruption. Caught installer failures restore the safety graph under the
exclusive mutation gate. Recovery failure hides the logger behind an export/
retry flow. Export reads the artifact as JSON bytes on either platform.
Account handover clears the previous owner's boxes, cursors,
intents, safety artifacts and route/native state before showing another cache; what
that owner had not synced is set aside for it first (see
[Accounts On This Device](#accounts-on-this-device)).

### Storage engine: Hive CE

The boxes are read and written by `hive_ce` (with `hive_ce_flutter` for
`initFlutter` and `hive_ce_generator` for the adapters), the maintained fork of
Hive 2.2.3, which the app used before. Imports are
`package:hive_ce/hive_ce.dart`. Every `typeId` and `@HiveField` index is
unchanged and must stay so.

**Existing data opens as it is.** Hive CE keeps Hive 2's box file format, so no
migration step runs. `initFlutter()`
still puts the boxes straight in the application documents directory, with no
sub-directory. `test/fixtures/hive_2_2_3/` holds boxes that the app's real
adapters wrote on Hive 2.2.3 (every model type with every nullable field null
and set, the raw `training_operations` and `exercise_definitions` boxes, a
compacted box, a box with deleted and overwritten keys left in the file, and
the pre-id int-keyed plans and sessions). `test/hive_fixture_compat_test.dart`
opens copies with the current Hive, directly and through `HiveService.init`,
and asserts every value; it then appends to them, compacts them, and writes
and rereads the same data with the current Hive. Replaying the fixture's
writes with hive_ce produces files byte for byte identical to the Hive 2.2.3
ones, for every box in the set, including the pre-id int-keyed ones. Do not regenerate the fixtures with any other Hive: they stand in for
what is already on users' phones (`generate_hive_2_2_3_fixture.dart` records
how they were made).

What does change:

- **DateTime precision.** hive_ce 2.21 stores a `DateTime`'s microseconds;
  Hive 2.2.3 kept whole milliseconds. Old rows have no microseconds to keep, and
  new stamps now read back exactly as they were written (`DateTime.now()` normally
  has microseconds on Android). Whole-millisecond values encode identically.
  Sync depends on this. The server stamps `updated_at` to the microsecond, and
  the daily comparison asks whether the local `updatedAt` equals it. A local
  stamp is now the server's stamp exactly, so the comparison is stable: a
  workout is not downloaded again on later days. Rows that Hive 2.2.3 saved hold
  the stamp cut to the millisecond, so the first full pull after the upgrade
  (the first daily comparison, or the weekly download) finds each of them
  different, downloads it once and stores the exact stamp, which re-stamps every
  such row; after that nothing differs. Anything else that compares a stored
  `DateTime` with an outside value at a coarser grain (the running timer
  against the native notification's milliseconds in `app_shell.dart`) has to
  compare at that grain.
- **Adapters** read numbers through `num` (`(f as num).toInt()`), so a field
  stored as an `int` or a `double` reads back as the declared type.
- **`initFlutter`** registers `ColorAdapter` and `TimeOfDayAdapter` at type ids
  200 and 201; keep OpenGym's ids clear of those. Since hive_ce_flutter 2.6 it
  also computes checksums with the platform's zlib (a native-asset hook that
  links `libz`; it falls back to Dart if zlib cannot be loaded). The checksum is
  the same CRC-32, so the files are unchanged.

**Downgrading.** hive_ce's documentation does not promise that Hive 2.x can
read what it writes, and it adds frame types and features Hive 2 lacks (type ids
above 223, `Set`, `Duration`, microsecond `DateTime`s). For OpenGym's
current models the files are byte-identical to Hive 2.2.3's for whole-millisecond
values, and Hive 2.2.3 reads a hive_ce-written microsecond `DateTime` back with
the microseconds dropped. That holds today only: a future hive_ce feature used in
a model, or a type id above 223, would make an older APK unable to read the box.
Treat a downgrade as unsupported. Android also refuses to install an APK whose
`versionCode` is lower than the installed one, so going back normally means
uninstalling the app, which erases the Hive boxes; sync restores a signed-in
account's data, and a backup export restores the rest.

**Memory and full scans.** Hive CE does not change either. A normal `Box` decodes
every value into memory when it opens and `values` iterates that map, so
the whole database is in RAM while the app runs. There is no query API and no
index: every filter (`where` over `box.values`) is a linear scan of the box.
Hive CE's changelog and benchmarks report faster opening of large boxes than
Hive 2, which helps launch time, not memory or scan cost. `HiveService.sessionScans` counts the
full session scans and the tests above (`logging_rebuilds_test` and friends)
hold the logging path to none; `LiveSessionIndex` and the provider's
single-row upserts keep the draft path off the box.

A logged workout is a couple of kilobytes, so even years of history is a few
megabytes and nothing needs restructuring now.
If sessions grow enough to matter, the options, cheapest first:

1. **In-memory secondary indexes** over the session box (by split, plan, date),
   built at open and kept by its change events, as `LiveSessionIndex` already
   does for drafts. No storage change.
2. **A lazy sessions box** (`openLazyBox`): only keys stay in memory and each value
   is read from disk on demand. Reads become `Future`s, so every synchronous
   `HiveService` session read, the live index and the providers would change,
   and a scan costs a disk read per row. It trades RAM for latency; it only pays
   with the indexes above, which narrow what is read.
3. **Split cold history from hot**: keep the last months in the in-memory box
   and older sessions in a lazy box (or one box per year), opened on demand for
   History and Stats.
4. **A SQL store** (drift or sqflite) with real indexes, if filtering history
   in the database becomes necessary. This is a data migration with its own
   recovery story, not a package swap.

`IsolatedHive` exists for sharing a box across isolates (background work); it
does not reduce memory.

## Cloud Sync

`SyncService` implements a small last-write-wins sync loop between Hive and
Supabase Postgres.

The client sends the level it syncs at as `x-opengym-training-schema`: it asks
for 5 and falls back to 4, then 3, on a server without that level's migration.
After a successful local safety copy and preparation, the additive SQL RPC activates an irreversible
per-account schema boundary. Activated accounts reject old reads and writes
through the API pre-request guard; unactivated accounts retain legacy access.
RLS and grants remain separate required deployment checks. Local tests do not
certify production configuration or authorize activation/deployment.

Every request, sign-in ones included, goes through `PatientClient`, which
gives up when the server has not started to answer within 30 seconds or an
answer pauses for 20. It limits silence rather than the whole request, so a
long download over a slow connection still finishes. A read is tried twice.
The sync that asked then fails like any other, and the next one tries again.

A change that needs the mutation gate (Finish, a new plan, a block edit) does
not wait for a running sync to end: the sync gives way. It does so only while
the device's rows are whole, meaning as they were before the sync or as the
normalization after a pull left them. Once a pull has altered a row
(`SyncService._whole`), the sync first pulls the rest and normalizes, so a
change never sees half of what another device did, such as a block without its
weeks. It stops between requests or leaves a read unanswered, but always waits
for an upload under way, whose answer says what the server stored. What was
sent stays sent and the rest stays marked to upload. A sync that gave way is no
failure, its set-aside rows stay listed, and it starts again two seconds after
the change. A sync somebody waits for never gives way: *Retry*, signing out,
import, clearing data and deleting a block. `test/finish_during_sync_test.dart`
finishes a workout at every request of a sync, against another device's
changes, and expects the result of finishing before it or after it.

Signed-in clients cannot hard-delete: no synced table grants `DELETE` to
`authenticated` (`20261203120000_revoke_workout_client_deletes.sql` removed it
from plans and sessions). Removing a row is a tombstone written by update, so
the delete reaches every device. `supabase/migrations` alone rebuilds the
database; `20260904000000_baseline_workout_tables.sql` holds the two workout
tables that predate migrations and is marked applied, not run, in production.

Sync pulls/normalizes before migrated uploads, pushes parents before children,
then pulls again and replays completion evidence. Deleted splits normally upload
last; capacity/name reuse may require uploading a pending parent tombstone first.
The second normalization runs only when a row changed after the first.

`SyncService.changes` makes every open screen read its data again, so a sync
fires it only when this device's rows are different afterwards
(`_HeldRows`), or when a change was newly refused or is no longer. A row that
was only uploaded, and came back as it was sent, is not a change.
`statusChanges` fires after every sync.

Schema 2 activation backfills intended duration and per-plan availability
without rewinding progress, then rejects schema 1 clients for that account.
Installing the migration alone does not activate an account. Schema 3 adds the exercise catalog and protects exercise IDs from older clients.
Schema 4 adds the block lifecycle, and schema 5 protects the settings nested in
exercises (both below).
Session JSON remains training schema 1 because its slot representation has not
changed.
Exercise definitions, blocks, weeks, plans, sessions, progress and the active
preference sync as rows. Exercise definitions are pulled before workouts and
pushed before plan/session references; explicit merges dominate unmerged copies.
A missing custom merge target is deferred metadata: the last known movement
remains usable offline, and later target delivery completes resolution. Missing
metadata never blocks local preparation; definition shape and account ownership
remain validated.
Sessions retain duplicate slot logs under distinct IDs. Conflict resolution is
whole-row LWW, with durable tombstone precedence and live-progress revision
ordering on equal timestamps. The newest *edit* wins, judged on the server's
clock rather than each phone's (`20261203130000_server_clock_conflicts.sql`):

- Every sync asks `public.sync_clock()` for the server's time and keeps the
  offset (`SyncClock`, persisted per device; a sample within two seconds of
  the offset in use, or with a round trip over five seconds, changes
  nothing). Every stamp that takes part in a conflict comes from
  `SyncClock.now()`, which also never steps back by less than ten seconds,
  so this device's own edits stay in order. A phone whose clock runs fast or
  slow is corrected once it has synced. Only a missing function (PGRST202 or
  404) means an older server that judges raw stamps; any other failure stops
  the sync like any request, and the last answer is remembered across
  restarts, so a passing outage never makes this device compare raw stamps.
- The server keeps each row's `updated_at` as its writer sent it, and records
  `accepted_at`, the server time it accepted the stored version (for a block
  also `planned_week_count_accepted_at`, the time it accepted the length).
  Those move only when an edit (or a length) wins: an upload that loses or
  changes nothing leaves them alone, a rename leaves the length's alone, and a
  client cannot set them. A stored row's edit time is
  `least(updated_at, accepted_at)` and an upload's `least(updated_at, now())`:
  no edit counts as later than when the server took it. An app that does not
  correct its clock (1.0.27 and older) can then no longer win every conflict
  by running fast; at worst its edit counts as made when it arrived. A slow
  uncorrected clock still makes that phone's edits look older, which only the
  correction fixes. The length clock is judged the same way against its own
  column, and a writer that omits or echoes it still ties. A row stored
  before the migration has neither time and falls back to `server_seq`, which
  holds still: a write that changes nothing (an upload that lost, or one that
  sent what is stored) moves nothing at all, and the first write that does
  change such a row (a rename, a merged length, a backfill) first pins its
  acceptance times to the `server_seq` it had, so a stale fast stamp never
  starts counting as recent.
- Keeping the stamp as sent means an older app reads back exactly what it
  uploaded and marks it synced. The client mirrors the server: a pulled row's
  edit time is the same `least()` (only against a server that answers
  `sync_clock`), and it is stored as the row's `updatedAt`.
- A block's length is this device's to send only when it was changed here.
  The client keeps the length and clock each block last had on the server
  (`sync_block_lengths_<user>`); a block whose length still matches takes
  the server's on every pull, and its uploads (a rename, say) leave the length
  out, so they can neither undo a newer length set elsewhere nor revive a
  stale clock. A length changed here and not uploaded is weighed against the
  server's, its clock judged no later than now. A block the server has but
  this device has no record of (last synced by an older app) always takes the
  server's length: such a block cannot tell a pending length change from a
  fast phone's stale stamp. Known limit: a length changed offline in 1.0.27
  and still not uploaded when the app updates is lost; the rest of that
  pending edit (a rename, say) still uploads. A block the server does not
  have yet sends its length.
- Stamps decide only against a change this device has not uploaded. A
  pulled row with no pending local change is applied as it is, because the
  server has already resolved every conflict since this device last saw it;
  the server's answer to one of this device's own uploads is applied the same
  way. Tombstone and merge precedence still apply.
- Whole-row resolution is kept on purpose: two devices editing the same
  workout keep one version, the later edit. Per-set merging is out of scope.
- **Where the rules are written.** On the server they are
  `training_internal.keep_newest_row`, `training_internal.keep_exercise_definition`
  and `public.touch_server_seq`. Earlier migrations hold older versions, and
  an applied migration is never edited, so a change is a new migration.
  `supabase/tests/training_blocks/README.md` (*Where the conflict rules live*)
  names the migration that holds each current definition, and
  `test_conflict_function_sources.py` fails until it does, then checks that
  the database runs exactly that body. The client mirrors the rules twice:
  `SyncService._editTime` with the pull's decision, and the test server in
  `test/support/replica_api.dart`. Both `test_sync_conflicts.py` and
  `test/sync_conflict_test.dart` run the cases in
  `supabase/tests/conflict_cases.json`, so a rule changed on one side alone
  fails a test.

Newer fields survive older apps. The server keeps the keys of a plan's,
workout's or exercise's `data` that an upload leaves out (1.0.22–1.0.25 do not
know `planExerciseIds`), so the client writes every field, null included,
and a field is cleared by sending null, never by leaving it out. Add new
fields at the top level of `data`: one nested inside exercises or sets would
still be dropped by an older app's whole-row upload and needs the training
schema gate instead.

That gate is schema 5 (`20261222130000_nested_exercise_settings_gate.sql`) for
what plans and workouts keep inside exercises and sets: supersets, progression,
load type, rep ranges, prescription, effort, rest, unperformed rows, today's
adjustments and done marks. An account rises to 5 when an updated app first
syncs it, and from then on apps that would erase those fields (1.0.29 and older)
are refused with PT426 and stop syncing until updated. Apply the migration
before releasing the client: against a server without it the client stays at 4
and the fields are exposed. A device that reaches 5 reads every row in full once,
because an older app on it may have stored copies without the fields under the
same stamps, and saving such a copy would erase them. The web app sends 5 too and
keeps every field it does not know. Known limit: an edit made on an older version
while it is refused uploads after the update like any offline edit, so if it is
the newest edit of that plan or workout it replaces the whole row, these fields
included.

Intended block length resolves on its own clock at schema 4: the newer
duration change wins and a tie (including every pre-4 writer, which sends no
clock) keeps the larger count, so a rename never undoes a shorten or an
extension. Before schema 4 the count only grows. The client falls back to schema
3 against a server without
`20261116120000_block_lifecycle.sql`, where shortening and deleting stay
unavailable. Deleting a block goes through a guarded RPC that refuses a split's
last block and a block in use. A block deleted on another device while this one
still has a workout in it or a plan positioned in it is rescued: that live work
moves to a successor block with an ID derived from the deleted one. Rescue
applies to local-only data and to an account whose negotiated schema is 4; below
that (including an account whose level is not known yet) the older cascade
applies, because a server without the migration refuses a relinked session on
every sync. A completed workout whose progress write was interrupted is applied
to its progress row before the rescue changes that row's revision. A block
shorter than its highest allocated week is healed up to that week. Known limits:
rescue keeps every live workout in the deleted block, including history of
deleted plans, so a rescued block cannot be deleted while it holds them. Each
block is rescued on its own, and one which cannot be rescued cleanly (the graph
would stop validating, or its weeks cannot be mapped) follows the older cascade,
which tombstones the live workouts in it; every such skip is logged with the
block ID and the reason. A block-length change made offline by an app version
older than schema 4 carries no clock, so it loses to a length another device has
since set at schema 4 (weeks already reached are still kept by the heal step),
and the server's clock decides which length edit is newest. Once an
account is at schema 4, older app versions are fenced off and stop syncing
until updated. There is no set-level merge.

Pulls paginate in explicit ascending `server_seq`/ID order. `server_seq` is
assigned by the server when the row is written (`clock_timestamp()`), never by
the client, and every write holds the account's lock from before that moment
until it commits, so per account it follows commit order: a row uploaded late
with an old `updated_at` still gets a new `server_seq` and reaches every
cursor. Startup/manual/account recovery and periodic full sweeps remain as a
backstop; absence from a partial pull never implies deletion.

What a sync costs follows what changed, not the size of the history:

- **Uploads go in batches.** Each table's changed rows go up as one
  array upsert per batch of at most 100 rows and about 512 KB of JSON
  (`uploadBatchRows`, `uploadBatchBytes`), tables still parents first and
  deleted splits last; 1,000 changed workouts take 10 requests where they
  took 1,000. The server's conflict triggers run per row, and the response
  carries every row as stored, so each answer is applied by id exactly as a
  single upload's would be. Rows are checked here first (owner, a parent set
  aside, validation) and wait without a request as before. One row a trigger
  refuses fails the whole statement and stores none of it, and a batch can
  also fail where its rows alone would not: a legacy week whose
  `reserve_week_label` trigger renumbers a later row of the same statement
  (21000, one row touched twice), or a statement timeout (57014). So a
  refused batch is halved, about two requests per halving, until each part
  goes through or a row is alone; alone, it goes through its own upload,
  which sets it aside or resolves it (a week renumbered on a duplicate, say)
  exactly as before, and the rest upload. Only an error about the request
  itself stops the sync without halving (`failsWholeRequest`: an update
  being required, the session or token, the schema, the server or its
  database connection); a real outage that halving cannot tell apart still
  stops the sync once a row is alone. A batch is sent with the union of its rows' columns and a
  missing one as null, so a block that leaves its length out never shares a
  batch with one that sends it. A row answered as sent is marked synced with
  the rest of its batch (workouts in one Hive `putAll`), checked against this
  device's copy in the same step, so an edit made meanwhile stays pending.
  Splits (at most a few, with their own capacity and name handling) and the
  active-split preference still go one at a time, and so does a bootstrap
  row, which is inserted only when absent.
- **Full pulls are kept where something needs them.** Splits are read in
  full on every sync: the deleted-split check and the provisional `My Split`
  need every split id the server has. Blocks are too: whether this device
  sends a block's length depends on having recorded the server's length for
  every block it has (`_lengthChangedHere`), and blocks are few. Exercise
  definitions and weeks were read in full on every sync, and everything once
  a day, because a server before `20261203130000` stamps `server_seq` with
  the start of the transaction, which can commit after a pull has passed it.
  A server that answers `sync_clock` stamps it when the row changes, under
  the account lock, so against it they are pulled incrementally like the
  rest; against an older server they stay full.
- **The daily full pull of workouts is a comparison, and once a week a
  download.** A full download of every workout against a commit-ordered
  server records when it ran (`sync_full_pull_ordered_<user>`, removed
  whenever the server is not commit-ordered, and on handover). From then on
  no row can be missing for want of a pull, so on the other days the daily
  backstop only repairs this device's own copy: it reads every workout's id,
  split, plan, week link, week number, edit time and tombstone, a few hundred
  bytes each in pages of 500, and downloads in full, by id, only those this
  device lacks, holds with any of those different, has a pending change to,
  or holds back. It forgets held rows the server no longer has and leaves
  the cursor alone. What it does not repair is a clean workout whose content
  differs while all of those match: `data` (exercises, sets, timers, notes,
  the plan name) damaged on this device, or a write here that changed a
  workout without marking it changed. Once 7 days have passed since the
  last full download (`workoutsFullPullEvery`), the daily pull downloads
  every workout again and applies each, as every daily pull used to, which
  overwrites such a copy with the server's. Every other table, a full pull
  someone asks for (`syncBeforeReplacing`) and a first sync still download
  everything.
- **A full pull's cursor stops at the server's clock.** A full pull reads
  by id in pages, so a row another device writes while it runs can fall
  behind the page being read while a later write is read. The cursor a full
  pull saves is therefore no later than the server clock measured at the
  start of the cycle (`sync_clock`, read under the account lock that every
  write holds until it commits, so every row stamped before it had
  committed), and the next incremental pull reads everything since.
- **Off the UI thread.** Workouts are pulled with `data` as text
  (`data::text`); a page of 64 or more is decoded, and each row's workout
  built, in a background isolate (`compute`), and a row that does not build
  there is applied on the UI isolate, where it fails or is held as before.
  Pulled workouts are written to Hive 50 at a time (`putAll`), deciding each
  batch with nothing else running in between, and the rows held or released
  among them are saved after that write, so a sync stopped in between leaves
  the held rows as they were. The other tables are small and applied row by
  row as before.
New lazy slots use a block/number UUIDv5 identity, so independent offline
allocations reuse one Week 2. Legacy random-ID append collisions preserve both
IDs, rebasing the conflicting week and session labels, with three push attempts. Retry exhaustion leaves local
data dirty. One bad row never blocks the rest: a row that fails validation
here, or that the server rejects with an error about that row (SQLSTATE class
22 or 23, a raised exception, an ownership check), is set aside
(`SyncRowRejected`) and stays pending locally, while every other row uploads.
Rows whose split, block, plan or week had its own upload set aside wait
without a request; a parent that only failed to arrive from the server does
not hold back this device's rows under it. A pulled row this device cannot
apply, including one too malformed to read (a cast or an argument that
fails), is kept by id with its reason (`sync_pull_rejected_<user>`), the cursor
moves past it (and never backwards), and it is fetched again by id until it
applies, when it is forgotten. Each sync fetches at most 100 held rows per
table, once, in its first pass, oldest first; one that still fails goes to the
back, so every held row comes round without anyone tapping *Retry*. A full
pull reads every row anyway, and forgets a held row the server no longer
returns. Only an account change, the network and local storage stop the sync
from inside a pulled row. The account row counts both kinds
(*2 changes couldn't sync. Retry, or update OpenGym*) with *Retry*. Anything
else (the network, the account, an update being required) still stops the
sync and shows as retryable/upgrade-required, while Hive remains available for
local training after successful preparation.
Concurrent sync calls share an active future; account-generation checks reject
old-account results, and structural mutations serialize with sync.

When online support is configured, a signed-out launch shows the login
screen, and *Continue without account* opens the app instead (see
[Accounts On This Device](#accounts-on-this-device)). The Supabase URL
and publishable key are compiled in as `--dart-define` defaults
(`SUPABASE_URL`, `SUPABASE_ANON_KEY`), and row-level security is the security
boundary. A build that overrides either one with an empty value is
offline-only: it skips auth and opens the app shell directly.

## Accounts On This Device

The cache holds one owner at a time: the account in
`RecoveryLedger.cacheOwner`, or nobody.
Nobody owns it in local-only use, in an offline-only build, or with data from
before accounts. `AdoptLocalData` hands the cache from one owner to the next,
under the exclusive mutation gate and without network calls. An account
syncs only once its cache is prepared on this device (`_canSync` checks
`AdoptLocalData.isPreparedForCurrentUser`): not between a sign-in and its
preparation, and not under the password-reset screen.

With no account the owner is null throughout: unowned splits, plans,
workouts, blocks, weeks and progress, and an active split filed under the
`local` preference key (`kLocalPreferenceKey`, `HiveService.preferenceKey`),
which no account has and sync never sends. Everything that takes an owner
(`SplitProvider`, `SplitRepository`, `SplitInstallTarget`, the preset
installer, `CoachApplier` and its stale check) takes it nullable, so
local-only use and the offline-only build offer the whole app: creating,
renaming, switching and deleting splits up to the same five, ready-made
programs (which reuse an untouched local `My Split` as they reuse an
account's), and the Coach from chat to review and apply.

- **Local-only use.** *Continue without account* on the login screen sets
  `LocalOnlyMode` (`local_only_mode` in SharedPreferences) and opens the app
  with no session: no sync, no network, and no wait for the sign-in check.
  The choice is remembered, so later launches open the app directly, offline
  included. Preparation is the offline-only build's, plus a handover first if
  an account's cache is still on the device (its session ended without a
  sign-out). Settings → Account offers *Sign in or create account*, which
  opens the login screen as a page with a back control. If preparation fails,
  the recovery screen also offers *Sign in instead*, which ends local-only use
  for the login screen, since the remembered choice would otherwise reopen the
  failure at every launch. A password-reset link opened in local-only use
  signs in to that account, so the app is not built under the recovery screen
  until the new password is saved; cancelling the reset returns to local-only
  use with nothing moved, and finishing it asks about the device's data like
  any sign-in.
- **Signing in asks first.** When an account signs in over an unowned cache
  that holds work (a live plan or workout, a custom exercise, or a split of
  the person's own), preparation stops with `LocalDataNeedsConsent` before
  anything is given to the account, and `AddLocalDataScreen` shows the
  account's email, what would be added, *Add to account* and *Cancel
  sign-in*. Cancelling ends the session and nothing else, so the device goes
  back to what it was. An unanswered question is asked again at the next
  launch, and nothing syncs until it is answered.
- **Links sign in only what this device asked for.** `SupabaseService.authOptions`
  keeps the SDK to the one-time codes of requests made here (a password reset,
  an email confirmation) and the errors sent in their place. Every other link
  opens the app and changes nothing.
- **Then the account adopts unowned data.** Once told to add it, every unowned
  row is stamped with the account and marked dirty, next to whatever the
  account already has (the ledger's `adopted` step only records that this
  device has adopted for it before). The rows were made on
  the device, so their IDs are new to the account and add to it; a split whose
  name the account already uses is renamed on upload (*My Split (2)*). The
  workspace check runs provisionally, so a default split or active-split
  choice made on the device never overwrites the account's own. An untouched
  local workspace (no plans, workouts, custom exercises or splits of its own)
  is dropped rather than adopted, so signing in adds no empty split. The local
  active split becomes the account's when it has none on this device. A
  successful preparation ends local-only use. Splits deleted in local-only
  use, and every row under them, leave the device instead: they never reached
  a server, and their tombstones would upload children of a parent the server
  has never had. A Coach key saved without an account moves to the account's
  slot unless the account has one, and so does the Coach's profile; its chats
  always move. Either way the device slot is emptied. The
  move is idempotent and runs again on a sign-in resumed after the app
  stopped.
- **The split limit.** Adoption takes every local split, with no question to
  the server. The server keeps at most five live splits per account
  (`enforce_split_limit`) and refuses one more; sync sets that split aside
  like any refused row, its children wait for it without a request, and
  everything else uploads. `SyncService.splitsOverLimit` reads which splits
  that refusal hit from `rejectedRows`, and the app says so plainly: the
  account row reads *Your account allows 5 splits. Delete one to sync
  <name>.*, and Manage splits marks that split. The split counts read *6
  splits, 1 over the limit* rather than *6 of 5*, and the Coach treats a
  count at or past the limit as no room. Deleting a split lets the next
  sync upload it with its children (the capacity refusal first sends the
  pending tombstone, `_releaseDeletedSplit`).
- **Storage limits.** The server keeps one row to 1 MB of text and one account
  to 64 MB as stored (`training_internal.enforce_storage_limits`); 2,000
  workouts take about 2 MB. Only growth is judged, so a row or an account
  already past a limit can still be edited, made smaller and deleted. A refusal
  is a check violation, so sync sets the row aside like any other: it stays on
  this device and the rest uploads.
- **Splits the server never had.** Splits are pulled in full on every sync, so
  after that pull sync knows which ones the server has ever had, and it
  settles the following at once, before any other table downloads. A dirty
  deleted split it never had uploads nothing: it and every row under it are
  marked synced. The `My Split` a sign-in makes while the cache is empty
  (provisional: no edit stamp) stays only while the account has no other
  split; once a pull has brought the account's own, an untouched one that
  never uploaded leaves the device without anything being sent, and the
  active choice moves to one of the account's splits. A split the server may
  have is never touched. Then a split made here whose name the pull brought
  too is renamed *My Split (2)*, as the server's duplicate-name refusal
  would have it. Until then the cache may hold two live splits of one name,
  and it may hold a sixth live split: the graph check
  (`TrainingBlockGraph.validate`) never holds the five-split limit, not even
  for a backup, which must restore what it was made from, and holds unique
  names only for backups (`enforceUniqueNames`), so a sync
  stopped between the download and the rename never leaves a cache that fails
  its own preparation. Creating or renaming a split, installing a program and
  the Coach still keep to five, uniquely named.
- **Signing out.** Settings → *Sign out* asks first, then runs a last sync
  (`syncBeforeSignOut`). If anything is still unsynced (offline, a failed
  sync, or an app that must update to sync), a dialog says how much and
  offers *Try again*, *Cancel* or *Sign out anyway*. Signing out ends the
  session and hands the cache over: the account's Hive rows, pull cursors,
  full-sync stamp, split-migration backups and recovery snapshots leave the
  device, and so does its Coach key, whether its data was removed or set
  aside (a credential, pasted again after signing in). The Coach's profile and
  chats go too: they are only ever on the device, and the sign-out dialog says
  so. The same happens when
  another account or local-only use takes the device after a session ended.
  The login screen follows, and *Continue without account* starts an empty
  local workspace.
- **Handover order.** The pull cursors, full-sync stamp and migration backups
  go first, so a handover the app stops in leaves no cursor trusting rows that
  are gone. An interrupted replacement or training operation of the account's
  is finished from its safety copy before the rows are read, and only then is
  the safety copy removed. Rows leave by ID, exactly those just set aside and
  only while still as they were read (`OwnedRows.readAs` keeps each row's
  edit stamp, dirty flag and tombstone at read time, since the rows
  themselves are the live Hive objects a save may edit in place), never by
  clearing whole boxes: a save that lands meanwhile (a new row, a new version
  of one already read, or a delete made in place) stays, still the account's,
  and the next preparation sets it aside. The cache owner is cleared last.
  An account signing in over a cache with none of its splits runs the
  workspace check provisionally, so a synthesized `My Split` never renames
  the server's split or resets its active choice.
- **Unsynced rows are set aside, never deleted.** Whenever an account's cache
  leaves the live boxes (sign-out, local-only use, or another account signing
  in after a session expired) and any of its rows are dirty, the whole cache
  is written to a per-account set-aside copy (`AccountSetAside`) before the
  boxes are cleared: a flushed file beside the Hive boxes renamed into place,
  as recovery snapshots are, or an IndexedDB entry on the web. It is the whole
  cache rather than the dirty rows so that it comes back as a graph that was
  valid when it left. Only that account's own sign-in on this device reads it:
  its rows return with their sync flags, so dirty rows upload and clean ones
  are reconciled by the next pull, and a row the cache already holds in a
  newer version stays. The copy is deleted once its rows are on disk. A copy
  set aside again merges over the earlier one. A copy that can't be read is
  never overwritten or deleted, since it may be the only record of something:
  the next copy goes in another slot beside it, and restoring takes every
  copy that reads, so one bad file blocks no handover.
- **No other account sees them.** Preparation runs before any account data is
  shown. A row in an unowned cache that belongs to some account (a save that
  landed after a handover) is set aside for that account and removed before
  anything is adopted.
- **Recovery is for its owner.** When a replacement fails partway, the recovery
  screen and its safety copy show only while the account they belong to is in
  use (`TrainingDataGate`). Another account opens normally, and the recovery
  waits for its owner.

## Migrations And Recovery On This Device

The app updates itself from GitHub, so an install can jump from any release
to this one, and one stopped part-way through a recovery must finish it after
the update. These are the paths that bring a cache up to date or finish
interrupted work. The last column says whether an update from a released
version (1.0.1+2 to 1.0.27+28) can still need the path; *unreleased* paths
handle state only builds since then make.

| Path | Runs when | Protects against | Progress kept in | From a release |
| --- | --- | --- | --- | --- |
| Id-key migration (`HiveService._migrateToIdKeys`) | `HiveService.init`, until done | Rows from before 1.0.1 keyed by position, without IDs or sync metadata. A JSON copy (`idkey_backup_*`) is taken first | Ledger `idKeysMigrated`. Also the marker the intro, the theme default and the plan colours default use to tell an old install | Every release runs it at first launch, so an update finds it done unless that run failed and is retrying |
| Split migration (`HiveService.ensureSplitWorkspace`) | Every account preparation and every sync | Plans and workouts from before splits (1.0.4 and older) without a split; an account without a workspace or active split | Runs every time (idempotent). Ledger `splitScopeBackedUp` per account records its one safety copy (`split_scope_backup_*_<id>`, removed at handover) | Yes: data from 1.0.1 to 1.0.4 |
| Unowned workspace (`HiveService.ensureOfflineSplitWorkspace`) | Preparing an unowned cache (offline-only build, local-only use) | Unowned plans and workouts with no split, or no split at all | None: idempotent | Yes |
| Training normalization (`TrainingBlockMigration`) | Every preparation, once per sync and again when its last pull changed a row, every import | Workouts without weeks (before 1.0.14); missing blocks, weeks, progress, lengths and available weeks; duplicate week labels; parent tombstones; live work in a block deleted elsewhere (rescue) | Ledger journal `normalization` per owner (path, last phase). Its safety copy `training-safety-<owner>` is taken when missing, and again after a completed run when late legacy rows arrive | Yes: data from 1.0.1 to 1.0.13, and late legacy rows |
| Exercise identity (`ExerciseIdentityMigration`) | Inside normalization and replacement | Occurrences without an exercise ID (before 1.0.17) | None: pure, read from the rows | Yes |
| Replacement roll-forward (`TrainingBlockRestore`) | `replace`: backup import, clearing data, sample data, ready-made programs and the Coach's plans. `recover`: every preparation, the start of every sync, a block delete, a handover, the data gate's retry | A replacement of the whole graph stopped between writes. Rolled forward, never back, after a process death | Ledger journal `restore` per owner (owner, operation, safety copy, last phase), present until complete. Safety copy `training-restore-<owner>` holds the original and the fixed desired graph | Yes, since 1.0.14 |
| Training operation intents (`HiveService.recoverTrainingOperations`, `WorkoutProgressionService.recoverBoundaryUnderGate`) | Before every training batch, every preparation, the start of every sync | A block creation (`create`), a new plan or split (`addition`, `TrainingBlockRestore.addUnderGate`), a week relabel (`weekRebase`) or a week boundary (`boundary`) stopped between writes. Only rows still missing are written, so a later edit or delete stays. A new plan or split that also changes rows already here (old workouts without a week, rows without an owner) is a full replacement instead | The intent in the `training_operations` Hive box: the data and the marker in one, deleted when finished. Replacement safety copies include it | Yes, since 1.0.14 |
| First adoption (`AdoptLocalData`, `_adoptRows`) | An account preparing over an unowned cache, or for the first time on this device | Unowned rows that never upload; a workspace made on the device overwriting the account's | Ledger `adopted` per account, set once rows are stamped; ledger `cacheOwner`, set before | Yes |
| Local pieces of an adoption (`_adoptLocalPreference`, `_dropDeletedLocalSplits`, `CoachKeySlots.moveDeviceKeyTo`, `CoachMemorySlots.moveDeviceTo`) | Every adoption | The local active split; splits deleted in local-only use; the Coach key, profile and chats kept without an account | None: each is idempotent and read from rows or slots | Unreleased |
| Handover (`AdoptLocalData._handOver`) | Another account, local-only use or a sign-out taking the device | One account's cache seen by another; unsynced rows lost | Ledger `cacheOwner`, cleared last, so an interrupted handover runs again. Pull cursors and `training_full_pull_<id>` go first. The owner's journals and safety copies go once its recoveries have run | Yes: any release's owner |
| Other owners' rows (`_setAsideOtherOwners`) | Preparing an unowned cache | An account's row left by an interrupted handover or a save that landed after it | None: read from the rows' owners | Unreleased |
| Set-aside restore (`AccountSetAside`) | The account signing in on this device | Unsynced rows lost at a handover | The set-aside copies `training-set-aside-<id>` themselves; each is removed once restored | Unreleased |
| Kept exercise names (`ExerciseNameAdoption`) | Every preparation, until done; waits until the owner has a plan or a workout | Renames of bundled movements made before catalog names (1.0.25 and older) seeming to undo themselves | Ledger `exerciseNamesKept` per owner | Yes, since 1.0.26 |
| Sync's own recovery (`SyncService`) | Every sync | A pulled row that cannot apply (`sync_pull_rejected_<id>`, retried each sync); splits the server never had (`_settleLocalOnlySplits`); duration clocks on a server below schema 4 | `SyncService`'s own SharedPreferences keys: sync state, owned and cleared there, not in the ledger | Partly unreleased |
| Exercise catalog repair (`removeUnreadableExercises`) | `ExerciseCatalog.open`, only when the catalog's box won't open | A damaged entry in the catalog's file. Its movement keeps its name in every plan and workout. The original file stays beside the new one as `.unreadable` | None: a file that opens is left alone | Yes |
| Theme default, plan colours default and first run (`SettingsProvider.resolveStoredThemeMode`, `SettingsProvider.resolveStoredPlanColors`, `TutorialPreferences.loadIntroPending`) | Startup, before Hive opens | An old install switching to the new theme default or losing its plan colours in workouts, or being shown the intro | Their own settings keys. All three read `RecoveryLedger.idKeysMigrated` to tell an old install | Yes |

No path has been removed: each can still be reached from a released version,
or handles state that current builds make. The id-key migration comes
closest, because every release runs it at first launch. A run that failed is
retried at the next launch, and its marker also identifies old installs, so
it stays.

**One record for progress.** Before `RecoveryLedger`, progress was kept in
three places: SharedPreferences keys (`idkey_migration_v1_done`, `lastUserId`,
`adopted_<id>`, `split_scope_migration_<id>`, `exercise_names_adopted_<id or
local>`, `training_migration_<owner>`, `training_restore_pending_<owner>`),
intents in the `training_operations` Hive box, and the recovery files whose
presence is the pending work (the normalization safety copy, set-aside
copies). The SharedPreferences keys are now one versioned record,
`recovery_ledger`:

```json
{"version": 1, "idKeysMigrated": true, "cacheOwner": "<account>",
 "local": {"exerciseNamesKept": true, "normalization": {"path": "…", "phase": "complete"}},
 "accounts": {"<account>": {"adopted": true, "splitScopeBackedUp": true,
                            "exerciseNamesKept": true, "restore": {"…": "…"}}}}
```

`local` is the unowned cache's section and `accounts` holds one per account
that has been on the device. A handover keeps every owner's steps and clears
only the handed-over owner's journals, as the old keys did. The intents and
the recovery files stay where they are. They hold the data a recovery
replays, and their presence already is the pending work, so a second record
of it could only disagree with them.

Every read folds in any old key still present first, and the key is then
deleted. Folds are serialized, and every change is a read-modify-write of the
whole record with nothing awaited between, so concurrent callers never lose
each other's changes. A journal that does not read is kept as found, so the
recovery that reads it still stops as it did. `test/recovery_ledger_test.dart`
builds old states the way an older app leaves them (each key alone, all of
them, mid-replacement and mid-normalization, before adoption and handover),
and each must end where the app before the ledger did.

**An older app run in between.** Downgrading is not supported (Android only
installs a lower version from a debuggable build or a rooted device, and
both lose the data), but a desktop build or a developer can run an older
OpenGym on the same data. That app reads only the old keys. Writing them as
well would keep it informed, but keys left behind go stale as this version
moves on: an older app finding `lastUserId` still naming an account that has
since handed over would take another account's sign-in for a change of user
and clear the whole cache, unsynced work included. So the old keys are
deleted, and an older app is detected instead. Every release runs the id-key
migration at start and sets `idkey_migration_v1_done` again when it finds it
missing, and a signed-in one also sets `lastUserId`, so any old key found
next to an existing record means an older app ran since. Its keys then win
where present, and for what it left no key:

- the cache owner is cleared. That app treated the cache as unowned, so
  anything it made has no owner, and a handover from the stale owner would
  set that work aside as the account's. Rows keep their own owner, so
  clearing loses nothing;
- a replacement journal is dropped, not rolled forward. That app could not
  see it, and rolling forward would replace what was logged there since. The
  safety copy stays on disk until the owner's next handover;
- steps (`adopted`, `splitScopeBackedUp`, `exerciseNamesKept`,
  `idKeysMigrated`) only add up: no app undoes one. The older app does
  repeat them (it re-runs the id-key migration and re-adopts, marking rows
  for upload, and retakes the migration copies), which is harmless;
- a normalization journal stays, as an older app leaving it alone always
  did: it only decides when a new safety copy is taken.

A fold the app stops in must not be taken for an older app, or it would drop
a replacement still owed a roll-forward. Before deleting anything, the fold
saves the record with a `folding` marker, the old keys and values in the
order it deletes them, and removes the marker once the last key is gone. The
next read finishes the fold when the keys left are exactly the tail of that
list, values included. Anything else is an older app. The id-key flag is
deleted first, so an older app setting it again after a crash never looks
like the tail. Replacement journals are deleted last, so a crash leaves an
older app every replacement it could still finish itself. A replacement that
app could see is rolled forward; one it could not is dropped. The tests stop
a fold after every step, with and without an older app starting next. The
one case this can't see: a crash inside a fold, followed by a build before
1.0.14 without accounts whose id-key migration fails, which then writes no
old key while it edits plans and workouts.

**A record that can't be read.** It is never started over, since that would
forget an interrupted recovery. Startup stops on `UnreadableLedgerException`
(from wherever the record is first read: the intro check, the id-key
migration or preparation) and shows `UnreadableLedgerScreen` instead of the
retry screen, because retrying would fail the same way:

- **Export a backup** opens the boxes without the id-key migration
  (`HiveService.openBoxes`) and shares one `BackupService` backup per owner
  in the cache. An owner whose data does not validate as a backup (a
  replacement stopped part-way, say) is exported whole, as the safety copies
  hold it.
- **Set aside and continue** keeps the damaged value under
  `recovery_ledger_unreadable_<ms>` and starts a new record. The new record
  says the id-key migration has run: a record exists only where this version
  has started, and every start runs that migration first. Everything else
  starts over, which at worst marks rows for upload again. It is offered only
  when no replacement safety copy (`training-restore-*`) exists, since only
  the record could finish a replacement. Such a copy stays after a
  replacement completes, so this answers no whenever it can't tell. A
  normalization safety copy does not count: normalization replays from the
  rows at every start, and every device that has opened training data keeps
  one, so counting it would mean never offering a way out.
- A record from a newer OpenGym (`version` above this one's) is not damaged:
  the screen asks for the latest version and offers only the export.

## Navigation

`AppShell` owns the main tab layout using an `IndexedStack` so tabs preserve
their state; a tab that cannot be seen holds still instead of rebuilding for
each change (`TabGate`, see Logging cost). In the phone layout, horizontal swipes across the screen select
the adjacent destination in Home, History, Statistics Overview, Lifts,
Blocks, Records, Settings order and update the bottom navigation. Statistics
consumes swipes between its sections before leaving for History or Settings;
swiping in from either side opens the nearest section. Without logged workouts,
Statistics has a single empty screen. The first and last tabs do not wrap.
Vertical scrolling stays within the current screen, and short accidental drags
do not switch destinations. Charts keep their own horizontal browsing gestures.
Main-tab changes use the same selection behavior as navigation taps. The Coach
overlay keeps its own gestures; main-tab swiping resumes when it closes.

Android's predictive back gesture is enabled
(`enableOnBackInvokedCallback`), so a back swipe previews the page underneath
on Android 13+; screens that guard unsaved work still intercept it through
`PopScope`. Starting a workout from Home's Next up card flies the plan name
into the workout header (`PlanTitleHero`); other entry points open normally.

At 900dp and wider the bottom tabs become a desktop rail with the same
destinations under the same names and icons (Home, History, Stats,
Settings), led by the Dashboard, so a resized window never renames a tab.

The selected bottom tab is marked by a short accent rule on the top hairline as
well as by colour and weight, so selection never rests on colour alone. When the
selection moves, the rule slides while both destinations' icon and label ease
their colour over the same time (`NavSelection`), and the update dot fades in
and out rather than popping (`NavBadge`); the desktop rail settles its labels
and icons the same way. The label's weight changes at once: the bundled
Manrope files are static weights, so a weight eased through them would re-lay
the label out in steps and shift it. Moving to another tab gives a selection
haptic and a brief fade-in from partial opacity (`SurfaceFade`), so its first
frame already shows the new tab rather than the bare page (none under reduced
motion). The weekly-training shortcut's switch
to Stats fades the same way. Tapping the tab that is already showing scrolls it back to the top;
on Home it also closes the Coach and Manage.

While a workout is in progress, a resume strip sits directly above the bottom
navigation (below the content beside the desktop rail). It shows the plan's
colour, the plan name, and the live session clock, and opens that workout in
one tap, switching split if needed. It shows the running timer, or else a paused
workout started within the last 12 hours (`LiveSessions.live`), or longer ago
when its plan has been deleted, which opens in History's editor instead. Home
leaves it out while its launcher offers the same workout with the same clock;
one from another split, or of a deleted plan, still gets the strip there.

The strip follows the live-session index, which follows the sessions box, so
finishing, deleting, or a sync pull removes it. Pushed routes such as the
workout screen cover it. When it appears or goes while the shell is in view, it
folds open or closed above the navigation (`Collapsible`), and a strip on its
way out takes no taps or semantics. A change made while a route covers the shell
or the app is in the background lands at rest, so returning never replays it,
and so does a change of tab. Inside the strip, running and paused change
together at once, and the clock ticks without animating.

| Tab | Screen |
| --- | --- |
| Home | `HomeScreen` |
| History | `HistoryScreen` |
| Stats | `StatsScreen` |
| Settings | `SettingsScreen` |

Workout plan creation, editing, and active workout logging are separate screens
opened from the main flow. The Coach is the exception: it opens over Home
inside the Home tab, so the tab bar or rail stays visible (see `docs/coach.md`).
Asked from another screen (an exercise's menu, the workout summary, Stats, the
block review), it is an ordinary pushed page with that question already sent.
It arrives as a page one level deeper does in the exercise picker, fading in
while it travels the last 24px from the end side, and leaves the same way back
over `AppMotion.standard`. Home keeps its state beneath, stops taking taps the
moment the Coach starts to arrive, and takes them again the moment it starts
to leave; the leaving Coach gives up focus, closing the keyboard. A Coach
closed out of view (behind another tab, for the tour, or on sign-out) simply
goes.

Back dismisses the nearest active layer before leaving its parent. Manage is a
Home mode: Back restores normal Home, and leaving or reselecting Home clears
Manage. Back from the History, Stats, or Settings root selects normal Home;
Back from normal Home retains the platform's exit behavior. Pushed pages
return to their entry point, including a logged workout opened from History or
Home's trained-day shortcut. The weekly-training shortcut selects Stats, whose
Back returns Home.

The exercise picker and preset browser have internal pages. System Back (and
the in-page back arrow) steps from a category or selected-exercises list to
muscle groups, or from preset details to the catalog; another system Back
closes the flow. Picker Done closes it from any page with everything chosen so
far, so adding from one group is one tap on Done, as Close, outside taps, and
dragging the picker down close it. Preset browsing retains the goal and catalog position.
Saving, deleting, or installing blocks dismissal until success or failure.

`WorkoutDestination.active(planId)`, `.week(planId, weekId)` and
`.session(sessionId)` carry route intent. Delivery re-fetches the exact current
records and rejects account changes, deleted sessions and missing explicit
slots. Exact IDs win over same-number weeks and duplicate logs. A completed
session opens its plan's logger at its own block and week
(`openLoggedWorkout`); an orphan session opens the Edit workout screen and keeps
its retained display labels. History, resume and native
timer text includes block context when resolvable; optional notification text
never becomes identity.

`AppNavigationObserver` owns account-scoped route tracking. Workout and editor
states register their normal asynchronous leave flows with it. Timer intents
reuse the route displaying the exact session, rather than stacking another
copy. Returning through an editor honors save/discard prompts. A cancelled
leave keeps the current screen in place. Dialogs and sheets retain their input
and confirmations; both new workout pushes and route reuse wait until those
layers close. A pending notification finish confirmation waits for an autosave
or timer action to finish, even when no route changes. Deferred opens recheck
that the session is still live. The observer is replaced along with the
Navigator when the account changes.

After the intro, a guided tour spotlights the real UI without tapping anything
or creating data (`GuidedTour`). It lights the navigation as a whole, the
bottom bar on phones and the rail on wide layouts, and says what History, Stats
and Settings hold. How to start is said once, by the empty Home, beside the
buttons for it, so the intro and the tour leave it out. Where there are plans
already (*Replay tutorial*, an account that has synced) a first step lights
*New plan* under the plan list and says where the presets are. The card keeps one horizontal position and width on every step
(the column inside the page margins, up to 480 wide, centred), so Back, Next
and Done never move sideways; only its vertical place follows the target, and
it never covers what it lights. The last step offers Back and Done, not Skip;
an only step offers Done, with no count.

The tour leaves one hint for the workout log, which teaches what can't be
guessed from labels: tap a weight or reps to change it, hold a set to delete
it, hold an exercise name to reorder. `TutorialPreferences` keeps it pending
once the tour is finished or skipped (and when the intro skips the tour), and
again after Settings → *Replay tutorial*; it defaults to off, so installs that
predate it never see it. While pending, a draft workout shows it at the top of
the log, scrolling with it, as a raised notice (`WorkoutGesturesHint`), folded
by `Collapsible`, read in place rather than announced; *Got it* clears it.

The same notice teaches how a set is marked done: *Sets tick off as you go*,
two short sentences (a set you change ticks off when you move on, with the
sets before it; one done as planned is a tap on its number), and a sample set
number to try it on, whose answer says the check undoes it, drawn by the rows' own
`SetDoneMark`. The sample logs nothing and is left out of the semantics tree,
where the sentence says it. This part defaults to on (`set_done_guide_v1`), so
every installation sees it once, including those that predate the tour, and
only on a workout whose sets can be ticked. Someone with the gestures hint
pending gets both in one notice and one *Got it* settles both; everyone else
gets the set-done part alone.

Android workout notifications use a system chronometer for elapsed time and
retain Pause/Resume and Finish controls in the notification panel. While
running, they request Live Update promotion on Android 16+ so supported devices
can also show the timer in a status-bar chip. Pausing withdraws that request;
resuming restores it. Promotion depends on the Android release, manufacturer and
user notification settings. Other devices keep the regular timer notification.

## Bundled Workout Presets

The app compiles a read-only catalog of workout programs from the reviewed
preset research. Catalog metadata is never written to Hive or Supabase. Choosing
a program copies its workout days into ordinary user-owned plans, with explicit
positions so their schedule order survives synchronization. Every preset starts
in Block 1 with an intended length of its `blockWeeks` (four for every bundled
preset; the length lives with the preset data), allocating only Week 1 at
installation. A new split's Block 1 is created at that length. When the
untouched default split is reused, its existing block grows to the preset's
length but never shrinks, so a longer existing block keeps its length. The
preset detail shows it as *Starts with* a *N-week block* before installing.
Each workout advances independently through Week 4, then uses the block boundary
prompt on its next ordinary entry to add a week or create a new block.
Installation is an
exclusive local mutation with compensating rollback across split, plan, and
active-preference boxes.

Interface copy keeps one vocabulary for these: a **plan** is one workout
(*Upper A*), a **split** is the set of plans someone trains (*My Split*), and a
**preset** is a ready-made split they can install. "Routine" is not used. Each
preset's *Best for* value is written to read after those words and on its own
(*Most lifters*, *Shorter, frequent sessions*).

*Browse presets*, in the Home split menu and in the empty Home and dashboard,
opens the preset browser (*Workout presets*); a preset's details install it
with *Use this preset*. A segmented goal
track filters the catalog, and each program card shows its workout/rest rhythm
as accent squares beside its days and session length. Details lead with the
program's name, a figure sheet (days, minutes per session, exercises, who it
suits) and a labelled schedule whose training cells carry Home's plan mark
(`PlanNumberTile`, what `PlanMarker` paints): the day's number in its solved
plan colour on the control fill, as the foldable workout-day list does too.
Rest cells are a quiet dash on the same fill.
Folded days expose complete prescriptions, RIR, rest and substitutions; shared
guidance closes the page before the user creates a copy. The catalog and a
program's details trade places along a horizontal axis, as the exercise
picker's pages do (`PageSwitchTransition`); the install bar belongs to the
details and travels with them. Both pages stay alive throughout, each on its
own scroll position, so the catalog keeps its goal and place, and the page
that isn't showing is offstage. Each page is built once per change, not on
every frame of it. Workout days fold open and away (`Collapsible`).

## UI Design

OpenGym uses a clean, practical visual language with a restrained personal
signature:

- Clear type hierarchy keeps workout names, values, units, and supporting text
  distinct at a glance.
- Calm backgrounds and surfaces give dense training data room to breathe.
- Rounded corners follow a size-graduated scale: badges are the tightest,
  controls and cards rounder, and sheets and dialogs — whatever floats over a
  scrim — the roundest. Pills are fully round.
- Elevation reads as light. Pages sit on the background; the few things that
  stand forward (the workout launcher, preset cards, the Edit workout
  exercise cards, dashboard panels) are *raised*:
  white with a soft two-layer shadow in light mode, and in dark mode a lifted
  fill with a hairline edge, since a shadow has nothing to fall on
  (`RaisedCard`, `raisedDecoration`). Sheets, dialogs and menus are raised too,
  and the scrim separates them. Nothing sits darker than the page except a
  control's own fill, and a card is never nested in another ground.
- Controls are fills, not outlines. Text fields, steppers, chips, segment
  tracks, secondary buttons and keypad keys sit on the control fill. The one
  segmented control, `SegmentTrack` (Settings' theme, weight unit and week
  start, Stats' time range and block measure, the preset browser's goal),
  marks the choice with a single rounded thumb inset in the track that slides
  between options, not a square-edged segment. The thumb is a neutral raised
  out of the track (`segmentThumbGroundColor`: white with the raised shadow in
  light mode, a raised step above the fill in dark mode), never the accent, so
  a setting never reads like a primary button; the chosen label is primary ink
  and semibold, the others secondary ink. A field rings only for focus or an
  error (`RingInputBorder`). Secondary buttons are
  filled neutrals, and frequent-but-not-primary actions such as Add exercise
  use the tonal accent: the accent's quiet wash with accent ink.
- Lines are hairlines: dividers, ledger rows, the header and tab rules, and
  card edges in dark mode. The 3:1 border is kept for the edge of an unfilled
  control — an unselected radio, an off switch, an empty week bar.
- In menus and lists, the chosen row is marked by a check and a heavier
  weight, not a coloured wash behind it.
- Dark and light themes share the same semantic color helpers.
- User-selectable accents, compact plan markers, and focused data highlights
  carry the app's character.
- The eight accent families are Blue, Amber, Coral, Rose, Teal, Violet, Slate,
  and Green. They are clearly coloured without going neon. Saved accent indices
  keep their original color family. Text and fills are solved separately for
  readability in each mode, and each role keeps the seed's *vividness* (its
  share of the sRGB chroma available at that hue and lightness) under an
  absolute chroma cap. Darkened tones therefore don't turn dusty or brown. The wordmark uses a dedicated, more saturated `brandAccent`
  tone of the selected color; ordinary controls retain the softer accent.
  Settings offers them as bare swatches painted in each accent's fill tone
  (`accentFillToneFor`), the ground its buttons and bars will take, not the
  darker ink tone; the chosen one gets a ring in the accent's ink and a
  check, which settle in together, rather than a tile behind it.
- The `> OpenGym` wordmark serves as the main brand signature. Keep it consistent
  and give it room instead of repeating the prompt symbol elsewhere.
- Every screen except Home shares one header (`AppHeader`): flat on the page
  colour, with a permanent hairline underneath and no tint on scroll, so in
  dark mode it reads as black. Screen and dialog titles are set a size up from
  section titles (20px, extra bold, tightly tracked). Home keeps its `> OpenGym` brand header, followed
  by a slash and a borderless active-split selector. An icon-only Coach action
  sits at the trailing edge on a quiet accent circle when available. The
  split menu settles out of the selector as it opens and closes at once.
  Choosing another split crosses the selector's name to the new one while its
  width eases, and fades Home's content in from partial opacity over `quick`
  (`SurfaceFade`). The last split's plans go at once rather than crossing, so
  nothing from them is read or tapped on its way out. The same fade marks plans arriving on an empty Home, or the last
  one deleted, while Home is in view; a change made under a page or on
  another tab is simply there on the way back.
- Back is always the same neutral arrow (`AppBackButton`) with a *Back*
  tooltip, including the steps back inside the exercise picker and preset
  browser.
- With *Plan colors in workouts* on (Settings → Appearance; off by default),
  a plan's colour is the colour of its day. The workout screen and the
  summary that follows it are wrapped in `PlanTheme`
  (`lib/widgets/plan_theme.dart`), which then builds a whole theme from the
  plan's hue with `buildTheme`, the way the app's theme is built from the
  accent seed. Inside it every accent role is the plan's: Start and Finish, the
  plan tabs' underline, the active cell's wash, Add set, the keypad's *Next*
  key and step keys, the week bar. Each is solved for contrast by the same
  solver, so nothing is hand-matched, and the neutrals don't change. Dialogs
  and sheets opened from the workout capture the theme and wear it too; the
  keypad overlay copies it from its table. `PlanTheme` wraps the route, not
  the screen's body: a screen's own `context` sits above whatever its
  `build` returns. The workout's header belongs to whichever plan is on
  show; its accented parts wear `CarriedPlanTheme`: the same themes,
  blended as the pager moves between two plans. A plan with no colour keeps the
  app's accent. With the setting off, as a new installation has it,
  `PlanTheme` and `CarriedPlanTheme` keep the app's accent for every plan, and
  so does the mark beside the workout's title, while the plan markers on Home,
  the running-workout bar, History and the plan editor stay as they are. It is
  `SettingsProvider.planColorsInWorkouts`, stored as
  `plan_colors_in_workouts` and backed up as `planColorsInWorkouts`, optional
  so older backups still import. An installation from before the default
  became off keeps its plan colours (see the Settings notes below). The app's
  own accent (Settings) colours everything that belongs to no plan: the
  wordmark, the main tabs, Stats, Settings, links on Home. The plan editor
  keeps the accent, since the plan's colour can change while it is open.
  Delete stays in the error role on a neutral ground in every plan's theme,
  so it is told from a red or orange plan's filled buttons by form as well
  as by colour. Every question before a delete, clear or discard is one dialog
  (`showConfirmDialog`, or `PersistenceDialog` where the work can fail) with
  that button as its only red. On History a plan colour is still only the short bar before
  each row's name.
- A ground means tappable. A read-only value is a bold `figures` value in the
  primary text colour with no ground and no border, in rows separated by square
  single-edge hairlines, so it reads as a record and not as an editable cell.
  The set table (the workout, the plan editor, editing a log) is the one
  exception: its weight and reps are bare bold figures and its RPE the
  coloured `@8`, with no ground at rest, so the table reads as a log. Its
  header and the keypad say the cells can be changed. Only the cell the
  keypad is editing lifts into the accent wash (`accentMuted`), easing in
  from the same colour at no opacity. The set number is a plain quiet
  number; in the live workout it is also how a set is marked done (as is
  changing its figures), turning into an accent check, still with nothing
  drawn round it.
- Unknown data is left out rather than given a placeholder. A session
  duration that is null or under a minute counts as unknown
  (`knownDurationSeconds`), so History never shows "0m".
- Don't nest a ground inside a card. History is a ruled ledger, not a stack
  of cards: each month heads its workouts with a count over a strong rule,
  and each workout is a row on the page ground separated by hairlines. A row
  is two lines of text on one grid: the workout name (`titleLarge`, through
  `titleCase` as Home shows it) across the full width, led by a short bar in
  its plan's colour (the workout header's 3×20 mark; `planColorOf`, so the
  accent for a plan with no colour or one that was deleted) on every row,
  record or not, then its block, week and known duration. The bar is
  decorative and left out of the row's single spoken reading. The date is the
  grid's first column and never outranks the name: the day (15px `figures`)
  sits on the name's baseline and the weekday on the details' baseline, in
  their style. At narrow widths or large text the date moves above the row. A
  second workout on the same day leaves the date out, and the rule between
  the two starts after the date column. The record mark sits at the right,
  centred on the two lines: a trophy and how many exercises set a record
  (*2 records*), as accent ink on no ground, because most workouts in a good
  month carry one and a filled badge on each shouted down the list. It is
  not the plan's colour: the bar already says which plan, and a red or
  orange count read as a warning. A row with no record
  gives the name the full width. There is
  no volume or set count, and no exercise list: the workout itself is a tap
  away. A search that found a workout by an
  exercise, not by its name, names the matching exercises beneath so the
  result explains itself. A session with no performed sets says *No sets
  logged*. The ledger appears
  with the tab, without an arrival. Searching folds a match count open under
  the field, and the results and *No matching workouts* cross in place; typing
  more only changes what is shown, and replays nothing. A split with nothing
  logged has no search field. A row opens the
  workout in its plan's logger at the block and week it was logged in, and
  Back returns to the same place in History.
- A plan's menu (long press, *…* on a row, or *Plan actions* in Manage) is a
  modal bottom sheet with a drag handle, not a dialog. *Edit plan* leads,
  then *Duplicate plan* and *Change color*, and *Delete plan* is always the
  last row, set apart by a rule and the error colour. *Change color* opens a
  dialog holding the plan editor's own palette (`PlanColorPicker`), each
  swatch named for its colour to screen readers; it closes on Save with no
  snackbar, since the marker's new colour is the confirmation. In Manage, the
  drag grip leads each card and *Plan actions* trails it, so the two targets
  sit at opposite ends, and a tap on a card opens its menu rather than a
  workout: Manage arranges plans, and a grab that misses the grip changes
  nothing. Entering Manage folds the next workout and the week away so
  the plans rise to the top, while the rows cross to cards and *Manage* to
  *Done*; leaving unfolds them. Manage cleared by the app (another tab,
  reselecting Home, the tour) settles at once. Grid cards slide to their new
  places when one is dropped, moved from its menu, or deleted. They take ink
  but don't give under the finger: each carries a grip, and a give would pull
  against the card being lifted.
- The workout marks records while you lift. A set that would be a record if
  logged as entered (see Records: one set per lift, judged against earlier
  logs, never on a lift's first workout) gets a trophy badge, which pops in as
  it is earned, and a heavy haptic when the entry closes. A badge the log opens
  with, or one on a card scrolled back into view, is simply there, and so is
  one that moves up a row when a set above it is deleted. A set that goes
  past its Previous set (more weight, or
  more reps at the same weight) shows an accent arrow beside Previous.
  Exercises with no history are never marked.
- The workout screen names the plan once. In a split with several plans that is
  the marked plan tab, set a step larger than the week bar's tabs, and the
  header's title is what the lifter is on (`WorkoutWeekTitle`): the log's week
  over its block and, from Start until Finish, the session clock at title size
  over both. A finished log shows its duration beside the block. A split with
  one plan has nothing to switch to, so it has no tabs and the header keeps the
  name, over the block and week until Start and the clock from then on. Screen
  readers hear the plan's name in the title either way. Opened from Home's
  launcher, the plan's name flies to whichever of the two says it.
- Finish in the workout header is labelled, not a bare check; large text on a
  narrow phone falls back to the icon. Finish and the compact timer controls
  expose their enabled state and tap action to screen readers. Logging opens
  a summary in the workout's colour (`PlanTheme`: the plan's with plan colours
  on, or else the accent). It opens with a block painted in that fill: the date and weekly
  workout count, the plan name at display size, its block and week, then one
  line saying what the workout took: duration, sets and reps, each figure
  followed by its unit, spread across the width and wrapping for large text.
  Text on the block is `onAccentColor`, and its quieter lines
  `onAccentSoftColor`. The summary arrives once, on one controller: the
  block settles in from 0.97 on the spring, its figures count up to what the
  workout took, and the standout lift, the other lifts and the wordmark
  follow, each fading and lifting into place. Screen readers hear the final
  figures from the first frame. The main figure is a lift, not a total: one set
  of the standout lift at readout size, in the log's own notation
  (`125 kg × 10`). The standout is the workout's heaviest record, a heaviest
  weight before the other kinds. It shows the record's own set in the accent
  and what that beat, in the words Stats uses (`Up from 120 kg`, `8-rep best,
  up from 80 kg`). With no record it is the heaviest set (then the most reps,
  then the longest hold), in primary ink with its label.
  Volume is not shown: a tonnage total says nothing a lifter acts on. Every
  other lift follows as a ledger in the order logged: the lift, how its top
  set moved, and the top set, in columns as wide as their widest entry so
  figures share a right edge. A top set is the heaviest set of the lift (the
  least assisted), then the most reps; the longest hold for a timed
  exercise. It is compared with the most recent earlier workout of the same
  plan that had the lift, weight before reps (`+5 kg`, `+1 rep`); a gain is
  in the accent, a loss in secondary ink, and no change says nothing. A lift
  new to the split reads *First time* and is never a record; another record
  carries a trophy, and accent figures unless a lighter set than its top one
  set it. An exercise logged twice in the
  workout is one lift. When the columns would leave a name too little room
  (large text, a narrow phone) each lift stacks. Compact spacing keeps a
  six-lift summary on one phone screen; accessibility text and longer
  workouts scroll. The wordmark signs the summary at the bottom. Share lands
  the arrival before it captures, so the image always holds the final
  figures at full opacity. The header's
  Share action captures the complete summary as an opaque PNG after pending
  paint finishes, crossing to its progress in place while it works; that
  cross sits in the header, outside the image. *Done* goes Home, where the
  week has just gained a day, whichever tab the workout was opened from
  (`AppNavigationObserver.goHome`); the header's back arrow goes back to the
  log. At the end of a block the next choice waits for the plan's next visit,
  which asks before its clock starts.
- The workout moves sparingly, because it is used mid-set in glances. The
  exception is changing plan, which is swiping between pages and should feel
  like it. During a swipe the log follows the finger one to one with the
  next plan's log beside it, and the header goes with them without moving:
  the title gives way to the next plan's in place and, with plan colours on,
  the plan's colour blends toward the next plan's. At the first and last plan, with nothing
  to go to, the log gives a little and then resists, and the title and
  colour stay, so the edge reads as an edge. Let go short of a switch, the
  pages spring back, carrying the flick, without overshoot. A switch, by
  swipe or tab, settles the pages on the chosen plan (see Pages, dialogs
  and sheets) with a selection tick, while the header, the plan tabs and
  the week bar hold still. The plans are pages of one screen, so Back,
  Android's predictive back and iOS's edge swipe leave it after a switch. A
  set deleted from its hold menu folds away so the rows below rise into its
  place, in the workout and the plan editor. Work in flight (saving, starting
  or pausing the clock, logging, changing blocks) shows its progress line
  only once it has lasted 300ms, and the line folds open and away rather
  than shoving the log down and back; its label is in the tree from the
  start but is announced only once shown. A failed save's message and Retry
  fold open the same way. Holding an exercise's name or its note picks it
  up to move: the log folds to one short row per exercise, each travelling
  from its card's title, and the held row rises onto the raised ground from
  the name. Each row is numbered by its place, the numbers opening a column
  before the names as the log folds; a row that changes place rolls its
  number to the new one (`RollingFigure`). Rows of one height step aside one
  place at a time as it passes,
  and pushing it against the top or bottom scrolls them at a pace that grows
  with the push; a row picked up near an edge scrolls nothing until it is
  pushed further that way. Let go, the log is scrolled so the exercise sits
  where it was dropped, and every row travels back onto its title as the
  cards return, the numbers folding away. There is no handle on the cards: a
  tap on a name or note says *Hold and drag to reorder*, and the first *Move up*
  or *Move down* from *Edit exercise* mentions the drag once in a snackbar.
  Changing week, the
  header's timer controls and the clock change in place without motion.
  Under reduced motion every change is immediate: the log doesn't follow a
  swipe, and a switch lands at once.
- Haptics are named for the moment (`lib/utils/haptics.dart`): a selection
  tick when the main tab changes, the workout changes plan, or a plan or
  exercise is dropped into a new place, a light impact when a plan card or exercise is picked up to drag, a
  medium impact when
  the workout clock starts, a heavy one for a new record or a logged workout.
  Keypad keys keep their own selection clicks. A selection tick also marks
  the workout opening from Home, a cell opening the keypad, a set added, and
  a set marked done.
- Create and Edit plan share the workout log's open exercise sections, hairline
  dividers, filled weight/rep cells, and optional RPE controls. Exercises start
  expanded and can be collapsed or reordered using the trailing grip; with two
  or more, *Collapse all* (or *Expand all* once every one is folded) sits at
  the end of the Exercises heading, so a long plan can be reviewed and
  reordered folded. Add set uses the app accent; Delete exercise stays separate
  in the error role. Holding a set opens its delete action, as in the workout.
  The shared keypad takes RPE from 1 to 10 and can clear it. A rating is a
  whole number, so typing another digit replaces it and the decimal point's
  key is *10*. Wide editor tables scroll at large text sizes. The plan colour
  palette opens from a compact colour pill (the swatch and a chevron, labelled
  *Change color* for screen readers and as its tooltip) to leave more room for
  training targets; Add exercise stays pinned at the bottom as a tonal button.
  The plan name is the page's title: a large field led by the plan's colour
  bar and underlined by a hairline, the accent while typing. The starting week (or, when editing,
  the training block) and the colour pill share one row beneath it at phone
  width; a split's first plan has only the colour pill there. Save in the
  header is a pill. The line under the Exercises heading
  follows the cards: how to change targets while any card is open, and how to
  open one while all are folded.
- The editor moves with the app's motion tokens (`lib/theme/motion.dart`):
  exercise cards fold and unfold by growing and fading from the top while the
  folded summary gives way, chevrons turn, the palette and the missing-exercise
  message open the same way, the exercise count rolls, and the colour bar and
  swatch ease to a new colour. Exercises that arrive (from a starter or the
  picker) fade and lift into place, a starter's in quick sequence, and the
  line under the Exercises heading arrives with the first of them; exercises
  loaded with a plan don't. Under reduced motion every change is immediate.
- Creating a plan starts at its name: the field takes focus on a new plan (not
  on an edit), and the plan's colour defaults to the first palette colour no
  other plan in the split wears, repeating in order once all ten are taken.
  Until the first exercise is added, the list's place holds one line of
  guidance and a *Start from* card of rows (*Push day*, *Pull day*, *Leg day*,
  *Upper body*, *Lower body*, *Full body*; `lib/data/plan_starters.dart`). Each
  row names what it holds and trains (*6 exercises · Chest, shoulders, arms*,
  the busiest three muscle groups) beside a tonal plus. Each copies one day of
  a bundled hypertrophy preset (exercises, set and rep targets, and the
  preset's note) into the draft, folded so the whole workout shows at once,
  names the plan only when the name is still blank, and puts the keyboard
  away. A snackbar offers *Undo* for six seconds; it is withdrawn by any edit
  to the exercises (Undo would discard the edit too), by opening the exercise
  picker, by Save, and by leaving the editor, and it ignores a tap while it
  fades. It clears any snackbars queued before it, so it is always the one a
  withdrawal hides. The guidance has no ground of its own;
  only the tappable starters are raised.
- Save is a quiet pill until the plan has a name and an exercise, and the
  accent once it has both. Quiet, it is the app's secondary button (the
  control fill with primary ink, so it still reads as pressable), and it stays
  flat in every state. It never disables (except while
  saving): a tap on an incomplete plan names each gap where it is, *Name this
  plan to save it* under the name (which takes focus) and *Add at least one
  exercise to save* in the empty list, and each message clears as soon as its
  gap is filled. Screen readers hear what is missing as the button's hint.
- An exercise added to a plan starts with three sets (eight reps, or 30 seconds
  for a hold) at no target weight. In the plan's exercise picker, exercises
  already in the plan read *Added*, as in the workout, so a stray tap can't
  drop one along with its targets; removing stays with the card's Delete. When
  the picker closes on a plan that already had exercises, the editor scrolls
  the new ones into view, as many as fit and never past the first.
- The exercise picker (`lib/widgets/exercise_picker_sheet.dart`, shared by
  the plan editor and the workout) is a tall sheet with a drag handle, a
  search field, and pages that trade places along a horizontal axis: a fade
  and a 24px shift, arriving from the end side when going deeper (a group,
  the selected list, then search results) and from the start side going back.
  Typing more into a search does not replay it, and under reduced motion the
  page simply changes. Muscle groups open as two columns of illustrated
  cards on the control fill: the front and back body map
  (`MuscleGroupIllustration`) leads, then the name and *13 exercises*. The
  three rows grow to fill the sheet (an open keyboard doesn't shrink them; the
  grid scrolls instead), and two cards in a row always match in height. A group
  with selections takes the selected ground and an accent edge, reads
  *2 of 13 selected* in the accent, and ends its text with an accent count
  badge, kept off the figures. Under 360dp or at large text each group becomes
  a full-width row led by its primary figure, with the badge and a chevron at
  the end. Cards give slightly under the finger, except under reduced motion. A
  group's page keeps its small figure beside the name in the header. The footer
  says *Changes apply as you select.* above *Selected (N)* and *Done* (stacked
  at narrow widths and large text). Selected is the quiet secondary button at
  zero and turns tonal once anything is chosen, and its number rolls.
- Timed exercises use *Seconds* in editable set tables and the shared keypad,
  including History and set dialogs. Counts remain integer seconds in the
  existing reps field. Ordinary and custom exercises retain *Reps*. RPE uses
  the same editable cell treatment as weight and count, with an accessible
  label and optional value.
- A collapsed plan-editor row previews its sets in `figures`: the target
  (*3 × 12 · 70 kg*, or up to four mixed sets and then *+N*) and, only when
  the exercise has been trained in this split, *Last:* with the best set from
  that session. Optional RPE is included in the target preview.
- Settings is four or five groups, each a quiet label over one raised card of
  rows split by hairlines: Appearance (theme, accent), Workout (weight unit,
  week start, the Coach switch and, with it on, the *About you* and *Coach key*
  rows, *Manage exercises*), Data (export, import, *Clear current split
  data* last and in the error colour), Account (signed in: the email with the
  sync status and *Retry*, then *Sign out*; without an account: *Sign in or
  create account*), and About (update
  check, Wi-Fi download on Android, *Replay tutorial*). The version and credit
  close the page as a centred footer. Rows carry no leading icons, a subtitle
  only when it says something the title doesn't, and a chevron only when they
  open another page. *Load sample data* replaces the active split's workouts,
  so it is a development tool. It only appears in debug builds
  (`SettingsScreen.showSampleData`, which defaults to `kDebugMode`).
- Settings stays still while it saves: the progress banner waits
  `AppMotion.patience` and only then fades in over the top of the page, and
  out again (`PatientProgress`), so work that finishes at once never flashes
  it, and nothing under it moves. A switch whose description changes with it
  (the Coach's) crosses to the new line and eases the row to its new height,
  and the sync status, its *Retry*, and the update check's line cross to
  their next state. Under reduced motion each simply changes.
- Settings → Workout → *Weight unit* (Kilograms / Pounds, styled like the theme
  selector) sets `SettingsProvider.weightUnit` (`kg` or `lbs`, stored as
  `weight_unit`, backed up as `weightUnit`). A new installation starts on the
  unit of the device's region (`lib/utils/region_defaults.dart`: pounds in
  the United States, its territories and Liberia), and one already in use
  whose user never chose keeps kilograms, since the weights it holds were
  typed as kilograms. Either answer is stored at the first launch
  (`SettingsProvider.resolveStoredWeightUnit`), so travelling changes nothing.
  **Storage is always kilograms**: Hive, sync rows and backups never change.
  The unit only converts at the interface edge, and every conversion goes
  through `lib/utils/weight_units.dart`. The Coach's request and response are
  such an edge: the model reads and writes the chosen unit, and Dart converts. The set table and keypad, the edit-set
  and add-set dialogs, the History edit screen, the plan editor previews and the
  Coach diff card show and accept the chosen unit; Stats, History, the
  workout summary and the desktop Dashboard convert through
  `statistics_format.dart`. The keypad steps weight by ±2.5/±1 in kilograms
  and ±5/±2.5 in pounds. An exercise with its own progression step leads with
  that, backed by the unit's larger one, as long as it is a round figure in
  the unit shown. Reps and RPE step by one and a hold by five seconds or one,
  so no step key is ever dead; the first step on an unrated set fills in the
  last rating above it, or 8. Values keep full precision in storage and are
  rounded only for display; retyping the figure a cell showed keeps the
  stored kilograms exactly, so opening a pounds cell never drifts a value.
- The workout's keypad and an exercise's menu open the *Plate calculator*
  (`showPlateSheet`, `lib/widgets/workout/plate_sheet.dart`): a sheet that
  says which plates go on each side of the bar. In the workout log the
  keypad's bottom-right key is *Plates* in place of the hide key, since the
  header's tick already closes the keypad; it keeps its place whichever
  field has the keys and shows the set in edit. The keypad sits above every
  route, so it steps aside for the sheet and comes back on the same cell
  when the sheet closes (`SetEntryTable.onShowPlates`). A timed exercise,
  the plan editor and History keep the hide key. From the menu the sheet
  opens on the exercise's first set weight. Either way it offers the
  exercise's other set weights as chips; *Lighter* and *Heavier* step to the
  next weight the plates can make. One end of the bar is drawn with the
  heaviest plate against the collar, each plate labelled and as tall as it is
  heavy, in the accent (the plan's colour in a workout that wears it), over the same plates
  in words, which is what a screen reader gets. A weight the plates cannot
  make shows the closest lighter load and says so; a weight under the bar
  says that. It only reads the workout: nothing it does changes a set. The
  maths is in `lib/utils/plates.dart` and works in the display unit, because
  a gym's bars and plates are made in one unit: kilograms load 25, 20, 15,
  10, 5, 2.5 and 1.25 on a 20, 15 or 10 kg bar, pounds load 45, 35, 25, 10, 5
  and 2.5 on a 45, 35 or 15 lb bar, and *No bar* covers plate-loaded
  machines. The bar is remembered per exercise and unit on this device
  (`PlatePreferences`, `plate_bars_v1` in SharedPreferences); it describes
  the gym, not the training, so it is neither synced nor backed up.
- Settings → Workout → *Week starts on* (Monday / Sunday / Saturday) sets
  `SettingsProvider.weekStartsOn` (a `DateTime` weekday, stored as
  `week_starts_on`, backed up as `weekStartsOn`, optional so older backups
  still import). A new installation takes the day its region's calendars start
  on, and one in use whose user never chose keeps Monday
  (`resolveStoredWeekStart`), as with the unit. It decides every calendar week the app shows: Home's week
  strip (its letters start on that day), its totals and the plans' *Done*
  marks, the workout summary's weekly count, Stats' periods, weekly bars and
  heatmap rows, and the desktop dashboard. Every week goes through
  `startOfWeek(date, firstDay:)` in `lib/utils/format.dart`, whose `firstDay`
  has no default, and widgets read the day with `SettingsProvider.weekStartOf`.
  It does not touch the rotation: *Next up* is always the plan after the last
  one trained, so rest days need no setting.
- Appearance defaults to *System* on a new installation. An installation from
  before that default whose user never picked a theme keeps *Light*, so an
  update never changes how the app looks. `main` settles this before the first
  frame (`SettingsProvider.resolveStoredThemeMode`), using the first-run intro
  flag as the sign of an earlier install, and stores the answer.
- *Plan colors in workouts* is off on a new installation: every workout uses
  the accent. An installation from before that default whose user never
  touched the switch keeps it on, because its workouts have always worn their
  plans' colours; a stored choice, on or off, is always kept. It is settled
  and stored with the theme (`SettingsProvider.resolveStoredPlanColors`). A
  backup carries the setting as it stood, so restoring one made with plan
  colours on turns them on.
  The sample is six weeks of a four-day upper/lower week (Upper A, Lower A,
  Upper B, Lower B): a finished four-week Hypertrophy block ending in a
  deload, then two weeks of a five-week Strength block. Today is the start of
  Strength week 3, lazily allocated, so every plan has Previous sets.
- Stats uses four persistent views: Overview, Lifts, Blocks, and Records.
  Charts and figures sit directly on the page, without a vertical feed of
  panels. Overview pairs a weekly volume timeline with the selected week's
  workout, performed-set and rep totals, then a compact training-day calendar
  that starts with the week of the first workout.
  It opens on the last complete week; the Home weekly shortcut selects the
  week in progress. Partial weeks are explicitly named and never compared with
  completed weeks. Exercise filtering applies to the plot and its totals; the
  calendar always shows all training in the active split. History browses
  horizontally, with an exact readout and accessible selection for every week.
  Lifts shows one lift at a time, with a period selector, a measure picker,
  a selectable trend plot, change, and best in period. The plot spaces its
  workouts by the time between them (`timeSpacedCenters`), so three days
  and two weeks draw different slopes; no two points sit closer than a 48dp
  target (scaled with text), so bunched workouts widen the scrolling plot,
  and a break longer than the screen is held to its width. Date labels that
  would collide are left out, the newest always kept. Its exercise picker
  opens the lift directory with sparklines in a sheet. The fixed time ranges
  (`4W`, `12W`, `6M`, `1Y`, `All`, spoken in full) use `SegmentTrack`;
  measure descriptions explain the calculation. Blocks opens on the block of
  the latest workout. A horizontally scrollable bar chart compares Volume,
  Sets, Workouts, or Records across logged blocks in saved block order: one
  bar per block from a zero baseline under a round top guide, the selected
  block in the accent fill and the rest in the quieter opaque step.
  Selection updates the readout and all detail below. The chart defaults to
  averages per trained week, with Block total available from the calculation
  control. A two-column totals layout replaces compressed metrics and repeated
  rate subtitles. Weekly bars reveal exact values on selection; strength gains
  expand to show their estimated-1RM endpoints. The page scrolls naturally so
  its chart, totals, weekly workload, and gains have room to breathe.
  Sessions belong to blocks through their training week. Wherever Stats
  names a plan (under a readout, over a workout's records, in a point's spoken
  label) it passes through `titleCase`, as Home does, so one plan reads the same
  everywhere. Records lists each workout's achievements under its plan and date,
  newest first; a row opens to show the rest, and older workouts load on demand.
  Headline figures roll to a new value (`RollingFigure`): up when it grew,
  down when it fell, and plain under reduced motion. A view chosen with its
  tab or a swipe trades places with the last along the tabs' order, a fade
  and a 24px shift in the direction of travel; entering Stats from another
  tab or the Home shortcut shows the view without one. Charts appear with
  their screen and never grow in. The weekly bars ease to new heights when
  the exercise filter changes, and a week new to the plot grows from the
  baseline; the Lifts line crosses to a new lift, period or measure, and the
  Blocks bars to a new measure or basis, rather than morphing between two
  different datasets, while their readouts and figures land at once. Within
  one measure the block bars ease to new heights like the weekly bars.
  Picking a block or a point moves the selection in place, and a selected week's bar eases its emphasis. Expanding
  gains, lifts and record tags folds open, and records revealed on demand
  arrive once. Signed changes use a true
  minus sign (`formatSignedChange`), and a change that rounds to zero has none.
  Numbers say only what they know: volume, even an average per trained week,
  reads to the whole unit (`formatExactVolume`), and an estimated 1RM to one
  decimal at most. Volume has that one name and that one format on every
  screen, in kilograms or pounds and never tonnes, so any two can be compared.
  A chart's guide label is written like the figure above it (`28,087 kg` over
  a `40,000 kg` guide). The Lifts plot's axis
  need not start at zero, so its bounds are round in the unit they are read
  in, on the clock for holds and whole for reps (`niceAxisBounds`), and both
  the top and the baseline are labelled.
  The four view controls remain visible while content scrolls; text can grow
  and scroll naturally on small screens. Returning to Stats resets its vertical
  offset. A lift whose sets in range are all at weight 0 falls back to its
  best reps in one set under the weight-based measures, and a timed lift
  shows its longest hold under every measure but sets; the measure label and
  values say so (`ProgressFallback`, helpers in `statistics_format.dart`).
  Derived values (eligible workouts, lift directory, records, weekly volume,
  lift summaries, blocks) are memoised on their inputs, so a rebuild of the
  hidden tab recomputes nothing, and records are worked out once and handed to
  `blockStatistics`. See [statistics design](docs/statistics-design.md) for
  references.
- The desktop Dashboard (900dp and wider, first in the rail) is drawn as
  Stats and Home are at that width. Four totals (*Total workouts*, *Workouts
  this week*, *Records*, *Plans*) sit on raised cards as Stats sets
  its figures: a 22px `headlineFigures` value in primary ink over a small
  label.
  Below them, raised panels with sentence-case titles set like *Your plans*
  (`DashboardPanel`): *Last workout*, with its plan, a dot-separated details
  line, the date and how long ago, and *View workout* (or *Resume*) as the
  one secondary button; *Activity*, which is Stats' own `WorkoutHeatmap`
  with its summary and legend; *Recent records*, the newest of the records
  Stats lists, each with its set and how long ago; *Your plans*, each led by its
  `PlanMarker` and opening that plan's workout; and *Progression*, the most
  logged lift's heaviest weight per workout in Strength's line
  (`TrendLinePainter`) with its lowest, best and change as Stats figures.
  Rows inside a panel are ruled by hairlines, not set on grounds; read-only
  values have no ground and the accent stays with the action and the line.
  Weights, volumes, dates and recency go through the shared formatters,
  counts through `countOf`, and each row reads to a screen reader as its
  visible words with commas for the dots.
- Home's weekly strip gives each day a full 48dp target without gaps, so all
  seven fit a 390dp phone. It answers "did I train", not "how much": each day
  is its letter in a 32dp circle, washed in `accentMuted` with
  `accentOnMuted` ink once the day holds a finished workout. A bar chart of
  sets per day once stood taller than the plans and coloured a third of the
  first screen; the counts are a tap away on Stats, and the heading keeps
  the week's totals. A day's wash crosses in over `standard` only when it
  changes while Home is in view: a workout finished on the workout page, or
  another split's week, is simply there. Today is marked by its bold letter
  and a small accent dot under it, the same dot the workout uses for the
  week being trained now. The seven days are always drawn, one line high,
  so the plans stay on the first screen.
- Home's launcher is the one raised card on the page. The workout name is
  the largest type, with *Next up* above it and, in a split with several
  plans, *Workout N of M* for the position in the rotation. Under way, the
  line reads *In progress* or *Paused* and ends in the session clock, as the
  workout's own header draws it; a workout begun without the timer has no
  clock. Both labels use secondary ink and wrap independently.
  The card once also carried the plan's marker and a rotation bar of every
  plan's colour; all three said "this is next" in a different way, and
  together they outweighed the name. The line below the name lists muscle
  groups in the picker's order and disappears for a plan of only custom
  exercises. *Start workout* or *Resume workout* carries the only play icon.
  Start also starts the session clock; Resume is offered for a workout with a
  set marked done whether or not its clock ran.
  A pointer can tap anywhere on the card. A keyboard or screen reader
  encounters the action once, on the button. The weekly summary keeps its
  “This week” label and Stats navigation affordance even before the first
  workout is logged.
- Plans on Home are flat rows separated by hairlines. The leading number
  (`PlanMarker`) uses the plan's colour directly on the page. Manage keeps
  its numbered tiles. Screen readers hear “Workout N of M” and the plan's
  name once. Exercise and set counts line up under the names. Each count
  stays with its unit, with `PhraseLine` wrapping between counts.
- A neutral check marks a plan trained since the start of the chosen week;
  screen readers hear “Done this week”. A plan can be both next and trained,
  and keeps its check. Being next or in progress is not marked: the launcher
  above names that plan. *Done* was once success green on every trained row, a
  column of green ticks louder than the plan names. The check sits before the
  actions menu and wraps below the counts when space is tight. Tapping the row
  opens that workout. The row of a plan under way resumes the same live session
  as the launcher, even if it belongs to an earlier week.
- The rows keep the page's edges, as History's do: each marker meets the left
  edge of *Your plans*, the launcher and the rules, and on the right the *…*
  icon, the *Manage* label and the week's chevron all end where the launcher
  does. The list is laid out 12dp into the page's gutter on both sides
  (`HomePlanRow.bleed`) and everything but its rows and text buttons is inset
  by the same amount, so a press or hover shape has room round its text and
  the whole of it takes taps. Manage's cards are raised, so it is their edge
  that meets the page's.
- A pointer hovering over a plan row tints the whole row once, through
  `RaisedCard` with `raised: false`.
- Home's column stops at 680dp. Header, launcher, week and plans share that
  measure, each padded inside the cap, and so one left edge, so a tablet or the desktop rail centres a phone-
  and-a-half column instead of stretching Start the width of the screen. At
  large text on a phone the wordmark scales down to its 40% share of the
  header rather than being clipped.
- Plan names are shown with the first letter of each word raised
  (`titleCase`) and everything else as typed, so `PPL`, `RDL focus` and
  `(heavy week)` read `PPL`, `RDL Focus` and `(Heavy Week)`. That holds
  everywhere a plan's name is displayed: Home, the workout header and plan
  tabs, the active workout bar, the summary and its shared image, dialogs,
  snackbars, semantics and the timer notification, and a session's
  `planName` snapshot too. Fields, storage, sync and backups keep the name
  as typed.
- Familiar labels and icons make actions understandable outside a technical
  audience.
- Pressed, focused, disabled, loading, empty, and error states should feel like
  parts of the same system. Home, History, Stats, the Dashboard and the
  exercise picker share one empty state (`EmptyState`): a quiet icon, what is
  missing, a line on what fills it, and the buttons for it where there are any.

Broad monospaced typography, square-bracket labels, and all-uppercase copy are
not part of the product identity. Figures that need to line up or hold their
width (Stats numbers and chart axes, record rows, the update status, the app
version, plan-editor rows) use `AppTypography.figures`: Manrope with tabular figures, so digits
align without a change of typeface. A figure read on its own, with its own label
(Stats' headline readouts, block totals and rows of totals, Dashboard tiles, the
workout summary, anything from about 20px up) uses
`AppTypography.headlineFigures` instead, with proportional digits: at that size
a tabular `1` stands apart in its side bearings, so `153 kg` read as `1 53 kg`.
JetBrains Mono (`trainingData`) remains
only in a few compact training-data spots outside Stats, Settings and the
workout dialogs. The `>` symbol is reserved for the OpenGym wordmark rather
than used as a general interface decoration.

Type sizes come from one scale, `AppFontSize` in
`lib/theme/app_typography.dart`: one step per text-theme role, from
`labelSmall` (11px) to `displayLarge` (32px), and the text theme is built
from it. Two steps sit above the text theme for headline readouts: `readout`
(40px, Stats' selected value) and `readoutLarge` (52px, the workout summary's
standout lift). Text takes its size from a text-theme role, or, where it can't (a
`figures` or `headlineFigures` style, the wordmark, a size used to measure a
layout), from the step of that size; there are no sizes between the steps.
A source scan in `test/theme_typography_test.dart` fails on a `fontSize:`
written as a number.

UI code should use theme helpers from `lib/theme/app_theme.dart` instead of
hardcoded black or white colors, and corner radii from `lib/theme/radii.dart`
instead of literal `BorderRadius` values. Radii are graduated by element size:
cards and dialogs are the roundest, while badges use a smaller radius, so the
same roundness reads correctly on a 148px card and a 20px badge. Retuning the
whole app means editing the six scale constants in that one file.

## Accessibility

The workout flow, Home, History and Stats are meant to be usable with a screen
reader and at the largest text size. `test/accessibility_guidelines_test.dart`
and `accessibility_semantics_test.dart` hold the main rules below; the shared
fixtures are in
`test/support/accessibility_harness.dart`.

**Screen readers**

- One control, one node, one reading. A button's name goes on the button's own
  node: put the label in the child (`Semantics(label:, excludeSemantics: true)`
  inside the `TextButton`), or give an outer `Semantics` its `onTap`. A
  `Semantics(label:)` *around* a button makes a second, inert node beside it and
  the control is read twice. `excludeSemantics` drops the ink's actions with the
  rest, so name `onTap`/`onLongPress` there too (plan tabs once could not be
  activated for this reason).
- Decorative marks and words a neighbour already says are excluded: the plan's
  colour mark, the set table's column header, the bare set number, the record
  badge, an empty Previous cell.
- A set row is one node whose label is its summary, such as *Set 2, 80
  kilograms, 8 reps, RPE 8, record*, followed by what it did last
  time. A set with nothing entered is *empty*, no weight is *bodyweight*, one
  rep is *1 rep*, and assistance (stored negative) is *20 kilograms assist*,
  never a minus. In the live workout the summary also says *done*, *not done
  yet* or *next set, not done yet*. Anything inside the row that is its own
  control (the set number that marks a live set done, the set number in
  History's editor) is a `container: true` node of its own, or it
  merges into the summary and the whole row reads, and activates, as that
  button. Its cells stay separate controls (*Set 2 Kg*, with the value *80
  kilograms* and the hint *Opens the keypad*), so a value can be edited
  without opening an actions menu. The set number is a checkbox: *Set 2 done*
  (checked), *Set 2, next. Mark done* or *Set 2. Mark done*, with the
  tooltip *Mark set 2 done* or *Mark set 2 not done*. The button under the
  table reads *Mark set 3 done*. The row carries the
  *Delete set* custom action. Effort and the record are left out of the
  summary when unset.
- Weights always carry their spoken unit (`weightUnitSpoken`). Figures that
  change under a screen reader's finger belong to one live region (the cell the
  keypad is editing) and nowhere else: the keypad header's copy of the value is
  excluded, and the running clock is not live.
- Keypad keys name what they do (*+2.5 kilograms*, *Decimal point*, *Delete
  digit* with the hint *Long press to clear*). A key that picks a field says
  whether it is `selected`; a key that cannot act is disabled, not silent.
- A control's state is in its label or flags, not its looks: *Start workout*,
  *Pause workout*, *Resume workout* (only after the clock has run), *Elapsed
  time*, *Paused at*. Plan and week tabs are buttons that report `selected`;
  the current week is its `value`.
- Work in flight and a failed save are live regions. That a workout was logged
  is announced once, when Finish completes (`SemanticsService.sendAnnouncement`),
  and the notice left on the log is not live, so opening or switching to a
  logged workout is quiet.
- Tooltips on icon-only controls are their names. A hint that only repeats a
  gesture screen readers cannot use (drag to reorder) is excluded.
- Menu and header copy uses the visible wording: separators such as `·` are
  replaced by commas in the spoken label.

**Large text**

- Fixed heights are minimums. A row, key or header that holds text grows with
  `MediaQuery.textScaler`; a fixed `SizedBox(height:)` around text is a bug.
- A row of label plus action stacks when the message would get less room beside
  the action than it needs, up to 60% of the row (`TrainingProgressNotice`,
  measured with the real font and text size), rather than squeezing it. At
  1.3x the keypad's field name may take two lines and Copy to the next set
  keeps only its glyph.
- Only figures that must stay on one line scale down (`FittedBox` with
  `scaleDown` on a keypad label); nothing in the set table or keypad may turn
  into an ellipsis.
- Look at it before shipping: the text-scale test renders 360×640 and 393×852
  at 1.3x, 1.6x and 2.0x, and its test glyphs are square and wider than
  Manrope, so a pass is the harder case. Layout at 1.0x does not change.

**Tap targets and contrast**

- Every tappable is 48dp square at least on Android and 44pt on iOS. A smaller
  painted shape (a 40px week plus, a header icon) takes its target from
  `MaterialTapTargetSize.padded` or a minimum size, never from the paint.
- The workout log at rest, with the keypad open and with the clock running,
  Home, History and Stats pass `androidTapTargetGuideline`,
  `iOSTapTargetGuideline`, `labeledTapTargetGuideline` and
  `textContrastGuideline` in both themes. No guideline needed an exemption; if
  one produces a false positive, say why in the test beside the call rather
  than loosening it.

## Motion

Motion in OpenGym has four jobs, and nothing moves for any other reason:

- **Continuity**: where something came from or went. A page pushed or popped,
  a sheet rising, a region folding open, a card reordered.
- **Feedback**: a touch acknowledged. Ink on rows, a raised card, a filled
  button or a keypad key giving under the finger and springing back, the
  keypad's readout moving with a step key.
- **Change**: a value that changed in place. A figure rolling, a segment thumb
  sliding, a loading state crossing to its content.
- **Arrival**: content appearing for the first time, once.

A motion that can't be justified in one sentence by one of these does not
exist. Within those jobs the app is allowed to enjoy itself: feedback has
some spring in it, and the things a user earns or finishes (a record, a
logged workout) arrive with a little ceremony. That is
`AppMotion.spring`, and it is kept for what the user did or won. The rules
that follow:

- Nothing waits on an animation. Content the user came for is laid out,
  tappable, findable and announced to screen readers from its first frame;
  only its opacity and transform move, and every animation can be
  interrupted. Leaving content stops taking taps as soon as it starts to go,
  and a dialog or sheet on its way out lets taps through to the page. Logging
  a set is the extreme case: it must feel instant.
- Arrivals decelerate on `AppMotion.curve`. Departures pass `AppMotion.exit`
  as the reverse curve of the animation that brought the thing in. Flutter
  evaluates a reverse curve against the same 0–1 value, so the leaving thing
  gives way at once and is mostly gone in the first half of its time: a
  departure reads shorter than its arrival, and leaves the way it came.
- Distances are small: lifts and shifts of 8 to 24px, and scale stays within
  about 0.96 to 1 (a press and a dialog use 0.97). The one longer travel
  follows a swipe: the workout's plans are pages carried by the finger one
  to one, a whole width apart. A plan card picked up to
  drag, or an exercise held to be moved, lifts to 1.025 under a deepening
  shadow, the one scale above full size. A record badge earned just now is the one mark that pops in from
  nothing: it pops only as it is earned, never when the log opens with it or
  a card scrolls back into view. Staggering is rare: first
  appearance only, a handful of items at most, 40ms apart, and never replayed
  on a rebuild, on returning to a tab, or on coming back from a pushed route.
- Reduced motion (`MediaQuery.disableAnimationsOf`) makes every change
  immediate, page pushes included. Each primitive applies it itself; motion
  written directly wraps its duration in `AppMotion.of`. The exception is
  `AnimatedSize`, which asserts when a size change is given no time: under
  reduced motion leave it out of the tree, as `StateSwitcher` does, rather
  than passing it a zero duration.
- Work that finishes within `AppMotion.patience` shows no progress
  indicator (`PatientProgress`). The sign-in check, loading local data,
  Settings' saves and the workout's saves usually take a frame or two, and a
  spinner, banner or progress line that appeared and vanished that fast
  would only flicker, or shove the page. Its label is in the tree from the
  start. Shown in place, it is in the semantics tree from the start too, so
  only the painting waits; folded open as a region, it takes no room until it
  opens, and is announced as it does. Under reduced motion it still waits,
  then appears without motion.
- A change made while the screen is covered lands at rest. A covered
  screen's tickers are muted but its animations' clocks keep running, so a
  change made under a pushed page or on another tab would otherwise jump, or
  play part of the way, as the page leaves. Check
  `TickerMode.valuesOf(context).enabled` and skip the animation.
- Large subtrees move by opacity and transform through the `*Transition`
  widgets; layout animates only for a region's own size (`Collapsible`,
  `StateSwitcher(animateSize: true)`, `PatientProgress(fold: true)`). Nothing
  loops: no pulsing, breathing or shimmering, which would hang
  `pumpAndSettle` in tests and cost battery mid-workout. The two things that
  repeat do so only while they mean something: a progress indicator spins
  while work is actually in flight, and the keypad's caret blinks in the
  empty cell being typed into. Controllers are disposed.
- Platform conventions win over novelty. Android keeps its predictive back
  preview, iOS its edge swipe, and Material ink stays the touch response for
  rows, text buttons and icon buttons. Filled buttons and keypad keys take
  the ink and also give (`PressGive`).

### Tokens

`lib/theme/motion.dart` holds the whole vocabulary:

| Token | Value | For |
| --- | --- | --- |
| `AppMotion.press` | 90ms | A button or key giving as the finger lands (`PressGive`) |
| `AppMotion.quick` | 150ms | A state flip, a press, one state crossing to another |
| `AppMotion.standard` | 220ms | A region opening or closing, a track moving, a dialog arriving, a sheet leaving |
| `AppMotion.enter` | 280ms | An arrival, a sheet rising, a scroll the reader should follow |
| `AppMotion.long` | 400ms | A large move across much of the screen: chart bars growing to a new week, intro pages |
| `AppMotion.stagger` | 40ms | The gap between arrivals in one batch |
| `AppMotion.patience` | 300ms | How long work may run before a progress indicator shows |
| `AppMotion.curve` | ease out cubic | Arriving, settling at a new value |
| `AppMotion.move` | ease in-out cubic | Something already on screen travelling to another place on screen: an intro page turning, the tour spotlight, a plan card sliding to a new slot, a plan title flying into the workout header |
| `AppMotion.exit` | ease in cubic | The reverse curve for leaving |
| `AppMotion.spring` | ease out back | A settle that goes slightly past its place: a button let go, a tab chosen, a mark earned, the summary's block landing. Not for a value read while it moves, or for long travel |
| `AppMotion.lift` | 8px | How far an arrival rises into place |
| `AppMotion.shift` | 24px | How far a page travels sideways when it trades places with another (`PageSwitcher`) |
| `AppMotion.scale` | 0.97 | A card or button giving under the finger, a dialog arriving |
| `AppMotion.keyScale` | 0.93 | A keypad key giving: small, so it gives further to be seen under a thumb |
| `AppMotion.settle` | critically damped spring | Content that tracked a gesture settling at the hand's speed: the workout's plan pages, back or on to the next plan |

`AppMotion.of(context, duration)` returns the duration, or zero under reduced
motion.

`long` is the longest any one of the app's own motions runs; a staggered
batch only delays its later items, by a few `stagger` steps at most. The
platform's page transitions are exempt (Android's fade-forwards slide runs
450ms): they carry the back gestures, so the app keeps them as the platform
has them. An arrival on `curve` comes from nowhere and settles; a move on
`move` starts from rest as well, because what moves was already being looked
at.

### Primitives

`lib/widgets/motion/` holds the few widgets screens build motion from. Each one
handles reduced motion itself.

- `PressScale` (feedback) eases a tappable *object* to 0.97 while it is
  pressed. It follows the object's own `InkWell` through `onHighlightChanged`,
  so it waits out a scroll's touch slop as the ink does, adds no gesture
  recognizer, and can't swallow a tap, long press or drag. For raised cards and
  large tiles; `RaisedCard` applies it to every raised card with an action.
  Not for list rows, text buttons or icon buttons, whose response is ink.
- `PressGive` (feedback) makes a filled button or a keypad key give: it
  shrinks to 0.97 (a key to 0.93) over `press` the moment a finger lands, and
  returns on `spring` over `standard` when let go. It only watches the
  pointer, so it adds no recognizer and takes nothing from its child, and it
  lets go once a press has travelled the touch slop and become a scroll.
  `AppButton` applies it to every kind but text, Home's *Start workout*
  among them; the keypad applies it to each key, and the summary's *Done*
  to its button.
  Pass `enabled: false` while the child is disabled.
- `Entrance` (arrival) fades a child in and lifts it 8px into place on its
  first build, with an optional `index` to stagger a batch (at most six steps).
  It plays once per `State`, so a rebuild, a tab return or a popped route never
  replays it. For content new to the screen, such as exercises added to a plan.
  Not for content that was already there, and not for items of a lazily built
  list, which are rebuilt when they scroll back.
- `Collapsible` (continuity) grows and fades a region open from the top, and
  folds it away and out of the tree when closed, so hidden controls hold no
  semantics. From the moment it starts to close it takes no taps, gives up
  keyboard focus and leaves the semantics tree, so a folding button can't be
  pressed and a folding field lets go of the keyboard; callers don't wrap it
  by hand. It starts at rest, so a region open on arrival is simply there,
  and it clips only while it moves (`FoldTransition`): a settled region lets a
  raised card's shadow fall outside it, where a `SizeTransition` would cut the
  shadow square.
  For expandable details, inline palettes and messages. Started open with
  `initiallyOpen` and closed, it folds a thing that has just gone out of its
  place and reports `onClosed` (a deleted set row).
- `StateSwitcher` (change) crosses one keyed state to the next in the same
  place over `quick`, stacking both so nothing jumps, and optionally easing
  the space they take to its new size (the size simply changes under reduced
  motion). The leaving state stops taking taps, gives up keyboard focus and
  leaves the semantics tree at once. For loading to content, empty to list,
  one label for another. Not for figures (use `RollingFigure`) or regions that
  open and close.
- `RollingFigure` (`lib/widgets/rolling_figure.dart`, change) rolls a
  headline figure up when it grew and down when it fell. It crosses over
  `enter`, not `quick` as `StateSwitcher` does, on purpose: the roll travels
  a line's height, and the eye has to follow it.
- `PageSwitcher` (continuity) trades one keyed page for another along a
  horizontal axis over `standard`: the arriving page slides the last `shift`
  into place from the end side going deeper and from the start side going
  back (mirrored under right-to-left), fading in from 30% of the way, while
  the leaving page clears out the other way in the first 35%. The arriving
  page is tappable and announced from its first frame; the leaving one takes
  no taps, focus or semantics. For the exercise picker's pages and Stats'
  views. `PageSwitchTransition` is the same trade driven by an animation of
  the caller's, for two pages that must both stay alive (the preset
  browser's catalog and details); its fade intervals are public for a trade
  driven another way. The workout's plans are not a trade but a pager (see
  below). Each page owns its scroll position: pages
  don't inherit the route's primary scroll controller, and a caller never
  hands both pages one controller; `OwnScrollController`
  (`lib/widgets/own_scroll_controller.dart`) gives each copy its own and
  hands the screen the newest, which History and the Coach use for lists
  that cross in a `StateSwitcher` too. Each page is built once per change.
- `SurfaceFade` (change) fades a whole surface in where it has replaced
  another, when its identity changes: from `SurfaceFade.floor` (0.4) to full
  over `quick`. What it replaced is gone at once, and the first frame already
  shows the new surface rather than the bare page, which a fade from zero
  would blink to (black, in dark mode). It plays only for a change the
  reader sees: not when disabled, under muted tickers (another tab, a pushed
  page), under reduced motion, or from or to a null identity (a first load).
  For the main tabs, Home's content changing split, and the auth gate's
  surfaces.
- `PatientProgress` (feedback) shows a progress indicator only for work
  still going after `patience`: fading it in place over `quick`, or with
  `fold` opening it as a region over `standard`. Done sooner, it leaves no
  trace; leaving, it keeps its last label and takes no taps or semantics.
  For the auth gate's spinners, Settings' banner and the workout's progress
  line.
- `showAppDialog` and `showAppSheet` (`app_modals.dart`) open every dialog
  and modal sheet; see below. `test/motion_test.dart` fails if `lib/` calls
  `showDialog` or `showModalBottomSheet` directly.

### Pages, dialogs and sheets

- Every push is a `MaterialPageRoute`, and `buildTheme` names each platform's
  transition rather than inheriting Material's defaults. Android uses the
  predictive back transition: a back swipe on Android 13+ previews the page
  underneath and can be cancelled, while a push or a tapped Back plays
  Android's fade-forwards slide. iOS and macOS use the Cupertino slide with
  edge-swipe back. Windows and Linux use Material's zoom, which suits a wide
  window better than a long slide. These transitions carry the back gestures,
  which is why the app keeps them instead of drawing its own; `PopScope`
  guards and the `PlanTitleHero` flight work under all three. Material paints
  the gap between two fading pages in the raised surface colour, which flashes
  grey in dark mode, so the app passes the page colour. Under reduced motion a
  push or pop lands at once, and a back swipe still follows the finger.
- There is no second route style for task flows. On iOS a full-screen-dialog
  route would lose edge-swipe back, and the workout's plans are not routes
  at all: they are pages of one screen (`PlanPager`), the way a photo
  viewer pages through photos. The logs sit side by side, a gap apart, and
  a horizontal drag on the log or the title carries them with the finger
  one to one, so the next plan's log is seen coming in as the current one
  goes; the plan tabs' underline travels between the two tabs with them.
  The header and the week bar hold still. Let go, the pages settle on the
  `settle` spring carrying the hand's speed, never past their place: on to
  the plan the drag was heading for when it was flicked (300px/s) or
  carried 15% of the width, else back. Past the first or last plan the log
  follows three tenths of the drag at first and less the further it is
  pulled, never as far as twice `shift`, and comes back without the flick. A drag can catch the pages mid-settle; let go slowly, they go
  to whichever plan is nearer. A tab tap settles the
  same way; a tab further than one plan away brings its plan in beside the
  one left, so the pages never race past the plans between, while the
  underline crosses the tabs between. The header follows the pages rather
  than waiting for them to land: the title and clock on show fade out over
  the first six tenths of a page and the next plan's fade in over the last
  six, in the same place (`PlanTitles`), and the parts of the header that
  carry the accent (Start and Finish, the travelling underline, the week
  bar) wear the blend of the two plans' themes by how far the pages have
  gone (`CarriedPlanTheme`; each page wears its own `PlanTheme`). Both are
  functions of the pages' position alone, and symmetric, so the plan on
  show changing as the settle starts, with a selection tick, moves nothing
  on screen. The actions and the week bar change with it. Only those parts
  wear the blend: everything under a theme that changes rebuilds on each
  frame, and blending the whole header's cost a third of a 90Hz frame on a
  Pixel 7. The rest of the header takes the new plan's theme at once.
  Nothing a swipe can wait for is done on a frame the pages move in.
  Neighbours are built once the screen has arrived, so the push never pays
  for them; the plans further off follow, nearest first, up to seven pages
  in all, so a far tab finds its log built. A page off show doesn't rebuild
  when its workout changes: it catches up once the workouts have been still
  for 400ms, so a sync applying rows rebuilds it once and not once per row.
  All of this is done one piece a frame, in frames where nothing is moving
  or being scrolled, and at the latest as a drag or tap is about to bring
  the page in. Training progress is replayed for the whole account, so the
  pages share the first page's replay; each replaying for itself reloaded
  the training store once per plan and rebuilt every log each time. Saved
  sessions changing reloads that store once, for every workout on it. Only
  the page on show takes taps, focus and semantics, runs tickers, rebuilds
  at once for its workout's changes or asks the boundary question. A plan swiped away
  saves in the background; if that save fails, the pager goes back to it
  with its error on show. Leaving the screen, by Back or by deleting the
  log on show, saves every plan swiped away first, and the pages hold
  still while it does.
  Under reduced motion the log doesn't follow the finger and the plan
  changes at once.
- A dialog fades in while it settles from 0.97 to full size over `standard`,
  and leaves with a plain fade on `exit`. `showDialog` takes one duration for
  both directions, so the exit is shorter in effect rather than in time. The
  date and time pickers open Material's own dialogs and keep its 150ms fade.
- A modal sheet keeps the platform's slide from the bottom edge: it rises over
  `enter` and drops away over `standard`, and dragging it follows the finger.
  The exercise picker, pushed as its own sheet route, takes the same timing
  through `appSheetAnimationStyle`.
- Popup menus keep Material's reveal from their anchor, which is continuity
  already and can't be retimed from the theme. Snackbars keep Material's
  motion. The floating notice keeps its own shape, a short drop from above
  while it settles from 0.97, on the app's timing: in over `enter` and out
  over `standard` on `exit`, and a notice on its way out takes no taps.
- The workout's block menu is a small popup route anchored above the block
  button, so Back and an outside tap close it like any menu. It moves as a
  dialog does: it fades in while it settles from 0.97 to full size out of the
  button's start edge over `standard`, and leaves with a plain fade at full
  size on `exit`.
- Changing week in the workout is a step along the week bar, so it moves
  the way the bar runs, and as far as a plan does: the whole log slides a
  page width, the week left going out as the next comes in beside it a
  `PlanPager.gap` apart, on the `settle` spring a tapped plan tab settles
  on (`WeekSlide`). A later week comes in from the end side and an earlier
  one from the start, and the week's notice (*Workout logged*, *Block
  complete*) goes with its log. Only transforms move: each log keeps its
  own layer and the week left is kept as it stood, so a frame of the slide
  builds nothing. The slide starts on the frame after the new week was
  built, so that frame, the expensive one, is not one of its frames, and
  it rests exactly at zero. A small shift with a cross-fade was tried
  first and read as the screen shaking: two weeks of one plan hold the
  same exercises, so nudging one against the other looks like a tremor,
  not a move. The selected tab's underline travels from the week left to
  the week chosen on the same spring, starting on the same frame, painted
  over the row so no tab relays out for it. Every tab is as wide as its
  label in bold, so choosing a week never pushes the tabs after it along.
  Another block's weeks are a new row: the row and the block name fade in
  from `SurfaceFade.floor` with the chosen week already underlined, while
  the log slides as before. A change of week made while a plan's page is
  off show, or under a pushed page, lands at rest. While both logs are on
  screen each keeps its own exercise cards, so the cards' keys are bound
  to the week the log was built for.
- The split menu is a `MenuAnchor` overlay with no transition that can be put
  on the tokens. It settles out of the split name like a dialog (a fade and
  0.97 to full size over `standard`) and closes at once.

### What does not animate

- The workout's set entry. Values land as they are typed, and a logged or
  added set is simply there. The keypad slides in once when entry starts, the
  active cell's wash eases across, and the table keeps the active row in
  view. A typed digit lands at once. The keys give under the thumb, a step
  key (`+2.5`, `−1`) moves the keypad's readout the way the value went (up
  from below for a plus, down from above for a minus, 8px on the spring),
  and the record badge pops. A set's tick fills over `quick` and its check
  lands on the spring, since the lifter has just done the set; none of these
  delays the next entry. A set deleted from its hold menu is the
  one row that moves: it folds away so the rows below rise into its place.
  Ink and haptics carry the feedback.
- The workout header through a change of week. Its timer controls and clock
  change in place.
- Content that was already there. A plan's own exercises when its editor
  opens, a list loaded with its screen and the History ledger appear without
  an arrival: staggering a screen's content on every visit is decoration.
- Returning to anything. Coming back to a tab or from a pushed route replays
  no arrival, roll or chart growth, and entering Stats shows its view without
  the sideways swap that changing views inside it uses. The resume strip, and
  Home's week days, are simply as they now are if they changed out of view.
- Charts on first appearance. Bars ease only to new values for the same
  weeks; a line shown for another lift, period or measure crosses to the new
  one rather than morphing through values nobody logged, and its readouts
  land at once.
- Surfaces the auth gate replaces. Login, recovery and the app fade in on the
  page colour, but what they replace is removed at once and never crosses
  beneath them, so the previous account's screens never linger.
- Search results. Typing into a search filters the list in place; rows don't
  arrive or leave, and a merged or renamed exercise simply takes its new
  place in Manage exercises.
- Main tabs. They change with a brief fade and no slide: they are peers, not a
  stack, and swiping between them is navigation, not a carousel. In the bar
  the chosen tab's icon and label spring up from 0.88 as they take the
  accent.
- Rows, text buttons and icon buttons do not scale; ink is their response.
- Figures below the headline. Only headline figures roll; the rest change in
  place. The workout summary's three totals count up once as it opens, and
  Share lands that count before it captures.
- Scroll jumps under reduced motion, and everything else in this section.

## Backup And Import

`BackupService` exports format v6: exercise definitions and merge redirects, all splits/plans/sessions, intended block
lengths, allocated weeks, each plan's available/active weeks, settings and
source-account provenance. The Coach's key, profile and chats are not in it. Imports validate the complete graph before replacing
local data. Versions 1–5 reuse exercise identity migration; versions 1–4 also normalize
training structure. Unsupported future versions and v6 backups missing exercise
IDs/definitions fail explicitly, as do v5+ backups missing duration/availability.
The limits on one row (names, an ID of at most 200 bytes, a block of at most 520
weeks) are in `TrainingRowRules`, which sync uses too: a backup over them is
refused with the reason, and a synced row over them is set aside. The
two size limits are for what comes in, not for data already on a device.

Same-account restore preserves training identities unless live restored rows
would resurrect known tombstones. Resurrection cases copy the training graph to
new identities, including progress and completion references. Restoring a
shorter schedule or removing a lazy slot also uses new training identities, so
its next deterministic week ID cannot be stranded behind a deletion marker.
Account-wide exercise identities remain stable in all of these same-account
structural copies, preserving saved merges. Foreign/unknown-provenance imports
copy the training graph and explicitly remap custom definitions, occurrences,
and all redirect target IDs together, including targets whose metadata has not
arrived. Activation state is never copied. Restores tombstone omitted records
and use the same recoverable replacement writer as installers.

A restore, clearing the current split and Clear All Data compare with what
this device holds, so for a signed-in account they first run a full sync
(`SyncService.syncBeforeReplacing`). Rows only the server has are then
replaced or cleared too, and a backup row another device deleted is seen as a
resurrection and restored under a new identity instead of being deleted again
by the next pull. If that sync cannot finish (offline, or an update is
required), or it leaves rows from the server that cannot be applied here (a
restore would keep the identity of a row whose deletion is the one that
failed, and a clear would miss it), the action refuses with
`SyncRequiredException`, says why in the dialog, and changes nothing. This
device's own set-aside changes do not stop it. Replacement stamps are later
than every version this device holds, so a restore wins even when this
device's clock is behind; against a server that judges edit times the bump
stops at now plus two seconds, so one wrong-clock stamp cannot push every
restored row years ahead.

*Export data* opens the share sheet at once, since a backup changes nothing, and
says *No backup was saved* when the sheet is closed without a choice, so nobody
relies on a file that doesn't exist. An import takes every
split a backup holds, even more than the five the app lets anyone create.

Deleting a plan tombstones progress and retains history. Split deletion cascades
the entire graph after saving the replacement preference. Clear All Data retains
split profiles and gives each a fresh Block 1 / Week 1. Sample replacement affects
only the active split. A pristine default split can be reused by installers;
renamed/extended/reordered empty structure counts as user content.

## Development Constraints

- Keep Provider as the app-wide state pattern.
- Keep Hive CE as the local source of truth.
- Run `flutter analyze` after changes.
- Run build runner after editing Hive model fields or type adapters.
- Do not edit generated `*.g.dart` files manually.
- Prefer theme-aware colors from `app_theme.dart`.
- Keep repositories thin unless there is a concrete need for more logic.

## Non-Goals

- Real-time collaborative editing.
- Server-first workout logging.
- Complex conflict merging inside individual exercises or sets.
- A custom design system beyond the existing theme and its colour, spacing,
  breakpoint, and radius tokens.
