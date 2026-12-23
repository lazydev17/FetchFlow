# FetchFlow Pre-Release Manual Verification Checklist

Automated CI now covers the required PR gate (`ci-gate`: lint/contract checks, Debug + Release builds, bundle verification, packaged Release launch smoke via `release-dry-run.sh`, unit/integration tests, Debug UI E2E suite, and Release real-app UI smoke), the nightly/manual extended workflow (full Debug UI suite + local-loopback transfer E2E), and the release workflow's packaged launch smoke before signing/draft creation. See [E2E_TESTING.md](E2E_TESTING.md) for tier details, test hook contracts, and local commands.

Everything below remains **manual-only**: macOS sandbox/permission prompts, Gatekeeper, hardware power events, VPN routing, notifications, and interactive OS integrations **cannot** be exercised headlessly in CI and must be tested manually before tagging any release.

## 1. App Sandbox, Filesystem & Security-Scoped Bookmarks
- [ ] Launch the Release `.app` from a DMG or `/Applications` and confirm Gatekeeper "Open Anyway" instructions match the release notes.
- [ ] Use **Settings → General → Choose Folder** (`NSOpenPanel`) to select a custom download directory, quit FetchFlow, relaunch, and verify a new download writes to that custom directory using the persisted security-scoped bookmark.
- [ ] Add a `.torrent` file from a folder outside `~/Downloads` via `AddTorrentSheet` (`⌘O`) and via drag-and-drop onto the drop zone; quit and relaunch to verify `securityScope.torrent.*` bookmark restoration.
- [ ] Click **Show in Finder** (`NSWorkspace.activateFileViewerSelecting`) on both a single-file and multi-file torrent.
- [ ] Open the **Inspector → GENERAL** tab for a downloaded media file and confirm **QuickLook** (`QLThumbnailGenerator`) displays a thumbnail preview.

## 2. Local Network, VPN Routing & Kill Switch
- [ ] On macOS 15+, trigger peer discovery (LSD / UPnP / NAT-PMP) and verify the **Local Network Privacy** prompt (`NSLocalNetworkUsageDescription`) appears cleanly and local peer discovery works after granting access.
- [ ] Start a torrent download on Wi-Fi, connect a VPN (`utun*` / `wg*`), and verify FetchFlow hot-swaps to the VPN tunnel and shows the green lock shield in the sidebar footer.
- [ ] Enable **Require VPN (Kill Switch)**, disconnect the VPN while a torrent is active, verify the orange alert shield + diagnostic warning banner appear, and verify with `lsof` / packet capture that traffic stops immediately without leaking onto `en0`.
- [ ] Reconnect the VPN and confirm transfers resume cleanly and the diagnostic banner clears.

## 3. Power Management & Notifications
- [ ] On a MacBook running on battery with **Automatically Switch to Eco Mode on Battery** enabled, unplug AC power and verify the Eco indicator appears in **Settings → Network** and `applySettings:` throttles limits.
- [ ] Confirm `pmset -g assertions` shows FetchFlow holding a sleep-prevention assertion while a download or metadata fetch is active, and releases it immediately upon pausing all torrents.
- [ ] Complete a small torrent with **Notify when download completes** enabled and verify the macOS Notification permission prompt and completion banner appear.

## 4. Sparkle 2 Auto-Update & Upgrade Continuity
- [ ] Install the previous released version (`v1.0.0`) with active torrents and custom settings, launch the new Release build over it, and verify all torrents, file priorities, and preferences survive intact.
- [ ] Trigger **FetchFlow → Check for Updates** (`SPUStandardUpdaterController`) against `appcast.xml` and verify Ed25519 signature validation and `Installer.xpc` relaunch flow when an update is published.
