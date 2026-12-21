#!/usr/bin/env bash
#
# release.sh - Complete local release orchestrator for FetchFlow.
#
# Pipeline:
#   1. Clean Release build for Apple Silicon (arm64)
#   2. Package FetchFlow-<version>.dmg with /Applications link & .sha256
#   3. Package FetchFlow-<version>.zip for Sparkle auto-updates & .sha256
#   4. Validate inputs, sign releases/appcast.xml using vendored Sparkle tools & EdDSA key
#   5. Output formatted GitHub Release notes with Gatekeeper instructions & checksums
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
APP_NAME="FetchFlow"

cd "$PROJECT_DIR"

# Determine, validate, and compute Version & Build through the shared validator.
RAW_TAG="${1:-}"
if [ -z "$RAW_TAG" ]; then
    RAW_VERSION="$(grep -m 1 "MARKETING_VERSION" "${PROJECT_DIR}/${APP_NAME}.xcodeproj/project.pbxproj" | awk -F '=' '{print $2}' | tr -d ' ;"')"
    RAW_TAG="v${RAW_VERSION#v}"
elif [[ "$RAW_TAG" != v* ]]; then
    RAW_TAG="v${RAW_TAG}"
fi

VERSION_INFO="$(python3 "${PROJECT_DIR}/scripts/release_version.py" "$RAW_TAG" --format tsv)"
IFS=$'\t' read -r TAG VERSION BUILD_NUMBER <<< "$VERSION_INFO"

# ---------------------------------------------------------------------------
# Preconditions
# ---------------------------------------------------------------------------
SPARKLE_BIN="${PROJECT_DIR}/scripts/bin/generate_appcast"
SPARKLE_KEY="${PROJECT_DIR}/.sparkle/sparkle_priv.key"

if [ ! -x "$SPARKLE_BIN" ]; then
    echo "ERROR: Sparkle generate_appcast tool not found or not executable at: $SPARKLE_BIN"
    exit 1
fi

if [ ! -f "$SPARKLE_KEY" ]; then
    echo "ERROR: Sparkle private key not found at: $SPARKLE_KEY"
    exit 1
fi

echo "======================================================================"
echo " Preparing Release: ${APP_NAME} ${VERSION} (Build ${BUILD_NUMBER}) [${TAG}]"
echo " Target Architecture: Apple Silicon (arm64)"
echo "======================================================================"

BUILD_OUTPUT="${PROJECT_DIR}/build/DerivedData"
APP_DIR="${BUILD_OUTPUT}/Build/Products/Release/${APP_NAME}.app"
DIST_DIR="${PROJECT_DIR}/releases"
mkdir -p "$DIST_DIR"

# ---------------------------------------------------------------------------
# 1. Build Release Scheme
# ---------------------------------------------------------------------------
echo ""
echo "--> Step 1: Building Release application..."

DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild clean build \
    -project "${APP_NAME}.xcodeproj" \
    -scheme "$APP_NAME" \
    -configuration Release \
    -derivedDataPath "$BUILD_OUTPUT" \
    MARKETING_VERSION="$VERSION" \
    CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
    ARCHS="arm64" \
    ONLY_ACTIVE_ARCH=YES \
    CODE_SIGN_IDENTITY="-" \
    CODE_SIGN_STYLE="Manual" \
    -quiet

if [ ! -d "$APP_DIR" ]; then
    echo "ERROR: Build failed; ${APP_DIR} does not exist."
    exit 1
fi
echo "    App successfully built at: ${APP_DIR}"

# ---------------------------------------------------------------------------
# Pre-Flight Verification Gate
# ---------------------------------------------------------------------------
echo ""
echo "--> Pre-Flight Gate: Validating application bundle..."
"${PROJECT_DIR}/scripts/verify-bundle.sh" "$APP_DIR" "$VERSION"

# ---------------------------------------------------------------------------
# 2. Package DMG (Installer for New Users)
# ---------------------------------------------------------------------------
echo ""
echo "--> Step 2: Packaging Distribution DMG..."
"${PROJECT_DIR}/scripts/make-dmg.sh" "$APP_DIR"
DMG_PATH="${DIST_DIR}/${APP_NAME}-${VERSION}.dmg"

# ---------------------------------------------------------------------------
# 3. Package ZIP (Sparkle Updater Archive)
# ---------------------------------------------------------------------------
echo ""
echo "--> Step 3: Packaging Sparkle update ZIP archive..."
ZIP_NAME="${APP_NAME}-${VERSION}.zip"
ZIP_PATH="${DIST_DIR}/${ZIP_NAME}"
rm -f "$ZIP_PATH"

ditto -c -k --sequesterRsrc --keepParent "$APP_DIR" "$ZIP_PATH"
(cd "$DIST_DIR" && shasum -a 256 "$ZIP_NAME" > "${ZIP_NAME}.sha256")

echo "    ZIP successfully packaged: ${ZIP_PATH}"
echo "    SHA-256: $(cat "${ZIP_PATH}.sha256")"

# ---------------------------------------------------------------------------
# 4. Generate, Sign & Validate Sparkle appcast.xml (Staging Directory)
# ---------------------------------------------------------------------------
echo ""
echo "--> Step 4: Signing and validating Sparkle appcast.xml..."
REPO_SLUG="${RELEASE_REPO:-lazydev17/FetchFlow}"
DOWNLOAD_URL_PREFIX="https://github.com/${REPO_SLUG}/releases/download/${TAG}/"

