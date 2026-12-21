#!/usr/bin/env python3
"""Contract tests for GitHub Actions workflows."""

from __future__ import annotations

import re
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]


def top_level_mapping(workflow_text: str, key: str) -> dict[str, str]:
    """Return scalar key/value entries from a top-level YAML mapping block."""
    block: list[str] = []
    in_block = False

    for line in workflow_text.splitlines():
        if not in_block:
            if line == f"{key}:":
                in_block = True
            continue
        if line and not line.startswith((" ", "\t", "#")):
            break
        block.append(line)

    if not in_block:
        raise AssertionError(f"Missing top-level '{key}:' block")

    values: dict[str, str] = {}
    for raw_line in block:
        line = raw_line.strip()
        if not line or line.startswith("#"):
            continue
        name, separator, value = line.partition(":")
        if not separator:
            raise AssertionError(f"Unsupported line in '{key}:' block: {raw_line!r}")
        values[name.strip()] = value.strip().strip("\"'")
    return values


class ReleaseWorkflowContractTests(unittest.TestCase):
    def test_release_concurrency_serializes_all_release_triggers(self) -> None:
        workflow = (REPO_ROOT / ".github" / "workflows" / "release.yml").read_text(encoding="utf-8")
        concurrency = top_level_mapping(workflow, "concurrency")

        self.assertEqual(
            concurrency.get("group"),
            "release-publish",
            "Release runs must share one static concurrency group across tag pushes and workflow_dispatch",
        )
        self.assertNotIn("${{", concurrency["group"], "Concurrency group must not depend on github.ref or event inputs")
        self.assertEqual(concurrency.get("cancel-in-progress"), "false")

    def test_release_workflow_uses_shared_version_validator(self) -> None:
        workflow = (REPO_ROOT / ".github" / "workflows" / "release.yml").read_text(encoding="utf-8")

        self.assertIn("scripts/release_version.py", workflow)
        self.assertNotIn("10#${MAJOR}", workflow, "Workflow must not compute build numbers with inline arithmetic")
        self.assertNotIn("Expected vMAJOR.MINOR.PATCH", workflow, "Workflow must not use an inline tag regex guard")

    def test_local_release_script_uses_shared_version_validator(self) -> None:
        release_script = (REPO_ROOT / "scripts" / "release.sh").read_text(encoding="utf-8")

        self.assertIn("scripts/release_version.py", release_script)
        self.assertNotIn("BUILD_NUMBER=$((10#", release_script, "Local release must not compute build numbers inline")

    def test_release_workflow_guards_state_before_build_signing_and_creation(self) -> None:
        workflow = (REPO_ROOT / ".github" / "workflows" / "release.yml").read_text(encoding="utf-8")
        guard_call = "scripts/check-release-state.sh"

        self.assertEqual(workflow.count(guard_call), 2, "Release state must be checked at start and before signing")
        first_guard = workflow.index(guard_call)
        second_guard = workflow.index(guard_call, first_guard + 1)
        build = workflow.index("- name: Build Release App")
        sign = workflow.index("- name: Generate signed Sparkle appcast")
        create = workflow.index("- name: Create Draft GitHub Release")

        self.assertLess(first_guard, build)
        self.assertLess(build, second_guard)
        self.assertLess(second_guard, sign)
        self.assertLess(sign, create)

    def test_pre_signing_guard_output_is_consumed_by_signing_step(self) -> None:
        workflow = (REPO_ROOT / ".github" / "workflows" / "release.yml").read_text(encoding="utf-8")
        pre_sign_index = workflow.index("- name: Re-check release state before signing")
        sign_index = workflow.index("- name: Generate signed Sparkle appcast")
        attest_index = workflow.index("- name: Attest build provenance")
        pre_sign_block = workflow[pre_sign_index:sign_index]
        sign_block = workflow[sign_index:attest_index]

        self.assertIn("id: release_guard", workflow[:pre_sign_index])
        self.assertIn("id: release_guard_pre_sign", pre_sign_block)
        self.assertIn(
            "PREVIOUS_PUBLISHED_TAG: ${{ steps.release_guard_pre_sign.outputs.previous_published_tag }}",
            sign_block,
        )
        self.assertNotIn("steps.release_guard.outputs.previous_published_tag", sign_block)
        self.assertIn('--previous-tag "${PREVIOUS_PUBLISHED_TAG}"', sign_block)

    def test_release_workflow_uses_create_only_gh_release(self) -> None:
        workflow = (REPO_ROOT / ".github" / "workflows" / "release.yml").read_text(encoding="utf-8")
        create_block = workflow[workflow.index("- name: Create Draft GitHub Release"):]

        self.assertNotIn("softprops/action-gh-release", workflow)
        self.assertIn("gh release create", create_block)
        self.assertIn("--draft", create_block)
        self.assertIn("--verify-tag", create_block)
        self.assertNotIn("--clobber", create_block)

    def test_release_workflow_validates_generated_appcast_fail_closed(self) -> None:
        workflow = (REPO_ROOT / ".github" / "workflows" / "release.yml").read_text(encoding="utf-8")
        sign_block = workflow[
            workflow.index("- name: Generate signed Sparkle appcast"):workflow.index("- name: Attest build provenance")
        ]

        self.assertNotIn("releases/latest/download/appcast.xml", workflow)
        self.assertNotIn("curl -fsSL", sign_block)
        self.assertIn('gh release download "${PREVIOUS_PUBLISHED_TAG}"', sign_block)
        self.assertIn("scripts/verify_sparkle_signature.swift derive", sign_block)
        self.assertIn("scripts/verify_appcast.py", sign_block)
        self.assertIn('--previous-feed "${PREVIOUS_FEED}"', sign_block)
        self.assertNotIn("cp appcast.xml", workflow)

    def test_release_dry_run_does_not_claim_target_enclosure_validation(self) -> None:
        script = (REPO_ROOT / "scripts" / "release-dry-run.sh").read_text(encoding="utf-8")

        self.assertNotIn("Target enclosure OK", script)
        self.assertNotIn("expected_enclosure", script)

    def test_local_release_validates_feed_without_overwriting_tracked_appcast(self) -> None:
        script = (REPO_ROOT / "scripts" / "release.sh").read_text(encoding="utf-8")

        self.assertIn("scripts/verify_appcast.py", script)
        self.assertNotIn('cp "${APPCAST_STAGING}/appcast.xml" "${PROJECT_DIR}/appcast.xml"', script)


