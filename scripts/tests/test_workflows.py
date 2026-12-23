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


class CIRequiredJobsContractTests(unittest.TestCase):
    def test_ci_gate_requires_ui_e2e_job(self) -> None:
        workflow = (REPO_ROOT / ".github" / "workflows" / "ci.yml").read_text(encoding="utf-8")
        ui_block = workflow[workflow.index("  ui-e2e:") : workflow.index("  ci-gate:")]
        gate_block = workflow[workflow.index("  ci-gate:") :]

        self.assertIn("-scheme FetchFlowUITests", ui_block)
        self.assertIn("xcodebuild test", ui_block)
        self.assertIn("-configuration Release", ui_block)
        self.assertIn("testReleaseConfigurationRealAppLaunchUI", ui_block)
        self.assertIn("Upload UI test logs and xcresult on failure", ui_block)
        self.assertIn("build/ci/UITest-Release.xcresult", ui_block)
        self.assertIn("build/ci/release-ui-support.txt", ui_block)
        self.assertIn("${HOME}/Downloads/FetchFlowReleaseUI.XXXXXX", ui_block)
        self.assertNotIn("environment:", ui_block)
        self.assertNotIn("secrets.", ui_block)

        self.assertIn("- ui-e2e", gate_block)
        self.assertIn("needs.ui-e2e.result", gate_block)
        self.assertIn('"${UI_RESULT}" != "success"', gate_block)
        for required_job in ("lint", "build-and-test", "ui-e2e"):
            with self.subTest(required_job=required_job):
                self.assertIn(f"- {required_job}", gate_block)

    def test_ci_workflow_has_no_production_secret_or_environment(self) -> None:
        workflow = (REPO_ROOT / ".github" / "workflows" / "ci.yml").read_text(encoding="utf-8")
        self.assertNotIn("SPARKLE_PRIVATE_KEY", workflow)
        self.assertNotIn("secrets.", workflow)
        self.assertNotIn("environment:", workflow)
        self.assertIn("fetchflow-ci-failure-", workflow)
        self.assertIn("fetchflow-ui-e2e-failure-", workflow)


