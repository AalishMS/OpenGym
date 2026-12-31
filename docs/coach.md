# AI Coach

The Coach answers questions about a user's training from their own log, and
creates and changes their workout plans. It proposes changes; the user reviews a
diff, picks the changes to keep, and applies them or discards the lot. Nothing
is written to Hive until the user applies.

What it can do:

- **Answer from the log.** It reads recent training with every question, and
  looks up older workouts, records and weekly volume when it needs them. A
  chart of the lift can go with the answer.
- **Build and change plans**, down to rep ranges, effort, rest, supersets and
  how the app progresses each exercise.
- **Copy a program** from a photo, a screenshot or pasted text.
- **Help during a workout**, knowing which sets are done.
- **Remember** what the user says about themselves, and keep their chats, on
  the device only.
- **Point things out** before being asked: a stalled lift, a muscle group left
  out, a block about to end. These are found on the phone, without a request.

The Coach runs on a Google AI Studio (Gemini) API key that **each user brings
themselves**. OpenGym holds no key and runs no server for it: the app calls
Gemini directly from the phone, the key sits in the platform's secure storage,
and the user's own Google terms and quota apply.

The Coach edits shared plan templates across training blocks. It is told where
each plan stands in its block, and the block's week-by-week program, but its
history is the active split's workouts by date, and the response contract can't
edit a block. Review shows a starting block/week for each added plan,
defaulting visibly to Week 1 of the first block. The picker includes the block's
intended future weeks; selecting one allocates no structure or sessions until
the added plan is applied. The shown ID is retained through reorder and
revalidated on apply. A new split has the sole
Block 1 / Week 1 choice; its Block 1 has an intended length of four weeks. Existing plan edits retain progress; removal tombstones
progress and keeps historical sessions.

## Settled direction

- An in-app Coach, with no MCP server and no backend.
- Gemini through the user's own Google AI Studio key: Flash-Lite first, with a
  second Flash-Lite generation as the fallback.
- The key lives in secure storage on the device, never in the APK, in
  SharedPreferences, Hive, a backup, sync, or a log. See The user's key.
- Analysis happens in Dart on the phone. The model sees a compact summary of
  the active split, and more of its log only when it asks. It never does
  arithmetic the phone can do, and never draws a chart's numbers itself.
- Each turn produces at most one proposal. Gemini's response schema enforces its
  shape, Dart validates it again, and a failed proposal gets at most one retry.
- What the Coach keeps (profile, facts, chats) stays on the device: no sync, no
  backup. It is opt-in, and off until turned on in Settings.
- The Coach needs no OpenGym account. It works in local-only use and in the
  offline-only build, from chat through review to applying a proposal, as long
  as a key is saved and the phone is online. Without an account a proposal
  writes unowned plans and splits, and the stale check reads the active split
  filed under the `local` preference key.

## Flow of one turn

```text
user message (and photos)
  -> CoachContextBuilder (Dart)     plans + training summary + profile + library names
  -> GeminiCoachClient              system prompt + context + messages, response schema, streamed
       the reply shows as it is written; "Writing the plan" while a proposal follows
  -> ProposalValidator (Dart)
       lookups -> CoachTrainingLog answers them from the log -> ask again (at most 2 rounds)
       ok      -> reply, charts, facts to remember, suggested questions
                  proposal -> ProposalDiff -> card -> review screen (ProposalSelection)
                           -> Apply kept changes / Discard
       errors  -> one retry with the exact errors -> validate again
       errors  -> show the reply, explain the plan could not be used
```

Most turns cost one model call. Each lookup round adds one (two at most), and
so does a retry. Every call is spent from the user's own Google quota.

`CoachProvider.send` is this loop. `Stop` cancels the request and puts the
question back in the input bar.

### What is attached, and what is looked up

Every request carries the summary below, so most questions need nothing more.
For the rest the model answers with `lookups` instead of a reply, and
`CoachTrainingLog.answer` runs them on the phone:

| Lookup | Gives |
| --- | --- |
| `exercise_history` | Up to 30 workouts with one exercise, set by set, with the estimated 1RM of each, and its bests. Optional dates. An exercise never logged says so and names the closest ones that were |
| `workouts` | Up to 15 workouts in a date range, set by set |
| `records` | Heaviest set, most reps and best estimated 1RM of up to 40 exercises, most trained first |
| `volume` | Workouts, sets, volume and sets for each muscle group, week by week: 12 weeks, or up to 26 |

- The summary stays attached rather than looked up: a small model that has to
  decide whether to ask sometimes skips it and makes data up. Data that is
  always present can't be skipped.
- Lookups are a field of the response schema, not Gemini function calls. One
  schema covers every answer, and the validator checks a lookup like the rest.
- After the second round the model is told to answer with what it has, and
  the validator drops any further lookup.

## Context sent to the model

`CoachContextBuilder` builds the context from the active split only. It reuses
`StatisticsAnalyticsService.eligibleSessions` and `estimatedOneRepMax`, plus
`ExerciseLibrary`. Alongside the JSON it returns a `CoachSnapshot`: the plan
list behind the refs, each plan's `updatedAt`, the split names, the unit, and
the custom exercises. The validator and the applier both work against that
snapshot. It also returns the `CoachTrainingLog` that lookups, charts and the
first screen's insights are read from.

```json
{
  "today": "2026-10-09",
  "weightUnit": "kg",
  "user": {
    "goal": "Build muscle",
    "daysPerWeek": 4,
    "injuriesAndLimits": "Sore left shoulder",
    "remembered": ["Trains at home on Sundays."]
  },
  "split": { "name": "Push Pull Legs", "splitCount": 2, "maxSplits": 5 },
  "plans": [
    {
      "ref": "p1",
      "name": "Push",
      "lastDone": "2026-10-07",
      "block": { "name": "Hypertrophy", "week": 3, "weeks": 5, "program": ["..."] },
      "exercises": [
        {
          "name": "Bench Press",
          "sets": [{ "reps": 8, "weight": 60 }, { "reps": 8, "weight": 60 }],
          "repRange": "8-12",
          "rpe": 8,
          "rest": "2-3 min",
          "progression": "double",
          "note": "Pause the first rep"
        }
      ]
    }
  ],
  "training": {
    "sessionsLast4Weeks": 11,
    "sessionsPerWeek": 2.8,
    "firstWorkout": "2026-03-02",
    "lastWorkout": "2026-10-07"
  },
  "recentWorkouts": [
    {
      "date": "2026-10-07",
      "plan": "Push",
      "minutes": 58,
      "exercises": { "Bench Press": "60x8@8, 60x8, 65x6", "Dips": "BWx10, BWx9" }
    }
  ],
  "muscles": { "Chest": { "setsPerWeek": 9, "previous4Weeks": 7.5 } },
  "exercises": [
    {
      "name": "Squat",
      "lastDate": "2026-10-06",
      "lastTopSet": { "reps": 5, "weight": 100 },
      "sessions4w": 4,
      "metric": "e1rm",
      "bestRecent": 116.7,
      "bestEarlier": 116.7,
      "earlierSet": { "date": "2026-09-15", "reps": 5, "weight": 100 },
      "trend": "stalled",
      "deload": 90
    }
  ],
  "library": ["Ab Wheel Rollout", "Arnold Press", "..."],
  "customExercises": ["Landmine Press"]
}
```

