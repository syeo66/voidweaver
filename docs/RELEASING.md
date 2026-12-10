# Releasing

Pushing a version tag makes CI publish a GitHub release with the APK.

```bash
make deploy             # = deploy-patch; or deploy-minor, deploy-major (runs tool/release.sh)
tool/release.sh 1.3.0-beta.1   # an explicit version
```

Write what users will notice under `## Unreleased` in [`CHANGELOG.md`](../CHANGELOG.md) as you make a change, and commit it with the change. A release needs that section: `tool/release.sh` asks (before its checks) whether to go on without notes if it's empty, and the working tree must be clean, so the notes are committed first. The release commit moves the section under `## X.Y.Z - date` (`tool/changelog.sh`, which CI uses to read it back); a release made without notes gets that heading too, with "Nothing to notice." under it, so the changelog has no gaps. Beta and final releases each consume the section, so write the final's own notes after a beta, or release it without them.

It bumps `version:` in `pubspec.yaml`, commits "release vX.Y.Z", tags it, and after a confirmation pushes `main` and the tag (`--dry-run` only prints the new version). It refuses to run off `main`, with uncommitted changes, or if the tag exists. Pushing goes to all of `origin`'s push URLs; only GitHub runs the workflow. Wait for CI on the pushed commit if you want the checks before the tag; otherwise the tag's own run does them before publishing.

Before the bump it regenerates the mocks (`dart run build_runner build`) and stops if that changes a file (stale mocks, or a `pubspec.lock` rewritten by `pub get`): CI's test job fails on stale mocks, and as the push of the release commit skips CI, only the tag's run would notice. The regenerated files are left in the tree to commit. Then it runs the integration tests (`flutter test integration_test`), which CI doesn't run for a release, on the first running Android emulator, and stops if they fail or change a file (a `pubspec.lock` rewritten by `pub get` would end up in the release commit). Only on an emulator: the tests reinstall the app and clear its data, which on a phone would remove the login and the cache. Without an emulator, the nightly workflow's integration tests count instead: if the newest completed nightly run on exactly this commit (`gh run list --workflow nightly.yml --commit`) has a passed `integration-test` job, it goes on. In any other case (no such run, the job failed or was skipped, `gh` missing or not logged in) it says why and asks whether to release without them; anything but `y` stops. To get a run for the commit, push it and start one: `gh workflow run nightly.yml`. It needs `jq` to read `flutter devices`.

Then the release-build checks (`tool/emulator_check.sh --fake-server --build`, see [ANDROID.md](ANDROID.md#checking-the-media-session-notification-and-bluetooth-controls)): media session, notification, media keys and resumption of the R8-shrunk APK, which the integration tests don't cover (they use a debug build). On the same emulator (`ANDROID_SERIAL`), against the fake server, so no login is needed; they clear the app's data too and take a few minutes for the build. A failed check stops the release; if the script can't run there (an emulator without arm64 or x86_64, the fake server didn't start), it asks whether to go on without them. Without an emulator, a passed `release-build-check` job in the newest completed nightly run on the commit counts instead, looked up like the integration tests above. Without one either, it asks only if something they cover changed since the last tag (or there is no tag): `android/`, `packages/voidweaver_player/`, `pubspec.lock` (the plugins), `.flutter-version` or `tool/build_release_apk.sh`; otherwise it says it skipped them.

After a larger change to playback (like a rewrite of the player's worker), release a beta first and use it for a few days: `tool/release.sh 1.3.0-beta.1`, then `tool/release.sh 1.3.0` for the final version. Give that one explicitly: `patch` from `1.3.0-beta.1` drops the suffix and bumps, which makes `1.3.1`.

The `release` job in `.github/workflows/flutter.yml` runs after tests and the release build passed. The integration tests run nightly instead (`.github/workflows/nightly.yml`, see [test/README.md](../test/README.md#nightly-checks)), not for a release. The job then:

- fails if the tag differs from the `version:` in `pubspec.yaml`,
- fails if the APK is signed with the debug key (`tool/check_apk_signature.sh`),
- creates the release with the `CHANGELOG.md` section of that version on top of generated notes (from the commits and PRs since the last tag), `voidweaver-v1.2.0.apk` and its `.sha256`. A version with a suffix (`1.2.0-beta.1`) is marked as a prerelease.

## Signing key (one time)

An installed app only updates to an APK signed with the same key, so releases need a stable key. Without one, CI signs with a debug key that is different on every run, and the release job refuses to publish.

```bash
# keytool comes with a JDK; Android Studio's is at
# "/Applications/Android Studio.app/Contents/jbr/Contents/Home/bin/keytool"
mkdir -p ~/.android-keys
keytool -genkeypair -v -keystore ~/.android-keys/voidweaver-release.jks -alias voidweaver \
  -keyalg RSA -keysize 4096 -validity 10000
base64 < ~/.android-keys/voidweaver-release.jks | gh secret set RELEASE_KEYSTORE_BASE64
gh secret set RELEASE_KEYSTORE_PASSWORD
gh secret set RELEASE_KEY_ALIAS          # voidweaver
gh secret set RELEASE_KEY_PASSWORD
```

Keep the `.jks` and its passwords somewhere safe outside the repository, as above (`*.jks` is also git-ignored). If the key is lost, installed copies can't be updated; users have to uninstall first, which clears their login and cache.

`android/app/build.gradle.kts` reads the key from `VOIDWEAVER_KEYSTORE_FILE`, `VOIDWEAVER_KEYSTORE_PASSWORD`, `VOIDWEAVER_KEY_ALIAS` and `VOIDWEAVER_KEY_PASSWORD`. To sign a release locally, export them before `tool/build_release_apk.sh`; without them the build is debug-signed, which is fine for local checks. Secrets aren't available to pull requests from forks, so those builds are debug-signed too.
