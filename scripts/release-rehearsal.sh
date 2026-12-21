#!/usr/bin/env bash
#
# release-rehearsal.sh - Disposable local/dry release rehearsal for FetchFlow.
#
# Uses an ephemeral Ed25519 key and a temporary copy of the app bundle. It
# never reads the production Sparkle key and never publishes a GitHub release.
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "$REPO_ROOT"

VERSION_INPUT=""
REHEARSAL_TAG=""
RELEASE_REPOSITORY="rehearsal/local"
OUTPUT_DIR="${REPO_ROOT}/build/rehearsal"
APP_SOURCE=""
PREVIOUS_FEED_INPUT=""

usage() {
    cat <<'USAGE'
Usage: scripts/release-rehearsal.sh [options]

Options:
  --version X.Y.Z       Version to rehearse (default: 1.0.1)
  --tag TAG             Rehearsal download tag (default: vX.Y.Z)
  --repository OWNER/REPO
                        Repository used in appcast URLs (default: rehearsal/local)
  --output-dir DIR      Output base directory (default: build/rehearsal)
  --app PATH            Use an existing FetchFlow.app instead of building
  --previous-feed PATH  Preserve history from an existing appcast.xml
  -h, --help            Show this help

This script generates a throwaway signing key and never reads production secrets.
USAGE
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --version)
            [ "$#" -ge 2 ] || { echo "ERROR: --version requires a value." >&2; exit 2; }
            VERSION_INPUT="$2"
            shift 2
            ;;
        --tag)
            [ "$#" -ge 2 ] || { echo "ERROR: --tag requires a value." >&2; exit 2; }
            REHEARSAL_TAG="$2"
            shift 2
            ;;
        --repository)
            [ "$#" -ge 2 ] || { echo "ERROR: --repository requires a value." >&2; exit 2; }
            RELEASE_REPOSITORY="$2"
            shift 2
            ;;
        --output-dir)
            [ "$#" -ge 2 ] || { echo "ERROR: --output-dir requires a value." >&2; exit 2; }
            OUTPUT_DIR="$2"
            shift 2
            ;;
        --app)
            [ "$#" -ge 2 ] || { echo "ERROR: --app requires a value." >&2; exit 2; }
            APP_SOURCE="$2"
            shift 2
            ;;
        --previous-feed)
            [ "$#" -ge 2 ] || { echo "ERROR: --previous-feed requires a value." >&2; exit 2; }
            PREVIOUS_FEED_INPUT="$2"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "ERROR: Unknown argument: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

if [ -z "$VERSION_INPUT" ]; then
    VERSION_INPUT="1.0.1"
fi
VERSION_INPUT="${VERSION_INPUT#v}"
VERSION_INFO="$(python3 "${SCRIPT_DIR}/release_version.py" "v${VERSION_INPUT}" --format tsv)"
IFS=$'\t' read -r CANONICAL_TAG VERSION BUILD_NUMBER <<< "$VERSION_INFO"
if [ -z "$REHEARSAL_TAG" ]; then
    REHEARSAL_TAG="$CANONICAL_TAG"
fi

if [ -z "$OUTPUT_DIR" ] || [ "$OUTPUT_DIR" = "/" ]; then
    echo "ERROR: Invalid output directory: ${OUTPUT_DIR}" >&2
    exit 1
fi

BUNDLE_DIR="${OUTPUT_DIR%/}/bundle"
rm -rf "$BUNDLE_DIR"
mkdir -p "$BUNDLE_DIR"