class LocalTransferE2EContractTests(unittest.TestCase):
    def test_local_transfer_is_nightly_manual_release_config_e2e_not_required_ci(self) -> None:
        workflow = (REPO_ROOT / ".github" / "workflows" / "ui-smoke.yml").read_text(encoding="utf-8")
        job_block = workflow[workflow.index("  local-transfer-e2e:") :]
        script = (REPO_ROOT / "scripts" / "e2e-local-transfer.sh").read_text(encoding="utf-8")
        helper = (REPO_ROOT / "Tests" / "E2E" / "local_transfer_helper.py").read_text(encoding="utf-8")
        seeder = (REPO_ROOT / "Tests" / "E2E" / "local_seeder.cpp").read_text(encoding="utf-8")

        self.assertIn("  schedule:\n", workflow)
        self.assertIn("  workflow_dispatch:\n", workflow)
        self.assertNotIn("  pull_request:\n", workflow)
        self.assertIn("./scripts/e2e-local-transfer.sh", job_block)
        self.assertIn("Upload local transfer logs and xcresult on failure", job_block)
        self.assertNotIn("environment:", workflow)
        self.assertNotIn("secrets.", workflow)
        self.assertNotIn("SPARKLE_PRIVATE_KEY", workflow)

        self.assertIn("-scheme FetchFlowUITests", script)
        self.assertIn("-configuration Release", script)
        self.assertIn("testLocalLoopbackTorrentTransferE2E", script)
        self.assertIn("Tests/E2E/local_seeder.cpp", script)
        self.assertIn("127.0.0.1", helper)
        self.assertIn("local_peer_class_id", seeder)
        self.assertIn("upload_limit", seeder)

        ci_workflow = (REPO_ROOT / ".github" / "workflows" / "ci.yml").read_text(encoding="utf-8")
        self.assertNotIn("testLocalLoopbackTorrentTransferE2E", ci_workflow)

    def test_ui_smoke_workflow_runs_full_debug_suite_and_uploads_failure_artifacts(self) -> None:
        workflow = (REPO_ROOT / ".github" / "workflows" / "ui-smoke.yml").read_text(encoding="utf-8")
        ui_block = workflow[workflow.index("  ui-smoke:") : workflow.index("  local-transfer-e2e:")]
        local_block = workflow[workflow.index("  local-transfer-e2e:") :]

        self.assertIn("name: UI Launch Smoke (Non-Required)", workflow)
        self.assertIn("nightly", workflow.lower())
        self.assertIn("pre-release", workflow.lower())
        self.assertIn("local-loopback", workflow)

        self.assertIn("xcodebuild test", ui_block)
        self.assertIn("-scheme FetchFlowUITests", ui_block)
        self.assertNotIn("-only-testing", ui_block, "ui-smoke job must run the full Debug UI suite")
        self.assertNotIn("-configuration Release", ui_block, "ui-smoke job runs the Debug UI suite")
        self.assertIn("if: failure()", ui_block)
        self.assertIn("fetchflow-ui-smoke-failure-", ui_block)
        self.assertIn("build/ci/build-UITest.log", ui_block)
        self.assertIn("build/ci/UITest.xcresult", ui_block)

        self.assertIn("./scripts/e2e-local-transfer.sh", local_block)
        self.assertIn("if: failure()", local_block)
        self.assertIn("fetchflow-local-transfer-failure-", local_block)
        self.assertIn("build/ci/build-UITest-LocalTransfer.log", local_block)
        self.assertIn("build/ci/UITest-LocalTransfer.xcresult", local_block)
        self.assertIn("build/e2e/run/helper.log", local_block)
        self.assertIn("build/e2e/run/seeder.log", local_block)


class ReleaseLaunchSmokeContractTests(unittest.TestCase):
    def test_packaged_zip_app_runs_launch_smoke_during_release_dry_run(self) -> None:
        dry_run = (REPO_ROOT / "scripts" / "release-dry-run.sh").read_text(encoding="utf-8")
        smoke = (REPO_ROOT / "scripts" / "release-smoke.sh").read_text(encoding="utf-8")

        extract_index = dry_run.index('ditto -x -k "$ZIP_PATH" "$EXTRACT_DIR"')
        seal_index = dry_run.index('codesign --verify --deep --strict "${EXTRACT_DIR}/FetchFlow.app"')
        smoke_index = dry_run.index('"${REPO_ROOT}/scripts/release-smoke.sh" "${EXTRACT_DIR}/FetchFlow.app"')
        self.assertLess(extract_index, seal_index)
        self.assertLess(seal_index, smoke_index)

        self.assertNotIn("SPARKLE_PRIVATE_KEY", dry_run)
        self.assertNotIn("secrets.", dry_run)
        self.assertNotIn("-FetchFlowUITestMode", dry_run)

        self.assertIn("FETCHFLOW_SUPPORT_DIR", smoke)
        self.assertIn('${HOME}/Downloads/FetchFlowSmoke.XXXXXX', smoke)
        self.assertNotIn("-FetchFlowUITestMode", smoke)
        self.assertNotIn("FETCHFLOW_E2E_STORAGE_ISOLATION", smoke)
        self.assertNotIn("SPARKLE_PRIVATE_KEY", smoke)
        self.assertNotIn("secrets.", smoke)
        self.assertIn("CGWindowListCopyWindowInfo", smoke)

    def test_release_workflow_runs_packaging_smoke_before_signing(self) -> None:
        workflow = (REPO_ROOT / ".github" / "workflows" / "release.yml").read_text(encoding="utf-8")
        build_index = workflow.index("- name: Build Release App")
        dry_run_index = workflow.index("- name: Run bundle verification & packaging dry-run")
        signing_index = workflow.index("- name: Generate signed Sparkle appcast")
        draft_index = workflow.index("- name: Create Draft GitHub Release")
        self.assertLess(build_index, dry_run_index)
        self.assertLess(dry_run_index, signing_index)
        self.assertLess(signing_index, draft_index)
        dry_run_block = workflow[dry_run_index:signing_index]
        self.assertIn("./scripts/release-dry-run.sh", dry_run_block)
        self.assertIn('build/DerivedData/Build/Products/Release/FetchFlow.app', dry_run_block)
        self.assertIn('DRY_RUN_KEEP: "1"', dry_run_block)
        self.assertNotIn("SPARKLE_PRIVATE_KEY", dry_run_block)
        self.assertNotIn("secrets.", dry_run_block)

    def test_release_workflow_keeps_production_secret_in_signing_step_only(self) -> None:
        workflow = (REPO_ROOT / ".github" / "workflows" / "release.yml").read_text(encoding="utf-8")
        signing_index = workflow.index("- name: Generate signed Sparkle appcast")
        attest_index = workflow.index("- name: Attest build provenance")
        signing_block = workflow[signing_index:attest_index]

        self.assertNotIn("SPARKLE_PRIVATE_KEY", workflow[:signing_index])
        self.assertNotIn("secrets.", workflow[:signing_index])
        self.assertIn("SPARKLE_KEY: ${{ secrets.SPARKLE_PRIVATE_KEY }}", signing_block)


