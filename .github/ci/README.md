# CI Baselines

These files lock the legacy baseline so CI enforces a **ratchet**: existing warnings are documented without mass-editing unrelated code, **any newly introduced warning fails the build**, and **a fixed/reduced warning also fails until its baseline entry is tightened in the same change**.

- [`warnings-baseline.json`](warnings-baseline.json): Exact allowed counts of normalized compiler and Xcode tool warnings for each clean Debug, Release, and test `xcodebuild` log (checked by `scripts/check-warnings.py`). Each clean log must match the baseline exactly; new/excess warnings and stale reduced/absent entries both fail.
- [`swiftlint-baseline.json`](swiftlint-baseline.json): Exact SwiftLint violation multiset checked by `scripts/check_swiftlint_baseline.py` against `swiftlint lint --reporter json --quiet`. New violations and stale entries for fixed violations both fail.

When fixing a legacy warning, reduce or remove the count in the corresponding baseline file in the same PR. Never increase counts to hide new warnings. The warning ratchet expects clean build logs; incremental logs that omit known warnings are intentionally rejected.
