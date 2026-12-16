# CI Baselines

These files lock the legacy baseline so CI enforces a **ratchet**: existing warnings are documented without mass-editing unrelated code, and **any newly introduced warning fails the build**.

- [`warnings-baseline.json`](warnings-baseline.json): Maximum allowed counts of normalized compiler and Xcode tool warnings across Debug + Release `xcodebuild` runs (checked by `scripts/check-warnings.py`).
- [`swiftlint-baseline.json`](swiftlint-baseline.json): Existing SwiftLint findings captured at Phase 1 adoption (checked by `swiftlint lint --strict --baseline .github/ci/swiftlint-baseline.json`).

When fixing a legacy warning, reduce the count in the corresponding baseline file in the same PR. Never increase counts to hide new warnings.
