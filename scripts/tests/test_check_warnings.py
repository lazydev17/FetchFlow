#!/usr/bin/env python3
"""Tests for the compiler/toolchain warning ratchet."""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
SCRIPT = REPO_ROOT / "scripts" / "check-warnings.py"

RN_KEY = (
    "FetchFlow/NetworkInterfaceService.swift: warning: reference to captured var 'self' in "
    "concurrently-executing code; this is an error in the Swift 6 language mode"
)
UNUSED_KEY = "FetchFlow/TorrentWrapper.mm: warning: unused function 'is_media_extension' [-Wunused-function]"
APPINTENTS_KEY = "appintentsmetadataprocessor: warning: Metadata extraction skipped (no AppIntents.framework dependency)"


def baseline_json(*, include_unused: bool = True) -> dict:
    warnings = {RN_KEY: 1}
    if include_unused:
        warnings[UNUSED_KEY] = 1
    return {
        "warnings": warnings,
        "per_target_warnings": {APPINTENTS_KEY: 1},
    }


def write_log(
    path: Path,
    *,
    rn: int = 1,
    unused: int = 1,
    appintents: int = 1,
    extra: list[str] | None = None,
) -> None:
    lines: list[str] = []
    for _ in range(rn):
        lines.append(
            f"{REPO_ROOT}/FetchFlow/NetworkInterfaceService.swift:53:17: warning: reference to captured "
            "var 'self' in concurrently-executing code; this is an error in the Swift 6 language mode"
        )
    for _ in range(unused):
        lines.append(
            f"{REPO_ROOT}/FetchFlow/TorrentWrapper.mm:164:13: warning: unused function "
            "'is_media_extension' [-Wunused-function]"
        )
    for index in range(appintents):
        lines.append(
            f"2026-12-17 18:30:46.{index} appintentsmetadataprocessor[{2720 + index}:12037] warning: "
            "Metadata extraction skipped. No AppIntents.framework dependency found."
        )
    lines.extend(extra or [])
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


class CheckWarningsTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.temp_dir = Path(self.temp.name)
        self.addCleanup(self.temp.cleanup)
        self.baseline = self.temp_dir / "warnings-baseline.json"
        self.baseline.write_text(json.dumps(baseline_json()), encoding="utf-8")

    def run_check(self, *args: str, baseline: Path | None = None) -> subprocess.CompletedProcess:
        baseline_path = baseline or self.baseline
        return subprocess.run(
            [sys.executable, str(SCRIPT), "--baseline", str(baseline_path), *args],
            check=False,
            capture_output=True,
            text=True,
        )

    def test_exact_baseline_counts_pass(self) -> None:
        log = self.temp_dir / "clean.log"
        write_log(log)
        result = self.run_check(str(log), str(log))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("PASS", result.stdout)

    def test_new_warning_fails(self) -> None:
        log = self.temp_dir / "new.log"
        write_log(log, extra=["warning: something new"])
        result = self.run_check(str(log))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("NEW/EXCESS", result.stderr)

    def test_fixed_warning_with_stale_baseline_fails(self) -> None:
        log = self.temp_dir / "fixed.log"
        write_log(log, unused=0)
        result = self.run_check(str(log))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("REDUCED", result.stderr)
        self.assertIn("warnings-baseline.json", result.stderr)

    def test_zero_warnings_with_unchanged_baseline_fails(self) -> None:
        log = self.temp_dir / "zero.log"
        write_log(log, rn=0, unused=0, appintents=0)
        result = self.run_check(str(log))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("REDUCED", result.stderr)

    def test_updated_baseline_after_reduction_passes(self) -> None:
        reduced = self.temp_dir / "reduced-baseline.json"
        reduced.write_text(json.dumps(baseline_json(include_unused=False)), encoding="utf-8")
        log = self.temp_dir / "fixed.log"
        write_log(log, unused=0)
        result = self.run_check(str(log), baseline=reduced)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_per_target_scaling_exact_and_stale(self) -> None:
        log = self.temp_dir / "tests.log"
        write_log(log, appintents=2)
        exact = self.run_check("--targets", "2", str(log))
        self.assertEqual(exact.returncode, 0, exact.stderr)

        stale_log = self.temp_dir / "tests-stale.log"
        write_log(stale_log, appintents=1)
        stale = self.run_check("--targets", "2", str(stale_log))
        self.assertNotEqual(stale.returncode, 0)
        self.assertIn("REDUCED", stale.stderr)

    def test_each_log_must_match_baseline_independently(self) -> None:
        exact = self.temp_dir / "exact.log"
        zero = self.temp_dir / "zero.log"
        write_log(exact)
        write_log(zero, rn=0, unused=0, appintents=0)
        result = self.run_check(str(exact), str(zero))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("REDUCED", result.stderr)


if __name__ == "__main__":
    unittest.main()
