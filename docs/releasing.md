# Releasing

Maintainer notes for publishing a new Android build. Agents follow the same
rules in the *Releasing* section of [AGENTS.md](../AGENTS.md).

OpenGym updates itself. Installed copies poll the GitHub Releases API, and when
a newer build is published they offer to download and install it — no app store
involved. Publishing is a tag push and one approval; GitHub Actions does the
rest.

## Cutting a release

1. Bump `version:` in `pubspec.yaml`. **Always increment the `+build` number** —
   it becomes the Android `versionCode`, it is what the updater compares, and
   Android refuses to install an APK whose versionCode did not increase. A new
   version name with the same build number is an unpublishable release. The
   number is never reset, and the workflow can't tell that one was used before.

   ```yaml
   version: 1.0.1+2
   ```

2. Commit `pubspec.yaml` on its own, then tag with `v` + the exact pubspec
   version and push:

   ```bash
   git add pubspec.yaml && git commit -m "chore: release 1.0.1+2"
   git tag v1.0.1+2 && git push && git push origin v1.0.1+2
   ```

   Don't use `git commit -am`. It also commits the generated plugin
   registrants under `linux/`, `macos/`, and `windows/`, which pick up
   line-ending-only changes on every build. Push the tag by name, not with
   `--tags`, so stray local tags stay local.

3. Approve the release on GitHub: **Actions**, the run, **Review deployments**.
   `.github/workflows/release.yml` first checks that the tag matches pubspec
   (and fails loudly if not), then runs the tests and builds the APKs side by
   side, and waits. Nothing is signed or published until you approve, and a run
   nobody approves fails after 30 days.

There is no need to run the full test suite by hand first: CI has run it on the
pull request and on `main`, and this workflow runs it once more.

Once approved, the workflow signs the two APKs and publishes them as a GitHub
Release, which takes about a minute. The key is used only there, never on a
machine that runs Gradle or the tests. Before publishing, it checks that both carry the certificate every
release since 1.0.1 was signed with (its fingerprint is `RELEASE_CERT_SHA256` in
the workflow), the build number from pubspec, and only the processor types they
should. Installed apps pick the release up on their next check.

| File | For |
|---|---|
| `OpenGym-<tag>.apk` | Any 32- or 64-bit ARM phone. This is the one to install by hand |
| `OpenGym-<tag>-arm64.update` | The app itself, on 64-bit ARM phones. The same version at about half the size. Its name must not end in `.apk`, because versions up to 1.0.30 take the first `.apk` they find |

The run also keeps the debugging symbols, as the artifacts `symbols-universal`
and `symbols-arm64`. Read a stack trace from a release build with
`flutter symbolize -i trace.txt -d <symbols file>`.

The release body is what the in-app update dialog shows as "What's changed".
It is built from the `feat:`, `fix:`, and `perf:` commit subjects since the
previous tag, or from the tag message if you push an annotated tag
(`git tag -a`). Write it as a `- ` list of user-facing changes.

## How installed copies update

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

## One-time setup

Signing keys are not in the repository. Generate a keystore once and keep it
forever — **every** APK must be signed with the same key, or installed copies
cannot update and the only way forward is uninstall-and-reinstall, which erases
local data. The key's certificate fingerprint is pinned in
`.github/workflows/release.yml` (`RELEASE_CERT_SHA256`), so a new key also fails
there. OpenGym's key already exists, so only a fork needs a new one, and it has
to change that fingerprint too.

```bash
keytool -genkeypair -v -keystore android/app/opengym-release.jks -keyalg RSA -keysize 2048 -validity 10000 -alias opengym
```

Then create `android/key.properties` (git-ignored) so local release builds are
signed with that key. Without the file they fall back to the debug key, and an
official release can't install over such a copy:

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
read them. Don't add them as repository secrets too: every workflow could read
those without approval.

| Secret | Value |
| --- | --- |
| `KEYSTORE_BASE64` | `base64 -w0 android/app/opengym-release.jks` |
| `KEYSTORE_PASSWORD` | the keystore password |
| `KEY_ALIAS` | the key alias (`opengym` above) |
| `KEY_PASSWORD` | the key password |

`android/key.properties`, `*.jks`, and `*.keystore` are git-ignored. Never
commit them, and never paste the base64 anywhere but the secret field.

## Updating from a pre-1.0.1 hand-installed build

Builds distributed before 1.0.1 were signed with the debug key and used a
different application ID (`com.example.gymapp.offline`). Android treats the new
release as a **different app**, so it installs alongside the old one and starts
empty. Migrating once:

1. In the old app: **Settings → Export data**, and keep the file somewhere safe.
2. Install the new APK, then **Settings → Import data** and pick that file.
3. Uninstall the old app.

Do the export *first*. Uninstalling the old app deletes its local database.