class TestOnlyPathIsolationContractTests(unittest.TestCase):
    def test_non_release_workflows_do_not_reference_production_secret_or_environment(self) -> None:
        for name in ("ci.yml", "ui-smoke.yml", "release-rehearsal.yml", "codeql.yml"):
            with self.subTest(workflow=name):
                workflow = (REPO_ROOT / ".github" / "workflows" / name).read_text(encoding="utf-8")
                self.assertNotIn("SPARKLE_PRIVATE_KEY", workflow)
                self.assertNotIn("secrets.", workflow)
                self.assertNotIn("environment:", workflow)

    def test_test_smoke_and_rehearsal_scripts_do_not_reference_production_secret(self) -> None:
        for relative in (
            "scripts/release-dry-run.sh",
            "scripts/release-smoke.sh",
            "scripts/e2e-local-transfer.sh",
            "scripts/test.sh",
            "scripts/ci.sh",
            "scripts/release-rehearsal.sh",
        ):
            with self.subTest(script=relative):
                text = (REPO_ROOT / relative).read_text(encoding="utf-8")
                self.assertNotIn("SPARKLE_PRIVATE_KEY", text)
                self.assertNotIn("${{ secrets.", text)
                self.assertNotIn(".sparkle", text)

        for relative in (
            "Tests/E2E/local_transfer_helper.py",
            "Tests/E2E/local_seeder.cpp",
        ):
            with self.subTest(file=relative):
                text = (REPO_ROOT / relative).read_text(encoding="utf-8")
                self.assertNotIn("SPARKLE_PRIVATE_KEY", text)
                self.assertNotIn("${{ secrets.", text)


