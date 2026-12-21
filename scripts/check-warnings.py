#!/usr/bin/env python3
"""
Warning ratchet for Xcode builds.

Parses one or more clean xcodebuild logs, normalizes warnings (stripping repo
root, line/column numbers, process IDs, and Swift diagnostic group tags that
vary between Xcode versions), and compares exact counts against
`.github/ci/warnings-baseline.json`. Exits non-zero if any warning is new or
increased, or if a baseline entry is stale because a warning was reduced or
fixed without tightening the baseline in the same change.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from collections import Counter
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
BASELINE_PATH = REPO_ROOT / ".github" / "ci" / "warnings-baseline.json"

FILE_WARNING_RE = re.compile(r"^(?P<file>/.+?):\d+(?::\d+)?:\s*warning:\s*(?P<msg>.+?)\s*$")
TOOL_WARNING_RE = re.compile(r"^(?P<tool>[A-Za-z0-9_.-]+?)(?:\[\d+:\d+\])?:?\s+warning:\s*(?P<msg>.+?)\s*$")
TIMESTAMP_TOOL_RE = re.compile(
    r"^\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2}:\d{2}(?:\.\d+)?\s+(?P<tool>[A-Za-z0-9_.-]+)\[\d+:\d+\]:?\s+warning:\s*(?P<msg>.+?)\s*$"
)
PLAIN_WARNING_RE = re.compile(r"^warning:\s*(?P<msg>.+?)\s*$")
SWIFT_TAG_RE = re.compile(r"\s+\[#[A-Za-z0-9_]+\]$")
APPINTENTS_RE = re.compile(
    r"^Metadata extraction skipped[.,]\s*[Nn]o AppIntents\.framework dependency found\.?$"
)


def normalize_warning(line: str, repo_root: Path) -> str | None:
    stripped = line.rstrip("\r\n")
    # Skip Swift/Clang ASCII-art diagnostic tree repetitions (e.g. "    | `- warning: ...")
    if stripped.lstrip().startswith("|"):
        return None

    m = FILE_WARNING_RE.match(stripped)
    if m:
        file_path = m.group("file")
        msg = SWIFT_TAG_RE.sub("", m.group("msg"))
        try:
            rel = str(Path(file_path).resolve().relative_to(repo_root.resolve()))
        except ValueError:
            repo_marker = f"/{repo_root.name}/"
            if repo_marker in file_path:
                rel = file_path.split(repo_marker, 1)[1]
            else:
                rel = file_path
        return f"{rel}: warning: {msg}"

    m = TIMESTAMP_TOOL_RE.match(stripped)
    if m:
        msg = SWIFT_TAG_RE.sub("", m.group("msg"))
        if m.group("tool") == "appintentsmetadataprocessor" and APPINTENTS_RE.match(msg):
            msg = "Metadata extraction skipped (no AppIntents.framework dependency)"
        return f"{m.group('tool')}: warning: {msg}"

    m = TOOL_WARNING_RE.match(stripped)
    if m:
        msg = SWIFT_TAG_RE.sub("", m.group("msg"))
        return f"{m.group('tool')}: warning: {msg}"

    m = PLAIN_WARNING_RE.match(stripped)
    if m:
        msg = SWIFT_TAG_RE.sub("", m.group("msg"))
        return f"warning: {msg}"

    return None


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Enforce FetchFlow warning ratchet on xcodebuild logs.")
    parser.add_argument(
        "--targets",
        type=int,
        default=1,
        help="Number of Xcode targets built per log (scales per_target_warnings budget).",
    )
    parser.add_argument(
        "--baseline",
        type=Path,
        default=BASELINE_PATH,
        help="Path to warnings baseline JSON (default: .github/ci/warnings-baseline.json).",
    )
    parser.add_argument("logs", nargs="+", help="Path(s) to clean xcodebuild log files.")
    args = parser.parse_args(argv[1:])

    if args.targets < 1:
        print("ERROR: --targets must be >= 1", file=sys.stderr)
        return 2

    baseline_path: Path = args.baseline
    if not baseline_path.is_file():
        print(f"ERROR: Baseline file not found at {baseline_path}", file=sys.stderr)
        return 2

    baseline_data = json.loads(baseline_path.read_text(encoding="utf-8"))
    allowed: dict[str, int] = dict(baseline_data.get("warnings", {}))
    for key, per_target_limit in baseline_data.get("per_target_warnings", {}).items():
        allowed[key] = allowed.get(key, 0) + int(per_target_limit) * args.targets

    total_observed = 0
    unique_observed: set[str] = set()
    excess_failures: list[str] = []
    reduced_failures: list[str] = []

    for log_arg in args.logs:
        log_path = Path(log_arg)
        if not log_path.is_file():
            print(f"ERROR: Build log not found: {log_path}", file=sys.stderr)
            return 2

        observed: Counter[str] = Counter()
        with log_path.open("r", encoding="utf-8", errors="replace") as fh:
            for line in fh:
                key = normalize_warning(line, REPO_ROOT)
                if key is not None:
                    observed[key] += 1

        total_observed += sum(observed.values())
        unique_observed.update(observed.keys())

        for key in sorted(set(observed) | set(allowed)):
            count = observed.get(key, 0)
            limit = allowed.get(key, 0)
            if count > limit:
                excess_failures.append(f"  [{log_path.name}] NEW/EXCESS ({count} > baseline {limit}): {key}")
            elif count < limit:
                reduced_failures.append(f"  [{log_path.name}] REDUCED ({count} < baseline {limit}): {key}")

    print("======================================================================")
    print("Warning Ratchet Summary")
    print("======================================================================")
    print(f"Logs checked:      {len(args.logs)} (targets={args.targets})")
    print(f"Observed warnings: {total_observed} across {len(unique_observed)} unique signature(s)")
    print(f"Per-log budget:    {sum(allowed.values())} across {len(allowed)} unique signature(s)")

    if excess_failures:
        print("\nERROR: New or increased compiler/toolchain warnings detected:", file=sys.stderr)
        for item in excess_failures:
            print(item, file=sys.stderr)

    if reduced_failures:
        print(
            "\nERROR: Warning baseline is stale; warnings were reduced or absent in a clean log. "
            "Update .github/ci/warnings-baseline.json in this change:",
            file=sys.stderr,
        )
        for item in reduced_failures:
            print(item, file=sys.stderr)

    if excess_failures or reduced_failures:
        return 1

    print("\nPASS: Observed warning counts match baseline exactly.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
