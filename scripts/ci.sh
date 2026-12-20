#!/usr/bin/env bash
#
# ci.sh - Local and CI verification entrypoint for FetchFlow.
#
# Reproduces the checks run by GitHub Actions:
#   1. Validates vendored dependencies in Libraries/
#   2. Lints property lists, XML, project file, shell scripts, and SwiftLint
#   3. Performs clean unsigned (ad-hoc) Debug and Release arm64 builds
#   4. Validates the Release FetchFlow.app bundle via verify-bundle.sh
#   5. Runs FetchFlowTests unit, integration, and upgrade-compatibility suite
#   6. Enforces the compiler/toolchain warning ratchet via check-warnings.py
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "$REPO_ROOT"

CI_DIR="${REPO_ROOT}/build/ci"
mkdir -p "$CI_DIR"

# ---------------------------------------------------------------------------
# 0. Select Xcode toolchain
# ---------------------------------------------------------------------------
if [ -z "${DEVELOPER_DIR:-}" ] || [ "${DEVELOPER_DIR:-}" = "/Library/Developer/CommandLineTools" ]; then
    ACTIVE_DIR="$(xcode-select -p 2>/dev/null || true)"
    if [ -n "$ACTIVE_DIR" ] && [ "$ACTIVE_DIR" != "/Library/Developer/CommandLineTools" ] && [ -d "$ACTIVE_DIR" ]; then
        export DEVELOPER_DIR="$ACTIVE_DIR"
    elif [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
        export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
    fi
fi

echo "==> Toolchain:"
xcodebuild -version
swift --version

# ---------------------------------------------------------------------------
# 1. Verify vendored binary dependencies
# ---------------------------------------------------------------------------
echo ""
echo "==> Verifying vendored dependencies in Libraries/..."
REQUIRED_LIBS=(
    "Libraries/libtorrent-rasterbar.a"
    "Libraries/openssl_lib/libssl.a"
    "Libraries/openssl_lib/libcrypto.a"
    "Libraries/boost_lib/libboost_filesystem.a"
    "Libraries/boost_lib/libboost_thread.a"
    "Libraries/Sparkle.framework/Sparkle"
)
for lib in "${REQUIRED_LIBS[@]}"; do
    if [ ! -e "$lib" ]; then
        echo "ERROR: Missing vendored dependency: $lib" >&2
        exit 1
    fi
done
echo "    All required vendored dependencies present."

# ---------------------------------------------------------------------------
# 2. Config, plist, XML, script & SwiftLint checks
# ---------------------------------------------------------------------------
echo ""
echo "==> Validating project.pbxproj, Info.plist, entitlements, XML, and scripts..."
plutil -lint FetchFlow.xcodeproj/project.pbxproj FetchFlow/Info.plist FetchFlow/FetchFlow.entitlements
xmllint --noout appcast.xml FetchFlow.xcodeproj/xcshareddata/xcschemes/*.xcscheme
bash -n scripts/*.sh

if [ "${CI_SKIP_LINT:-0}" != "1" ]; then
    if command -v shellcheck >/dev/null 2>&1; then
        shellcheck -S warning scripts/*.sh
    else
        echo "    Note: shellcheck not installed locally; skipping (enforced in CI lint job)."
    fi

    if command -v swiftlint >/dev/null 2>&1; then
        swiftlint lint --strict --baseline .github/ci/swiftlint-baseline.json
        SWIFTLINT_CURRENT="${CI_DIR}/swiftlint-current.json"
        swiftlint lint --reporter json --quiet > "$SWIFTLINT_CURRENT"
        python3 scripts/check_swiftlint_baseline.py \
            --baseline .github/ci/swiftlint-baseline.json \
            --current "$SWIFTLINT_CURRENT"
    elif [ "${CI:-false}" = "true" ]; then
        echo "ERROR: swiftlint is required in CI." >&2
        exit 1
    else
        echo "    Note: swiftlint not installed locally; skipping."
    fi
fi

# ---------------------------------------------------------------------------
# 3. Clean Debug & Release arm64 unsigned (ad-hoc) builds
# ---------------------------------------------------------------------------
run_build() {
    local config="$1"
    local dd_dir="${CI_DIR}/DerivedData-${config}"
    local xcresult="${CI_DIR}/${config}.xcresult"
    local log_file="${CI_DIR}/build-${config}.log"

    rm -rf "$xcresult"
    echo ""
    echo "==> Building FetchFlow (${config}, arm64, ad-hoc unsigned)..."
    set +e
    xcodebuild \
        -project FetchFlow.xcodeproj \
        -scheme FetchFlow \
        -configuration "$config" \
        -destination 'platform=macOS' \
        -derivedDataPath "$dd_dir" \
        -resultBundlePath "$xcresult" \
        ARCHS=arm64 \
        ONLY_ACTIVE_ARCH=YES \
        CODE_SIGN_IDENTITY="-" \
        CODE_SIGN_STYLE="Manual" \
        clean build 2>&1 | tee "$log_file"
    local status=${PIPESTATUS[0]}
    set -e
    if [ "$status" -ne 0 ]; then
        echo "ERROR: xcodebuild (${config}) failed with exit code ${status}." >&2
        return "$status"
    fi
}

run_build "Debug"
run_build "Release"

# ---------------------------------------------------------------------------
# 4. Verify assembled Release bundle & run release packaging dry-run
# ---------------------------------------------------------------------------
echo ""
echo "==> Verifying Release bundle..."
RELEASE_APP="${CI_DIR}/DerivedData-Release/Build/Products/Release/FetchFlow.app"
./scripts/verify-bundle.sh "$RELEASE_APP"

if [ "${CI_SKIP_RELEASE_DRY_RUN:-0}" != "1" ]; then
    echo ""
    ./scripts/release-dry-run.sh "$RELEASE_APP"
fi

# ---------------------------------------------------------------------------
# 5. Warning ratchet check for builds
# ---------------------------------------------------------------------------
echo ""
python3 ./scripts/check-warnings.py "${CI_DIR}/build-Debug.log" "${CI_DIR}/build-Release.log"

# ---------------------------------------------------------------------------
# 6. Automated Unit & Upgrade-Compatibility Tests (skip if CI_SKIP_TESTS=1)
# ---------------------------------------------------------------------------
if [ "${CI_SKIP_TESTS:-0}" != "1" ]; then
    echo ""
    ./scripts/test.sh
    echo ""
    python3 ./scripts/check-warnings.py --targets 2 "${CI_DIR}/build-TestUnit.log"
fi

echo ""
echo "CI checks passed."