class DocumentationContractTests(unittest.TestCase):
    def test_e2e_testing_documentation_exists_and_documents_tiers_hooks_and_identifiers(self) -> None:
        doc_path = REPO_ROOT / "docs" / "E2E_TESTING.md"
        self.assertTrue(doc_path.is_file(), "docs/E2E_TESTING.md must exist")
        text = doc_path.read_text(encoding="utf-8")

        expected_snippets = [
            # Tiers and gates
            "Required PR gate",
            "Nightly / manual extended E2E",
            "Release workflow gate",
            "Manual-only pre-release checks",
            "ci-gate",
            "build-and-test",
            "ui-e2e",
            "UI Launch Smoke (Non-Required)",
            "release-dry-run.sh",
            "release-smoke.sh",
            "testReleaseConfigurationRealAppLaunchUI",
            "testLocalLoopbackTorrentTransferE2E",
            "release-ui-support.txt",
            "FETCHFLOW_E2E_STORAGE_ISOLATION=1",
            "local peer class",
            "RELEASE_CHECKLIST.md",
            # Accessibility identifier contract
            "addTorrentButton",
            "playPauseButton",
            "deleteSelectedButton",
            "detailsButton",
            "filterMenu",
            "dismissWarningButton",
            "selectAllTorrentsToggle",
            "dropZoneLabel",
            "torrentCheckbox-",
            "torrentName-",
            "torrentStatus-",
            "addSourcePicker",
            "magnetField",
            "pasteMagnetButton",
            "browseTorrentFileButton",
            "chooseDestinationButton",
            "addTorrentErrorLabel",
            "cancelAddTorrentButton",
            "submitAddTorrentButton",
            "settingsTab-",
            "chooseFolderButton",
            "useDefaultFolderButton",
            "autoStartDownloadsToggle",
            "notifyOnCompletionToggle",
            "autoCheckUpdatesToggle",
            "installedVersionLabel",
            "checkNowButton",
            "limitDownloadRateToggle",
            "limitUploadRateToggle",
            "maxActiveTorrentsStepper",
            "networkInterfacePicker",
            "killSwitchToggle",
            "autoEcoOnBatteryToggle",
            "aboutVersionLabel",
            "inspectorTab-",
            "inspectorCloseButton",
            "settingsWindow",
            # Launch/test hooks and engine modes
            "-FetchFlowUITestMode",
            "FETCHFLOW_TEST_DEFAULTS_SUITE",
            "FETCHFLOW_SUPPORT_DIR",
            "FETCHFLOW_E2E_STORAGE_ISOLATION",
            "FETCHFLOW_E2E_DOWNLOAD_DIR",
            "offline test engine",
            "real online engine",
            "#if DEBUG",
            "XCTSkip",
            # Local commands
            "./scripts/test.sh",
            "./scripts/release-dry-run.sh",
            "./scripts/release-smoke.sh",
            "./scripts/e2e-local-transfer.sh",
            "xcodebuild test",
            "-scheme FetchFlowUITests",
            "-configuration Release",
            "-only-testing:FetchFlowUITests/LaunchSmokeTests/testReleaseConfigurationRealAppLaunchUI",
            'CODE_SIGN_IDENTITY="-"',
            'CODE_SIGN_STYLE="Manual"',
            "ARCHS=arm64",
            "ONLY_ACTIVE_ARCH=YES",
            # Failure artifacts
            "fetchflow-ci-failure-",
            "fetchflow-ui-e2e-failure-",
            "fetchflow-ui-smoke-failure-",
            "fetchflow-local-transfer-failure-",
            "build/ci/UITest.xcresult",
            "build/ci/UITest-Release.xcresult",
            "build/ci/UITest-LocalTransfer.xcresult",
            "build/e2e/run/helper.log",
            "build/e2e/run/seeder.log",
            # Deterministic loopback fixture
            "127.0.0.1",
            "makes no external network",
            "DHT, LSD, UPnP, and NAT-PMP",
            "1 MiB",
            "32 KiB",
            "SHA-256",
        ]
        for snippet in expected_snippets:
            with self.subTest(snippet=snippet):
                self.assertIn(snippet, text)

    def test_release_docs_reference_automated_e2e_gates(self) -> None:
        releasing = (REPO_ROOT / "docs" / "RELEASING.md").read_text(encoding="utf-8")
        for snippet in (
            "E2E_TESTING.md",
            "ci-gate",
            "release-dry-run.sh",
            "release-smoke.sh",
            "UI Launch Smoke (Non-Required)",
            "local-loopback",
        ):
            with self.subTest(document="RELEASING.md", snippet=snippet):
                self.assertIn(snippet, releasing)

        checklist = (REPO_ROOT / "docs" / "RELEASE_CHECKLIST.md").read_text(encoding="utf-8")
        for snippet in (
            "E2E_TESTING.md",
            "Automated CI",
            "manual-only",
            "Gatekeeper",
            "security-scoped bookmark",
            "Local Network",
            "Kill Switch",
            "Eco Mode",
            "Notify when download completes",
            "Sparkle 2",
        ):
            with self.subTest(document="RELEASE_CHECKLIST.md", snippet=snippet):
                self.assertIn(snippet, checklist)
        self.assertGreaterEqual(
            checklist.count("- [ ]"),
            14,
            "Manual pre-release checklist items must not be deleted when adding automated coverage notes",
        )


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


