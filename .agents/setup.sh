#!/usr/bin/env bash
#
# Idempotent, non-interactive Linux (Ubuntu 24.04 x86_64) environment setup
# for FetchFlow's CI lint and validation toolchain.
#
# Matches the tool versions pinned in .github/workflows/ci.yml and installs
# Swift 6.3.3 (matching Xcode 26.6) so SwiftLint can load libsourcekitdInProc.so.
# macOS builds and XCTest/XCUITest suites require Xcode on macOS.
#
set -euo pipefail

if [ "$(uname -s)" != "Linux" ] || [ "$(uname -m)" != "x86_64" ] || ! command -v apt-get >/dev/null 2>&1; then
    echo "Skipping Linux CI lint setup on $(uname -s)/$(uname -m) (macOS builds use Xcode directly)."
    exit 0
fi

# Strip non-interactive early-return guard so BASH_ENV shells pick up PATH exports.
if [ -f "${HOME}/.bashrc" ]; then
    sed -i '/case \$- in/,/esac/d' "${HOME}/.bashrc" || true
fi

SUDO=()
if [ "$(id -u)" -ne 0 ] && command -v sudo >/dev/null 2>&1; then
    SUDO=(sudo)
fi

SWIFT_VER="6.3.3"
SWIFT_TAG="swift-${SWIFT_VER}-RELEASE"
SWIFT_DIR="/usr/share/swift-${SWIFT_VER}"
SWIFT_URL="https://download.swift.org/swift-${SWIFT_VER}-release/ubuntu2404/${SWIFT_TAG}/${SWIFT_TAG}-ubuntu24.04.tar.gz"

TOOLS_DIR="${HOME}/.cache/fetchflow-ci-tools"
ACTIONLINT_VER="v1.7.12"
ACTIONLINT_SHA256="8aca8db96f1b94770f1b0d72b6dddcb1ebb8123cb3712530b08cc387b349a3d8"
SWIFTLINT_VER="0.65.1"
SWIFTLINT_SHA256="caeed6f4a679c35539ffaf124f6c4ab4a8416917f7d8796279dc52b74026059d"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT

# 1. Install missing apt packages (skip apt-get entirely when already present).
REQUIRED_PKGS=(yamllint shellcheck libxml2-utils curl tar unzip)
if [ ! -x "${SWIFT_DIR}/usr/bin/swift" ]; then
    REQUIRED_PKGS+=(
        binutils libcurl4t64 libedit2 libgcc-13-dev libncurses6 libpython3-dev
        libsqlite3-0 libstdc++-13-dev libxml2 libz3-4 pkg-config tzdata zlib1g-dev
    )
fi

MISSING_PKGS=()
for pkg in "${REQUIRED_PKGS[@]}"; do
    if ! dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q "install ok installed"; then
        MISSING_PKGS+=("$pkg")
    fi
done

if [ "${#MISSING_PKGS[@]}" -gt 0 ]; then
    "${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive apt-get update -qq
    "${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${MISSING_PKGS[@]}"
fi

# 2. Install actionlint and SwiftLint (SHA-256 verified, matching .github/workflows/ci.yml).
mkdir -p "${TOOLS_DIR}"

if [ ! -x "${TOOLS_DIR}/actionlint" ]; then
    TMP_TAR="${TMP_DIR}/actionlint.tar.gz"
    curl -fsSL "https://github.com/rhysd/actionlint/releases/download/${ACTIONLINT_VER}/actionlint_${ACTIONLINT_VER#v}_linux_amd64.tar.gz" -o "${TMP_TAR}"
    echo "${ACTIONLINT_SHA256}  ${TMP_TAR}" | sha256sum -c -
    tar -xzf "${TMP_TAR}" -C "${TOOLS_DIR}" actionlint
    chmod +x "${TOOLS_DIR}/actionlint"
fi

if [ ! -x "${TOOLS_DIR}/swiftlint" ]; then
    TMP_ZIP="${TMP_DIR}/swiftlint.zip"
    curl -fsSL "https://github.com/realm/SwiftLint/releases/download/${SWIFTLINT_VER}/swiftlint_linux_amd64.zip" -o "${TMP_ZIP}"
    echo "${SWIFTLINT_SHA256}  ${TMP_ZIP}" | sha256sum -c -
    unzip -q -o "${TMP_ZIP}" swiftlint -d "${TOOLS_DIR}"
    chmod +x "${TOOLS_DIR}/swiftlint"
fi

# 3. Install Swift 6.3.3 toolchain (provides libsourcekitdInProc.so for SwiftLint).
if [ ! -x "${SWIFT_DIR}/usr/bin/swift" ]; then
    TMP_SWIFT="${TMP_DIR}/swift.tar.gz"
    curl -fsSL "${SWIFT_URL}" -o "${TMP_SWIFT}"
    "${SUDO[@]}" mkdir -p "${SWIFT_DIR}"
    "${SUDO[@]}" tar -xzf "${TMP_SWIFT}" --strip-components=1 -C "${SWIFT_DIR}"
fi

if [ "$(readlink /usr/share/swift 2>/dev/null || true)" != "${SWIFT_DIR}" ]; then
    "${SUDO[@]}" ln -sfn "${SWIFT_DIR}" /usr/share/swift
fi

LD_CONF="/etc/ld.so.conf.d/swift.conf"
EXPECTED_LD_LINE="/usr/share/swift/usr/lib/swift/linux"
if [ ! -f "${LD_CONF}" ] || [ "$(cat "${LD_CONF}")" != "${EXPECTED_LD_LINE}" ]; then
    printf '%s\n' "${EXPECTED_LD_LINE}" | "${SUDO[@]}" tee "${LD_CONF}" >/dev/null
    "${SUDO[@]}" ldconfig
fi

# 4. Persist PATH exports idempotently in ~/.bashrc.
touch "${HOME}/.bashrc"
for export_line in \
    'export PATH="$HOME/.cache/fetchflow-ci-tools:$PATH"' \
    'export PATH="/usr/share/swift/usr/bin:$PATH"'; do
    grep -qxF "${export_line}" "${HOME}/.bashrc" || echo "${export_line}" >> "${HOME}/.bashrc"
done
