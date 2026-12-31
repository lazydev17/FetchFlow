# Releasing FetchFlow

This document describes how FetchFlow releases are built, verified, published, and rolled back.

## Who Can Make Releases

Only the repository maintainer (`@lazydev17`) can trigger or publish releases:

- Release tags (`v*`) are protected by a GitHub tag ruleset so outside contributors cannot trigger release workflows.
- Release jobs run inside the protected **`release`** GitHub Environment, which requires manual maintainer approval before `SPARKLE_PRIVATE_KEY` is accessible.
- All releases are created as **GitHub Draft Releases** first and only become visible (and live in Sparkle's update feed) after manual verification and publication.

## Versioning & Build Numbering

FetchFlow follows canonical Semantic Versioning (`vMAJOR.MINOR.PATCH`) with no leading zeros or prerelease/build suffixes. Sparkle compares `CFBundleVersion` monotonically across updates, so every release tag computes an integer build number from the tag:

```text
CFBundleVersion = MAJOR * 10000 + MINOR * 100 + PATCH
# Examples:
#   v1.0.0 -> 10000
#   v1.0.1 -> 10001
#   v1.2.0 -> 10200
```

To keep that encoding collision-free, release tags must satisfy `MAJOR` in `0..9999` and `MINOR`/`PATCH` in `0..99`. Tags such as `v1.0.100` (which would collide with `v1.1.0`) or `v1.00.1` are rejected by `scripts/release_version.py` in both the release workflow and `scripts/release.sh`.

Never reuse or decrease a released version number once users have installed it.

## Signing & Distribution Model

- **Code signing:** FetchFlow builds are ad-hoc signed (`CODE_SIGN_IDENTITY="-"`) with App Sandbox and Sparkle XPC entitlements embedded (`FetchFlow/FetchFlow.entitlements`). FetchFlow does not currently ship with an Apple Developer ID certificate or Apple notarization, so release notes include first-launch Gatekeeper instructions (**System Settings → Privacy & Security → Open Anyway**).
- **Update verification:** Sparkle 2 (`2.10.0`) cryptographically signs update archives with an Ed25519 key (`SPARKLE_PRIVATE_KEY` in CI) and verifies updates against `SUPublicEDKey` in `FetchFlow/Info.plist`. Before creating a draft, the release workflow derives the public key from the secret, requires it to match the built app's `SUPublicEDKey`, downloads the previous feed from the highest published release, and validates the generated appcast's target URL/length/Ed25519 signature, strict version increase, and preservation of every previous item.
- **Integrity & provenance:** Every release includes `.sha256` checksum files for both `.dmg` and `.zip` artifacts and GitHub build provenance attestations for the DMG and ZIP.

## Disposable Release Rehearsal

Use `scripts/release-rehearsal.sh` to rehearse building, packaging, signing, and validating a release locally without touching production keys or releases. It generates a throwaway Ed25519 key, signs a temporary copy of the app bundle, verifies the generated appcast with `scripts/verify_appcast.py`, and writes a non-production bundle under `build/rehearsal/bundle/`.

The manual **Release Rehearsal (Non-Production)** workflow runs the same rehearsal with `contents: read` and no production environment/secret. Draft release creation plus `actions/attest`/`gh attestation verify` is gated to a disposable non-production repository with `sandbox_draft=true`; the production repository never creates rehearsal tags or releases.

## Automated E2E Gates

FetchFlow has three automated test tiers plus a manual-only pre-release checklist; see [E2E_TESTING.md](E2E_TESTING.md) for the full contract, local commands, and failure artifacts.

- **Required PR gate (`ci-gate` in `.github/workflows/ci.yml`):** lint/contract checks, Debug + Release builds and `FetchFlowTests` (including `release-dry-run.sh` packaged Release launch smoke), the full Debug XCUITest UI suite, the Release-configuration real-app UI smoke, and the required Release local-loopback transfer E2E.
- **Scheduled transfer monitor (`Transfer E2E Monitor` in `.github/workflows/ui-smoke.yml`):** runs the same local-loopback transfer E2E on a daily schedule/manual dispatch to catch intermittent infrastructure issues; failures require triage even though this scheduled workflow is not a PR check.
- **Release workflow gate (`.github/workflows/release.yml`):** runs `./scripts/test.sh`, the required local-loopback transfer E2E, and `./scripts/release-dry-run.sh` (bundle/entitlements, DMG/ZIP packaging, and `release-smoke.sh` on the extracted app) before the signed Sparkle appcast step and draft release creation.

## Release Procedure

1. **Confirm automated gates are green:**
   Ensure the latest commit on `main` passed `CI / ci-gate` (lint, Debug + Release builds, `verify-bundle.sh`, packaged Release launch smoke via `release-dry-run.sh`, `FetchFlowTests`, Debug UI E2E suite, Release real-app UI smoke, required local-loopback transfer E2E, and warning ratchet). Also review the latest `Transfer E2E Monitor` run or dispatch it manually against the release commit.
2. **Run manual pre-release checks:**
   Complete every item in [RELEASE_CHECKLIST.md](RELEASE_CHECKLIST.md) that headless CI cannot verify (Gatekeeper, Sandbox bookmarks, Finder/QuickLook, Local Network prompt, live VPN Kill Switch, battery throttling, notifications, and in-app Sparkle upgrade test).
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
   The release workflow refuses to start if the tag was not newly created, already has any release (published, prerelease, or draft), or is not strictly newer than every existing tag/release and build number. Any existing draft or prerelease release must be resolved first.
   *(A manual `workflow_dispatch` with an existing tag is only accepted as a retry when that tag has never had any release and is still the highest, strictly next version; it cannot update or overwrite an existing release.)*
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
   If the release workflow failed after creating a draft, delete that draft before retrying; the guard intentionally refuses to overwrite any existing release.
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