class E2EUITestContractTests(unittest.TestCase):
    def test_key_controls_expose_stable_accessibility_identifiers(self) -> None:
        expected_identifiers = {
            "FetchFlow/ContentView.swift": [
                "addTorrentButton",
                "playPauseButton",
                "deleteSelectedButton",
                "detailsButton",
                "filterMenu",
            ],
            "FetchFlow/FileList.swift": [
                "selectAllTorrentsToggle",
                "torrentCheckbox-",
                "torrentName-",
                "dropZoneLabel",
            ],
            "FetchFlow/AddTorrentSheet.swift": [
                "addSourcePicker",
                "magnetField",
                "pasteMagnetButton",
                "browseTorrentFileButton",
                "chooseDestinationButton",
                "addTorrentErrorLabel",
                "cancelAddTorrentButton",
                "submitAddTorrentButton",
            ],
            "FetchFlow/SettingsView.swift": [
                "settingsTab-",
                "chooseFolderButton",
                "useDefaultFolderButton",
                "autoStartDownloadsToggle",
                "notifyOnCompletionToggle",
                "autoCheckUpdatesToggle",
                "installedVersionLabel",
                "checkNowButton",
                "limitDownloadRateToggle",
                "limitUploadRateToggle",
                "maxActiveTorrentsStepper",
                "networkInterfacePicker",
                "killSwitchToggle",
                "autoEcoOnBatteryToggle",
                "aboutVersionLabel",
            ],
            "FetchFlow/TorrentInspectorView.swift": [
                "inspectorTab-",
                "inspectorCloseButton",
            ],
        }
        for relative_path, identifiers in expected_identifiers.items():
            with self.subTest(file=relative_path):
                text = (REPO_ROOT / relative_path).read_text(encoding="utf-8")
                for identifier in identifiers:
                    self.assertIn(identifier, text)

    def test_settings_app_storage_uses_isolated_engine_defaults_store(self) -> None:
        settings = (REPO_ROOT / "FetchFlow" / "SettingsView.swift").read_text(encoding="utf-8")
        unisolated = re.findall(r'@AppStorage\("[^"]+"\)', settings)
        self.assertEqual(unisolated, [], "All @AppStorage properties must honor EngineSettings.userDefaults")

    def test_launch_test_hooks_are_explicitly_gated(self) -> None:
        app_source = (REPO_ROOT / "FetchFlow" / "FetchFlowApp.swift").read_text(encoding="utf-8")
        self.assertIn('arguments.contains("-FetchFlowUITestMode")', app_source)
        self.assertIn('environment["FETCHFLOW_E2E_STORAGE_ISOLATION"] == "1"', app_source)
        self.assertIn("guard isTestHost || isUITestMode || isE2EStorageIsolation else { return nil }", app_source)
        self.assertIn("FETCHFLOW_TEST_DEFAULTS_SUITE", app_source)
        self.assertIn("FETCHFLOW_SUPPORT_DIR", app_source)
        self.assertIn("FETCHFLOW_E2E_DOWNLOAD_DIR", app_source)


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
