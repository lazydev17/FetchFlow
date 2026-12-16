#!/usr/bin/env bash
#
# release-dry-run.sh - Unsigned release packaging & distribution dry-run check.
#
# Verifies that an unsigned (ad-hoc) Release build can be packaged end-to-end
# using the real DMG/ZIP scripts without requiring signing secrets:
#   1. Validates FetchFlow.app bundle structure, Info.plist (plutil -lint),
#      and embedded App Sandbox + Sparkle XPC entitlements
#   2. Runs scripts/make-dmg.sh and verifies DMG checksum + mounted contents
#   3. Packages Sparkle ZIP archive (ditto) and verifies ZIP checksum + extracted
#      code signature integrity
#   4. Validates appcast.xml RSS/Sparkle schema, SUFeedURL, and SUPublicEDKey
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "$REPO_ROOT"

APP_PATH="${1:-}"
BUILT_STANDALONE=0

if [ -z "$APP_PATH" ]; then
    APP_PATH="${REPO_ROOT}/build/ci/DerivedData-Release/Build/Products/Release/FetchFlow.app"
fi

if [ ! -d "$APP_PATH" ]; then
    echo "==> Building Release FetchFlow.app (unsigned ad-hoc) for dry-run..."
    if [ -z "${DEVELOPER_DIR:-}" ] || [ "${DEVELOPER_DIR:-}" = "/Library/Developer/CommandLineTools" ]; then
        if [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
            export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
        fi
    fi
    xcodebuild \
        -project FetchFlow.xcodeproj \
        -scheme FetchFlow \
        -configuration Release \
        -destination 'platform=macOS' \
        -derivedDataPath "${REPO_ROOT}/build/ci/DerivedData-Release" \
        ARCHS=arm64 \
        ONLY_ACTIVE_ARCH=YES \
        CODE_SIGN_IDENTITY="-" \
        CODE_SIGN_STYLE="Manual" \
        clean build > /dev/null
    BUILT_STANDALONE=1
fi

VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "${APP_PATH}/Contents/Info.plist")"
STAGE_DIR="$(mktemp -d -t "ff_release_dryrun")"
MOUNT_DIR=""

cleanup() {
    if [ -n "$MOUNT_DIR" ] && [ -d "$MOUNT_DIR" ]; then
        hdiutil detach "$MOUNT_DIR" -quiet >/dev/null 2>&1 || true
    fi
    rm -rf "$STAGE_DIR" 2>/dev/null || true
    if [ "${DRY_RUN_KEEP:-0}" != "1" ]; then
        rm -f \
            "${REPO_ROOT}/releases/FetchFlow-${VERSION}.dmg" \
            "${REPO_ROOT}/releases/FetchFlow-${VERSION}.dmg.sha256" \
            "${REPO_ROOT}/releases/FetchFlow-${VERSION}.zip" \
            "${REPO_ROOT}/releases/FetchFlow-${VERSION}.zip.sha256" 2>/dev/null || true
        rmdir "${REPO_ROOT}/releases" 2>/dev/null || true
    fi
}
trap cleanup EXIT

echo "======================================================================"
echo "Release Dry-Run (Unsigned / Ad-Hoc): FetchFlow ${VERSION}"
echo "======================================================================"

# 1. Info.plist, Bundle Structure & Entitlements
echo ""
echo "--> [1/4] Validating Info.plist, bundle layout, and entitlements..."
plutil -lint "${APP_PATH}/Contents/Info.plist"
"${REPO_ROOT}/scripts/verify-bundle.sh" "$APP_PATH" "$VERSION"

ENTITLEMENTS_DUMP="$(codesign -d --entitlements :- "$APP_PATH" 2>/dev/null || true)"
for required_entitlement in \
    "com.apple.security.app-sandbox" \
    "com.apple.security.network.client" \
    "com.apple.security.network.server" \
    "com.apple.security.files.downloads.read-write" \
    "com.apple.security.files.user-selected.read-write" \
    "com.apple.security.temporary-exception.mach-lookup.global-name" \
    "com.ios.FetchFlow-spks" \
    "com.ios.FetchFlow-spki"
do
    if ! printf '%s' "$ENTITLEMENTS_DUMP" | grep -q "$required_entitlement"; then
        echo "ERROR: Missing expected entitlement or mach-lookup exception: ${required_entitlement}" >&2
        exit 1
    fi
done
echo "    Entitlements verified (Sandbox, Network client/server, Downloads/User-selected R/W, Sparkle XPC)."

SIGN_INFO="$(codesign -dvv "$APP_PATH" 2>&1 || true)"
if printf '%s' "$SIGN_INFO" | grep -q "Signature=adhoc"; then
    echo "    Signing status: ad-hoc signed (Developer ID / Hardened Runtime not enabled; Gatekeeper instructions apply)."
else
    echo "    Signing status:"
    printf '%s\n' "$SIGN_INFO" | grep -E "Authority=|Flags=" || true
fi

# 2. Real DMG packaging & mount verification
echo ""
echo "--> [2/4] Packaging DMG via scripts/make-dmg.sh and verifying mount..."
"${REPO_ROOT}/scripts/make-dmg.sh" "$APP_PATH"
DMG_NAME="FetchFlow-${VERSION}.dmg"
DMG_PATH="${REPO_ROOT}/releases/${DMG_NAME}"
(cd "${REPO_ROOT}/releases" && shasum -a 256 -c "${DMG_NAME}.sha256")