# Use a dedicated staging directory so generate_appcast only indexes the new zip.
APPCAST_ROOT="$(mktemp -d -t "sparkle_stage_${APP_NAME}")"
APPCAST_STAGING="${APPCAST_ROOT}/archives"
PREVIOUS_FEED="${APPCAST_ROOT}/previous-appcast.xml"
mkdir -p "$APPCAST_STAGING"
trap 'rm -rf "$APPCAST_ROOT" 2>/dev/null || true' EXIT
cp "$ZIP_PATH" "$APPCAST_STAGING/"

APP_PLIST="${APP_DIR}/Contents/Info.plist"
APP_PUBLIC_KEY="$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$APP_PLIST")"
KEY_PUBLIC_KEY="$(swift "${PROJECT_DIR}/scripts/verify_sparkle_signature.swift" derive < "$SPARKLE_KEY")"
if [ "$KEY_PUBLIC_KEY" != "$APP_PUBLIC_KEY" ]; then
    echo "ERROR: Sparkle private key does not match the app's SUPublicEDKey." >&2
    exit 1
fi

PREVIOUS_TAG=""
if [ -n "${PREVIOUS_APPCAST_FILE:-}" ]; then
    cp "$PREVIOUS_APPCAST_FILE" "$PREVIOUS_FEED"
else
    RELEASES_FILE="${APPCAST_ROOT}/releases.json"
    gh api --paginate --slurp "repos/${REPO_SLUG}/releases?per_page=100" \
        | python3 -c 'import json, sys; pages = json.load(sys.stdin); print(json.dumps([release for page in pages for release in page]))' \
        > "$RELEASES_FILE"
    PREVIOUS_TAG="$(python3 - "$PROJECT_DIR/scripts" "$RELEASES_FILE" <<'PY'
import json
import sys

sys.path.insert(0, sys.argv[1])
from release_guard import previous_published_tag

with open(sys.argv[2], encoding="utf-8") as releases_file:
    print(previous_published_tag(json.load(releases_file)) or "")
PY
)"
    if [ -n "$PREVIOUS_TAG" ]; then
        gh release download "$PREVIOUS_TAG" \
            --repo "$REPO_SLUG" \
            --pattern appcast.xml \
            --dir "$APPCAST_ROOT"
        if [ ! -f "${APPCAST_ROOT}/appcast.xml" ]; then
            echo "ERROR: Published release ${PREVIOUS_TAG} has no appcast.xml asset." >&2
            exit 1
        fi
        mv "${APPCAST_ROOT}/appcast.xml" "$PREVIOUS_FEED"
    else
        cat > "$PREVIOUS_FEED" <<'EOF'
<?xml version="1.0" standalone="yes"?>
<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0">
  <channel>
    <title>FetchFlow</title>
  </channel>
</rss>
EOF
    fi
fi

cp "$PREVIOUS_FEED" "${APPCAST_STAGING}/appcast.xml"

"$SPARKLE_BIN" \
    --download-url-prefix "$DOWNLOAD_URL_PREFIX" \
    --ed-key-file "$SPARKLE_KEY" \
    --maximum-versions 0 \
    --maximum-deltas 0 \
    "$APPCAST_STAGING"

python3 "${PROJECT_DIR}/scripts/verify_appcast.py" \
    --feed "${APPCAST_STAGING}/appcast.xml" \
    --previous-feed "$PREVIOUS_FEED" \
    --previous-tag "$PREVIOUS_TAG" \
    --target-version "$VERSION" \
    --target-build "$BUILD_NUMBER" \
    --target-tag "$TAG" \
    --zip "$ZIP_PATH" \
    --app-info-plist "$APP_PLIST" \
    --repository "$REPO_SLUG"

cp "${APPCAST_STAGING}/appcast.xml" "${DIST_DIR}/appcast.xml"
echo "    releases/appcast.xml validated and cryptographically signed with EdDSA."

# ---------------------------------------------------------------------------
# Summary & Release Notes
# ---------------------------------------------------------------------------
DMG_HASH="$(cat "${DMG_PATH}.sha256" | awk '{print $1}')"
ZIP_HASH="$(cat "${ZIP_PATH}.sha256" | awk '{print $1}')"

echo ""
echo "======================================================================"
echo " RELEASE ARTIFACTS READY:"
echo "======================================================================"
echo " DMG:     ${DMG_PATH}"
echo " ZIP:     ${ZIP_PATH}"
echo " APPCAST: ${DIST_DIR}/appcast.xml"
echo ""
echo "----------------------------------------------------------------------"
echo " SUGGESTED GITHUB RELEASE NOTES:"
echo "----------------------------------------------------------------------"
cat <<EOF
## FetchFlow ${TAG}

### What's New
- Native Apple Silicon (arm64) high-performance BitTorrent engine powered by libtorrent-rasterbar 2.0.11.
- Modern minimalist application icon and native macOS Sequoia/Tahoe design.
- In-app automatic updates via Sparkle with cryptographic Ed25519 verification.

### Installation
Choose your preferred download:
- **\`${APP_NAME}-${VERSION}.dmg\`**: Drag and drop \`${APP_NAME}.app\` into your Applications folder.
- **\`${APP_NAME}-${VERSION}.zip\`**: Archive used by the in-app automatic updater.

> **First Launch on macOS (Gatekeeper)**:
> This application is independently signed with Ed25519 cryptographic verification. On first open, macOS may state that the developer cannot be verified:
> 1. Open **System Settings → Privacy & Security**.
> 2. Scroll down to the security section for **${APP_NAME}**.
> 3. Click **Open Anyway** and confirm. (This is only required once).

### Integrity Checksums (SHA-256)
\`\`\`
${DMG_HASH}  ${APP_NAME}-${VERSION}.dmg
${ZIP_HASH}  ${APP_NAME}-${VERSION}.zip
\`\`\`
EOF
echo "======================================================================"
