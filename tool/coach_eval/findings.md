## Findings, 2026-12-28

Written by Claude after reading every reply of the runs labelled `v2`. The turns
were read against each case's "good" note, not graded.

### Decision

**Keep `gemini-3.5-flash-lite` with `low` thinking, and `gemini-3.1-flash-lite`
as the fallback.** On the shipped prompt 34 of the 35 turns Google answered
passed first time, and the other after its retry.

- **`minimal` thinking** starts sooner (1.2 s against 2.7 s) but needed a retry in
  3 of 11 turns and judged worse: it merged a replaced lift into six sets, and
  rewrote plans for a request that should get a question first.
- **`high` thinking** took two to three times as long (9.7 s a turn, up to 17 s)
  for answers no better, so the app offers no "think longer" switch.
- **Google's 503s** hit 6 of the 44 calls of the final run, in 1 to 5 seconds
  each. The eval has no fallback; the app does. `new_from_nothing` never got
  through on the final prompt; it passed on the version just before it, whose
  run isn't kept.

### What the first draft got wrong, and what fixed it

1. **A fact taken as a request.** "I train at home now" rewrote every plan. The
   prompt now says to remember it, say what it changes, and offer.
2. **Weekday requests renamed plans** ("Saturday Legs"). The prompt now says how
   the app works: any plan can be started on any day.
3. **Suggestions nobody can use**, such as "Log my workout" or "Looks good". The
   prompt limits them to what the Coach can do, and the validator drops the
   small talk.
4. **Weights no gym can load** (104.25 lbs, a 48.5 kg press). The step up, deload
   and comeback weights are now worked out on the phone. In `progress_weights`
   and `comeback` the model used all 30 it was given exactly, and deloaded the
   stalled bench rather than raising it.
5. **One superset of four exercises** instead of two pairs. Fixed in the prompt.
6. **A stand-in lift in the middle of a workout** was once written into the plan
   for good. The prompt now asks for it in words only.
7. **A rep range that didn't hold its sets** cost a retry. The validator now
   moves the reps, or drops the range, instead of asking again.

### What a phone showed, and what fixed it

Found by using the app on a OnePlus Nord with a six-week log, after the runs
above. The final prompt was tried there and on `stalled_fix` here, and `review_by_lift`
ran just before the last wording changes (both labelled `v2-steady`). The other
cases weren't rerun: Google answered 503 to 7 of the 10 calls that hour, and those
runs aren't kept. New cases: `mid_workout_sets_left`, `mid_workout_target`,
`review_by_lift`, and a stricter `photo_program`.

1. **A date copied from the prompt.** The review example read "67.5 kg for 5
   since late November", and the Coach wrote "since late November" about a squat
   first done on Dec 22. Example replies in the prompt now hold placeholders, never a
   weight or a date that could pass for the user's.
2. **A new heaviest squat called a stall.** 85 kg for 8 and 92.5 kg for 5 give
   the same estimated 1RM, so it was told to deload. That is now `steady`, and
   each lift comes with its `earlierSet`, so a review compares two real sets.
3. **The next weight told as a lifted one** ("Up to 140 kg" on a 135 kg
   deadlift). The prompt now says those are for the next workouts.