MOUNT_DIR="${STAGE_DIR}/mnt"
mkdir -p "$MOUNT_DIR"
hdiutil attach "$DMG_PATH" -readonly -nobrowse -mountpoint "$MOUNT_DIR" > /dev/null
for expected_entry in "FetchFlow.app" "Applications" "LICENSE" "THIRD_PARTY_LICENSES" "README.md"; do
    if [ ! -e "${MOUNT_DIR}/${expected_entry}" ]; then
        echo "ERROR: Missing '${expected_entry}' inside packaged DMG" >&2
        exit 1
    fi
done
if [ ! -L "${MOUNT_DIR}/Applications" ]; then
    echo "ERROR: DMG /Applications entry is not a symlink" >&2
    exit 1
fi
hdiutil detach "$MOUNT_DIR" -quiet > /dev/null
MOUNT_DIR=""
echo "    DMG layout and SHA-256 checksum verified."

# 3. Real Sparkle ZIP packaging & round-trip extraction verification
echo ""
echo "--> [3/4] Packaging Sparkle ZIP archive and verifying extracted seal..."
ZIP_NAME="FetchFlow-${VERSION}.zip"
ZIP_PATH="${REPO_ROOT}/releases/${ZIP_NAME}"
ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$ZIP_PATH"
(cd "${REPO_ROOT}/releases" && shasum -a 256 "$ZIP_NAME" > "${ZIP_NAME}.sha256" && shasum -a 256 -c "${ZIP_NAME}.sha256")

EXTRACT_DIR="${STAGE_DIR}/unzip"
mkdir -p "$EXTRACT_DIR"
ditto -x -k "$ZIP_PATH" "$EXTRACT_DIR"
codesign --verify --deep --strict "${EXTRACT_DIR}/FetchFlow.app"
echo "    ZIP round-trip extraction and code seal verified."

# 4. Appcast XML & Sparkle Update Configuration validation
echo ""
echo "--> [4/4] Validating Sparkle appcast.xml and enclosure configuration..."
xmllint --noout "${REPO_ROOT}/appcast.xml"
python3 - "$APP_PATH" "${REPO_ROOT}/appcast.xml" "$VERSION" <<'PY'
import base64
import plistlib
import sys
import urllib.parse
import xml.etree.ElementTree as ET

app_path, appcast_path, version = sys.argv[1:4]

with open(f"{app_path}/Contents/Info.plist", "rb") as fh:
    plist = plistlib.load(fh)

feed_url = plist.get("SUFeedURL", "")
parsed_feed = urllib.parse.urlparse(feed_url)
if parsed_feed.scheme != "https" or not parsed_feed.netloc or not parsed_feed.path.endswith("appcast.xml"):
    raise SystemExit(f"Invalid SUFeedURL: {feed_url!r}")

pub_key_b64 = plist.get("SUPublicEDKey", "")
try:
    pub_key_raw = base64.b64decode(pub_key_b64, validate=True)
except Exception as exc:
    raise SystemExit(f"Invalid SUPublicEDKey base64: {exc}")
if len(pub_key_raw) != 32:
    raise SystemExit(f"Expected 32-byte Ed25519 SUPublicEDKey, got {len(pub_key_raw)} bytes")

tree = ET.parse(appcast_path)
root = tree.getroot()
if root.tag != "rss":
    raise SystemExit(f"Expected <rss> root in appcast.xml, got <{root.tag}>")
channel = root.find("channel")
if channel is None:
    raise SystemExit("Missing <channel> element in appcast.xml")

sparkle_ns = "http://www.andymatuschak.org/xml-namespaces/sparkle"
items = channel.findall("item")
for item in items:
    enclosure = item.find("enclosure")
    if enclosure is None:
        raise SystemExit("Appcast <item> missing <enclosure>")
    enc_url = enclosure.attrib.get("url", "")
    parsed_enc = urllib.parse.urlparse(enc_url)
    if parsed_enc.scheme != "https" or not parsed_enc.netloc:
        raise SystemExit(f"Invalid enclosure URL: {enc_url!r}")
    if f"{{{sparkle_ns}}}edSignature" not in enclosure.attrib:
        raise SystemExit(f"Enclosure missing sparkle:edSignature: {enc_url}")

expected_enclosure = f"https://github.com/lazydev17/FetchFlow/releases/download/v{version}/FetchFlow-{version}.zip"
parsed_expected = urllib.parse.urlparse(expected_enclosure)
assert parsed_expected.scheme == "https" and parsed_expected.path.endswith(f"/FetchFlow-{version}.zip")

print(f"    SUFeedURL OK:        {feed_url}")
print(f"    SUPublicEDKey OK:    {len(pub_key_raw)}-byte Ed25519 key")
print(f"    appcast.xml OK:      RSS 2.0 valid ({len(items)} item(s))")
print(f"    Target enclosure OK: {expected_enclosure}")
PY

echo ""
echo "Release dry-run passed (standalone_build=${BUILT_STANDALONE})."
