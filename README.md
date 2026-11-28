# Application Platform GitHub Actions

Reusable workflows mirroring `app-project-pipelines` for GitHub-hosted runners.

Published at `doppelt-digital/app-project-github-actions`. Customer repositories get a bootstrap `.github/workflows/ci.yml`:

```yaml
jobs:
  ci:
    uses: doppelt-digital/app-project-github-actions/.github/workflows/flutter.yml@main
    secrets: inherit
```

Layout in this folder maps to the GitHub repo:

| Here | GitHub repo |
|------|-------------|
| `workflows/*.yml` | `.github/workflows/` |
| `actions/setup-asdf/` | `.github/actions/setup-asdf/` |

macOS jobs default to `macos-15`. Expo projects can select a compatible runner and Xcode with `MAINPATH_EXPO_IOS_RUNNER` and `MAINPATH_EXPO_DEVELOPER_DIR`. Toolchains use the composite ASDF action.

## Expo native builds

Existing callers keep test-only behavior until MainPath explicitly provisions the
repository variables `MAINPATH_EXPO_ANDROID_ENABLED` and/or
`MAINPATH_EXPO_IOS_ENABLED` to `true`. Signed builds run on `main` after tests;
pull requests never receive signing jobs. Android produces a signed AAB and APK,
and iOS produces an App Store IPA. Artifacts are scoped to the source SHA.

MainPath provisions only the selected frontend's upload key and the selected
organization store connections, encrypted under the GitHub repository public
key. All managed secret names start with `MAINPATH_`; manual secrets are preserved.
Provisioning writes these secrets before enabling either native platform.

Android signing first reads the durable OpenBao slot for the organization,
project and frontend configuration, for both generated and imported keys. An
existing platform-generated key can be validated and migrated into that slot
once. Direct GitHub projects do not need a GitLab app repository. Missing keys,
temporary source errors, invalid passwords and mismatched fingerprints stop
provisioning before changing any GitHub secret or flag. Existing keys are never
silently replaced. Materialize the verified existing key through
`mp platform projects import-android-keystore` when no durable slot exists.

| Repository variable | Purpose |
| --- | --- |
| `MAINPATH_ANDROID_APP_IDENTIFIER` / `MAINPATH_IOS_APP_IDENTIFIER` | Expected package identity, checked against the effective Expo config |
| `MAINPATH_ANDROID_KEYSTORE_ALIAS` | Existing upload key alias, default `upload` |
| `MAINPATH_APP_VERSION` | Optional numeric marketing version; otherwise package.json |
| `MAINPATH_BUILD_NUMBER_OFFSET` | Optional existing-store version-code offset; each run/attempt increases it |
| `EXPO_PUBLIC_API_URL` | Public native backend address; never a credential |

An absent GitHub API URL variable must not override an application's default
with an empty string. The native action unsets blank optional values in its own
shell before npm, Expo, Gradle, CocoaPods and Xcode run; explicit nonempty values
remain available to all of those processes.

Android consumes `MAINPATH_ANDROID_KEYSTORE_BASE64` and
`MAINPATH_ANDROID_KEYSTORE_PASSWORD`. iOS consumes the selected
`MAINPATH_APP_STORE_CONNECT_KEY_ID`, `MAINPATH_APP_STORE_CONNECT_KEY_ISSUER_ID`,
`MAINPATH_APP_STORE_CONNECT_KEY`, `MAINPATH_APP_STORE_CONNECT_DEVELOPER_TEAM_ID`,
plus `MAINPATH_MATCH_GIT_URL`, `MAINPATH_MATCH_GIT_BASIC_AUTHORIZATION` and
`MAINPATH_MATCH_PASSWORD`. Match runs **readonly**: the bundle ID, certificate and
App Store provisioning profile must already exist in that team's signing repo.
Missing signing material fails explicitly; a debug-signed fallback is not used.

Store writes require an explicit workflow dispatch on `main`. The Expo caller
provides separate `publish_ios` and `publish_android` inputs; `publish_beta` is the
older combined option. Android targets its internal Play track. iOS uploads an
App Store IPA to TestFlight and waits for processing.

With `MAINPATH_STORE_AUTOMATION_ENABLED=true`, UI changes generate native
screenshots automatically. `generate_screenshots` forces a fresh capture. The
project's screenshot script renders its real native screens; Frameit adds device
frames and localized headings. Raw images, framed images and capture manifests
are retained as workflow artifacts. During `publish_ios`, framed screenshots
are uploaded to the prepared `MAINPATH_APP_VERSION`, and the build is assigned
to an internal group. `MAINPATH_TESTFLIGHT_TESTER_EMAILS` selects existing Apple
team members; group membership, build assignment and tester state are verified.
A `testflight-distribution-<commit>` artifact records the confirmed result.
These workflows do not submit public App Store review or distribute externally.

Publish `actions/expo-native/` with the workflows to the shared GitHub repo.
Its Android signing helper is a byte-for-byte copy of
`frontend-template/general/bin/inject-expo-android-signing.sh`; the regression
suite checks that both providers use the same signing injection. Source checks:

```sh
node --test github-actions/actions/expo-native/native.test.cjs
bash -n github-actions/actions/expo-native/run.sh
ruby -c github-actions/actions/expo-native/Fastfile
```

### Android capture on small hosted runners

Projects whose native screenshot script implements `SCREENSHOT_PHASE=build` and
`SCREENSHOT_PHASE=capture` can opt in with the repository variable
`MAINPATH_EXPO_ANDROID_BUILD_FIRST=true`. The workflow compiles the debug APK
before booting QEMU, then runs capture and Frameit in the same checkout. The
capture script must verify the APK belongs to the current commit and Metro port.
The build phase must not start a development server or require a running emulator.
Other projects retain the combined capture path.
