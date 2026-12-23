#!/usr/bin/env bash
#
# e2e-local-transfer.sh - Nightly/pre-release local-loopback transfer E2E.
#
# Compiles the test-only libtorrent seeder and runs the Release-configuration
# local transfer XCUITest against the real FetchFlow app. No external network
# peers are used.
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "$REPO_ROOT"

if [ -z "${DEVELOPER_DIR:-}" ]; then
    if [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
        export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
    fi
fi

SEEDER_DIR="${REPO_ROOT}/build/e2e"
SEEDER_BIN="${SEEDER_DIR}/local_seeder"
mkdir -p "$SEEDER_DIR"

echo "==> Compiling local-loopback libtorrent seeder..."
xcrun clang++ \
    -std=c++17 \
    -O0 \
    -arch arm64 \
    -mmacosx-version-min=15.6 \
    -I "${REPO_ROOT}/Libraries/openssl_include" \
    -I "${REPO_ROOT}/Libraries/boost_include" \
    -I "${REPO_ROOT}/Libraries/libtorrent_include" \
    "${REPO_ROOT}/Tests/E2E/local_seeder.cpp" \
    -L "${REPO_ROOT}/Libraries" \
    -L "${REPO_ROOT}/Libraries/boost_lib" \
    -L "${REPO_ROOT}/Libraries/openssl_lib" \
    -ltorrent-rasterbar \
    -lboost_filesystem \
    -lboost_chrono \
    -lboost_random \
    -lboost_thread \
    -lssl \
    -lcrypto \
    -framework CoreFoundation \
    -framework SystemConfiguration \
    -framework Foundation \
    -o "$SEEDER_BIN"

RUN_DIR="${REPO_ROOT}/build/e2e/run"
rm -rf "$RUN_DIR"
mkdir -p "$RUN_DIR"
SESSION_ROOT="$(mktemp -d "${HOME}/Downloads/FetchFlowE2E.XXXXXX")"
DOWNLOAD_DIR="${SESSION_ROOT}/downloads"
SUPPORT_DIR="${SESSION_ROOT}/support"
mkdir -p "$DOWNLOAD_DIR" "$SUPPORT_DIR"
HELPER_PID=""
cleanup() {
    if [ -n "$HELPER_PID" ] && kill -0 "$HELPER_PID" 2>/dev/null; then
        kill "$HELPER_PID" 2>/dev/null || true
        wait "$HELPER_PID" 2>/dev/null || true
    fi
    rm -rf "$SESSION_ROOT" 2>/dev/null || true
}
trap cleanup EXIT

echo "==> Starting local tracker and seeder..."
python3 "${REPO_ROOT}/Tests/E2E/local_transfer_helper.py" "$RUN_DIR" "$SEEDER_BIN" "$DOWNLOAD_DIR" "$SUPPORT_DIR" \
    > "${RUN_DIR}/helper.log" 2>&1 &
HELPER_PID=$!

for _ in $(seq 1 150); do
    if [ -f "${RUN_DIR}/context.json" ]; then
        break
    fi
    if ! kill -0 "$HELPER_PID" 2>/dev/null; then
        echo "ERROR: local transfer helper exited early:" >&2
        cat "${RUN_DIR}/helper.log" >&2 || true
        exit 1
    fi
    sleep 0.2
done
if [ ! -f "${RUN_DIR}/context.json" ]; then
    echo "ERROR: local transfer helper did not become ready:" >&2
    cat "${RUN_DIR}/helper.log" >&2 || true
    exit 1
fi

echo "==> Running Release local-loopback transfer E2E..."
mkdir -p "${REPO_ROOT}/build/ci"
rm -rf "${REPO_ROOT}/build/ci/UITest-LocalTransfer.xcresult"
xcodebuild test \
    -project FetchFlow.xcodeproj \
    -scheme FetchFlowUITests \
    -configuration Release \
    -destination 'platform=macOS' \
    -derivedDataPath "${REPO_ROOT}/build/ci/DerivedData-UITests-LocalTransfer" \
    -resultBundlePath "${REPO_ROOT}/build/ci/UITest-LocalTransfer.xcresult" \
    -only-testing:FetchFlowUITests/LaunchSmokeTests/testLocalLoopbackTorrentTransferE2E \
    ARCHS=arm64 \
    ONLY_ACTIVE_ARCH=YES \
    CODE_SIGN_IDENTITY="-" \
    CODE_SIGN_STYLE="Manual" 2>&1 | tee "${REPO_ROOT}/build/ci/build-UITest-LocalTransfer.log"