- **Refs, not IDs.** Plans are labelled `p1` to `pN` in position order. Small
  models garble UUIDs, so the client maps refs back to plan IDs.
- **Weights are in the user's unit.** The app stores kilograms. For someone who
  lifts in pounds the context, the lookups and the answer are all in pounds, and
  Dart converts both ways, so the model never does. A weight it sends back
  unchanged keeps the exact kilograms stored, rather than a rounded round trip.
  Each answer is kept with the unit it was written in (`CoachEntry.weightUnit`)
  and is only ever read in that one. After the unit is changed in Settings, turns
  answered in the other unit, or with none recorded, are left out of the history.
- **Set lines** (`recentWorkouts`, lookups) read weight x reps @ effort:
  `60x8@8`. `BWx10` is bodyweight, `-20x8` has 20 of assistance, `45s` is a
  hold. Lines cost about a third of the tokens of the same sets as objects.
- **`user`** is the profile from *About you* and the facts remembered from
  chats. Only what is filled in is sent.
- **`workoutInProgress`** is there during a workout of this split: its sets done
  and still to do. That is the one with the timer, or, since the timer is
  optional, the one whose sets were ticked off last within 12 hours
  (`LiveSessionIndex.underway`). The prompt asks for a one or two sentence
  answer then, counting only the sets left, and for today's targets and stand-in
  lifts in words: a plan change is for good, and doesn't reach the workout being
  logged.
- **`timed: true`** marks an exercise whose `reps` are seconds.
- **`prescription` and `effort`** carry what the plan says when it doesn't fit
  `repRange` or `rpe`, such as a mixed `1 x 1 + 1 x 3` or an RIR target.
- **Missing targets.** An exercise that has fewer `setTargets` than `sets` is
  padded the way the plan editor shows it: 8 reps at 0 kg. A weight of 0 means
  "no weight target", which is how bundled presets store targets. A negative
  weight is assistance.
- **Trend.** Each exercise is measured over a 28-day window split into two
  halves. "Recent" is the last 14 days and "earlier" is the 14 days before
  that. The metric is the best estimated 1RM per session, or the best reps when
  the exercise has no 1RM (bodyweight and assisted work, or more than 20 reps).
  Sets of 13 to 20 reps are estimated as if they were 12, as in Stats.
  `bestRecent` and `bestEarlier` are the best values in each half. The trend is
  set as follows:
  - `not_recent`: the exercise wasn't trained in the window.
  - `new`: the first time it was ever trained falls inside the window.
  - `not_enough_data`: fewer than 3 sessions in the window, or one half has
    none.
  - `improving`: `bestRecent` is more than 2.5% above `bestEarlier`, or at
    least 1% above it and better than the exercise has ever been. Steady steps
    on a heavy lift are small ones: 5 kg on a 200 kg leg press is 2.4%.
  - `declining`: `bestRecent` is more than 2.5% below `bestEarlier`.
  - `steady`: about as strong as before, on a set the exercise had never had: no
    earlier set was as heavy for as many reps. 85 kg for 8 and then 92.5 kg for
    5 give the same estimate, but the bar has never been heavier, so it is no
    stall. It also covers sets of 13 to 20 reps, whose estimate follows the
    weight but not the reps: a Face Pull that goes from 15 to 18 reps.
  - `stalled`: anything else.

  Known gap: above 20 reps a weight increase doesn't show.
