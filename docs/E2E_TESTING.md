# FetchFlow E2E & Release-Safety Testing

This document describes FetchFlow's automated test tiers, the stable UI test
contract, the launch/test hooks, how to reproduce each tier locally, and where
CI uploads failure artifacts. It complements
[RELEASE_CHECKLIST.md](RELEASE_CHECKLIST.md), which lists the checks that remain
manual-only.

## Test Tiers

| Tier | Trigger | Workflow / jobs | What runs | Required? |
| --- | --- | --- | --- | --- |
| **Required PR gate** | `pull_request`, `push` to `main`, `merge_group`, `workflow_dispatch` | `.github/workflows/ci.yml` — `ci-gate` needs `lint`, `build-and-test`, and `ui-e2e` | `lint`: actionlint, `yamllint --strict`, zizmor, Python/workflow contract tests, `bash -n`, shellcheck, plist/XML/JSON validation, SwiftLint ratchet. `build-and-test`: appcast signature test, `./scripts/ci.sh` (clean Debug + Release builds, `verify-bundle.sh`, `release-dry-run.sh` including packaged Release launch smoke, `FetchFlowTests`, warning ratchet). `ui-e2e`: full Debug `FetchFlowUITests` suite, Release-configuration real-app smoke (`testReleaseConfigurationRealAppLaunchUI`), and required Release local-loopback transfer E2E (`./scripts/e2e-local-transfer.sh`). | Yes — `ci-gate` fails if any of the three jobs fail |
| **Nightly / manual monitoring** | Daily schedule (`0 6 * * *` UTC) and `workflow_dispatch` | `.github/workflows/ui-smoke.yml` — `Transfer E2E Monitor` with job `local-transfer-e2e` | Runs `./scripts/e2e-local-transfer.sh` against the real online app engine on a local loopback tracker/seeder and uploads failure evidence. The same transfer test is already required in `ci-gate` and `release.yml`; this monitor avoids running a duplicate Debug UI suite. | No — scheduled monitoring, not a PR check; failures still require triage |
| **Release workflow gate** | `v*` tag push or `workflow_dispatch` with a tag | `.github/workflows/release.yml` — `build-and-release` (`environment: release`, maintainer approval) | `./scripts/test.sh`, `./scripts/e2e-local-transfer.sh`, unsigned Release app build, and `./scripts/release-dry-run.sh "build/DerivedData/Build/Products/Release/FetchFlow.app"`. The dry-run validates bundle/entitlements, builds and mounts the DMG, builds the Sparkle ZIP, extracts it, verifies the code seal, and runs `scripts/release-smoke.sh` on the extracted app before `Generate signed Sparkle appcast` and `Create Draft GitHub Release`. | Yes — failure stops the release before signing and draft creation |
| **Disposable release rehearsal** | Manual `workflow_dispatch` only | `.github/workflows/release-rehearsal.yml` | Builds/signs/packages a rehearsal bundle with a throwaway Ed25519 key. No production `release` environment or `SPARKLE_PRIVATE_KEY` is used. Draft release + attestation rehearsal is allowed only in a disposable non-production repository with `sandbox_draft=true`. | No — manual, non-production only |
| **Manual-only pre-release checks** | Before tagging/publishing a release | [RELEASE_CHECKLIST.md](RELEASE_CHECKLIST.md) | Gatekeeper "Open Anyway", sandbox/security-scoped bookmarks, Show in Finder, QuickLook, Local Network privacy prompt, VPN routing + kill-switch leak check, battery/Eco mode, sleep assertions, notifications, and a real Sparkle upgrade from the previous published version. | Manual — not automatable headlessly |

Required PR UI coverage (`ui-e2e` in `ci.yml`) currently runs these Debug UI
tests from `Tests/FetchFlowUITests/LaunchSmokeTests.swift`:

- `testAppLaunchesShowsMainWindowAndTerminates`
- `testToolbarAndAddTorrentSheetCancelAndInvalidMagnetValidation`
- `testAddValidMagnetShowsRowAndPauseResumeRemoveFlows`
- `testFilterMenuInteraction`
- `testSettingsTabsAndPersistedToggleAcrossRelaunch`
- `testCheckForUpdatesMenuItemExistsAndIsDisabledInUITestMode`

