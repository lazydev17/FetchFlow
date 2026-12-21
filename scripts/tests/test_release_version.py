#!/usr/bin/env python3
"""Tests for canonical FetchFlow release tag and build-number validation."""

from __future__ import annotations

import importlib.util
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
SCRIPT = REPO_ROOT / "scripts" / "release_version.py"


def load_release_version_module():
    if not SCRIPT.is_file():
        raise AssertionError(f"Missing release version validator: {SCRIPT}")
    spec = importlib.util.spec_from_file_location("release_version", SCRIPT)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


class ReleaseVersionTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.rv = load_release_version_module()

    def test_accepts_canonical_versions_and_computes_build_numbers(self) -> None:
        cases = [
            ("v0.0.0", "0.0.0", 0),
            ("v1.0.0", "1.0.0", 10000),
            ("v1.0.1", "1.0.1", 10001),
            ("v1.0.99", "1.0.99", 10099),
            ("v1.1.0", "1.1.0", 10100),
            ("v1.2.3", "1.2.3", 10203),
            ("v9999.99.99", "9999.99.99", 99999999),
        ]
        for tag, version, build in cases:
            with self.subTest(tag=tag):
                parsed = self.rv.parse_tag(tag)
                self.assertEqual(parsed.tag, tag)
                self.assertEqual(parsed.version, version)
                self.assertEqual(parsed.build, build)

    def test_rejects_minor_or_patch_at_100_to_prevent_build_collisions(self) -> None:
        for tag in ("v1.0.100", "v1.100.0", "v1.100.100"):
            with self.subTest(tag=tag):
                with self.assertRaises(self.rv.VersionError):
                    self.rv.parse_tag(tag)

    def test_rejects_major_above_supported_maximum(self) -> None:
        with self.assertRaises(self.rv.VersionError):
            self.rv.parse_tag("v10000.0.0")

    def test_rejects_noncanonical_or_malformed_tags(self) -> None:
        invalid = [
            "",
            "1.0.0",
            "v1.0",
            "v1.0.0.0",
            "v1.00.1",
            "v01.0.0",
            "v1.0.01",
            "V1.0.0",
            "v1.0.0-rc1",
            "v1.0.0+build",
            "v1.0.0 ",
            "v1.0.0\n",
            "v1..0",
            "v-1.0.0",
        ]
        for tag in invalid:
            with self.subTest(tag=tag):
                with self.assertRaises(self.rv.VersionError):
                    self.rv.parse_tag(tag)

    def test_cli_writes_github_outputs(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            output_file = Path(tmp) / "github-output.txt"
            result = subprocess.run(
                [sys.executable, str(SCRIPT), "v1.2.3", "--github-output", str(output_file)],
                check=False,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(
                output_file.read_text(encoding="utf-8"),
                "tag=v1.2.3\nversion=1.2.3\nbuild=10203\n",
            )
            self.assertIn("Target tag: v1.2.3, version: 1.2.3, build: 10203", result.stdout)

    def test_cli_tsv_format(self) -> None:
        result = subprocess.run(
            [sys.executable, str(SCRIPT), "v1.1.0", "--format", "tsv"],
            check=True,
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.stdout.strip(), "v1.1.0\t1.1.0\t10100")

    def test_cli_fails_closed_without_writing_outputs_on_invalid_tag(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            output_file = Path(tmp) / "github-output.txt"
            output_file.write_text("sentinel=keep\n", encoding="utf-8")
            result = subprocess.run(
                [sys.executable, str(SCRIPT), "v1.0.100", "--github-output", str(output_file)],
                check=False,
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("ERROR:", result.stderr)
            self.assertEqual(output_file.read_text(encoding="utf-8"), "sentinel=keep\n")


if __name__ == "__main__":
    unittest.main()
