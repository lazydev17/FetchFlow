# Releasing FetchFlow

This document describes how FetchFlow releases are built, verified, published, and rolled back.

## Who Can Make Releases

Only the repository maintainer (`@lazydev17`) can trigger or publish releases:

- Release tags (`v*`) are protected by a GitHub tag ruleset so outside contributors cannot trigger release workflows.
- Once the hardened release workflow is enabled, release jobs run inside the protected **`release`** GitHub Environment, which requires manual maintainer approval before `SPARKLE_PRIVATE_KEY` is accessible.
- All releases are created as **GitHub Draft Releases** first and only become visible (and live in Sparkle's update feed) after manual verification and publication.

## Versioning & Build Numbering

FetchFlow follows Semantic Versioning (`vMAJOR.MINOR.PATCH`). Sparkle compares `CFBundleVersion` monotonically across updates, so every release tag computes an integer build number from the tag:

```text
CFBundleVersion = MAJOR * 10000 + MINOR * 100 + PATCH
# Examples:
#   v1.0.0 -> 10000
#   v1.0.1 -> 10001
#   v1.2.0 -> 10200
```

Never reuse or decrease a released version number once users have installed it.

## Signing & Distribution Model

- **Code signing:** FetchFlow builds are ad-hoc signed (`CODE_SIGN_IDENTITY="-"`) with App Sandbox and Sparkle XPC entitlements embedded (`FetchFlow/FetchFlow.entitlements`). FetchFlow does not currently ship with an Apple Developer ID certificate or Apple notarization, so release notes include first-launch Gatekeeper instructions (**System Settings → Privacy & Security → Open Anyway**).
- **Update verification:** Sparkle 2 (`2.10.0`) cryptographically signs update archives with an Ed25519 key (`SPARKLE_PRIVATE_KEY` in CI) and verifies updates against `SUPublicEDKey` in `FetchFlow/Info.plist`.
- **Integrity & provenance:** Every release includes `.sha256` checksum files for both `.dmg` and `.zip` artifacts (plus GitHub build provenance attestations once the hardened release workflow is enabled).

## Release Procedure

1. **Confirm CI is green on `main`:**
   Ensure the latest commit on `main` passed `CI / ci-gate` (lint, Debug + Release builds, `verify-bundle.sh`, `release-dry-run.sh`, `FetchFlowTests`, and warning ratchet).
2. **Run manual pre-release checks:**
   Complete every item in [RELEASE_CHECKLIST.md](RELEASE_CHECKLIST.md) that headless CI cannot verify (Sandbox bookmarks, Finder/QuickLook, Local Network prompt, live VPN Kill Switch, battery throttling, notifications, and in-app Sparkle upgrade test).
3. **Prepare version & changelog PR:**
   - Update `CHANGELOG.md` (and `MARKETING_VERSION` in `FetchFlow.xcodeproj/project.pbxproj` if updating the baseline project version).
   - Merge via a normal PR into `main`; never push directly to `main`.
4. **Create and push the release tag:**
   ```bash
   git checkout main
   git pull origin main
   git tag -a vX.Y.Z -m "FetchFlow vX.Y.Z"
   git push origin vX.Y.Z
   ```
   *(Alternatively, trigger the **Release** workflow manually via GitHub Actions `workflow_dispatch` with the tag name.)*
5. **Approve the `release` environment deployment:**
   Open the triggered GitHub Actions run and approve the pending `release` environment gate.
6. **Verify the Draft Release before publishing:**
   - Download `FetchFlow-X.Y.Z.dmg`, `FetchFlow-X.Y.Z.zip`, their `.sha256` files, and `appcast.xml` from the **Draft** release.
   - Verify checksums (`shasum -a 256 -c FetchFlow-X.Y.Z.dmg.sha256`), mount the DMG, launch `FetchFlow.app`, and confirm version/build number in **Settings → General / About**.
   - Confirm `appcast.xml` points to `https://github.com/lazydev17/FetchFlow/releases/download/vX.Y.Z/FetchFlow-X.Y.Z.zip` and contains a `sparkle:edSignature`.
7. **Publish:**
   Review the release notes on the GitHub Draft Release and click **Publish release**. Once published as Latest, Sparkle clients polling `https://github.com/lazydev17/FetchFlow/releases/latest/download/appcast.xml` will discover the update.

## How to Roll Back or Pull a Bad Update

### Case A: Caught Before Clicking "Publish release"
1. Delete the **Draft** release in GitHub Releases.
2. Delete the tag remotely and locally:
   ```bash
   git push origin --delete vX.Y.Z
   git tag -d vX.Y.Z
   ```
Zero users were exposed.

### Case B: Bad Release Was Already Published
1. **Stop serving the broken feed immediately:**
   - On the bad release `vX.Y.Z`, delete `appcast.xml` (or revert the release to Draft / delete the release) so `releases/latest/download/appcast.xml` stops advertising the bad update to clients that have not updated yet.
   - Verify the previous good release (`vX.Y.(Z-1)`) is once again marked **Latest** and serves a valid `appcast.xml` at `https://github.com/lazydev17/FetchFlow/releases/latest/download/appcast.xml`.
2. **Roll forward for users who already updated:**
   - Sparkle **will not downgrade** an installation whose `CFBundleVersion` is already `>=` the feed's highest `sparkle:version`.
   - Fix or revert the regression on `main` via PR, complete [RELEASE_CHECKLIST.md](RELEASE_CHECKLIST.md), and publish a **new higher patch version** `vX.Y.(Z+1)` (e.g., `v1.0.2` if `v1.0.1` was bad) so already-affected users automatically update cleanly to the fixed build.
3. **Never rewrite history or reuse tags:**
   Never force-push over a published `v*` tag or re-upload a modified `.zip` under the same version/build number, as cached feeds and Sparkle signature checks will reject or fail inconsistently.
