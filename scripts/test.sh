#!/usr/bin/env bash
#
# test.sh - Automated Unit & Integration Test Runner for FetchFlow
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "$REPO_ROOT"

TEST_OUT_DIR="${REPO_ROOT}/build/ci"
DD_DIR="${FETCHFLOW_TEST_DERIVED_DATA:-${TEST_OUT_DIR}/DerivedData-Tests}"
RESULT_BUNDLE="${FETCHFLOW_TEST_XCRESULT:-${TEST_OUT_DIR}/TestUnit.xcresult}"
LOG_FILE="${FETCHFLOW_TEST_LOG:-${TEST_OUT_DIR}/build-TestUnit.log}"

mkdir -p "$TEST_OUT_DIR"
rm -rf "$RESULT_BUNDLE"

if [ -z "${DEVELOPER_DIR:-}" ] || [ "${DEVELOPER_DIR:-}" = "/Library/Developer/CommandLineTools" ]; then
    ACTIVE_DIR="$(xcode-select -p 2>/dev/null || true)"
    if [ -n "$ACTIVE_DIR" ] && [ "$ACTIVE_DIR" != "/Library/Developer/CommandLineTools" ] && [ -d "$ACTIVE_DIR" ]; then
        export DEVELOPER_DIR="$ACTIVE_DIR"
    elif [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
        export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
    fi
fi

echo "==> Running FetchFlowTests (XCTest unit, integration, and upgrade-compatibility suite)..."
set +e
xcodebuild test \
    -project FetchFlow.xcodeproj \
    -scheme FetchFlow \
    -destination 'platform=macOS' \
    -derivedDataPath "$DD_DIR" \
    -resultBundlePath "$RESULT_BUNDLE" \
    -enableCodeCoverage YES \
    -only-testing:FetchFlowTests \
    ARCHS=arm64 \
    ONLY_ACTIVE_ARCH=YES \
    CODE_SIGN_IDENTITY="-" \
    CODE_SIGN_STYLE="Manual" 2>&1 | tee "$LOG_FILE"
TEST_STATUS=${PIPESTATUS[0]}
set -e

if [ -d "$RESULT_BUNDLE" ]; then
    echo ""
    echo "==> Code Coverage Summary (informational):"
    xcrun xccov view --report --only-targets "$RESULT_BUNDLE" || true
fi

exit "$TEST_STATUS"