4. **"I've reset the weight" before anything was saved.** Telling it not to
   changed nothing. Giving the reply its first words ("This lowers...", "Here
   is...") fixed it on 3.5, while 3.1, the fallback, still wrote "I have
   adjusted your plan". So the card says *Not saved yet* whatever the words are.
5. **RPE 8 on every lift of a copied program.** A line under *Photos* didn't stop
   it. The rule now sits where `rpe` is defined: only when asked for or given.
6. **Seven harmless renames listed, and the one real swap left out** when it
   copied a photo. A swap now goes in that exercise's note ("Replaces EZ Bar
   Curl"), which is on screen while reviewing, and the reply lists no names.

### Still open

- It sometimes sums up loosely. One run listed the records correctly and then
  said all of those lifts were trending upward, with the bench stalled. Charts
  come from the log, but the words are the model's.
- At the ten-plan limit it can fold two requested days into one plan. It says so.

## Findings, 2026-10-10

Written by Claude after the runs below. The grades are provisional and await
the owner's confirmation.

### Decision

**Keep `gemini-3.5-flash-lite` and adjust the prompt.** The v1 prompt on
Flash-Lite almost always produces valid output: 88% of turns pass first time
and 98% after the retry. Its weak points are judgement, and they repeat
across runs, so they come from the prompt rather than from chance:

- one set per exercise for a beginner
- a plan target edited to stand in for a logged workout
- a stalled lift made heavier
- whole plans rewritten at the split and plan limits

Candidate prompt 2 plus a validator message fix brings the mean grade from
1.60 to 1.82 out of 2, with 100% passing after the retry, fewer output tokens
(median 489 against 734), and a faster median call (2.3 s against 2.8 s).

Flash isn't worth switching to:

- **It can't be compared fairly here.** `gemini-3.5-flash` has a free-tier
  limit of 2 requests a day. Of its 2 calls today, one got a 503 and the
  other answered `split_limit` perfectly, so there is 1 graded turn. That
  isn't enough to compare, and it can't grow on the free tier.
- **It's on its way out.** `gemini-3.5-flash` is still served but no longer
  on the pricing page. The current Flash models there (3.6 and 3.8) cost
  $0.75 / $3.75 per million tokens until 2026-12-31, then $1.50 / $7.50,
  against Flash-Lite's $0.30 / $2.50.
- **It's slower.** It thinks: about 1.8 times the latency here, and up to
  1.3k output tokens on the smoke test.
- If Flash is reconsidered once billing is on, run this eval on 3.6 or 3.8
  Flash, not 3.5.

### Numbers

| Model · prompt | Pass first / after retry | Median call | Median tokens in / out | Cost per call (paid, median) | Mean grade |
| --- | --- | --- | --- | --- | --- |
| Flash-Lite · v1 (deployed) | 35/40 · 39/40 | 2.8 s | 3228 / 734 | $0.0028 | 1.60 |
| Flash · v1 | 1/2 · 1/2 (one 503) | 4.9 s | 3216 / 660 | $0.0049 at the 3.6/3.8 price | 2.00 (1 turn) |
| Flash-Lite · candidate 1 | 38/40 · 40/40 | 2.8 s | 3487 / 705 | $0.0028 | not graded |
| Flash-Lite · candidate 2 | 38/40 · 40/40 | 2.3 s | 3571 / 489 | $0.0023 | 1.82 |
| Flash-Lite · candidate 2 + validator fix, `split_limit` only | 5/8 · 8/8 | 1.6 s | 3567 / 55 | $0.0012 | 2.00 |

The p90 call time is about 4 s on Flash-Lite. The worst call took 1,980
output tokens: a whole new four-plan split, 5.3 s. Calls today: 143
Flash-Lite (of 500 a day) and 2 Flash (of 2).

### Worst failures (v1, deployed prompt)

1. **`split_limit`, 2 of 2: a destructive rewrite.** The model tried
   `new_split` at 5 of 5 splits. The validator's retry error ended with "Use
   target "active_split" instead", so the retry turned all of Push Pull Legs
   into squat, bench, and deadlift days: 15 of 16 exercises removed and 11 added in one run, and
   14 changed and 2 removed in the other. The user asked for a separate split.
   The cause is our own retry message. **Fixed in this commit**: the
   validator now asks for `"proposal": null`, and 8 of 8 reruns answered
   that way.
2. **`plan_limit`: failed after the retry** (12, then 11 plans), so the chat
   would show "the plan couldn't be used". The other run passed by
   repurposing two existing plans without being asked.
3. **`log_and_schedule`, 2 of 2:** said it can't log, then set the bench
   target to 82.5 kg "to reflect your progression". Candidate 2 still does
   this in 1 of 2 runs, so this is the main open issue.
4. **`progress_weights`, 2 of 2:** raised the stalled bench while claiming
   to bump only the lifts that were progressing. One run also gave
   bodyweight dips a 2.5 kg target.
5. **`new_from_nothing`, 2 of 2:** every exercise had one set ("1×10"). The
   model reads `sets` as a single entry.

The quality concern from step 3 (four lifts swapped across three plans for a
sore shoulder) did not come back on this fixture. Every run changed Push
only. The v1 prompt left out the "see a professional" line once in two runs;
candidate 2 always includes it.

### Other findings

- **The retry reply describes the fix, not the plan.** After a retry,
  candidate 2 answered "I have corrected the exercise name to Calf Raise",
  which is all the user would see. The proposed `retryInstruction` change
  below is untested.
- **High-rep progress reads as stalled.** In `CoachContextBuilder`, an
  exercise done for more than 12 reps uses the reps metric. So Face Pull,
  Lateral Raise, or Calf Raise at 15 reps with a rising weight show as
  `stalled`, and the model was told to deload them. A follow-up for the
  builder: use the best weight at the top rep count, or e1RM for up to 15
  reps.
- **The fallback is nearly empty on the free tier.** `COACH_FALLBACK_MODEL`
  is `gemini-3.5-flash`, so on a Flash-Lite 429 or 5xx the fallback can
  absorb only 2 calls a day for the whole project. A second Flash-Lite
  generation (`gemini-3.1-flash-lite`, which has its own quota) would be a
  better fallback during the closed test. That's a function-secret change,
  so it isn't made here.
- `COACH_GLOBAL_DAILY_LIMIT` is 450 against Flash-Lite's 500 a day, which is
  the planned 90%.

### Revision 2, deployed (later on 2026-10-10)

Candidate 2 and the `retryInstruction` line are now in the repo
(`contracts/v1.ts`, `prompt.ts`), and the eval ran against those files
directly (`v1-rev2`):

| Model | Pass first / after retry | Median call | Tokens in / out | Cost per call | Mean grade |
| --- | --- | --- | --- | --- | --- |
| `gemini-3.5-flash-lite` (primary) | 38/40 · 40/40 | 2.3 s | 3571 / 465 | $0.0022 | 1.89 |
| `gemini-3.1-flash-lite` (new fallback) | 18/20 · 20/20 | 3.1 s | 3575 / 734 | $0.0020 | 1.72 |

- **The retry fix works.** Replies after a retry now describe the plan, for
  example "I've added a core day for you".
- **Fixed on both runs:** the split limit, the plan limit, and the vague
  request.
- **Still open:** logging and rescheduling. Run 1 raised the bench and
  renamed Legs to "Saturday Legs". Run 2 changed nothing, but its reply
  claims it updated the bench. The review screen shows any such change
  before it's applied, so the harm is limited. It needs a further prompt
  pass, or a rule in the validator.
- **The fallback model is weaker.** `gemini-3.1-flash-lite` always produced
  valid output, but its judgement is worse:
  - `remove_day`: rewrote the whole split into full-body days
  - `new_split`: ignored the history and set every weight to 0
  - `vague`: deloaded three lifts instead of asking

  It only answers when the primary fails, and the user reviews every
  proposal, so the owner approved it as the fallback. The status strip
  names the model that answered.

### Revision 3, deployed (`coach` version 5)

On the device, an account at 5 splits got "you're at the maximum of 5
splits" in reply to a squat question. Revision 3 applies the split rule
only when a new split is requested, and adds "Never mention the split
limit unless the user asked for a new split". A new eval case,
`limit_unrelated`, covers it: 2 of 2 runs answered about the squat only.

The full set (21 cases ×2): 38/42 pass first time, 41/42 after the retry,
mean grade 1.86 (revision 2: 1.89, within run-to-run noise).

The one failure was `plan_limit`: the retry error said only "keep between 1
and 10", and the model added one plan too many again. The validator now
gives the exact room left ("It has 9 now, so add at most 1 new plan, and
say in the reply what didn't fit"). That's an app change, so it ships with
the next release. With it, 4 of 4 reruns passed (`v1-rev3-planfix`).

### Server change (revision 2, deployed 2026-10-10 as `coach` version 4; revision 3 above is version 5)

The schema and response shape don't change, so this stays **contract v1**:
ship the new prompt and the validator fix together. (When this was written the
prompt lived in a server function, so it could be redeployed without an app
release; it now ships in the app.)

`lib/services/coach/coach_prompt.dart`, `kCoachSystemPrompt`, moved from the
old server code (the full text of candidate 2 is
in `tool/coach_eval/prompts/v1_candidate2.txt`):

```diff
-  - "target": ... Use "new_split" only when the user asks for a separate program or split, and only if splitCount is below maxSplits.
+  - "target": ... Use "new_split" only when the user asks for a separate program or split, and only if splitCount is below maxSplits. Compare the two numbers: only when splitCount is equal to maxSplits (for example 5 of 5) is there no room. Then don't create a split and don't rewrite the active one: use "proposal": null, say they need to delete a split first, and offer to change the active split instead. When splitCount is below maxSplits, create the split they asked for.
-  - Each exercise: "name", "sets" (1 to 10 sets of {"reps": 1-100, "kg": 0-500}, a multiple of 0.25), "note" ...
+  - Each exercise: "name", "sets" (one entry per set, so 3 sets of 10 is three {"reps": 10, "kg": ...} entries; 1 to 10 sets; "reps" 1-100; "kg" 0-500, a multiple of 0.25). Use 2 to 4 sets per exercise unless the user asks otherwise, "note" ...
-  ... the active split must keep 1 to 10 plans.
+  ... the active split must keep 1 to 10 plans. Count before you answer: the plans already in "plans", plus the ones you add, minus the ones you remove, must be 10 or fewer. If a request doesn't fit, do the part that fits and say what didn't; never rename or repurpose a plan the user didn't mention to make room.
+- Change only what the request needs. Leave plans, exercises, and targets the user didn't ask about exactly as they are. For a vague request such as "improve my program", answer with "proposal": null and ask one short question about their goal; don't change targets across their plans.
-- You can only change plans: ... If asked, say so in the reply.
+- You can only change plans: ... If asked, say so in the reply, and never change a plan's targets to stand in for a logged workout. For example, "I did squats 5x5 at 100 kg today" gets "proposal": null and a reply saying to log it from the workout screen.
-- If the user mentions pain or an injury, avoid the movements that hurt, offer substitutions and lighter loading, and suggest seeing a qualified professional ...
+- If the user mentions pain or an injury, avoid the movements that hurt, offer substitutions and lighter loading, and in the reply always suggest seeing a qualified professional ...
-- Keep progression conservative: ... When a lift has stalled or is declining, suggest a deload ...
+- Keep progression conservative: ... Before changing a weight, read that exercise's "trend" in "exercises". Raise a target only when it is "improving". When a lift has stalled or is declining, never raise it; suggest a deload ...
```

`lib/services/coach/coach_prompt.dart`, `coachRetryInstruction` (not covered by
the eval yet):

```diff
     "",
     'Answer again with the whole corrected JSON object: {"reply", "proposal"}.',
+    'Write "reply" for the user about the plan, as if answering for the first time; don\'t mention these problems.',
   ].join("\n");
```

The examples in the prompt deliberately don't use the eval's own wording ("I
did squats…", "improve my program"), so the eval isn't graded against
phrases it was taught. Before shipping, rerun candidate 2 with the
`coachRetryInstruction` change on Flash-Lite (about 45 calls).
