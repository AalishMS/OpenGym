# AI Coach

The Coach lets a user create and restructure workout plans by chatting. It
proposes changes; the user reviews a diff, picks the changes to keep, and
applies them or discards the lot. Nothing is written to Hive until the user
applies.

The Coach runs on a Google AI Studio (Gemini) API key that **each user brings
themselves**. OpenGym holds no key and runs no server for it: the app calls
Gemini directly from the phone, the key sits in the platform's secure storage,
and the user's own Google terms and quota apply.

The Coach edits shared plan templates across training blocks. Its context remains
date-based completed history from the active split; it has no block-editing
response contract. Review shows a starting block/week for each added plan,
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
- Analysis happens in Dart on the phone. The model sees only a compact summary
  of the active split.
- Each turn produces one proposal. Gemini's response schema enforces its shape,
  Dart validates it again, and a failed proposal gets at most one retry.
- The Coach needs no OpenGym account. It works in local-only use and in the
  offline-only build, from chat through review to applying a proposal, as long
  as a key is saved and the phone is online. Without an account a proposal
  writes unowned plans and splits, and the stale check reads the active split
  filed under the `local` preference key.

## Flow of one turn

```text
user message
  -> CoachContextBuilder (Dart)       active split's plans + training summary + library names
  -> GeminiCoachClient                system prompt + context + messages, response schema
  -> Gemini returns {reply, proposal} structured JSON, one call (the fallback model on a 429/5xx)
  -> ProposalValidator (Dart)
       ok      -> ProposalDiff -> proposal card -> review screen (ProposalSelection)
               -> Apply kept changes / Discard
       errors  -> one retry with the exact errors -> validate again
       errors  -> show the reply, explain the plan could not be used
```

A turn costs one model call, or two when the first proposal fails validation.
Each call is spent from the user's own Google quota.

### Context is attached, not fetched

The model has no tools. The client attaches the training summary and the
exercise library to every request, and the model always answers in one fixed
`{reply, proposal}` JSON shape:

- Together the summary and library come to a few thousand tokens. Fetching them
  through tool calls would add a round trip, and so another request spent from
  the user's own quota.
- A small model that has to decide *whether* to call a tool sometimes skips it
  and makes up data instead. Data that is always present can't be skipped.
- A response schema is more reliable on small models than a function call the
  model may or may not choose to make.

## Context sent to the model

`CoachContextBuilder` builds the context from the active split only. It reuses
`StatisticsAnalyticsService.eligibleSessions` and `estimatedOneRepMax`, plus
`ExerciseLibrary`. Alongside the JSON it returns a `CoachSnapshot`: the plan
list behind the refs, each plan's `updatedAt`, the split names, and the custom
exercises. The validator and the applier both work against that snapshot.

```json
{
  "today": "2026-10-09",
  "weightUnit": "kg",
  "split": { "name": "Push Pull Legs", "splitCount": 2, "maxSplits": 5 },
  "plans": [
    {
      "ref": "p1",
      "name": "Push",
      "exercises": [
        {
          "name": "Bench Press",
          "sets": [{ "reps": 8, "kg": 60 }, { "reps": 8, "kg": 60 }, { "reps": 6, "kg": 65 }],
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
  "exercises": [
    {
      "name": "Squat",
      "lastDate": "2026-10-06",
      "lastTopSet": { "reps": 5, "kg": 100 },
      "sessions4w": 4,
      "metric": "e1rm",
      "bestRecent": 116.7,
      "bestEarlier": 116.7,
      "trend": "stalled"
    }
  ],
  "library": ["Ab Wheel Rollout", "Arnold Press", "..."],
  "customExercises": ["Landmine Press"]
}
```

- **Refs, not IDs.** Plans are labelled `p1` to `pN` in position order. Small
  models garble UUIDs, so the client maps refs back to plan IDs.
- **Weights are always kilograms.** The app stores and enters every weight in
  kg. The weight-unit setting only changes how History and Stats display them.
  The model reads and writes kg and never converts.
- **Missing targets.** An exercise that has fewer `setTargets` than `sets` is
  padded the way the plan editor shows it: 8 reps at 0 kg. A weight of 0 means
  "no weight target", which is how bundled presets store targets.
