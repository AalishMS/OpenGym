# Online support verification

The production app offers Supabase authentication, or *Continue without
account* for use on one device, and keeps Hive as its local runtime store. The
sync architecture, security invariants and account handover are described in
[DESIGN.md](../DESIGN.md).

Deployment checks that require live accounts remain manual:

- In Supabase Auth URL Configuration, set the site URL to
  `https://open-gym-product-page.vercel.app/app/` and allow redirects for
  `https://open-gym-product-page.vercel.app/app/**` and
  `http://localhost:8080/**`. Keep only addresses in use.
- Also allow `io.opengym.app://reset-password/` for Android/iOS password
  recovery. Both platforms register this callback; Supabase's `app_links`
  handler exchanges the recovery link using the SDK's existing PKCE flow.
- With a real account, verify sign-up/sign-in on the deployed site, cross-device
  sync with mobile, and an offline reload after the site has been cached.
- Deploy the recovery UI before checking the desktop Forgot password action:
  it opens `https://open-gym-product-page.vercel.app/app/` in the browser, where
  the request is made with *Forgot password?*. The email request and reset link
  must use that same browser, so its PKCE verifier is available. Mobile requests
  must open their email link on the same installation that requested it. Open it
  within 5 minutes of the request (`SupabaseService.emailLinkMinutes`): the
  email link itself lasts an hour, but the server refuses the app's exchange
  after that. The app says so when it sends the email and when a link fails.
- Check password recovery with a real account on web and Android/iOS, including
  an app cold start, cancellation, an expired/reused link, a service failure,
  and the new password's sign-in. Confirm that the configured password policy
  is enforced by Supabase. The client asks for at least eight characters
  (`kMinNewPasswordLength`) when an account is created or a password is reset;
  signing in takes any password, so shorter ones set earlier keep working.

Mock-server tests cover field validation/focus, reset request/redirect, guarded
submission, failure/result announcements, password confirmation/update, and
keeping recovery visible through subsequent auth events. They do not verify
the deployment's redirect allowlist, email delivery, or device link handling.

The values embedded in `SupabaseService` are publishable client configuration,
not service-role credentials. Row-level security is the security boundary.

## Accounts and local-only use

Host tests cover the handover with a mocked auth server and an unreachable
database. On a real installation and test accounts, check:

- A fresh install in airplane mode: *Continue without account* opens the app,
  a plan and a workout can be logged, splits can be created, renamed, switched
  and deleted, a ready-made program installs, and a restart (still offline)
  opens the app again without the login screen. Online, with a key saved, the
  Coach answers and a proposal can be reviewed and applied.
- From that local-only use, sign in to an account that already has plans and
  history on the server. After the first sync, both the account's data and the
  device's data are present, the local active split is active, and the Coach
  key saved without an account works without pasting it again; a local split
  named like an existing one is renamed *My Split (2)*. With local splits that
  don't fit (an account at four splits, three local ones): all three appear on
  the device, the account row says *Your account allows 5 splits. Delete one
  to sync <name>.*, Manage splits marks that split, everything else syncs, and
  deleting a split lets the next sync upload it with its plans and workouts.
  A split deleted in local-only use before signing in never reaches the
  server.
- Open a password-reset link while in local-only use, then cancel the reset:
  the app returns to local-only use and no local plan reached the account.
- Sign out with everything synced: the device's Hive boxes and
  `training-*-<account>.json` files no longer hold the account's data, and
  the Coach asks for a key again after signing back in, with no past chats and
  an empty *About you*.
- Log a workout offline, then sign out: the warning names it, *Try again*
  fails while offline, and *Sign out anyway* leaves a
  `training-set-aside-<account>.json` file. Sign in with another account and
  confirm none of it appears; sign in again with the first account, reconnect,
  and confirm the workout reaches the server and the file is gone.


## Training-block compatibility

The training-block SQL is covered by the server tests in
[`supabase/tests/training_blocks/`](../supabase/tests/training_blocks/README.md),
which run against a local PostgreSQL and PostgREST. The browser's recovery
storage and Android's timer notification have their own tests, which neither CI
nor a plain `flutter test` runs. Set `CHROME_EXECUTABLE` if Chrome isn't found;
the first Android command creates `gradlew`:

```bash
flutter test --platform chrome test/training_recovery_web_test.dart
flutter build apk --config-only
(cd android && ./gradlew :app:testDebugUnitTest)
```

The checks below need a live project, real accounts or a device, so they stay
manual:

- Apply the additive training-block migration through the release workflow.
  Verify the API pre-request guard is configured for every exposed workout and
  preference table; nullable columns alone do not protect an activated account.
- Verify authenticated table grants and owner/split RLS/foreign keys against the
  target project's actual Data API configuration. Publishable keys do not bypass
  those controls.
- With isolated accounts, check unactivated legacy reads/writes, then successful
  local safety backup/preparation followed by activation with the capable client.
  Confirm old reads, upserts, deletes and preference writes receive upgrade-required
  errors after activation, including an old request queued across activation.
- On two actual installations, check offline independent workout completion,
  same-number weeks in different blocks, duplicate log access, competing appends,
  late legacy upgrade and matching-week initialization. Check account switch,
  interrupted import/restart, dismissed boundary choices, exact nonactive timer
  resume and Finish confirmation behind sheets/autosaves.
- Check Android cold restart and notification pause/resume/Finish on a device,
  including old persisted notification snapshots. Profile the large-data fixture
  on the project's Android device for frame spikes. These checks are pending by
  user choice; host widget timings and native JVM tests do not replace them.
- Establish full browser workout interaction separately. Web compilation/hot
  restart and targeted real-Chrome storage/recovery/export tests pass; these do
  not certify end-to-end workout interaction.

Activation is an irreversible per-account writer boundary. After activation,
use forward fixes or stop new activations; do not downgrade data to an old
client. Deployment, release, tags and version bumps require separate authorization.

## Exercise identity (schema 3)

Before releasing the exercise identity client, apply
`20261105120000_exercise_identity_catalog.sql` and verify the existing
`training_internal.guard_training_schema` pre-request hook is active in the
production Data API. Migration installation alone must leave existing account
capabilities unchanged.

With isolated test accounts, verify that a schema 3 sync activates only its own
account and that schema 2 reads and writes for that upgraded account return
`PT426`. Accounts which have not upgraded must retain their prior behavior.
Anonymous catalog reads/writes must fail, and one account must not read or
update another account's `exercise_definitions` rows, even with a known ID.

Create a custom exercise on one device, sync, and find it in the picker on a
second device and in another split of the same account. Merge its duplicate
name into the intended movement, then sync both devices in each order. Exercise
statistics and previous sets should combine, all sets and historical names
should remain, and a stale unmerged definition must not reverse the merge.
Repeat while the duplicate has a newer rename timestamp than the merge.

Export and restore format 6, including a merged custom exercise. Restore an
older unmerged same-account backup and confirm the saved redirect survives.
Restore into a different test account and confirm custom IDs and all their
references move together. Switch accounts on a shared device and confirm the
previous account's custom exercise names are absent. Log once more offline,
restart, and confirm that its identity and history remain available.


For interrupted catalog delivery, stop the originating device's upload after a
custom source redirect is accepted but before its custom target is published.
Let a second device receive that prefix, then restart it offline. Local
preparation and Retry must succeed; the last known source/target in the chain
must remain selectable and all its sets must remain available. Publish the
missing target and reconnect the receiving device: its existing logs must now
resolve to that target without rewriting their saved exercise IDs or names.

For same-account restore, export a backup before a custom exercise is merged,
then merge it and extend the live block beyond the backup's duration. Restore
the shorter backup. Training graph IDs should change as required by structural
recovery, while the custom exercise ID and saved merge remain intact and its
strength history stays combined. Repeat with a deleted session and an added
lazy week omitted by the backup.

## Settings inside exercises (schema 5)

The order matters. Deploy the web app that sends schema 5 first (it works
against the server as it is), then apply
`20261222130000_nested_exercise_settings_gate.sql`, then release the app.
Applied last, the migration would leave updated phones at schema 4, where an
older phone can still erase the settings; a web app left at 4 would be refused
by every account an updated phone has synced.

With isolated test accounts on two phones, one updated and one on 1.0.29, sync
both, then give a plan a superset and a progression rule on the updated phone
and sync it. The older phone must report that it needs an update and upload
nothing. Rename the plan in the web app: the superset and the rule must still be
there on the updated phone. Then update the older phone and sync: it must show
them before anything is edited on it.
