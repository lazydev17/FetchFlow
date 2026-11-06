#!/usr/bin/env bash
#
# test.sh - Automated Test Runner for FetchFlow
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
SRC_DIR="${PROJECT_ROOT}/TorrentClient/FetchFlow"
TEST_DIR="${PROJECT_ROOT}/TorrentClient/Tests"

# Locate built Frameworks directory in DerivedData
DERIVED_APP=$(find "${HOME}/Library/Developer/Xcode/DerivedData" -type d -name "FetchFlow.app" -path "*/Products/Debug/*" 2>/dev/null | head -n 1)

if [ -z "${DERIVED_APP}" ]; then
    echo "Building FetchFlow before running tests..."
    DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild build \
        -project "${PROJECT_ROOT}/TorrentClient/FetchFlow.xcodeproj" \
        -scheme FetchFlow \
        -configuration Debug \
        -destination "platform=macOS" \
        CODE_SIGN_IDENTITY="" CODE_SIGNING_ALLOWED=NO > /dev/null
    DERIVED_APP=$(find "${HOME}/Library/Developer/Xcode/DerivedData" -type d -name "FetchFlow.app" -path "*/Products/Debug/*" 2>/dev/null | head -n 1)
fi

FRAMEWORKS_DIR="${DERIVED_APP}/Contents/Frameworks"
BIN_OUTPUT="/tmp/fetchflow_tests_runner"

# Compile automated tests
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swiftc \
    -o "${BIN_OUTPUT}" \
    -F "${FRAMEWORKS_DIR}" \
    -Xlinker -rpath -Xlinker "${FRAMEWORKS_DIR}" \
    "${SRC_DIR}/Models.swift" \
    "${SRC_DIR}/EngineSettings.swift" \
    "${SRC_DIR}/NetworkInterfaceService.swift" \
    "${TEST_DIR}/AutomatedTests.swift"

# Execute test suite
export DYLD_FRAMEWORK_PATH="${FRAMEWORKS_DIR}"
"${BIN_OUTPUT}"
