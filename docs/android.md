# Android apps on the same Mac

If an app also has an Android version, the runner that builds the iOS app can check, sign and upload that one too.
It needs nothing in GitHub: the JDK and SDK come from Android Studio, the upload key and the Google Play credentials
stay on the Mac.

| Workflow | What it does | iOS counterpart |
|---|---|---|
| `android-check.yml` | Unit tests + debug build on every PR | `pr-check.yml` |
| `play.yml` | Builds any branch, signs it, uploads it to a Google Play **testing** track | `testflight.yml` |

Production is refused on purpose: promote a tested build in Play Console.

## Once per Mac

1. **Android Studio** in `/Applications`, opened once so it installs the SDK (`~/Library/Android/sdk`). Jobs use its
   bundled JDK. Install the platforms and NDK versions your projects ask for; accept the licenses.
2. `scripts/ci-signing-setup.sh keychain`, if TestFlight builds don't run on this Mac yet.
3. **[gplay](https://github.com/tamtom/play-console-cli)**, for uploads: `brew install tamtom/tap/gplay`, then
   `gplay auth setup` with a Google Cloud service account. `gplay auth status` shows whether it works.

## Once per app

1. **Upload key** — in your own terminal, so the password lands in no transcript:
   ```bash
   scripts/ci-signing-setup.sh android com.example.app ~/myapp-upload.jks
   # the password is already an item in your login keychain:
   scripts/ci-signing-setup.sh android com.example.app ~/myapp-upload.jks --from-login myapp-upload-keystore
   ```
   It signs a throwaway file first, so a wrong password or alias shows up here and not in a job. The password goes into
   `ci.keychain` (jobs can't read the login keychain); the keystore stays where it is.
   Keep it out of `Desktop`, `Documents` and `Downloads`: macOS asks for permission before a background job may read
   those, and nobody sees the question.
   A project that signs its own release bundle uses `signing: project` instead and skips this.
2. **Access on Google Play** — Play Console › *Users and permissions* › the service account › *App permissions* › add the
   app with *Release apps to testing tracks*. The app must exist there, and its very first bundle has to be uploaded by
   hand in Play Console.
3. **Caller workflows** — copy [templates/android-check.yml](../templates/android-check.yml) and
   [templates/play.yml](../templates/play.yml) to the app repo's `.github/workflows/` and fill in the `__…__` parts.

Try it with **Upload** unticked first: the job builds and signs, doesn't contact Google Play, and leaves the signed
bundle in the run's artifacts for 7 days.

## Version codes

Google Play never accepts the same version code twice. `version-code` decides where it comes from:

| Value | Version code | Needs |
|---|---|---|
| `date` (default) | Today's `YYMMDD01`, counting up — the same scheme as the iOS build number | `versionCode = providers.gradleProperty("versionCode").orNull?.toInt() ?: 1` in `build.gradle.kts` |
| `next` | Highest on Google Play + 1 | the same line |
| `project` | Whatever the Gradle project says, e.g. the commit count (the whole history is checked out) | — |
| a number | That number | the same line |

Moving from small numbers to `date` is one-way: version codes can't go down again.

## Phone and TV

Several bundles matching `bundles` go into one release, e.g. `tasks: ':app:bundlePhoneRelease :app:bundleTvRelease'`.
They need different version codes, so use `version-code: project` or have the project add an offset for one of them.

## Notes

- The password goes to `jarsigner` only. Gradle, its plugins and the code under test never see it.
- `status: draft` (default) waits in Play Console until you roll it out; `completed` reaches testers right away.
- Gradle's caches (`~/.gradle`) persist between jobs like the SPM cache does.
- `android/test.sh` tests the signing and upload logic on a Mac with a throwaway key and a fake `gplay`.