The two Release-only tests throw `XCTSkip` under `#if DEBUG` (so they are
skipped in the Debug UI suite) and execute only in the Release branch:

- `testReleaseConfigurationRealAppLaunchUI` — runs in the `ui-e2e` job with
  `-configuration Release` and `-only-testing`; the release workflow's packaged
  launch smoke is covered separately by `scripts/release-dry-run.sh` /
  `scripts/release-smoke.sh`.
- `testLocalLoopbackTorrentTransferE2E` — runs via
  `./scripts/e2e-local-transfer.sh` in the required `ui-e2e` PR gate, the
  release workflow gate, and the scheduled `local-transfer-e2e` monitor.

## Accessibility Identifier Contract

XCUITests locate controls by stable, inert accessibility identifiers. Do not
rename or remove these identifiers without updating
`Tests/FetchFlowUITests/LaunchSmokeTests.swift`,
`Tests/E2E/local_transfer_helper.py` (where relevant), the contract tests in
`scripts/tests/test_workflows.py`, and this document.

| Surface | Source file | Stable identifier / prefix |
| --- | --- | --- |
| Settings window | `FetchFlow/SettingsWindowController.swift` | `settingsWindow` (window identifier) |
| Main window & toolbar | `FetchFlow/ContentView.swift` | `addTorrentButton`, `playPauseButton`, `deleteSelectedButton`, `detailsButton`, `filterMenu`, `dismissWarningButton` |
| Torrent list | `FetchFlow/FileList.swift` | `selectAllTorrentsToggle`, `dropZoneLabel`, `torrentCheckbox-<infoHash>`, `torrentName-<infoHash>`, `torrentStatus-<infoHash>` |
| Add Torrent sheet | `FetchFlow/AddTorrentSheet.swift` | `addSourcePicker`, `magnetField`, `pasteMagnetButton`, `browseTorrentFileButton`, `chooseDestinationButton`, `addTorrentErrorLabel`, `cancelAddTorrentButton`, `submitAddTorrentButton` |
| Settings tabs & controls | `FetchFlow/SettingsView.swift` | `settingsTab-<general\|bandwidth\|network\|about>`, `chooseFolderButton`, `useDefaultFolderButton`, `autoStartDownloadsToggle`, `notifyOnCompletionToggle`, `autoCheckUpdatesToggle`, `installedVersionLabel`, `checkNowButton`, `limitDownloadRateToggle`, `limitUploadRateToggle`, `maxActiveTorrentsStepper`, `networkInterfacePicker`, `killSwitchToggle`, `autoEcoOnBatteryToggle`, `aboutVersionLabel` |
| Torrent inspector | `FetchFlow/TorrentInspectorView.swift` | `inspectorTab-<GENERAL\|PROGRESS\|FILES\|CONNECTIONS>`, `inspectorCloseButton` |

Guidelines:

- Identifiers are metadata only and must not change app behavior.
- Per-torrent elements use the torrent's info hash suffix so tests do not rely
  on row order.
- Tab identifiers use the enum raw values (`SettingsTab` / `InspectorTab`).
- Every Settings `@AppStorage` property must honor `EngineSettings.userDefaults`
  so the UI test defaults suite stays isolated; the workflow contract tests
  enforce that no unisolated `@AppStorage("...")` is added to `SettingsView.swift`.

## Launch & Test Hook Contract

`LaunchTestConfiguration.resolve(environment:arguments:)` in
`FetchFlow/FetchFlowApp.swift` returns `nil` for a normal app launch. Test hooks
are off unless the process is an XCTest host (`XCTestConfigurationFilePath`), is
launched with `-FetchFlowUITestMode`, or sets
`FETCHFLOW_E2E_STORAGE_ISOLATION=1`. With no hooks, the app uses the normal
production `TorrentManager()` and Application Support storage.

