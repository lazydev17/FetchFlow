#!/usr/bin/env python3
"""Enforce an exact SwiftLint baseline so legacy violations cannot return.

Compares normalized violation multiset from `swiftlint lint --reporter json`
against `.github/ci/swiftlint-baseline.json`. Both new violations and stale
baseline entries (fixed violations not removed from the baseline) fail.
"""

from __future__ import annotations

import argparse
import json
import sys
from collections import Counter
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
BASELINE_PATH = REPO_ROOT / ".github" / "ci" / "swiftlint-baseline.json"

ViolationKey = tuple[str, int, int, str, str, str]


class SwiftLintBaselineError(ValueError):
    """Raised when a SwiftLint baseline or current report is malformed."""


def _normalize_path(raw_path: str, repo_root: Path) -> str:
    path = Path(raw_path)
    if not path.is_absolute():
        path = repo_root / path
    try:
        relative = path.resolve().relative_to(repo_root.resolve())
    except ValueError:
        relative = path
    return relative.as_posix()


def _violation_key(entry: dict, repo_root: Path) -> ViolationKey:
    if not isinstance(entry, dict):
        raise SwiftLintBaselineError(f"Expected object, got {type(entry).__name__}")

    if "violation" in entry:
        violation = entry.get("violation")
        if not isinstance(violation, dict):
            raise SwiftLintBaselineError("Baseline entry has invalid 'violation' object")
        location = violation.get("location")
        if not isinstance(location, dict):
            raise SwiftLintBaselineError("Baseline violation is missing 'location' object")
        file_value = location.get("file")
        line_value = location.get("line")
        character_value = location.get("character", 0)
        rule_value = violation.get("ruleIdentifier")
        severity_value = violation.get("severity", "warning")
        reason_value = violation.get("reason", violation.get("ruleDescription", ""))
    else:
        file_value = entry.get("file")
        line_value = entry.get("line")
        character_value = entry.get("character", 0)
        rule_value = entry.get("rule_id")
        severity_value = entry.get("severity", "warning")
        reason_value = entry.get("reason", "")

    if not isinstance(file_value, str) or not file_value:
        raise SwiftLintBaselineError(f"Violation is missing file path: {entry!r}")
    if not isinstance(rule_value, str) or not rule_value:
        raise SwiftLintBaselineError(f"Violation is missing rule identifier: {entry!r}")
    try:
        line = int(line_value)
        character = int(character_value or 0)
    except (TypeError, ValueError) as exc:
        raise SwiftLintBaselineError(f"Violation has invalid line/character: {entry!r}") from exc

    return (
        _normalize_path(file_value, repo_root),
        line,
        character,
        rule_value,
        str(severity_value).lower(),
        str(reason_value),
    )


def load_violation_counts(path: Path, label: str, repo_root: Path = REPO_ROOT) -> Counter[ViolationKey]:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise SwiftLintBaselineError(f"Unable to read {label} at {path}: {exc}") from exc
    if not isinstance(data, list):
        raise SwiftLintBaselineError(f"{label} at {path} must be a JSON array")
    counts: Counter[ViolationKey] = Counter()
    for index, entry in enumerate(data):
        try:
            counts[_violation_key(entry, repo_root)] += 1
        except SwiftLintBaselineError as exc:
            raise SwiftLintBaselineError(f"Malformed {label} entry #{index + 1}: {exc}") from exc
    return counts


def _format_key(key: ViolationKey) -> str:
    file_name, line, character, rule, severity, reason = key
    return f"{file_name}:{line}:{character} [{severity}] {rule}: {reason}"


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Enforce exact SwiftLint baseline counts.")
    parser.add_argument(
        "--baseline",
        type=Path,
        default=BASELINE_PATH,
        help="Path to SwiftLint baseline JSON (default: .github/ci/swiftlint-baseline.json).",
    )
    parser.add_argument(
        "--current",
        type=Path,
        required=True,
        help="Path to JSON produced by `swiftlint lint --reporter json --quiet`.",
    )
    args = parser.parse_args(argv[1:])

    try:
        baseline_counts = load_violation_counts(args.baseline, "SwiftLint baseline")
        current_counts = load_violation_counts(args.current, "current SwiftLint report")
    except SwiftLintBaselineError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2

    excess = current_counts - baseline_counts
    stale = baseline_counts - current_counts

    print("======================================================================")
    print("SwiftLint Baseline Ratchet Summary")
    print("======================================================================")
    print(f"Baseline violations: {sum(baseline_counts.values())}")
    print(f"Current violations:  {sum(current_counts.values())}")

    if excess:
        print("\nERROR: New or increased SwiftLint violations detected:", file=sys.stderr)
        for key in sorted(excess):
            print(
                f"  NEW/EXCESS ({current_counts.get(key, 0)} > baseline {baseline_counts.get(key, 0)}): "
                f"{_format_key(key)}",
                file=sys.stderr,
            )

    if stale:
        print(
            "\nERROR: SwiftLint baseline is stale; violations were reduced or fixed. "
            "Update .github/ci/swiftlint-baseline.json in this change:",
            file=sys.stderr,
        )
        for key in sorted(stale):
            print(
                f"  STALE/REDUCED ({current_counts.get(key, 0)} < baseline {baseline_counts.get(key, 0)}): "
                f"{_format_key(key)}",
                file=sys.stderr,
            )

    if excess or stale:
        return 1

    print("\nPASS: Current SwiftLint violations match baseline exactly.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