class RehearsalWorkflowContractTests(unittest.TestCase):
    def setUp(self) -> None:
        self.workflow = (REPO_ROOT / ".github" / "workflows" / "release-rehearsal.yml").read_text(
            encoding="utf-8"
        )

    def test_rehearsal_workflow_is_manual_only_and_never_uses_production_secret_or_environment(self) -> None:
        self.assertIn("  workflow_dispatch:\n", self.workflow)
        self.assertNotIn("\n  push:\n", self.workflow)
        self.assertNotIn("\n  pull_request:\n", self.workflow)
        self.assertNotIn("environment:", self.workflow)
        self.assertNotIn("SPARKLE_PRIVATE_KEY", self.workflow)
        self.assertNotIn(".sparkle", self.workflow)

    def test_rehearsal_build_job_is_read_only(self) -> None:
        rehearse_block = self.workflow[
            self.workflow.index("  rehearse:") : self.workflow.index("  sandbox-draft:")
        ]
        self.assertIn("permissions:\n      contents: read", rehearse_block)
        self.assertNotIn("contents: write", rehearse_block)
        self.assertNotIn("attestations: write", rehearse_block)
        self.assertNotIn("id-token: write", rehearse_block)

    def test_sandbox_draft_job_requires_disposable_repository_and_verifies_attestation(self) -> None:
        sandbox_block = self.workflow[self.workflow.index("  sandbox-draft:") :]
        self.assertIn("github.repository != 'lazydev17/FetchFlow'", sandbox_block)
        self.assertIn("inputs.sandbox_draft == true", sandbox_block)
        self.assertIn("Refuse production repository", sandbox_block)
        self.assertIn("actions/attest@1e69f48acb82d1966a394da916b4c1698aa569d6", sandbox_block)
        self.assertIn("gh release create", sandbox_block)
        self.assertIn('--repo "${GITHUB_REPOSITORY}"', sandbox_block)
        self.assertIn("--draft", sandbox_block)
        self.assertIn("gh attestation verify", sandbox_block)
        self.assertNotIn("--verify-tag", sandbox_block)
        self.assertIn("contents: write", sandbox_block)

    def test_rehearsal_script_uses_throwaway_key_and_hardened_validator(self) -> None:
        script = (REPO_ROOT / "scripts" / "release-rehearsal.sh").read_text(encoding="utf-8")
        self.assertIn("openssl rand -base64 32", script)
        self.assertIn("verify_appcast.py", script)
        self.assertIn("verify_sparkle_signature.swift", script)
        self.assertNotIn("SPARKLE_PRIVATE_KEY", script)
        self.assertNotIn(".sparkle", script)