| Hook | Kind | Effect |
| --- | --- | --- |
| `-FetchFlowUITestMode` | Launch argument | Activates isolated test configuration with the **offline test engine** (`offlineMode: true`, no network interface resolver, no system notification observer). Uses an ephemeral defaults suite (`com.ios.FetchFlow.test-host.<pid>`) and ephemeral support directory unless explicitly overridden, resets defaults when no explicit suite is set, and forces battery state off. Also disables **Check for Updates** in the menu (`UpdaterViewModel`). This is the mode used by the Debug UI suite. |
| `FETCHFLOW_TEST_DEFAULTS_SUITE` | Environment | Selects an explicit isolated `UserDefaults` suite for `EngineSettings.userDefaults`. When set explicitly, defaults are not reset (`resetsDefaults == false`). Requires one of the activation conditions above to take effect. |
| `FETCHFLOW_SUPPORT_DIR` | Environment | Overrides the support/resume directory. Honored by `LaunchTestConfiguration` and also read directly by `TorrentWrapper` (even without test mode), which allows `release-smoke.sh` to launch the real app without touching Application Support. Because the app is sandboxed, the path must be writable under its entitlements: smoke/E2E scripts create it under `~/Downloads`. |
| `FETCHFLOW_E2E_STORAGE_ISOLATION=1` | Environment | Activates isolated defaults/support paths while keeping the **real online engine** (`usesOfflineEngine == false`, real network interface resolver and notification observer). Does not require `-FetchFlowUITestMode`; the local-transfer XCUITest uses this to test real libtorrent transfers. Also disables Sparkle automatic update checks (`UpdaterViewModel`) so the loopback fixture makes no external network requests. |
| `FETCHFLOW_E2E_DOWNLOAD_DIR` | Environment | Only honored when the real engine is used (i.e. with `FETCHFLOW_E2E_STORAGE_ISOLATION=1`). Points the custom download directory at the E2E session directory and clears the bookmark override. The launch fixture also disables DHT, LSD, UPnP, and completion notifications in the isolated defaults so the local-loopback test is deterministic. It does not modify normal user settings. |

Additional contract notes:

- Test and smoke paths are non-production: `ci.yml`, `ui-smoke.yml`,
  `release-rehearsal.yml`, `scripts/release-dry-run.sh`,
  `scripts/release-smoke.sh`, `scripts/e2e-local-transfer.sh`,
  `scripts/test.sh`, and `scripts/ci.sh` do not reference `SPARKLE_PRIVATE_KEY`,
  `.sparkle`, or the production `release` environment. Do not add production
  secrets or signing behavior to PR, nightly, smoke, or rehearsal paths.
- `scripts/release-smoke.sh` launches the real app binary with only
  `FETCHFLOW_SUPPORT_DIR` isolated (in a temporary `~/Downloads/FetchFlowSmoke.*`
  directory so the sandboxed app can write it). It intentionally does **not**
  pass `-FetchFlowUITestMode` or any other test hook, so the packaged app runs
  its normal engine and updater path. It verifies the process stays alive and
  presents a main window via `CGWindowListCopyWindowInfo`.
- `testReleaseConfigurationRealAppLaunchUI` reads the optional
  `build/ci/release-ui-support.txt` path created by the `ci.yml` `ui-e2e` step
  (a temporary `~/Downloads/FetchFlowReleaseUI.*` directory); without that file
  it falls back to the runner temp support directory. Both smoke paths
  intentionally use the real `UserDefaults.standard`, so on a developer Mac run
  them against a disposable state (or in CI) to avoid touching real saved
  downloads.
- Release-only tests use a `#if DEBUG` branch that throws `XCTSkip`, and their
  real assertions live in the `#else` (Release) branch. Keep them this way so
  the Debug PR suite stays fast and they only run in Release configurations.
- Unit tests in `Tests/FetchFlowTests/AppWindowSmokeTests.swift` cover
  `LaunchTestConfiguration` (disabled for normal launch, ephemeral isolation,
  explicit overrides, blank-value fallbacks, test host, and real-engine E2E
  isolation).

## Running Tests Locally

Prerequisites: macOS on arm64, Xcode 26.x selected (`DEVELOPER_DIR` or
`xcode-select`), and the vendored dependencies present under `Libraries/`.

### Python / Contract / Shell Checks

```bash
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s scripts/tests -p 'test_*.py' -v
bash -n scripts/*.sh
shellcheck -S warning scripts/*.sh
```

### Unit & Integration Tests

