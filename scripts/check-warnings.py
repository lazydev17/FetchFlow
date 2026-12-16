#!/usr/bin/env python3
"""
Warning ratchet for Xcode builds.

Parses one or more xcodebuild logs, normalizes warnings (stripping repo root,
line/column numbers, process IDs, and Swift diagnostic group tags that vary
between Xcode versions), and compares counts against `.github/ci/warnings-baseline.json`.
Exits non-zero if any new or increased warning is detected.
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
    parser.add_argument("logs", nargs="+", help="Path(s) to xcodebuild log files.")
    args = parser.parse_args(argv[1:])

    if args.targets < 1:
        print("ERROR: --targets must be >= 1", file=sys.stderr)
        return 2

    if not BASELINE_PATH.is_file():
        print(f"ERROR: Baseline file not found at {BASELINE_PATH}", file=sys.stderr)
        return 2

    baseline_data = json.loads(BASELINE_PATH.read_text(encoding="utf-8"))
    allowed: dict[str, int] = dict(baseline_data.get("warnings", {}))
    for key, per_target_limit in baseline_data.get("per_target_warnings", {}).items():
        allowed[key] = allowed.get(key, 0) + int(per_target_limit) * args.targets

    total_observed = 0
    unique_observed: set[str] = set()
    failures: list[str] = []
    improved: list[str] = []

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

        for key, count in sorted(observed.items()):
            limit = allowed.get(key, 0)
            if count > limit:
                failures.append(f"  [{log_path.name}] NEW/EXCESS ({count} > baseline {limit}): {key}")

        for key, limit in sorted(allowed.items()):
            count = observed.get(key, 0)
            if count < limit:
                improved.append(f"  [{log_path.name}] REDUCED ({count} < baseline {limit}): {key}")

    print("======================================================================")
    print("Warning Ratchet Summary")
    print("======================================================================")
    print(f"Logs checked:      {len(args.logs)} (targets={args.targets})")
    print(f"Observed warnings: {total_observed} across {len(unique_observed)} unique signature(s)")
    print(f"Per-log budget:    {sum(allowed.values())} across {len(allowed)} unique signature(s)")

    if improved:
        print("\nLegacy warnings reduced or absent in incremental/clean log:")
        for item in improved:
            print(item)

    if failures:
        print("\nERROR: New or increased compiler/toolchain warnings detected:", file=sys.stderr)
        for item in failures:
            print(item, file=sys.stderr)
        return 1

    print("\nPASS: Zero new warnings introduced.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
