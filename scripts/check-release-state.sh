#!/usr/bin/env bash
#
# check-release-state.sh - Fail-closed preflight for FetchFlow release state.
#
# Reads the triggering event, target tag, current checkout, remote tags, and
# GitHub release state, then delegates validation to release_guard.py.
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "$REPO_ROOT"

if [ -z "${TAG:-}" ]; then
    echo "ERROR: TAG is required." >&2
    exit 1
fi
if [ -z "${EVENT_NAME:-}" ]; then
    echo "ERROR: EVENT_NAME is required." >&2
    exit 1
fi
if [ -z "${REPO:-}" ]; then
    echo "ERROR: REPO is required." >&2
    exit 1
fi
if [ -z "${GH_TOKEN:-}" ]; then
    echo "ERROR: GH_TOKEN is required to inspect release state." >&2
    exit 1
fi

git fetch origin '+refs/heads/main:refs/remotes/origin/main'
git fetch origin '+refs/tags/v*:refs/tags/v*'

HEAD_SHA="$(git rev-parse HEAD)"
MAIN_SHA="$(git rev-parse refs/remotes/origin/main)"
if ! TAG_COMMIT="$(git rev-parse --verify "refs/tags/${TAG}^{commit}" 2>/dev/null)"; then
    echo "ERROR: Tag '${TAG}' does not resolve to a commit." >&2
    exit 1
fi

if git merge-base --is-ancestor "${HEAD_SHA}" "${MAIN_SHA}"; then
    HEAD_IS_ANCESTOR="true"
else
    HEAD_IS_ANCESTOR="false"
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT

python3 - "${TMP_DIR}/tags.json" <<'PY'
import json
import subprocess
import sys

format_string = "%(refname:short)\t%(objectname)\t%(*objectname)"
output = subprocess.check_output(
    ["git", "for-each-ref", f"--format={format_string}", "refs/tags"],
    text=True,
)
tags = []
for line in output.splitlines():
    parts = line.split("\t")
    name = parts[0]
    object_name = parts[1] if len(parts) > 1 else ""
    peeled_name = parts[2] if len(parts) > 2 else ""
    tags.append({"name": name, "commit": peeled_name or object_name})
with open(sys.argv[1], "w", encoding="utf-8") as output_file:
    json.dump(tags, output_file)
PY

gh api --paginate --slurp "repos/${REPO}/releases?per_page=100" \
    | python3 -c 'import json, sys; pages = json.load(sys.stdin); print(json.dumps([release for page in pages for release in page]))' \
    > "${TMP_DIR}/releases.json"

python3 "${SCRIPT_DIR}/release_guard.py" check \
    --event "${EVENT_NAME}" \
    --tag "${TAG}" \
    --head "${HEAD_SHA}" \
    --tag-commit "${TAG_COMMIT}" \
    --event-created "${EVENT_CREATED:-}" \
    --event-forced "${EVENT_FORCED:-}" \
    --head-is-ancestor-of-main "${HEAD_IS_ANCESTOR}" \
    --tags-json "${TMP_DIR}/tags.json" \
    --releases-json "${TMP_DIR}/releases.json" \
    --github-output "${GITHUB_OUTPUT:-}"