- **Trend.** Each exercise is measured over a 28-day window split into two
  halves. "Recent" is the last 14 days and "earlier" is the 14 days before
  that. The metric is the best estimated 1RM per session, or the best reps when
  the exercise has no 1RM (bodyweight work, or more than 20 reps). Sets of 13
  to 20 reps are estimated as if they were 12, as in Stats. An assisted set
  (stored as a negative weight; only imported data carries one today) is sent
  as bodyweight, 0 kg, so an assisted lift's trend is measured in reps.
  `bestRecent` and `bestEarlier` are the best values in each half. The trend is
  set as follows:
  - `not_recent`: the exercise wasn't trained in the window.
  - `new`: the first time it was ever trained falls inside the window.
  - `not_enough_data`: fewer than 3 sessions in the window, or one half has
    none.
  - `improving`: `bestRecent` is more than 2.5% above `bestEarlier`.
  - `declining`: `bestRecent` is more than 2.5% below `bestEarlier`.
  - `stalled`: anything else.

  Known gap: from 13 to 20 reps the estimate follows the weight but not the
  reps, so a Face Pull that goes from 15 to 18 reps at the same weight reads as
  `stalled`. Above 20 reps a weight increase doesn't show either. (The eval
  found the gap when it began at 13 reps; adding weight at 13 to 20 reps now
  reads as `improving`.)
- **Caps.** The summary includes the 25 most recently trained exercises and
  every plan in the split. It counts only completed, non-deleted sessions.
- **Never sent:** session and set notes (free text the user wrote for
  themselves), other splits' contents, the user's email or ID, and individual
  session dates beyond those listed above. Plan notes *are* sent, because they
  are part of the plan the Coach may rewrite.
- **`customExercises`** lists names used in this split's plans or sessions that
  aren't in the library. The Coach can keep these in existing plans.
- **One name per exercise.** Plan exercises, the history summary and
  `customExercises` all use the exercise's current catalog name
  (`ExerciseCatalog.label`), not the name stored on the plan or log. A renamed
  exercise therefore reads as one exercise, and a renamed library exercise is
  listed in `customExercises` under its new name so the model can use it.

## Response contract (model output)

```json
{ "reply": "Short explanation shown in the chat.", "proposal": null }
```

or

```json
{
  "reply": "I split your week into upper and lower days...",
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
            "sets": [{ "reps": 10, "kg": 22.5 }, { "reps": 10, "kg": 22.5 }],
            "note": null,
            "custom": false
          }
        ]
      },
      { "ref": null, "name": "Arms", "exercises": ["..."] }
    ],
    "removePlanRefs": ["p3"]
  }
}
```

- `proposal: null` is a valid answer, for questions such as "why has my squat
  stalled?" that don't need a plan change.
- `target` is `active_split`, or `new_split` together with a `newSplitName`.
- Each entry in `plans` is a **whole plan**. A `ref` means "replace this plan's
  name and exercises", and `ref: null` means "add this plan". Plans the
  proposal doesn't mention stay unchanged. In a new split every plan has
  `ref: null`.
- No field can describe a session, a date, a week, or a logged set. The schema
  can't express a `WorkoutSession`, so the Coach can't create one, and plan
  targets stay display-only.
- `custom: true` marks a name that isn't in the library. It's only valid when
  the user asked for it. The review screen labels custom exercises.

`coachResponseSchema` (`lib/services/coach/coach_prompt.dart`) is this shape,
and `GeminiCoachClient` hands it to Gemini as the response schema. The Dart
validator checks the result again whatever the model returned.

## Validation

`ProposalValidator` is pure Dart. It takes the model's output string and a
`CoachSnapshot`. It returns either a `CoachReply`, which holds the reply text
and an optional `ValidatedProposal`, or a list of errors written for the model
to fix. It never throws on bad model output.

