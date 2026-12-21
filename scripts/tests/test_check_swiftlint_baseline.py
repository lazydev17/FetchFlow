#!/usr/bin/env python3
"""Tests for exact SwiftLint baseline enforcement."""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
SCRIPT = REPO_ROOT / "scripts" / "check_swiftlint_baseline.py"


def baseline_entry(file: str, line: int, rule: str, reason: str, character: int | None = 1) -> dict:
    location: dict[str, object] = {"file": file, "line": line}
    if character is not None:
        location["character"] = character
    return {
        "violation": {
            "ruleName": rule.replace("_", " ").title(),
            "location": location,
            "severity": "warning",
            "ruleDescription": reason,
            "reason": reason,
            "ruleIdentifier": rule,
        },
        "text": "",
    }


def current_entry(file: str, line: int, rule: str, reason: str, character: int | None = 1) -> dict:
    return {
        "character": character,
        "file": file,
        "line": line,
        "reason": reason,
        "rule_id": rule,
        "severity": "Warning",
        "type": rule.replace("_", " ").title(),
    }


BASE_ENTRIES = [
    baseline_entry("FetchFlow/FetchFlowApp.swift", 57, "trailing_whitespace", "Lines should not have trailing whitespace"),
    baseline_entry("FetchFlow/methods/functions.swift", 7, "trailing_newline", "Files should have a single trailing newline", None),
]


class SwiftLintBaselineTests(unittest.TestCase):
    def setUp(self) -> None:
        if not SCRIPT.is_file():
            raise AssertionError(f"Missing SwiftLint baseline checker: {SCRIPT}")
        self.temp = tempfile.TemporaryDirectory()
        self.temp_dir = Path(self.temp.name)
        self.addCleanup(self.temp.cleanup)
        self.baseline = self.temp_dir / "swiftlint-baseline.json"
        self.current = self.temp_dir / "current.json"
        self.baseline.write_text(json.dumps(BASE_ENTRIES), encoding="utf-8")

    def run_check(self) -> subprocess.CompletedProcess:
        return subprocess.run(
            [
                sys.executable,
                str(SCRIPT),
                "--baseline",
                str(self.baseline),
                "--current",
                str(self.current),
            ],
            check=False,
            capture_output=True,
            text=True,
        )

    def write_current(self, entries: list[dict]) -> None:
        self.current.write_text(json.dumps(entries), encoding="utf-8")

    def test_exact_match_passes_with_relative_and_absolute_paths(self) -> None:
        self.write_current(
            [
                current_entry(
                    str(REPO_ROOT / "FetchFlow/FetchFlowApp.swift"),
                    57,
                    "trailing_whitespace",
                    "Lines should not have trailing whitespace",
                ),
                current_entry(
                    str(REPO_ROOT / "FetchFlow/methods/functions.swift"),
                    7,
                    "trailing_newline",
                    "Files should have a single trailing newline",
                    None,
                ),
            ]
        )
        result = self.run_check()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("PASS", result.stdout)

    def test_new_violation_fails(self) -> None:
        self.write_current(
            [
                current_entry("FetchFlow/FetchFlowApp.swift", 57, "trailing_whitespace", "Lines should not have trailing whitespace"),
                current_entry("FetchFlow/FetchFlowApp.swift", 60, "trailing_whitespace", "Lines should not have trailing whitespace"),
                current_entry("FetchFlow/methods/functions.swift", 7, "trailing_newline", "Files should have a single trailing newline", None),
            ]
        )
        result = self.run_check()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("NEW/EXCESS", result.stderr)

    def test_fixed_violation_with_stale_baseline_fails(self) -> None:
        self.write_current(
            [
                current_entry("FetchFlow/FetchFlowApp.swift", 57, "trailing_whitespace", "Lines should not have trailing whitespace"),
            ]
        )
        result = self.run_check()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("STALE/REDUCED", result.stderr)
        self.assertIn("swiftlint-baseline.json", result.stderr)

    def test_duplicate_counts_are_compared_as_multiset(self) -> None:
        duplicate = current_entry("FetchFlow/FetchFlowApp.swift", 57, "trailing_whitespace", "Lines should not have trailing whitespace")
        self.write_current(
            [
                duplicate,
                dict(duplicate),
                current_entry("FetchFlow/methods/functions.swift", 7, "trailing_newline", "Files should have a single trailing newline", None),
            ]
        )
        result = self.run_check()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("NEW/EXCESS", result.stderr)

    def test_malformed_current_json_fails(self) -> None:
        self.current.write_text("{not-json", encoding="utf-8")
        result = self.run_check()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("ERROR:", result.stderr)

    def test_multi_occurrence_diagnostics_report_total_counts(self) -> None:
        entry = baseline_entry(
            "FetchFlow/FetchFlowApp.swift",
            57,
            "trailing_whitespace",
            "Lines should not have trailing whitespace",
        )
        current = current_entry(
            "FetchFlow/FetchFlowApp.swift",
            57,
            "trailing_whitespace",
            "Lines should not have trailing whitespace",
        )

        self.baseline.write_text(json.dumps([entry, entry]), encoding="utf-8")
        self.write_current([current, current, current])
        excess = self.run_check()
        self.assertNotEqual(excess.returncode, 0)
        self.assertIn("NEW/EXCESS (3 > baseline 2)", excess.stderr)

        self.baseline.write_text(json.dumps([entry, entry, entry]), encoding="utf-8")
        self.write_current([current, current])
        stale = self.run_check()
        self.assertNotEqual(stale.returncode, 0)
        self.assertIn("STALE/REDUCED (2 < baseline 3)", stale.stderr)


if __name__ == "__main__":
    unittest.main()