class LintToolingContractTests(unittest.TestCase):
    def setUp(self) -> None:
        workflow = (REPO_ROOT / ".github" / "workflows" / "ci.yml").read_text(encoding="utf-8")
        self.lint_block = workflow[workflow.index("  lint:") : workflow.index("  build-and-test:")]

    def test_lint_tools_are_pinned_and_checksum_verified_without_executable_cache_skip(self) -> None:
        expected_snippets = [
            "ACTIONLINT_VER: v1.7.12",
            "ACTIONLINT_SHA256: 8aca8db96f1b94770f1b0d72b6dddcb1ebb8123cb3712530b08cc387b349a3d8",
            "SWIFTLINT_VER: 0.65.1",
            "SWIFTLINT_SHA256: caeed6f4a679c35539ffaf124f6c4ab4a8416917f7d8796279dc52b74026059d",
            "SHELLCHECK_VER: v0.12.0",
            "SHELLCHECK_SHA256: 28827970d4166f58329182a0593f506ea54b40e34f18414ff43392baff9dc754",
            "ZIZMOR_VER: v1.33.1",
            "ZIZMOR_SHA256: 3e6a301c7a820a2501915f5a9de8c0486da82bdec7965f068477538a98743d43",
            "YAMLLINT_LOCK: .github/ci/requirements-lint.txt",
            "--require-hashes",
            "--only-binary=:all:",
            "actionlint -color .github/workflows/*.yml",
            "zizmor --offline --pedantic .github/workflows",
        ]
        for snippet in expected_snippets:
            with self.subTest(snippet=snippet):
                self.assertIn(snippet, self.lint_block)

        self.assertNotIn("if [ ! -x", self.lint_block, "Cached executables must not skip verification/extraction")
        self.assertGreaterEqual(self.lint_block.count("fetch_verified \\"), 4)
        self.assertGreaterEqual(self.lint_block.count("sha256sum -c"), 3)

    def test_yamllint_lockfile_pins_all_dependencies_with_hashes(self) -> None:
        lockfile = (REPO_ROOT / ".github" / "ci" / "requirements-lint.txt").read_text(encoding="utf-8")
        for requirement in ("yamllint==1.38.0", "pathspec==1.1.1", "PyYAML==6.0.5"):
            self.assertIn(requirement, lockfile)
        self.assertEqual(lockfile.count("--hash=sha256:"), 3)

    def test_bundle_scripts_do_not_pipe_into_grep_q_under_pipefail(self) -> None:
        for relative in ("scripts/release-dry-run.sh", "scripts/verify-bundle.sh"):
            with self.subTest(script=relative):
                text = (REPO_ROOT / relative).read_text(encoding="utf-8")
                self.assertNotIn("| grep -q", text)


class WorkflowPinningTests(unittest.TestCase):
    def test_all_workflow_actions_are_pinned_to_full_commit_shas(self) -> None:
        uses_re = re.compile(r"^\s*uses:\s*([^\s#]+)", re.MULTILINE)
        for workflow_path in sorted((REPO_ROOT / ".github" / "workflows").glob("*.yml")):
            with self.subTest(workflow=workflow_path.name):
                text = workflow_path.read_text(encoding="utf-8")
                for action_ref in uses_re.findall(text):
                    self.assertRegex(
                        action_ref,
                        r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_./-]+@[0-9a-f]{40}$",
                        f"Unpinned action reference in {workflow_path.name}: {action_ref}",
                    )


if __name__ == "__main__":
    unittest.main()