| Check | Rule |
| --- | --- |
| Shape | Required keys and types are present. Unknown keys are ignored |
| Exercise name | Matches the library or `customExercises`, ignoring case and extra spaces, and is normalised to that casing. Otherwise it needs `custom: true` and 1–40 characters |
| Sets | 1–10 per exercise. Reps 1–100. Weight 0–500 kg, rounded to 0.25 |
| Exercises | 1–15 per plan, with no duplicate names in a plan |
| Plans | A new split has 1–7 plans. The active split keeps 1–10 plans after applying |
| Plan name | 1–40 characters, unique in the resulting split ignoring case |
| Refs | Each `ref` exists in the snapshot and appears once. Each `removePlanRefs` entry exists and isn't also edited |
| New split | Follows the `SplitProvider.nameError` rules, and fails when the user already has five splits |
| Notes | At most 200 characters. An empty note becomes null |
| No-op | A proposal that changes nothing is an error. The model should use `proposal: null` instead |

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
moved, and notes that changed. Exercises are matched by name, ignoring case.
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
screen copies into exercise notes.

## The model call

`GeminiCoachClient` (`lib/services/coach/gemini_coach_client.dart`) calls
Gemini's native `generateContent` straight from the phone. It is plain Dart
over `package:http` with an injectable `http.Client` and key store, so tests
drive it with a fake. It never throws: every outcome is a `CoachAnswer` or a
`CoachFailure`.

```http
POST https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent
x-goog-api-key: <the user's key>
```

```json
{
  "systemInstruction": { "parts": [{ "text": "<system prompt>" }, { "text": "<context header + context JSON>" }] },
  "contents": [
    { "role": "user", "parts": [{ "text": "Build me a 4-day upper/lower" }] },
    { "role": "model", "parts": [{ "text": "{\"reply\": \"...\", \"proposal\": null}" }] }
  ],
  "generationConfig": { "responseMimeType": "application/json", "responseJsonSchema": { "...": "..." } }
}
```

- **Prompt and schema are in the app.** `lib/services/coach/coach_prompt.dart`
  holds `kCoachSystemPrompt` and `coachResponseSchema`. Changing either needs
  an app release. The user's data and conversation are the only things that
  vary per request.
- **Where the context goes.** The prompt and the context are two parts of the
  system instruction, the context labelled as data. That keeps the turns
  strictly the user's conversation, which Gemini needs to alternate. A retry
  adds the previous output as a model turn and the validator's errors as a user
  turn.
- **The key is a header.** `x-goog-api-key`, never a query parameter, so it
  can't end up in a log of requested addresses.
- **Schema enforcement.** Gemini enforces `responseJsonSchema` or fails the
  call with a 400, so it can't be dropped silently. Dart validation runs
  either way.
- **No `maxItems` in the schema.** With `maxItems` on the nested `sets` and
  `exercises` arrays, Gemini answers a bare 400 `INVALID_ARGUMENT`. Every
  other bound (`minItems`, lengths, `minimum`/`maximum`, `enum`) is accepted.
  The prompt states the maximums and the Dart validator enforces them.
- **Thinking models.** Parts marked `thought` aren't the answer and are
  skipped. Thinking tokens count as output tokens.
- **History.** Each request sends up to five earlier turns as user/assistant
  pairs, plus the new message. Failed turns are left out, so the roles keep
  alternating. The assistant side is the model output re-encoded as compact
  JSON: Flash-Lite answers with indented JSON, about three times larger, and
  the history is billed as input on every turn. A turn whose plan failed twice
  is sent as `{"reply": ..., "proposal": null}`, so the model doesn't build on a
  plan the user never saw. If the request would exceed 30 KB, the oldest turns
  are dropped.

### Models and fallback

| Setting | Value |
| --- | --- |
| Primary | `gemini-3.5-flash-lite` (`kCoachModel`) |
| Fallback | `gemini-3.1-flash-lite` (`kCoachFallbackModel`), a second Flash-Lite generation with its own free-tier quota |
| Attempt timeout | 40 seconds |

On a 429, a 5xx, a network error, or a timeout the client tries the fallback
once, and the last attempt decides the outcome. A rejected key or request (a
400, 401, or 403) never falls back, because another model would be refused the
same way. The `gemini-2.5-*` models answer 404 "no longer available to new
users"; a 3.5 Flash model allows only 2 free requests a day, which is why it
isn't the fallback. Check current IDs with `GET {base}/models` before changing
either constant.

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

## UI

- **Entry point:** a Coach button in the Home header, next to the split control.
  The app shell shows `CoachScreen` over Home inside the Home tab, so the bottom
  bar (or the desktop rail) stays on screen. The back arrow, system back, or a
  second tap on Home closes it. Switching to another tab keeps it open under
  Home.