WORK_DIR="$(mktemp -d -t "fetchflow_rehearsal")"
MOUNT_DIR=""
cleanup() {
    if [ -n "$MOUNT_DIR" ] && [ -d "$MOUNT_DIR" ]; then
        hdiutil detach "$MOUNT_DIR" -quiet >/dev/null 2>&1 || true
    fi
    rm -rf "$WORK_DIR" >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "======================================================================"
echo "Disposable Release Rehearsal: FetchFlow ${VERSION} (Build ${BUILD_NUMBER})"
echo "Rehearsal tag: ${REHEARSAL_TAG}  Repository prefix: ${RELEASE_REPOSITORY}"
echo "======================================================================"

if [ -n "$APP_SOURCE" ]; then
    if [ ! -d "$APP_SOURCE" ]; then
        echo "ERROR: App bundle not found: ${APP_SOURCE}" >&2
        exit 1
    fi
    SOURCE_APP="$APP_SOURCE"
else
    if [ -z "${DEVELOPER_DIR:-}" ]; then
        if [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
            export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
        else
            ACTIVE_DIR="$(xcode-select -p 2>/dev/null || true)"
            if [ -n "$ACTIVE_DIR" ] && [ "$ACTIVE_DIR" != "/Library/Developer/CommandLineTools" ] && [ -d "$ACTIVE_DIR" ]; then
                export DEVELOPER_DIR="$ACTIVE_DIR"
            fi
        fi
    fi

    echo "--> Building Release app in disposable workspace..."
    BUILD_ARGS=(
        clean build
        -project FetchFlow.xcodeproj
        -scheme FetchFlow
        -configuration Release
        -destination 'platform=macOS'
        -derivedDataPath "${WORK_DIR}/DerivedData"
        "MARKETING_VERSION=${VERSION}"
        "CURRENT_PROJECT_VERSION=${BUILD_NUMBER}"
        ARCHS=arm64
        ONLY_ACTIVE_ARCH=YES
        CODE_SIGN_IDENTITY=-
        CODE_SIGN_STYLE=Manual
    )
    if ! xcodebuild "${BUILD_ARGS[@]}" > "${WORK_DIR}/xcodebuild.log" 2>&1; then
        echo "ERROR: xcodebuild failed; last log lines:" >&2
        tail -n 80 "${WORK_DIR}/xcodebuild.log" >&2 || true
        exit 1
    fi
    SOURCE_APP="${WORK_DIR}/DerivedData/Build/Products/Release/FetchFlow.app"
    if [ ! -d "$SOURCE_APP" ]; then
        echo "ERROR: Built app not found at ${SOURCE_APP}" >&2
        exit 1
    fi
fi

TEST_APP_DIR="${WORK_DIR}/test-app"
mkdir -p "$TEST_APP_DIR"
TEST_APP="${TEST_APP_DIR}/FetchFlow.app"
ditto "$SOURCE_APP" "$TEST_APP"
ENTITLEMENTS_FILE="${WORK_DIR}/app-entitlements.plist"
codesign -d --entitlements :- "$TEST_APP" > "$ENTITLEMENTS_FILE" 2>/dev/null
if [ ! -s "$ENTITLEMENTS_FILE" ]; then
    echo "ERROR: Failed to extract entitlements from ${SOURCE_APP}." >&2
    exit 1
fi

echo "--> Generating throwaway Sparkle Ed25519 key..."
SEED="$(openssl rand -base64 32 | tr -d '\n')"
KEY_FILE="${WORK_DIR}/rehearsal-sparkle.key"
(
    umask 077
    printf '%s' "$SEED" > "$KEY_FILE"
)
TEST_PUBLIC_KEY="$(printf '%s' "$SEED" | swift "${SCRIPT_DIR}/verify_sparkle_signature.swift" derive)"
if [ -z "$TEST_PUBLIC_KEY" ]; then
    echo "ERROR: Failed to derive throwaway Sparkle public key." >&2
    exit 1
fi

APP_PLIST="${TEST_APP}/Contents/Info.plist"
/usr/libexec/PlistBuddy \
    -c "Set :CFBundleShortVersionString ${VERSION}" \
    -c "Set :CFBundleVersion ${BUILD_NUMBER}" \
    -c "Set :SUFeedURL https://github.com/${RELEASE_REPOSITORY}/releases/latest/download/appcast.xml" \
    -c "Set :SUPublicEDKey ${TEST_PUBLIC_KEY}" \
    "$APP_PLIST"
codesign --force --deep --sign - --entitlements "$ENTITLEMENTS_FILE" "$TEST_APP" >/dev/null 2>&1
codesign --verify --deep --strict "$TEST_APP"
"${SCRIPT_DIR}/verify-bundle.sh" "$TEST_APP" "$VERSION"

DMG_NAME="FetchFlow-${VERSION}.dmg"
ZIP_NAME="FetchFlow-${VERSION}.zip"
DMG_PATH="${BUNDLE_DIR}/${DMG_NAME}"
ZIP_PATH="${BUNDLE_DIR}/${ZIP_NAME}"

echo "--> Packaging rehearsal DMG and ZIP..."
DMG_STAGE="${WORK_DIR}/dmg-stage"
mkdir -p "$DMG_STAGE"
ditto "$TEST_APP" "${DMG_STAGE}/FetchFlow.app"
ln -s /Applications "${DMG_STAGE}/Applications"
for doc in LICENSE THIRD_PARTY_LICENSES README.md; do
    if [ -f "${REPO_ROOT}/${doc}" ]; then
        cp "${REPO_ROOT}/${doc}" "${DMG_STAGE}/${doc}"
    fi
done
if [ -f "${REPO_ROOT}/Resources/AppIcon.icns" ]; then
    cp "${REPO_ROOT}/Resources/AppIcon.icns" "${DMG_STAGE}/.VolumeIcon.icns"
fi
hdiutil create \
    -volname "FetchFlow" \
    -srcfolder "$DMG_STAGE" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "$DMG_PATH" >/dev/null
(cd "$BUNDLE_DIR" && shasum -a 256 "$DMG_NAME" > "${DMG_NAME}.sha256")

ditto -c -k --sequesterRsrc --keepParent "$TEST_APP" "$ZIP_PATH"
(cd "$BUNDLE_DIR" && shasum -a 256 "$ZIP_NAME" > "${ZIP_NAME}.sha256")
(cd "$BUNDLE_DIR" && shasum -a 256 -c "${DMG_NAME}.sha256" && shasum -a 256 -c "${ZIP_NAME}.sha256")

echo "--> Verifying DMG mount and ZIP round-trip signature..."
MOUNT_DIR="${WORK_DIR}/mnt"
mkdir -p "$MOUNT_DIR"
hdiutil attach "$DMG_PATH" -readonly -nobrowse -mountpoint "$MOUNT_DIR" >/dev/null
for expected_entry in "FetchFlow.app" "Applications" "LICENSE" "THIRD_PARTY_LICENSES" "README.md"; do
    if [ ! -e "${MOUNT_DIR}/${expected_entry}" ]; then
        echo "ERROR: Missing '${expected_entry}' inside rehearsal DMG." >&2
        exit 1
    fi
done
if [ ! -L "${MOUNT_DIR}/Applications" ]; then
    echo "ERROR: Rehearsal DMG /Applications entry is not a symlink." >&2
    exit 1
fi
hdiutil detach "$MOUNT_DIR" -quiet >/dev/null
MOUNT_DIR=""

UNPACK_DIR="${WORK_DIR}/unzip"
mkdir -p "$UNPACK_DIR"
ditto -x -k "$ZIP_PATH" "$UNPACK_DIR"
codesign --verify --deep --strict "${UNPACK_DIR}/FetchFlow.app"

echo "--> Generating and validating signed rehearsal appcast..."
PREVIOUS_FEED="${WORK_DIR}/previous-appcast.xml"
if [ -n "$PREVIOUS_FEED_INPUT" ]; then
    cp "$PREVIOUS_FEED_INPUT" "$PREVIOUS_FEED"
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

APPCAST_STAGE="${WORK_DIR}/appcast-stage"
mkdir -p "$APPCAST_STAGE"
cp "$ZIP_PATH" "${APPCAST_STAGE}/"
cp "$PREVIOUS_FEED" "${APPCAST_STAGE}/appcast.xml"
DOWNLOAD_URL_PREFIX="https://github.com/${RELEASE_REPOSITORY}/releases/download/${REHEARSAL_TAG}/"

"${SCRIPT_DIR}/bin/generate_appcast" \
    --download-url-prefix "$DOWNLOAD_URL_PREFIX" \
    --ed-key-file "$KEY_FILE" \
    --maximum-versions 0 \
    --maximum-deltas 0 \
    "$APPCAST_STAGE"

xmllint --noout "${APPCAST_STAGE}/appcast.xml"
python3 "${SCRIPT_DIR}/verify_appcast.py" \
    --feed "${APPCAST_STAGE}/appcast.xml" \
    --previous-feed "$PREVIOUS_FEED" \
    --target-version "$VERSION" \
    --target-build "$BUILD_NUMBER" \
    --target-tag "$REHEARSAL_TAG" \
    --zip "$ZIP_PATH" \
    --app-info-plist "$APP_PLIST" \
    --repository "$RELEASE_REPOSITORY"

cp "${APPCAST_STAGE}/appcast.xml" "${BUNDLE_DIR}/appcast.xml"
cp "$PREVIOUS_FEED" "${BUNDLE_DIR}/previous-appcast.xml"

python3 - "${BUNDLE_DIR}/rehearsal-manifest.json" "$VERSION" "$BUILD_NUMBER" "$REHEARSAL_TAG" "$RELEASE_REPOSITORY" "$DMG_NAME" "$ZIP_NAME" <<'PY'
import hashlib
import json
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

manifest_path = Path(sys.argv[1])
bundle_dir = manifest_path.parent
version, build, tag, repository, dmg_name, zip_name = sys.argv[2:8]
hashes = {}
for name in (dmg_name, zip_name):
    hashes[name] = hashlib.sha256((bundle_dir / name).read_bytes()).hexdigest()
items = len(ET.parse(bundle_dir / "appcast.xml").getroot().findall("./channel/item"))
manifest = {
    "mode": "rehearsal",
    "non_production": True,
    "version": version,
    "build": int(build),
    "tag": tag,
    "repository": repository,
    "appcast_items": items,
    "sha256": hashes,
}
manifest_path.write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n", encoding="utf-8")
PY

echo ""
echo "Rehearsal bundle ready: ${BUNDLE_DIR}"
echo "  appcast.xml target tag: ${REHEARSAL_TAG}"
echo "  non-production throwaway signing key; no production secret was used."