```bash
./scripts/test.sh
```

Runs the `FetchFlow` scheme with `-only-testing:FetchFlowTests` and writes
`build/ci/build-TestUnit.log` and `build/ci/TestUnit.xcresult`. The CI
`build-and-test` job also runs `./scripts/ci.sh`, which performs clean Debug and
Release builds, bundle verification, `release-dry-run.sh`, and the warning
ratchet.

### Debug UI Suite (matches the `ui-e2e` job)

```bash
mkdir -p build/ci
rm -rf build/ci/UITest.xcresult
set -o pipefail
xcodebuild test \
  -project FetchFlow.xcodeproj \
  -scheme FetchFlowUITests \
  -destination 'platform=macOS' \
  -derivedDataPath build/ci/DerivedData-UITests \
  -resultBundlePath build/ci/UITest.xcresult \
  ARCHS=arm64 \
  ONLY_ACTIVE_ARCH=YES \
  CODE_SIGN_IDENTITY="-" \
  CODE_SIGN_STYLE="Manual" 2>&1 | tee build/ci/build-UITest.log
```

This runs the full Debug UI suite; the two Release-only tests are skipped with
`XCTSkip`. Writes `build/ci/build-UITest.log` and
`build/ci/UITest.xcresult`. The `ui-e2e` CI job also runs the Release-config
UI smoke and required local-transfer E2E.

### Release-Configuration Real-App UI Smoke

```bash
mkdir -p build/ci "${HOME}/Downloads"
rm -rf build/ci/UITest-Release.xcresult
SUPPORT_ROOT="$(mktemp -d "${HOME}/Downloads/FetchFlowReleaseUI.XXXXXX")"
trap 'rm -rf "$SUPPORT_ROOT"' EXIT
printf '%s\n' "$SUPPORT_ROOT" > build/ci/release-ui-support.txt
set -o pipefail
xcodebuild test \
  -project FetchFlow.xcodeproj \
  -scheme FetchFlowUITests \
  -configuration Release \
  -destination 'platform=macOS' \
  -derivedDataPath build/ci/DerivedData-UITests-Release \
  -resultBundlePath build/ci/UITest-Release.xcresult \
  -only-testing:FetchFlowUITests/LaunchSmokeTests/testReleaseConfigurationRealAppLaunchUI \
  ARCHS=arm64 \
  ONLY_ACTIVE_ARCH=YES \
  CODE_SIGN_IDENTITY="-" \
  CODE_SIGN_STYLE="Manual" 2>&1 | tee build/ci/build-UITest-Release.log
```

Writes `build/ci/build-UITest-Release.log` and
`build/ci/UITest-Release.xcresult`. The script-created `~/Downloads` directory
lets the sandboxed app actually use the support-directory override; the step
removes it on exit.

### Packaged Release Launch Smoke

```bash
# Full packaging dry-run (DMG + ZIP + extracted-app launch smoke).
# If no app path is given, the script builds a Release app first.
./scripts/release-dry-run.sh build/ci/DerivedData-Release/Build/Products/Release/FetchFlow.app

# Launch smoke only against an already-built/packaged app.
./scripts/release-smoke.sh build/ci/DerivedData-Release/Build/Products/Release/FetchFlow.app
```

`release-smoke.sh` creates a temporary support directory under
`~/Downloads/FetchFlowSmoke.XXXXXX`, launches the app binary with only
`FETCHFLOW_SUPPORT_DIR` set, waits for a main window, confirms the process is
still alive, then terminates it and cleans up. The `~/Downloads` location is
required because the app is sandboxed and has the Downloads read-write
entitlement; the smoke path still uses the real app's standard `UserDefaults`.

### Local-Transfer E2E (required in PR/release gates, also scheduled monitor)

```bash
./scripts/e2e-local-transfer.sh
```

This compiles `Tests/E2E/local_seeder.cpp` into `build/e2e/local_seeder`, starts
`Tests/E2E/local_transfer_helper.py` (local HTTP tracker + seeder on
`127.0.0.1`), and runs the Release-only
`testLocalLoopbackTorrentTransferE2E`. It writes
`build/ci/build-UITest-LocalTransfer.log` and
`build/ci/UITest-LocalTransfer.xcresult`. The script uses a temporary session
under `~/Downloads/FetchFlowE2E.XXXXXX` and cleans up the helper processes and
session directory on exit. Like all macOS XCUITests it drives the real foreground
app with synthesized input, so run it on a dedicated CI runner or an otherwise
idle desktop; it is not a background/headless test.