- **Availability:** the Coach is opt-in. Settings → Workout → Coach turns it on,
  and it starts off (`coach_enabled` in SharedPreferences). While it is off the
  button is hidden, an open Coach closes, and `send` does nothing. Turning it
  off also drops the conversation. The Coach needs no sign-in and shows in
  offline-only builds too. Plan editing never waits on the Coach.
- **First use:** a disclosure sheet covers:
  - that the Coach runs on the user's own Google AI Studio key
  - what is sent, and that it goes straight from the phone to Google: this
    split's plans, with the notes on their exercises, the names of custom
    exercises, and a summary of recent training, but not workout or set notes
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
- **Settings:** with the Coach on, a `Coach key` row says whether a key is saved
  (never the key). Tapping it opens a sheet to paste a new key (`Replace key`)
  or `Remove key`. Removing returns the Coach to the key screen.
- **Status strip:** under the title, "Using your own Google AI Studio key"
  until the first answer, then "Currently on gemini-3.5-flash-lite", the model
  that answered last, so a fallback shows as such.
- **Chat:** the empty state says what the Coach reads ("your 4 plans in Push
  Pull Legs and your last four weeks of training, and sends them to Google with
  your own key") and lists three suggestions as plain rows between hairlines,
  each with a hint: "Build a 4-day upper/lower", "My squat has stalled", and
  "Swap exercises for a sore shoulder". The conversation reads like a log, not a
  messenger: each question is a line marked with the accent, and the answer
  follows under a "Coach" label. While a request is out, the send button and a
  "Reading your plans" line show progress. There is no daily counter: the limit
  is Google's, on the user's key, and it shows only when a request hits it.
- **Failure lines:** a failed request shows its copy in the chat.
  `noConnection`, `unavailable`, and `upstream` add `Try again`, which removes
  the failed question and its failure line and sends the message again, so a
  recovered turn reads as one question and one answer. `noKey` and `invalidKey`
  add `Change key`, which opens the key sheet; saving a new key removes those
  lines, so the question can be asked again. `quotaExhausted` and `badRequest`
  are plain lines. Only the newest failure offers `Try again`: once the
  conversation moves on, an older failure stays as a plain line.
- **Proposal card:** a reply that carries a proposal shows a card under it, such
  as "Push Pull Legs · 2 plans changed, 1 added", with a `Review` button. A
  stale proposal shows "Plans changed. Ask again with the latest?" instead.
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
  whole app session, so leaving and reopening the Coach keeps it. It isn't
  saved to Hive, synced, or included in backups. It clears when the account
  changes, and a new conversation starts when the active split changes,
  because refs and proposals belong to one split.
- **Motion** (DESIGN.md's Motion section has the rules). A question the user
  sends, and the "Reading your plans" line under it, fade and lift into place;
  the reply then crosses in where that line was, without lifting again, and a
  failure line crosses to the progress line when it is tried again. Only rows
  new since the Coach opened arrive: the conversation it opens with, and rows
  rebuilt as they scroll back into view, are simply there. The welcome gives
  way to the conversation with a cross, and the key screen and the chat cross
  into each other. The connection notice and the reason over the review
  screen's buttons fold open and closed instead of pushing the screen. The send
  button's ground eases between quiet and the accent as the message empties and
  fills, and its arrow crosses to the progress ring while sending. The status
  strip crosses from its placeholder to the model after the first answer. The
  chat follows a new message with a scroll on `enter`. Under reduced motion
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
  substitutions and lighter loading, and suggesting a professional for sharp,
  persistent, or worsening pain
- keep progression conservative: small load steps, and a deload when a lift
  stalls

The disclosure sheet states that the Coach is not medical advice.

## Code layout

| File | Role |
| --- | --- |
| `lib/models/coach_proposal.dart` | Plain (non-Hive) proposal, snapshot, and reply types |
| `lib/services/coach/coach_context_builder.dart` | Training summary, context JSON, and snapshot |
| `lib/services/coach/proposal_validator.dart` | Parsing, validation, and error messages |
| `lib/services/coach/proposal_diff.dart` | Diff between the snapshot and the proposal |
| `lib/services/coach/proposal_selection.dart` | The changes the user keeps, resolved back into a proposal |
| `lib/services/coach/coach_applier.dart` | Exclusive write with rollback |
| `lib/services/coach/coach_request.dart` | The request (context, messages, retry), free of Flutter so the eval can use it |
| `lib/services/coach/coach_prompt.dart` | System prompt, response schema, and how a request becomes a Gemini conversation |
| `lib/services/coach/coach_client.dart` | `CoachClient`, the result types, and failure copy |
| `lib/services/coach/gemini_coach_client.dart` | The Gemini call: request shaping, fallback, parsing, error mapping |
| `lib/services/coach/coach_key_store.dart` | The key store (secure storage) and key checks |
| `lib/services/coach/coach_connection.dart` | The "needs a connection" probe |
| `lib/providers/coach_provider.dart` | App-session conversation, key state, and the turn loop |
| `lib/screens/coach_screen.dart`, `coach_review_screen.dart` | Chat and review |
| `lib/services/coach/coach_disclosure.dart` | Per-owner, per-version disclosure acceptance |
| `lib/widgets/coach/` | Home button, open flow, and `CoachHost` (the shell's hook), disclosure sheet, key screen and key sheet, status strip, chat entries and proposal card, review cards |
| `tool/coach_eval/` | Eval cases, runner, report, grades, and results |

There are no Hive model changes, so there's no adapter regeneration and no
backup format change. There is no server code: the app has no Edge Functions,
and `coach_usage` and its two functions in `supabase/migrations/` are history
the app no longer calls.

## Build order

1. **Pure Dart, no model:** the context builder, validator, and diff, each with
   unit tests. Then the applier, tested against real boxes with
   `hive_test_harness`, covering the stale check, rollback, and the new-split
   path.
2. **Model call:** the prompt, schema, and `GeminiCoachClient`, tested with a
   fake HTTP client (request shaping, parsing, fallback, error mapping).
3. **UI:** `CoachProvider`, the key screen, the chat, the proposal card, and the
   review screen, with widget tests that use a fake `CoachClient`.
4. **Eval:** 15–20 realistic requests with fixture histories, run against
   Flash-Lite and Flash through the app's own client (see Eval). Each model is
   scored on the validator pass rate first time, the pass rate after a retry,
   and a manual quality grade.

## Eval

`tool/coach_eval/` scores a model on 20 realistic requests (build step 4).

### Method

- **Cases** (`cases.dart`): each has a fixture split, plans, and a generated
  six-week log (`fixtures.dart`) whose trends come out as the case needs, for
  example a stalled bench. Each case also notes what a good answer looks like.
  The context comes from the real `CoachContextBuilder` with "today" fixed at
  2026-10-10. The cases cover a new program from nothing, a new split, edits,
  adding and removing plans, a stalled lift as a question and as a fix, pain
  in the shoulder and the knee, custom exercises, abbreviations, the
  five-split and ten-plan limits, two follow-ups that need the history, a
  vague request, logging, rescheduling and editing history (which the
  contract can't express), load progression, and an out-of-scope request.
- **Transport**: the model is called through the app's own `GeminiCoachClient`
  (`attempt`, so one model with no fallback), so the request is what the app
  would send. `run.dart` builds the body with the app's `CoachRequest`, fits
  the history the way `CoachProvider` does, validates with the real
  `ProposalValidator`, and retries once with `{previousOutput, errors}`. History
  is sent as compact JSON, as the app sends it. The key comes from the
  `GEMINI_API_KEY` environment variable, never a file in the repo, and the run
  spends that key's quota.
- **Not part of `flutter test` or CI.** It isn't a `_test.dart` file and it needs
  a key. Note that the context builder reaches Flutter through `ExerciseCatalog`,
  so `dart run` currently fails to compile it (`dart:ui` is unavailable); the
  eval needs a Flutter-aware runner. The runs below predate the move from the old
  server proxy to the in-app client and were not repeated.
- **Recorded per turn**: whether it passed first time and after the retry, the
  validator errors, latency around the model call, input and output tokens
  (thinking counts as output), the reply, and the diff rendered the way the
  review screen shows it. `--prompt FILE` tries a candidate system prompt
  without shipping it.
- **Results** are committed: each run's JSON and the generated
  `results/report.md` in `tool/coach_eval/results/`. The fixtures are
  synthetic, so nothing personal is in them, and the report is the evidence
  behind the model choice. The manual grades are in `grades.json`, and the
  findings are in `findings.md`.
- **Grading.** Each turn gets 0–2 on correctness, sensible loads, minimal
  change, health guidance (pain cases only), and reply clarity. The grades
  recorded on 2026-10-10 are Claude's provisional ones, for the owner to
  confirm.

Free-tier limits read in AI Studio on 2026-10-10: `gemini-3.5-flash-lite`
500 requests a day, `gemini-3.1-flash-lite` 500 a day (a separate quota),
`gemini-3.5-flash` **2** a day. Pass `--max-calls` for any
model with a small limit.

```bash
dart run tool/coach_eval/run.dart --dry-run                  # contexts only
dart run tool/coach_eval/run.dart --model gemini-3.5-flash-lite --repeat 2
dart run tool/coach_eval/run.dart --model gemini-3.5-flash \
  --cases sore_shoulder --max-calls 2                        # spend-capped
dart run tool/coach_eval/report.dart                         # re-render only
```

### Results, 2026-10-10

| Model · prompt | Pass first / after retry | Median call | Tokens in / out | Paid cost per call | Grade |
| --- | --- | --- | --- | --- | --- |
| Flash-Lite · v1 | 35/40 · 39/40 | 2.8 s | 3228 / 734 | $0.0028 | 1.60 / 2 |
| Flash · v1 | 1/2 · 1/2 (one 503) | 4.9 s | 3216 / 660 | ≈$0.0049 | 1 turn graded |
| Flash-Lite · candidate 2 | 38/40 · 40/40 | 2.3 s | 3571 / 489 | $0.0023 | 1.82 / 2 |
| Flash-Lite · v1 revision 2 (in the repo) | 38/40 · 40/40 | 2.3 s | 3571 / 465 | $0.0022 | 1.89 / 2 |
| 3.1 Flash-Lite · v1 revision 2 (fallback) | 18/20 · 20/20 | 3.1 s | 3575 / 734 | $0.0020 | 1.72 / 2 |
| Flash-Lite · v1 revision 3 (current, 21 cases) | 38/42 · 41/42 | 2.5 s | 3591 / 553 | $0.0025 | 1.86 / 2 |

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
- **Open issues:**
  - "Log today's bench at 82.5 kg" still edits a plan in 1 of 2 runs. One run
    renamed Legs to "Saturday Legs"; the other changed nothing but said it
    had.
  - High-rep work that progresses by weight reads as `stalled` (see Context
    sent to the model, Trend).
  - The free-tier fallback (`gemini-3.5-flash`, 2 a day) is nearly empty.

  The details and the exact prompt diff are in `tool/coach_eval/findings.md`.

### Before a release

- Check the two model IDs against a real key (`GET {base}/models`, or one
  message in the app). Google retires and renames Flash-Lite models, and a
  retired primary shows up as every turn falling back.
- Device checks that can't be automated: with Gboard open the input bar and send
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

- **Data goes from the phone to Google.** Plans and a training summary are sent
  under the user's own key and Google's terms. OpenGym doesn't see them and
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
- **Cost on a paid key**, at about 5k input and 1.5k output tokens per call:
  roughly $0.001 per call on 2.5 Flash-Lite ($0.10 / $0.40 per million tokens),
  $0.005 on 3.5 Flash-Lite, and $0.02 on 3.5 Flash. Prices vary widely between
  generations. The user pays; OpenGym can't cap it, and the app doesn't count
  requests.
- **A leaked key.** Anyone with the phone unlocked and the app open can open the
  Coach key sheet, but the key is never shown, only replaced or removed. The key
  is in the Keystore-backed secure storage, not in a backup. On Android, an
  auto-backup restore to a new phone brings back storage the Keystore can't
  decrypt, which the plugin resets, so the user pastes the key again.
- **Account and network.** The Coach needs a saved key and a connection. Both
  are checked before and during a request, and failures map to the copy in the
  error table. Nothing else in the app depends on the Coach.