- **`earlierSet`** is the set behind `bestEarlier` and the first day it was done,
  so a review compares two sets the user remembers ("85 kg for 8 on Dec 1, now
  92.5 kg for 5") and never has to guess a date.
- **Weights to propose** are worked out on the phone (`CoachLoads`) from the last
  top set, on a step a gym can load, and each lift carries at most one:
  - `next`, one small step up, while it is `improving` or `new`
  - `deload`, about a tenth off, once it is `stalled` or `declining`
  - neither while it is `steady`: it earns the next step by adding reps
  - `comeback` instead of either after 14 days without a workout: 90% of the
    last weight, 85% from four weeks, 80% from eight

  The prompt tells the model to use these and to raise nothing without a `next`,
  so a stalled lift has no figure to be raised to. A weight the user names wins.
- **Caps.** The 5 latest workouts, the 25 most recently trained exercises, and
  every plan in the split. Only completed, non-deleted sessions count.
- **Never sent:** session and set notes (free text the user wrote for
  themselves), other splits' contents, and the user's email or ID. Plan notes
  *are* sent, because they are part of the plan the Coach may rewrite.
- **`customExercises`** lists names used in this split's plans or sessions that
  aren't in the library. The Coach can keep these in existing plans.
- **One name per exercise.** Plan exercises, the history and
  `customExercises` all use the exercise's current catalog name
  (`ExerciseCatalog.label`), not the name stored on the plan or log. A renamed
  exercise therefore reads as one exercise, and a renamed library exercise is
  listed in `customExercises` under its new name so the model can use it.

## Response contract (model output)

```json
{
  "lookups": [],
  "reply": "Your bench has sat at **80 kg** for 8 weeks...",
  "charts": [{ "exercise": "Bench Press", "metric": "strength" }],
  "proposal": {
    "target": "active_split",
    "newSplitName": null,
    "plans": [
      {
        "ref": "p2",
        "name": "Push",
        "exercises": [
          {
            "name": "Incline Dumbbell Press",
            "sets": [{ "reps": 8, "weight": 22.5 }, { "reps": 8, "weight": 22.5 }],
            "repRange": "8-12",
            "rpe": 8,
            "rest": "2 min",
            "superset": "A",
            "progression": "double",
            "note": null,
            "custom": false
          }
        ]
      },
      { "ref": null, "name": "Arms", "exercises": ["..."] }
    ],
    "removePlanRefs": ["p3"]
  },
  "remember": ["Trains at home with dumbbells up to 24 kg"],
  "followUps": ["Make it 3 days instead"]
}
```

`lookups` and `reply` come first because the answer is streamed in this order:
the app knows at once whether it is a lookup, and can show the reply while the
plan is still being written.

- `proposal: null` is a valid answer, for questions such as "why has my squat
  stalled?" that don't need a plan change.
- `target` is `active_split`, or `new_split` together with a `newSplitName`.
- Each entry in `plans` is a **whole plan**. A `ref` means "replace this plan's
  name and exercises", and `ref: null` means "add this plan". Plans the
  proposal doesn't mention stay unchanged. In a new split every plan has
  `ref: null`.
- **Guidance fields are optional, and leaving one out keeps it.** `repRange`,
  `rpe`, `rest`, `superset` and `progression` map to the plan editor's own
  fields (`CoachGuidance`). `"none"` removes a range, rest or superset. An
  exercise the model rewrites without them doesn't lose what the user set.
- **Charts** name an exercise and a metric, never points. The app draws them
  from the log, so a chart can't be made up.
- `remember` holds lasting facts the user stated. Each shows under the reply
  with `Undo`.
- `followUps` are up to three questions the user might ask next, shown as pills.
- No field can describe a session, a date, a block, or a logged set. The schema
  can't express a `WorkoutSession`, so the Coach can't create one, and plan
  targets stay display-only.
- `custom: true` marks a name that isn't in the library. It's only valid when
  the user asked for it. The review screen labels custom exercises.

`coachResponseSchema` (`lib/services/coach/coach_prompt.dart`) is this shape,
and `GeminiCoachClient` hands it to Gemini as the response schema. The Dart
validator checks the result again whatever the model returned.

## Validation

`ProposalValidator` is pure Dart. It takes the model's output string and a
`CoachSnapshot`. It returns either a `CoachReply` or a list of errors written
for the model to fix. It never throws on bad model output.

| Check | Rule |
| --- | --- |
| Shape | Required keys and types are present. Unknown keys are ignored |
| Exercise name | Matches the library or `customExercises`, ignoring case and extra spaces, and is normalised to that casing. Otherwise it needs `custom: true` and 1–40 characters |
| Sets | 1–10 per exercise. Reps 1–100, or 1–600 seconds for a timed exercise. Weight up to 500 kg, rounded to 0.25 of the unit; negative only as assistance. A set without a `weight` is an error, never read as 0 |
| Rep range | Reps outside it are moved inside when every set misses it. When only some do, the range is dropped, since the sets are the plan |
| Superset | The same letter on neighbouring exercises. A letter on one exercise alone is dropped |
| Exercises | 1–15 per plan, with no duplicate names in a plan |
| Plans | A new split has 1–7 plans. The active split keeps 1–10 plans after applying |
| Plan name | 1–40 characters, unique in the resulting split ignoring case |
| Refs | Each `ref` exists in the snapshot and appears once. Each `removePlanRefs` entry exists and isn't also edited |
| New split | Follows the `SplitProvider.nameError` rules, and fails when the user already has five splits |
| Notes | At most 200 characters. An empty note becomes null |
| No-op | A proposal that changes nothing is an error. The model should use `proposal: null` instead |
| Extras | Suggested questions that ask nothing ("Looks good") are dropped. `lookups` (4), `charts` (2), `remember` (3) and `followUps` (3) past the limit or badly formed are dropped, never an error: none is worth a second request |

Errors name their path so that one retry can fix them, for example:
`proposal.plans[1].exercises[2].name: "Incline DB Press" is not in the library. Closest: "Incline Dumbbell Press".`
Closest matches come from token overlap, after expanding common gym
abbreviations such as DB, BB, and OHP.

The retry repeats the request with the previous output and the error list, and
asks for corrected JSON. If the second answer also fails, the chat shows the
reply text and says the plan couldn't be used.

## Proposal diff

`ProposalDiff.compute(validatedProposal)` returns one `PlanDiff` per affected
plan, marked `added`, `removed`, `changed`, or `unchanged`. For a changed plan
it reports a rename and, per exercise, whether it was `added`, `removed`,
`changed` (with old and new sets), or `unchanged`. It also flags exercises that
moved, and notes and guidance (rep range, effort, rest, superset, progression)
that changed. Exercises are matched by name, ignoring case.
The review screen renders the diff, and the same object supplies the summary on
the chat's proposal card ("2 plans changed, 1 added"). Each `PlanDiff` and
`ExerciseDiff` also keeps the stored plan or exercise and what the Coach
proposed, so a partial selection can be rebuilt from either side.

## Choosing changes

`ProposalSelection` (`lib/services/coach/proposal_selection.dart`) turns the
diff into changes the user can keep or skip. All of them start kept:

- each added, removed, or changed exercise, including each exercise of a new
  plan
- a plan's rename
- a plan's exercise order, when the Coach moved exercises it kept
- removing a whole plan

`resolve()` rebuilds a `ValidatedProposal` from the kept changes, with the same
snapshot. `CoachApplier` writes it exactly as it writes a whole proposal, with
the same stale check and rollback.

- A skipped edit or removal writes the stored exercise unchanged
  (`CoachExercise.stored`), so missing targets aren't padded and the note isn't
  trimmed. Unchanged exercises are copied the same way.
- A skipped removal goes back after the exercise it followed in the stored
  plan. With the reorder skipped, the stored order stays, and a kept addition
  goes after the exercise it followed in the proposal.
- A plan with nothing kept isn't written, so its `updatedAt` doesn't move. A
  new plan with no kept exercises isn't created.
- `problems` lists combinations the validator would have refused, in words for
  the user, and the review screen keeps `Apply` off while there are any: a plan
  left with no exercises, an active split left with no plans or more than 10,
  and two plans with the same name (a skipped rename can cause that).

## Applying

`CoachApplier` writes a validated proposal inside
`SyncService.runExclusiveLocalMutation`. It uses the same compensating rollback
as `WorkoutPresetInstaller`, including the fixed replacement journal and
owner-scoped safety graph for interrupted-write recovery.

- **Stale check first.** The snapshot records the active split and the
  `updatedAt` of every plan in it. If any of those changed between the request
  and the apply, through the user's own edit or a sync pull, the apply is
  refused and nothing is written. The proposal card then says "Plans changed.
  Ask again with the latest?" with an `Ask again` button. That button re-sends
  the same message with a fresh context as a new turn, and the old proposal is
  marked out of date. Last-write-wins never silently overwrites the newer
  plans.
- **Edited plans** keep their `id`, `position`, `planColor`, `splitId`, and
  `userId`, plus their active-week/state/revision. Only `name` and `exercises` change.
- **New plans** get:
  - a UUID and progress pointing at the reviewed durable starting week
  - the target `splitId` and the user's ID
  - the next `position` after the split's highest, or `0` in an empty split.
    If any plan in the split has no position (legacy order), new plans get
    none either, as in the plan editor, so they sort after the positioned ones
  - the first `kPlanColors` slot the split isn't already using, cycling once
    every slot is taken
- **Removed plans** become tombstones with the same fields
  `HiveService.softDeletePlan` sets (`deletedAt`, `updatedAt`, `dirty`). They
  also tombstone their progress and retain historical sessions. Copies and the
  replacement safety graph allow rollback without losing the originals.
- **A new split** follows `WorkoutPresetInstaller.install`. The applier
  creates the split, writes its plans with positions 0 to n−1, and makes the
  split active. The "reuse an untouched default split" rule and the 24-character
  name limit carry over. Both use `SplitInstallTarget`, which the installer
  shares.
- Every write sets `updatedAt` and `dirty`. Afterwards
  `SyncService.instance.scheduleSync()` runs once. A stale proposal returns
  `CoachApplyStale` instead of throwing; other failures throw after rollback.
- The UI applies through `SplitProvider.applyCoachProposal`, which reloads the
  splits. That also reloads `WorkoutPlanProvider`, which listens to it.

`ExerciseTemplate.sets` equals the length of the proposal's `sets` list, and
`setTargets` holds those sets. `note` is the plan guidance that the workout
screen copies into exercise notes. A guidance field the proposal left out keeps
the stored exercise's value.

## The model call

`GeminiCoachClient` (`lib/services/coach/gemini_coach_client.dart`) calls
Gemini's native `streamGenerateContent` straight from the phone. It is plain Dart
over `package:http` with an injectable `http.Client` and key store, so tests
drive it with a fake. It never throws: every outcome is a `CoachAnswer` or a
`CoachFailure`.

```http
POST https://generativelanguage.googleapis.com/v1beta/models/{model}:streamGenerateContent?alt=sse
x-goog-api-key: <the user's key>
```

```json
{
  "systemInstruction": { "parts": [{ "text": "<system prompt>" }, { "text": "<context header + context JSON>" }] },
  "contents": [
    { "role": "user", "parts": [{ "text": "How is my squat?" }] },
    { "role": "model", "parts": [{ "text": "{\"lookups\": [], \"reply\": \"...\", ...}" }] },
    { "role": "user", "parts": [{ "inlineData": { "mimeType": "image/png", "data": "..." } }, { "text": "Copy this program" }] }
  ],
  "generationConfig": {
    "responseMimeType": "application/json",
    "responseJsonSchema": { "...": "..." },
    "thinkingConfig": { "thinkingLevel": "low" }
  }
}
```

- **Streaming.** Each server-sent event adds a piece of the JSON answer
  (`GeminiStreamReader`). `CoachPartial` reads the unfinished JSON far enough to
  show the reply so far and to tell a lookup, a reply and a plan apart. Nothing
  partial is ever validated or applied.
- **Stopping.** The request is an `AbortableRequest`: `Stop`, a changed split or
  account, and either timeout cancel it.
- **Prompt and schema are in the app.** `lib/services/coach/coach_prompt.dart`
  holds `kCoachSystemPrompt` and `coachResponseSchema`. Changing either needs
  an app release. The user's data and conversation are the only things that
  vary per request.
- **Where the context goes.** The prompt and the context are two parts of the
  system instruction, the context labelled as data. That keeps the turns
  strictly the user's conversation, which Gemini needs to alternate. A lookup
  round adds the model's request as a model turn and the app's results as a
  user turn; a retry does the same with the previous output and the validator's
  errors.
- **`[App: ...]` lines.** The app adds one to a message when the model needs to
  know something the user didn't type: that the last proposal was applied,
  discarded, is still open or went stale, or that an earlier message had
  photos. Without it, "make it four sets" after an unapplied proposal would
  start from the old plan.
- **The key is a header.** `x-goog-api-key`, never a query parameter, so it
  can't end up in a log of requested addresses.
- **Schema enforcement.** Gemini enforces `responseJsonSchema` or fails the
  call with a 400, so it can't be dropped silently. A 400 that isn't about the
  key is sent once more without the schema and the thinking level, the two parts
  whose rules have changed before, so an installed app keeps working if they
  change again. Dart validation runs either way.
- **Photos** go inline with the newest message only, up to three
  (`CoachPhotos`). One over 3 MB, or in a format Gemini doesn't read, is redrawn
  at 1600 px on its longest side. They are never stored; a kept chat says how
  many there were.
- **No `maxItems` in the schema.** With `maxItems` on the nested `sets` and
  `exercises` arrays, Gemini answers a bare 400 `INVALID_ARGUMENT`. Every
  other bound (`minItems`, lengths, `minimum`/`maximum`, `enum`) is accepted.
  The prompt states the maximums and the Dart validator enforces them.
- **Thinking models.** Parts marked `thought` aren't the answer and are
  skipped. Thinking tokens count as output tokens.
- **History.** Each request sends up to six earlier turns as user/assistant
  pairs, plus the new message. Failed turns are left out, so the roles keep
  alternating. The assistant side is the model output re-encoded as compact
  JSON: Flash-Lite answers with indented JSON, about three times larger, and
  the history is billed as input on every turn. A turn whose plan failed twice
  is sent as `{"reply": ..., "proposal": null}`, so the model doesn't build on a
  plan the user never saw. If the request would exceed 60 KB without its photos,
  the oldest turns are dropped.

### Models and fallback

| Setting | Value |
| --- | --- |
| Primary | `gemini-3.5-flash-lite` (`kCoachModel`) |
| Fallback | `gemini-3.1-flash-lite` (`kCoachFallbackModel`), a second Flash-Lite generation with its own free-tier quota |
| Thinking | `low` on both. `minimal` made worse plans, and `high` took two to three times as long for the same ones (see Eval) |
| First word | 15 seconds, then the fallback is tried. The slowest answer in the eval began within 6. Not with a photo, which may still be uploading |
| Silence | 30 seconds without a word: between two, and before the fallback's first |

On a 429, a 5xx, a network error, or a timeout the client tries the fallback
once, and the last attempt decides the outcome. A rejected key or request (a
400, 401, or 403) never falls back, because another model would be refused the
same way. The `gemini-2.5-*` models answer 404 "no longer available to new
users"; a 3.5 Flash model allows only 2 free requests a day, which is why it
isn't the fallback. Check current IDs with `GET {base}/models` before changing
either constant. A failover starts the streamed reply over.

### Errors

The status decides the failure. Google's error body is read only to tell a
rejected key from another 400, and is never kept or logged: it can quote the
request.

| Outcome | `CoachFailureKind` | Copy |
| --- | --- | --- |
| No key saved, or storage unreadable | `noKey` | Add your Google AI Studio key to use the Coach. |
| 400 `API_KEY_INVALID` (or "API key not valid/expired"), 401, 403 | `invalidKey` | Google didn't accept your key. Check it in Google AI Studio, or paste a new one. |
| 429 on every model | `quotaExhausted` | Your Google AI Studio key has reached its limit for now. Free keys reset every day, so try again later. |
| Any other 400, 413, 422 | `badRequest` | Google refused the request. Try a shorter message. |
| Network error on every model | `noConnection` | The Coach needs a connection. Your plans still work offline. |
| 5xx on every model, or 404 | `unavailable` | Google's AI service is unavailable right now. Try again. |
| Timeout, or a 200 with no answer text (blocked, empty) | `upstream` | The Coach couldn't answer. Try again. |

## The user's key

- **Where it lives.** `SecureCoachKeyStore` (`coach_key_store.dart`) wraps
  `flutter_secure_storage`: the Android Keystore, the iOS and macOS Keychain,
  libsecret on Linux, and Windows credential storage. It is never in
  SharedPreferences, Hive, a backup (`BackupService`), a sync row, or a log.
  The Coach's code never prints the key, the prompt, the answer, or Google's
  error bodies. `test/coach_key_store_test.dart` pins this, including a scan of
  the sources that must not mention it. On the web the plugin keeps the key in
  browser storage, encrypted with a key kept beside it, which is weaker; the
  Android app is the supported platform.
- **Whose it is.** The key is stored per owner: the signed-in user's ID, or
  `device` when there is no account, so a key saved by one account isn't spent
  by the next account on a shared device. Signing in from local-only use moves
  the `device` key to the account (`CoachKeySlots.moveDeviceKeyTo`), unless the
  account already has a key of its own, and empties the device slot either
  way. Signing out deletes the account's key with its data, whether the data
  was removed or set aside for later: it is a credential, not data, so the next
  sign-in asks for it again. The key sheet says so: the key stays on the device
  until it is removed or the account signs out.
- **Entry.** The key is pasted, trimmed, and checked for the mistakes pasting
  makes: 20 to 200 characters of letters, digits, `_`, `-`, and `.`. It can't
  be checked against Google without spending a request, so a wrong key shows up
  as "Google didn't accept your key" on the first message. After a save the
  field is cleared.
- **Reading.** The client reads the store on every send, so a key changed in
  Settings applies to the next turn. `CoachProvider.keyState` (`unknown`,
  `missing`, `present`) only says whether a key exists. The key itself never
  leaves the store and the UI never shows it.

## What the Coach remembers

`DeviceCoachMemory` (`coach_memory.dart`) keeps two things in a Hive box of its
own, `coach_memory`, as JSON text. The box opens the first time the Coach does,
not at startup, and holds no model with an adapter.

- **The profile** (`CoachProfile`): goal, experience, days a week, time for a
  workout, equipment, and injuries or exercises to avoid, all optional, plus up
  to 20 remembered facts. The user edits it under *About you* and can delete any
  fact there.
- **Chats** (`CoachChat`), up to 30 for each owner. A chat belongs to the split
  it was about, because its refs and proposals do. A chat is saved each
  time the Coach answers, up to its last 60 lines. Photos aren't kept, only how
  many there were.

Reopening a chat validates its last proposals again against today's plans. One
that still fits can be applied; one whose plans changed shows as out of date.
Its weights are read in the unit the answer was written in, whichever is picked
now, and a proposal saved without a unit is out of date rather than guessed at.
Charts are drawn again from the log.

All of it stays on the device: never synced, never in a backup. It belongs to an
owner, like the key (the user's ID, or `device` without an account). Signing in
from local-only use moves the chats to the account, and the profile too unless
the account already has one here (`CoachMemorySlots.moveDeviceTo`). Signing out
deletes both.

The auth event comes before that move, so `CoachProvider.resetForAccount` reads
nothing, and `AuthenticatedHome` calls `rereadMemory` once the account's data is
ready. Storage that can't be read leaves the Coach working without a memory, and
is tried again the next time the memory is wanted. Until the stored profile has
been read, `saveProfile` doesn't write over it: what was added meanwhile joins it
once it can be read.

## Insights

`CoachInsights` (`coach_insights.dart`) reads the same context the model would
get and picks up to three things worth asking about. It makes no request, so the
first screen says something useful before a message is sent. In order:

| Insight | When |
| --- | --- |
| Ease back in | 10 or more days since the last workout. Shown alone: everything else describes training that has stopped |
| Look back at a workout | The last one was today or yesterday |
| A lift is going down | By its trend, for lifts still in a plan. The one furthest behind where it was |
| A block is in its last week | Every plan is in the last week of the same block |
| A lift has stalled | As above |
| A muscle group left out | No legs, back, chest or shoulders in four weeks with 6 or more workouts. Skipped when a custom exercise was logged, since it has no muscle group |
| A lift is going up | By its trend. The heaviest of the most-trained lifts |

Tapping one sends its question.

## UI

- **Entry points:** a Coach button in the Home header, next to the split control.
  The app shell shows `CoachScreen` over Home inside the Home tab, so the bottom
  bar (or the desktop rail) stays on screen. The back arrow, system back, or a
  second tap on Home closes it. Switching to another tab keeps it open under
  Home. Other screens open it as a pushed page with a question already asked, in
  a chat of its own (`CoachAskButton`, `showCoachAskSheet`):

  | From | Asks |
  | --- | --- |
  | An exercise's menu in a workout | What to aim for today, what to do instead, how to do it well, or how it is going |
  | The workout summary | How the workout went |
  | An exercise in Stats | How that lift is going |
  | The block review | What to change for the next block |
  | Home without a plan | *Build one with the Coach*: "Build me a plan" |

  Without a key the question waits, and is sent once a key is saved.
- **Availability:** the Coach is opt-in. Settings → Workout → Coach turns it on,
  and it starts off (`coach_enabled` in SharedPreferences). While it is off every
  entry point is hidden, an open Coach closes, and `send` does nothing. Turning
  it off also leaves the conversation; saved chats stay. The Coach needs no
  sign-in and shows in offline-only builds too. Plan editing never waits on it.
- **First use:** a disclosure sheet covers:
  - that the Coach runs on the user's own Google AI Studio key
  - what is sent, and that it goes straight from the phone to Google: messages
    and photos, what is written in About you, this split's plans with the notes
    on their exercises, the names of custom exercises, and the workouts it needs,
    but not workout or set notes
  - that chats and About you are kept only on the device
  - that Google's terms for the key apply, including how a free key's data may
    be used
  - that the user's own quota and costs apply
  - that the Coach is not medical advice

  It has an "I'm 18 or older" checkbox (see Risks and terms), and `Continue` stays
  disabled until it is ticked. The other action is `Not now`. Acceptance is
  stored in SharedPreferences for each owner and disclosure version, so changing
  the text asks again.
- **No key:** until a key is saved, the Coach screen shows the key screen in
  place of the conversation, and crosses to the chat once a key is saved. It
  says in plain words that the Coach runs on the user's own free Google AI
  Studio key, that OpenGym doesn't provide one and never sees it, and gives
  three steps: open Google AI Studio, create a key (the free tier is enough),
  paste it. `Get a free key` opens `https://aistudio.google.com/apikey` in the
  browser. Below are the key field (hidden by default, with show and paste
  buttons), `Save key`, and a note on where the key is kept and what is sent to
  Google. A rejected key shows as a line under the field.
- **Settings:** with the Coach on, `About you` opens the profile, and a
  `Coach key` row says whether a key is saved (never the key). Tapping it opens
  a sheet to paste a new key (`Replace key`) or `Remove key`. Removing returns
  the Coach to the key screen.
- **Header:** the split's name, then the model that answered last ("Push Pull
  Legs · Gemini 3.5 Flash-Lite"), so a fallback shows as such. `New chat` appears
  once there is a conversation. The menu holds `About you`, `Past chats` and
  `Coach key`.
- **First screen:** "What should we work on?", then up to three insights under
  *From your log*, the last chat to go on with, and a few things to try. Without
  a plan it offers first programs instead. One line at the end says what is read
  and sent.
- **Chat:** the conversation reads like a log, not a messenger: each question is
  a line marked with the accent, and the answer follows under a "Coach" label.
  - While an answer is on its way, one line says what is happening: "Reading
    your training", "Checking your Bench Press history", "Writing the plan". The
    reply shows as it is written, and the send button is `Stop`.
  - The chat keeps its end in view while an answer is written, until the
    question reaches the top of the screen. A long answer then grows downwards,
    so it can be read from its start. A finished answer's chart, `Review` or
    `Try again` is scrolled into view the same way. Someone who has scrolled
    back is left there. Sending closes an on-screen keyboard.
  - `CoachRichText` draws bold figures, bullets and numbered steps. Any other
    marks a model adds are dropped, and so is one that hasn't been closed yet.
  - Under the reply come its charts, the proposal card, what was saved to About
    you with `Undo`, and the suggested questions, on the newest answer only.
  - There is no daily counter: the limit is Google's, on the user's key, and it
    shows only when a request hits it.
- **Photos:** the button in the input bar opens the system's photo picker, for up
  to three. A photo sent without a word asks to turn the program into plans.
- **Failure lines:** a failed request shows its copy in the chat.
  `noConnection`, `unavailable`, and `upstream` add `Try again`, which removes
  the failed question and its failure line and sends the message again, so a
  recovered turn reads as one question and one answer. `noKey` and `invalidKey`
  add `Change key`, which opens the key sheet; saving a new key removes those
  lines and asks the newest question again. `quotaExhausted` and `badRequest`
  are plain lines. Only the newest failure offers `Try again`: once the
  conversation moves on, an older failure stays as a plain line.
- **Proposal card:** a reply that carries a proposal shows a card under it, such
  as "Push Pull Legs · 2 plans changed, 1 added", with "Not saved yet" under it
  and a `Review` button. A stale proposal shows "Plans changed. Ask again with the latest?" instead.
- **Review screen:** a header names the split ("Changes to your split" or "New
  split"), says nothing is saved until the user applies, and counts the
  selection ("6 of 8 changes selected") next to `Select all` / `Clear all`.
  Then one card per affected plan:
  - a header with a checkbox for the whole plan (mixed when only some changes
    are kept), the plan name, a status label (`New plan`, `Edited`, or `Delete
    plan`), and "1 of 2 changes selected"
  - one checkbox row per change. Tapping anywhere on the row toggles it. A
    verb line says what happens (`Add` in the accent ink, `Remove` in the
    error colour, `Change`, `Rename`, `Reorder`), so colour is never the only
    cue. Rows in a new plan skip the verb, since all of them are additions
  - changed sets, notes, names, and orders as `Before` and `After` lines, with
    the side that will be written in the stronger weight
  - a skipped row turns secondary and says `Skipped`
  - unchanged exercises folded into one "Unchanged: …" line
  - a label on custom exercises

  A deleted plan's card lists its exercises and has only the header checkbox.
  The bottom bar has `Discard` and `Apply`, which reads "Apply 6 of 8" when
  some changes are skipped. With nothing kept, or with a conflict, `Apply` is
  off, and the reason sits above the buttons. Apply shows progress, writes the
  kept changes, returns to Home, and shows "Plans updated". The chat card then
  says "Applied", or "Applied some changes". The selection lives on the
  proposal, so leaving the review and coming back keeps it.
- **Conversation memory:** the conversation is held in a `CoachProvider` for the
  whole app session, so leaving and reopening the Coach keeps it, and it is
  saved to `Past chats` (see What the Coach remembers). It clears when the
  account changes, and a new conversation starts when the active split changes,
  because refs and proposals belong to one split.
- **Motion** (DESIGN.md's Motion section has the rules). A question the user
  sends, and the "Reading your training" line under it, fade and lift into
  place; the reply then takes that line's place, without lifting again, and a
  failure line crosses to the progress line when it is tried again. A reply
  read as it was written doesn't arrive a second time when it is done. Only rows
  new since the Coach opened arrive: the conversation it opens with, and rows
  rebuilt as they scroll back into view, are simply there. The welcome gives
  way to the conversation with a cross, and the key screen and the chat cross
  into each other. The connection notice and the reason over the review
  screen's buttons fold open and closed instead of pushing the screen. The send
  button's ground eases between quiet and the accent as the message empties and
  fills, and its arrow crosses to a stop mark while an answer is on its way. The
  chat follows a new message with a scroll on `enter`, and an answer being
  written only while the user is reading along at the end. Under reduced motion
  each of these simply changes.

All of this uses the theme helpers, radius tokens, and sentence-case copy from
[ui-rules.md](ui-rules.md).

### UI implementation notes

- **Connection check.** There's no connectivity package. On open,
  `CoachScreen` resolves Google's API host (`probeCoachConnection`, skipped on
  the web) and shows the notice "The Coach needs a connection. Your plans still
  work offline." if that fails. A request that fails with no connection raises
  the same notice, and the next answer clears it. The input stays usable either
  way.
- **Stale checks** run when the chat opens, whenever `SplitProvider` reloads
  (including after a sync pull), and when `Review` is tapped, so an out-of-date
  card usually shows "Plans changed" before the user opens it. `Apply` still
  checks again. A stale check needs an owner to compare against, so it, and
  applying, follow whatever user ID `SplitProvider` uses for plans.
- **A new-split proposal** makes the new split active when it's applied, so the
  conversation starts over, as it does for any split change.
- **Disclosure** acceptance is the SharedPreferences key
  `coach_disclosure_v{version}_{owner}`. `kCoachDisclosureVersion` lives in
  `lib/services/coach/coach_disclosure.dart`.
- **The answer on its way** is `CoachProvider.progress`, a `ValueNotifier` of its
  own. It changes many times a second, so only the row that shows it rebuilds.
- **Looking at it.** `tool/previews/coach_preview_test.dart` renders each screen
  and sheet. Run it with `flutter test --dart-define=SHEETS_PREVIEW=true` and it
  writes PNGs to `build/previews/sheets/`. CI doesn't run the previews.
- **Tests.** In `test/coach_ui_test.dart`, Hive writes started inside a widget
  test's fake-async zone leave the plans box unable to close in `tearDownAll`.
  So the review test's applier defers, and the test runs the real
  `CoachApplier` inside `tester.runAsync`. The UI path through progress,
  outcome, navigation, and the snackbar is unchanged. Widget tests use a fake
  `CoachClient` and `MemoryCoachKeyStore` (`test/support/coach_keys.dart`), so
  they never touch secure storage.

## Health guidance

The system prompt tells the model to:

- not diagnose or present anything as medical advice
- respond to pain or injury by avoiding painful movements, offering
  substitutions and lighter loading for the one to three exercises most likely
  to hurt, and suggesting a professional for sharp, persistent, or worsening
  pain
- keep progression conservative: small load steps, a deload when a lift stalls,
  and about 85 to 90% of the last weights after two weeks or more away
- not judge a body or diagnose from a photo

The disclosure sheet states that the Coach is not medical advice.

## Code layout

| File | Role |
| --- | --- |
| `lib/models/coach_proposal.dart` | Plain (non-Hive) proposal, guidance, lookup, chart, snapshot, and reply types |
| `lib/models/coach_profile.dart`, `coach_chat.dart` | The profile, and a chat as it is kept |
| `lib/services/coach/coach_context_builder.dart` | Training summary, context JSON, and snapshot |
| `lib/services/coach/coach_training_log.dart` | Compact set lines, the lookups, sets for each muscle, and chart data |
| `lib/services/coach/coach_loads.dart` | The next step, deload and comeback weights |
| `lib/services/coach/coach_insights.dart` | What the log says before anything is asked |
| `lib/services/coach/proposal_validator.dart` | Parsing, validation, and error messages |
| `lib/services/coach/proposal_diff.dart` | Diff between the snapshot and the proposal |
| `lib/services/coach/proposal_selection.dart` | The changes the user keeps, resolved back into a proposal |
| `lib/services/coach/coach_applier.dart` | Exclusive write with rollback |
| `lib/services/coach/coach_request.dart` | The request (context, messages, photos, lookups, retry) and its limits |
| `lib/services/coach/coach_prompt.dart` | System prompt, response schema, and how a request becomes a Gemini conversation |
| `lib/services/coach/coach_client.dart` | `CoachClient`, the result types, and failure copy |
| `lib/services/coach/gemini_coach_client.dart` | The Gemini call: request shaping, streaming, fallback, error mapping |
| `lib/services/coach/coach_partial.dart` | Reads an answer while it is still arriving |
| `lib/services/coach/coach_photos.dart` | Picks photos and gets them ready to send |
| `lib/services/coach/coach_entry.dart` | One line of the chat, and how it is kept |
| `lib/services/coach/coach_memory.dart` | The profile and chats on the device, for each owner |
| `lib/services/coach/coach_key_store.dart` | The key store (secure storage) and key checks |
| `lib/services/coach/coach_connection.dart` | The "needs a connection" probe |
| `lib/providers/coach_provider.dart` | The conversation, key state, memory, and the turn loop |
| `lib/screens/coach_screen.dart`, `coach_review_screen.dart` | Chat and review |
| `lib/services/coach/coach_disclosure.dart` | Per-owner, per-version disclosure acceptance |
| `lib/widgets/coach/` | Home button, open flow, `CoachAskButton` and `CoachHost` (the shell's hook), ask sheet, disclosure sheet, key screen and key sheet, first screen, chat entries, rich text and charts, input bar, About you and Past chats, review cards |
| `tool/coach_eval/` | Eval cases, runner, report, grades, and results |

There are no Hive model changes, so there's no adapter regeneration and no
backup format change; `coach_memory` is a box of JSON text. There is no server code: the app has no Edge Functions,
and `coach_usage` and its two functions in `supabase/migrations/` are history
the app no longer calls.

## Build order

What the Coach is made of, in the order it depends on itself:

1. **Pure Dart, no model:** the context builder, training log, loads, insights,
   validator, and diff, each with unit tests. Then the applier, tested against
   real boxes with `hive_test_harness`, covering the stale check, rollback, and
   the new-split path.
2. **Model call:** the prompt, schema, and `GeminiCoachClient`, tested with a
   fake HTTP client (request shaping, streaming, fallback, error mapping).
3. **UI:** `CoachProvider`, the screens and sheets, with widget tests that use a
   fake `CoachClient`.
4. **Eval:** realistic requests with fixture histories, run through the app's own
   client (see Eval).

## Eval

`tool/coach_eval/` scores a model on 39 realistic requests. Run it after any
change to the prompt, the schema or the context: unit tests can't tell whether
the answers got worse.

Example replies in the prompt hold placeholders (`<weight> for <reps> on
<date>`), never a weight or a date. The model repeats what it is shown, and a
borrowed date reads like one from the user's log.

### Method

- **Cases** (`cases.dart`): each has a fixture split, plans, and a generated log
  (`fixtures.dart`) whose trends come out as the case needs, for example a
  stalled bench. Each case also notes what a good answer looks like. The context
  comes from the real `CoachContextBuilder` with "today" fixed at 2026-10-10.
  They cover new programs from nothing, from the profile, from a photo
  (`photos/program.png`, a made-up screenshot) and from pasted text; edits,
  supersets, rep ranges and rest; a stalled lift as a question and as a fix; pain
  in the shoulder and the knee; custom exercises and abbreviations; the
  five-split and ten-plan limits; follow-ups that need the history or an
  unapplied proposal; questions that need a lookup; pounds; a question in the
  middle of a workout; coming back after a month; facts to remember, and a mood
  not to; and what the contract can't express (logging, rescheduling, editing
  history).
- **Transport**: the model is called through the app's own `GeminiCoachClient`
  (`attempt`, so one model with no fallback), so the request is what the app
  would send. `run.dart` runs the same loop as `CoachProvider.send`: it answers
  lookups from the case's log, validates with the real `ProposalValidator`, and
  retries once. The key comes from the `GEMINI_API_KEY` environment variable,
  never a file in the repo, and the run spends that key's quota.
- **Not part of CI.** The exercise catalog needs Flutter, so `run.sh` runs it
  under the Flutter test runner, but outside `test/`, and it needs a key.
- **Recorded per turn**: whether it passed first time and after the retry, the
  validator errors, the time to the first words and to the end, input and output
  tokens (thinking counts as output), lookups, charts, facts, suggested
  questions, the reply, and the diff rendered the way the review screen shows it.
  `--prompt FILE` tries a candidate system prompt without shipping it.
- **Results** are committed: each run's JSON and the generated
  `results/report.md` in `tool/coach_eval/results/`. The fixtures are
  synthetic, so nothing personal is in them, and the report is the evidence
  behind the model choice. The manual grades are in `grades.json`, and the
  findings are in `findings.md`.

Free-tier limits read in AI Studio on 2026-10-10: `gemini-3.5-flash-lite`
500 requests a day, `gemini-3.1-flash-lite` 500 a day (a separate quota),
`gemini-3.5-flash` **2** a day. A full run takes about 40 requests. Pass
`--max-calls` for any model with a small limit.

```bash
tool/coach_eval/run.sh --dry-run                      # contexts only
tool/coach_eval/run.sh --label my-change --pace 4     # all 39, about 3 minutes
tool/coach_eval/run.sh --cases sore_shoulder,vague --repeat 3
tool/coach_eval/run.sh --report                       # re-render only
```

### Results, 2026-12-28

The second version of the contract: lookups, streaming, charts, guidance,
profile, photos. One run of the 36 cases on the shipped prompt, and smaller runs
to choose the model settings.

| Model · thinking | Turns that passed first / after retry | First words | Whole turn | Tokens in / out |
| --- | --- | --- | --- | --- |
| **3.5 Flash-Lite · low (shipped)** | 34/35 · 35/35 | 2.7 s | 4.8 s | 6645 / 810 |
| 3.1 Flash-Lite · low (fallback) | 11/12 · 12/12 | 2.1 s | 4.6 s | 6444 / 916 |
| 3.5 Flash-Lite · high | 10/10 · 10/10 | 6.6 s | 9.7 s | 6426 / 2887 |
| 3.5 Flash-Lite · minimal | 8/11 · 11/11 | 1.2 s | 3.0 s | 6472 / 768 |

Medians. A turn counts once Google answered it: 503s came back on 6 of 44 calls
in the final run, which the app would have sent to the fallback. One case,
`new_from_nothing`, got a 503 both times on the shipped prompt; it passed on the
version just before it. These turns were read, not graded.

- **`low` thinking.** `minimal` answers sooner but needed three retries in 11
  turns and judged worse (it merged a swapped lift into six sets, and rewrote
  plans when asked to choose first). `high` gave no better answers for two to
  three times the wait, so a "think longer" option was tried and left out.
- **The phone does the arithmetic.** The model used to pick its own steps, such
  as a 48.5 kg press. With `next`, `deload` and `comeback` in the context it used
  all 30 figures it was given in two cases exactly.
- **The fallback** is close behind, with slightly weaker judgement.
- **Since that run** the prompt changed after a check on a phone (the review
  format, `steady`, swaps noted on the exercise, `rpe` only when asked for). Only
  the cases it touched were rerun; see `findings.md`.

### Results, 2026-10-10 (first version)

| Model · prompt | Pass first / after retry | Median call | Tokens in / out | Paid cost per call | Grade |
| --- | --- | --- | --- | --- | --- |
| Flash-Lite · v1 | 35/40 · 39/40 | 2.8 s | 3228 / 734 | $0.0028 | 1.60 / 2 |
| Flash · v1 | 1/2 · 1/2 (one 503) | 4.9 s | 3216 / 660 | ≈$0.0049 | 1 turn graded |
| Flash-Lite · candidate 2 | 38/40 · 40/40 | 2.3 s | 3571 / 489 | $0.0023 | 1.82 / 2 |
| Flash-Lite · v1 revision 2 | 38/40 · 40/40 | 2.3 s | 3571 / 465 | $0.0022 | 1.89 / 2 |
| 3.1 Flash-Lite · v1 revision 2 (fallback) | 18/20 · 20/20 | 3.1 s | 3575 / 734 | $0.0020 | 1.72 / 2 |
| Flash-Lite · v1 revision 3 (21 cases) | 38/42 · 41/42 | 2.5 s | 3591 / 553 | $0.0025 | 1.86 / 2 |

Medians per call, from 40 turns (20 cases, each run twice). Costs use the
paid-tier prices: Flash-Lite $0.30 / $2.50 per million tokens. 3.5 Flash is
no longer on the pricing page, so its cost uses the current 3.6/3.8 Flash
price of $0.75 / $3.75.

- **Decision: keep `gemini-3.5-flash-lite` and revise the prompt.** Its
  failures were judgement, not schema, and they repeated across runs:
  - one set per exercise for a beginner
  - a target edited to stand in for a logged workout
  - a stalled lift made heavier
  - whole plans rewritten at the split and plan limits

  Prompt candidate 2 fixes most of them. Flash can't be compared fairly on
  the free tier (2 requests a day), costs more, is slower, and the 3.5
  generation is off the price list.
- **Validator fix (in the app).** At five splits, the retry error used to say
  "Use target "active_split" instead", and on the retry the model rewrote the
  whole active split. It now asks for `"proposal": null`, and 8 of 8 reruns
  answered that way.
- **Revision 2** is candidate 2 plus one `retryInstruction` line, so that
  after a retry the reply describes the plan rather than the correction. It
  lives in `coach_prompt.dart` (the eval ran on the same text when it lived in
  the old server code).
- **Fallback.** `kCoachFallbackModel` is `gemini-3.1-flash-lite`, which
  has its own quota; 3.5 Flash allows 2 requests a day. Its judgement is
  weaker (it once rewrote a whole split when asked to drop a day), but it
  only answers when the primary fails, and every proposal is reviewed.
- **Open then, fixed since:** "Log today's bench at 82.5 kg" edited a plan in 1 of
  2 runs and once renamed Legs to "Saturday Legs". The second version's prompt
  says how logging and weekdays work instead, and it hasn't recurred.

  The details and the exact prompt diff are in `tool/coach_eval/findings.md`.

### Before a release

- Check the two model IDs against a real key (`GET {base}/models`, or one
  message in the app). Google retires and renames Flash-Lite models, and a
  retired primary shows up as every turn falling back.
- Device checks that can't be automated: a photo picked from the gallery is sent
  and copied; `Stop` works on a slow connection; with Gboard open the input bar and send
  button stay above the keyboard; in airplane mode the connection notice shows
  and a sent message fails with the same copy and `Try again`; a deliberately
  wrong key shows "Google didn't accept your key" with `Change key`; a rotated
  key pasted in Settings applies to the next message.

## Risks and terms

Checked against Google's pages on 2026-10-09: the
[Gemini API terms](https://ai.google.dev/gemini-api/terms),
[pricing](https://ai.google.dev/gemini-api/docs/pricing),
[rate limits](https://ai.google.dev/gemini-api/docs/rate-limits), and
[billing](https://ai.google.dev/gemini-api/docs/billing). Read the exact
wording on those pages before relying on any of it.

- **Data goes from the phone to Google.** Plans, training history, the profile,
  messages and photos are sent under the user's own key and Google's terms. OpenGym doesn't see them and
  keeps no server-side copy. The disclosure sheet says so, and the key screen
  repeats it.
- **Free-tier data use.** On unpaid services Google uses prompts and responses
  to improve its products, and human reviewers may read them. The terms also
  say not to submit personal information to unpaid services, and training
  history is arguably personal. The disclosure tells free-key users this; a key
  with billing on is treated differently under Google's terms.
- **Age.** The terms forbid API clients that are "directed towards or … likely
  to be accessed by individuals under the age of 18". A gym app may well have
  teenage users, so the disclosure asks the user to confirm they are 18 or
  older. Without that confirmation the Coach stays unavailable. Whether a
  self-declared age gate is enough is a judgement call; it's the minimum.
- **EEA, UK, and Switzerland.** The terms say "You may use only Paid Services
  when making API Clients available to users in the European Economic Area,
  Switzerland, or the United Kingdom." That wording was written for a developer
  who ships a client on their own key. With a key the user creates under their
  own Google account and terms, it may not bind OpenGym, but that is a legal
  reading, not something this document settles. A public release in those
  regions should be checked against it.
- **Free-tier limits.** They apply per Google project, not per key, and reset at
  midnight Pacific time. They are the user's, not OpenGym's: free keys have a
  small daily request quota per model, and `gemini-3.5-flash` allows only 2 a
  day. The fallback model has its own quota, which is why a 429 tries it first.
- **Cost on a paid key**: about $0.004 for a typical call on 3.5 Flash-Lite at
  the prices of 2026-10-10 ($0.30 / $2.50 per million tokens), and about $0.01
  for a whole new program. Prices vary widely between generations. The user pays; OpenGym can't cap it, and the app doesn't count
  requests.
- **A leaked key.** Anyone with the phone unlocked and the app open can open the
  Coach key sheet, but the key is never shown, only replaced or removed. The key
  is in the Keystore-backed secure storage, not in a backup. On Android, an
  auto-backup restore to a new phone brings back storage the Keystore can't
  decrypt, which the plugin resets, so the user pastes the key again.
- **Account and network.** The Coach needs a saved key and a connection. Both
  are checked before and during a request, and failures map to the copy in the
  error table. Nothing else in the app depends on the Coach.