## Failure Artifacts

All failure artifacts are uploaded with `if: failure()`, retained for 7 days,
and ignore missing files (`if-no-files-found: ignore`).

| Artifact name | Workflow / job | Files |
| --- | --- | --- |
| `fetchflow-ci-failure-<run_id>` | `.github/workflows/ci.yml` — `build-and-test` | `build/ci/build-Debug.log`, `build/ci/build-Release.log`, `build/ci/build-TestUnit.log`, `build/ci/Debug.xcresult`, `build/ci/Release.xcresult`, `build/ci/TestUnit.xcresult` |
| `fetchflow-ui-e2e-failure-<run_id>` | `.github/workflows/ci.yml` — `ui-e2e` | `build/ci/build-UITest.log`, `build/ci/UITest.xcresult`, `build/ci/build-UITest-Release.log`, `build/ci/UITest-Release.xcresult`, `build/ci/build-UITest-LocalTransfer.log`, `build/ci/UITest-LocalTransfer.xcresult`, `build/e2e/run/helper.log`, `build/e2e/run/seeder.log` |
| `fetchflow-local-transfer-failure-<run_id>` | `.github/workflows/ui-smoke.yml` — `local-transfer-e2e` | `build/ci/build-UITest-LocalTransfer.log`, `build/ci/UITest-LocalTransfer.xcresult`, `build/e2e/run/helper.log`, `build/e2e/run/seeder.log` |
| `fetchflow-release-transfer-failure-<run_id>` | `.github/workflows/release.yml` — `build-and-release` | `build/ci/build-UITest-LocalTransfer.log`, `build/ci/UITest-LocalTransfer.xcresult`, `build/e2e/run/helper.log`, `build/e2e/run/seeder.log` |

Open `.xcresult` bundles in Xcode or inspect them with `xcrun xcresulttool`;
plain-text build/test logs and the local-transfer helper/seeder logs are
uploaded alongside them.

## Deterministic Local-Loopback Fixture

The local-transfer E2E is fully self-contained and makes no external network
requests:

- `Tests/E2E/local_transfer_helper.py` generates a deterministic 4 MiB payload
  (`FetchFlowE2E-payload.bin`, bytes `(index * 31 + 7) % 256`), a single-file
  bencoded torrent with 32 KiB pieces, and a local HTTP tracker on
  `127.0.0.1:<random port>/announce` that returns only the loopback seeder peer.
- `Tests/E2E/local_seeder.cpp` is compiled with the vendored libtorrent, Boost,
  and OpenSSL libraries into `build/e2e/local_seeder`. It listens on and uses
  only `127.0.0.1`, disables DHT, LSD, UPnP, and NAT-PMP, and applies the
  128 KiB/s upload cap to libtorrent's local peer class so loopback transfers
  are actually throttled (global session limits exempt local peers by default).
- The helper writes `build/e2e/run/context.json` (info hash, magnet, payload
  name/SHA-256/size, ports, download directory, support directory) plus
  `seeder.ready`, then waits until terminated.
- The XCUITest launches the real Release app in isolated storage mode, adds the
  magnet, waits for a partial payload file, pauses/resumes the torrent before
  completion, verifies the SHA-256 against the seeder payload (allowing the
  engine's peer reconnect backoff after resume), handles FetchFlow's Local
  Network permission prompt if macOS presents it, verifies Completed/Seeding
  status, quits, relaunches, and verifies the torrent row and completed state
  are restored. On checksum failure it attaches a screenshot and status/hash
  diagnostics for triage.
- Test-only helper/seeder code is never compiled into the app bundle or shipped
  in releases. It is built only under `build/e2e/` by
  `scripts/e2e-local-transfer.sh`. The temporary `~/Downloads/FetchFlowE2E.*`
  session is removed on exit, while `build/e2e/run/` logs remain available for
  CI failure artifact upload.
