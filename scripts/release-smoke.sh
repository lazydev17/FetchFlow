#!/usr/bin/env bash
#
# release-smoke.sh - Launch a built/packaged FetchFlow.app as a real app and
# verify that it stays alive and presents a main window.
#
set -euo pipefail

APP_PATH="${1:-}"
if [ -z "$APP_PATH" ] || [ ! -d "$APP_PATH" ]; then
    echo "Usage: $0 <path-to-FetchFlow.app>" >&2
    exit 2
fi

APP_BINARY="${APP_PATH}/Contents/MacOS/FetchFlow"
if [ ! -x "$APP_BINARY" ]; then
    echo "ERROR: Executable not found or not executable: ${APP_BINARY}" >&2
    exit 2
fi
if ! command -v swift >/dev/null 2>&1; then
    echo "ERROR: swift is required to inspect the launched app window." >&2
    exit 2
fi

# The app is sandboxed, so its support directory must live under a path allowed
# by its entitlements. Downloads is read-write for the app and writable by this
# script, unlike the host temp directory.
mkdir -p "${HOME}/Downloads"
WORK_DIR="$(mktemp -d "${HOME}/Downloads/FetchFlowSmoke.XXXXXX")"
SUPPORT_DIR="${WORK_DIR}/support"
APP_LOG="${WORK_DIR}/app.log"
mkdir -p "$SUPPORT_DIR"
APP_PID=""

cleanup() {
    if [ -n "$APP_PID" ] && kill -0 "$APP_PID" 2>/dev/null; then
        kill "$APP_PID" 2>/dev/null || true
        for _ in 1 2 3 4 5; do
            kill -0 "$APP_PID" 2>/dev/null || break
            sleep 0.2
        done
        kill -9 "$APP_PID" 2>/dev/null || true
        wait "$APP_PID" 2>/dev/null || true
    fi
    rm -rf "$WORK_DIR" 2>/dev/null || true
}
trap cleanup EXIT

window_present() {
    swift - "$1" <<'SWIFT'
import CoreGraphics
import Foundation

guard CommandLine.arguments.count == 2, let pid = Int32(CommandLine.arguments[1]) else {
    exit(2)
}
let options: CGWindowListOption = [.optionAll, .excludeDesktopElements]
let windowInfo = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
let hasMainWindow = windowInfo.contains { info in
    let ownerPID = info[kCGWindowOwnerPID as String] as? Int ?? -1
    let layer = info[kCGWindowLayer as String] as? Int ?? -1
    let bounds = info[kCGWindowBounds as String] as? [String: Any] ?? [:]
    let width = (bounds["Width"] as? NSNumber)?.doubleValue ?? 0
    let height = (bounds["Height"] as? NSNumber)?.doubleValue ?? 0
    return ownerPID == Int(pid) && layer == 0 && width >= 400 && height >= 300
}
exit(hasMainWindow ? 0 : 1)
SWIFT
}

echo "Launching Release app smoke: ${APP_PATH}"
FETCHFLOW_SUPPORT_DIR="${SUPPORT_DIR}" "${APP_BINARY}" > "${APP_LOG}" 2>&1 &
APP_PID=$!

WINDOW_OK=0
for _ in $(seq 1 30); do
    if ! kill -0 "$APP_PID" 2>/dev/null; then
        echo "ERROR: FetchFlow exited during launch." >&2
        cat "${APP_LOG}" >&2 || true
        exit 1
    fi
    if window_present "$APP_PID"; then
        WINDOW_OK=1
        break
    fi
    sleep 0.5
done

if [ "$WINDOW_OK" -ne 1 ]; then
    echo "ERROR: FetchFlow did not present a main window within the smoke timeout." >&2
    cat "${APP_LOG}" >&2 || true
    exit 1
fi

sleep 1
if ! kill -0 "$APP_PID" 2>/dev/null; then
    echo "ERROR: FetchFlow exited shortly after presenting its main window." >&2
    cat "${APP_LOG}" >&2 || true
    exit 1
fi

echo "PASS: Release app launched, stayed alive, and presented a main window (pid ${APP_PID})."
