#!/usr/bin/env python3
"""Tests for release tag/release/version-order safety guards."""

from __future__ import annotations

import copy
import importlib.util
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
SCRIPTS_DIR = REPO_ROOT / "scripts"
GUARD = SCRIPTS_DIR / "release_guard.py"

TARGET_SHA = "2" * 40
OTHER_SHA = "1" * 40
NEXT_SHA = "3" * 40

BASE_TAGS = [
    {"name": "v1.0.0", "commit": OTHER_SHA},
    {"name": "v1.0.1", "commit": TARGET_SHA},
]
BASE_RELEASES = [{"tag_name": "v1.0.0", "draft": False, "prerelease": False}]


def load_guard_module():
    if not GUARD.is_file():
        raise AssertionError(f"Missing release guard: {GUARD}")
    if str(SCRIPTS_DIR) not in sys.path:
        sys.path.insert(0, str(SCRIPTS_DIR))
    spec = importlib.util.spec_from_file_location("release_guard", GUARD)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


class ReleaseGuardTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.guard = load_guard_module()

    def validate(self, **overrides):
        params = {
            "event": "push",
            "tag": "v1.0.1",
            "head": TARGET_SHA,
            "tag_commit": TARGET_SHA,
            "event_created": "true",
            "event_forced": "false",
            "head_is_ancestor": True,
            "tags": copy.deepcopy(BASE_TAGS),
            "releases": copy.deepcopy(BASE_RELEASES),
        }
        params.update(overrides)
        return self.guard.validate_release_state(**params)

    def assert_rejected(self, **overrides) -> None:
        with self.assertRaises(self.guard.ReleaseGuardError):
            self.validate(**overrides)

    def test_accepts_new_push_tag_after_published_release(self) -> None:
        parsed = self.validate()
        self.assertEqual(parsed.tag, "v1.0.1")
        self.assertEqual(parsed.build, 10001)

    def test_accepts_workflow_dispatch_retry_for_unreleased_highest_tag(self) -> None:
        parsed = self.validate(
            event="workflow_dispatch",
            event_created="",
            event_forced="",
        )
        self.assertEqual(parsed.tag, "v1.0.1")

    def test_rejects_existing_published_release_for_target_tag(self) -> None:
        self.assert_rejected(
            releases=BASE_RELEASES + [{"tag_name": "v1.0.1", "draft": False, "prerelease": False}]
        )

    def test_rejects_existing_draft_release_for_target_tag(self) -> None:
        self.assert_rejected(
            releases=BASE_RELEASES + [{"tag_name": "v1.0.1", "draft": True, "prerelease": False}]
        )

    def test_rejects_existing_draft_or_prerelease_release_for_other_version(self) -> None:
        tags = BASE_TAGS + [{"name": "v1.0.2", "commit": NEXT_SHA}]
        for release in (
            {"tag_name": "v1.0.1", "draft": True, "prerelease": False},
            {"tag_name": "v1.0.1", "draft": False, "prerelease": True},
            {"tag_name": "draft-1", "draft": True, "prerelease": False},
        ):
            with self.subTest(release=release):
                self.assert_rejected(
                    tag="v1.0.2",
                    head=NEXT_SHA,
                    tag_commit=NEXT_SHA,
                    tags=tags,
                    releases=BASE_RELEASES + [release],
                )

    def test_rejects_lower_version_than_existing_tag_or_release(self) -> None:
        tags = [
            {"name": "v1.0.0", "commit": OTHER_SHA},
            {"name": "v1.0.1", "commit": TARGET_SHA},
        ]
        releases = [{"tag_name": "v1.0.1", "draft": False, "prerelease": False}]
        self.assert_rejected(
            tag="v1.0.0",
            head=OTHER_SHA,
            tag_commit=OTHER_SHA,
            tags=tags,
            releases=releases,
        )

    def test_rejects_legacy_collision_prone_or_malformed_existing_tag(self) -> None:
        for existing in ("v1.0.100", "v1.2"):
            with self.subTest(existing=existing):
                self.assert_rejected(
                    tag="v1.1.0",
                    tags=[
                        {"name": "v1.0.0", "commit": OTHER_SHA},
                        {"name": existing, "commit": OTHER_SHA},
                        {"name": "v1.1.0", "commit": TARGET_SHA},
                    ],
                )

    def test_rejects_forced_or_updated_push_event(self) -> None:
        self.assert_rejected(event_created="false")
        self.assert_rejected(event_forced="true")
        self.assert_rejected(event_created="")

    def test_rejects_head_not_matching_tag_commit_or_not_on_main(self) -> None:
        self.assert_rejected(head="4" * 40)
        self.assert_rejected(tag_commit="5" * 40)
        self.assert_rejected(head_is_ancestor=False)

    def test_rejects_missing_target_tag_in_tag_listing(self) -> None:
        self.assert_rejected(tags=[{"name": "v1.0.0", "commit": OTHER_SHA}])

    def test_rejects_malformed_existing_release_tag(self) -> None:
        self.assert_rejected(
            releases=BASE_RELEASES + [{"tag_name": "v1.bad", "draft": False, "prerelease": False}]
        )

    def test_previous_published_tag_uses_highest_semantic_version(self) -> None:
        releases = [
            {"tag_name": "v1.0.2", "draft": False, "prerelease": False},
            {"tag_name": "v1.0.10", "draft": False, "prerelease": False},
            {"tag_name": "v2.0.0", "draft": True, "prerelease": False},
            {"tag_name": "v1.9.0", "draft": False, "prerelease": True},
        ]
        self.assertEqual(self.guard.previous_published_tag(releases), "v1.0.10")
        self.assertIsNone(self.guard.previous_published_tag([]))

    def test_cli_passes_and_fails_closed(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tags_file = Path(tmp) / "tags.json"
            releases_file = Path(tmp) / "releases.json"
            output_file = Path(tmp) / "github-output.txt"
            tags_file.write_text(json.dumps(BASE_TAGS), encoding="utf-8")
            releases_file.write_text(json.dumps(BASE_RELEASES), encoding="utf-8")
            common = [
                sys.executable,
                str(GUARD),
                "check",
                "--event",
                "push",
                "--tag",
                "v1.0.1",
                "--head",
                TARGET_SHA,
                "--tag-commit",
                TARGET_SHA,
                "--event-created",
                "true",
                "--event-forced",
                "false",
                "--head-is-ancestor-of-main",
                "true",
                "--tags-json",
                str(tags_file),
                "--releases-json",
                str(releases_file),
                "--github-output",
                str(output_file),
            ]
            passed = subprocess.run(common, check=False, capture_output=True, text=True)
            self.assertEqual(passed.returncode, 0, passed.stderr)
            self.assertIn("Release guard passed", passed.stdout)
            self.assertEqual(output_file.read_text(encoding="utf-8"), "previous_published_tag=v1.0.0\n")

            releases_file.write_text(
                json.dumps(BASE_RELEASES + [{"tag_name": "v1.0.1", "draft": False, "prerelease": False}]),
                encoding="utf-8",
            )
            rejected = subprocess.run(common, check=False, capture_output=True, text=True)
            self.assertNotEqual(rejected.returncode, 0)
            self.assertIn("ERROR:", rejected.stderr)

            releases_file.write_text("{not-json", encoding="utf-8")
            malformed = subprocess.run(common, check=False, capture_output=True, text=True)
            self.assertNotEqual(malformed.returncode, 0)
            self.assertIn("ERROR:", malformed.stderr)


if __name__ == "__main__":
    unittest.main()
