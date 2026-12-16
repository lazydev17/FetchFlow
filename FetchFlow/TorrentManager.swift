import Foundation
import Combine
import AppKit
import IOKit.ps
@preconcurrency import UserNotifications

private struct SavedTorrentRecord: Codable {
    let uri: String
    let isFile: Bool
    let savePath: String
    let dateAdded: Date?
    let priority: String?
}

@MainActor
public class TorrentManager: ObservableObject {
    @Published public var torrents: [String: TorrentModel] = [:]
    @Published public var selectedInfoHash: String? = nil {
        didSet {
            updateFileProgressTimerState()
        }
    }
    @Published public var checkedInfoHashes: Set<String> = []
    @Published public var activeFilter: TorrentFilter = .all
    @Published public var searchText: String = ""

    // Session-level problems (for example, the listen port could not be
    // opened). Torrent-specific errors are attached to their TorrentModel.
    @Published public var engineError: String?

    // Human-readable failure from the most recent add attempt. AddTorrentSheet
    // shows this instead of a generic message.
    @Published public var lastAddError: String?

    // Aggregated metrics
    @Published public var totalDownloadRate: Int64 = 0
    @Published public var totalUploadRate: Int64 = 0

    // Diagnostic warning for VPN blocks / network stall
    @Published public private(set) var vpnDiagnosticWarning: String? = nil

    public func dismissVpnWarning() {
        vpnDiagnosticWarning = nil
    }

    private let wrapper: any TorrentEngineProtocol
    private let defaults: UserDefaults
    private let now: () -> Date
    private let interfaceResolver: (String) -> String?
    private let completionNotifier: ((String) -> Void)?
    private let observeSystemNotifications: Bool
    private let persistenceKey = "SavedTorrentsRecords_v1"

    private var settingsObserver: NSObjectProtocol?
    private var settingsApplyWorkItem: DispatchWorkItem?
    private var fileProgressTimer: Timer?
    private var downloadActivityToken: NSObjectProtocol?
    private var lastEngineSettingsSignature: String?
    private var isShuttingDown = false

    internal var hasActiveBackgroundActivityAssertion: Bool {
        downloadActivityToken != nil
    }

    public convenience init() {
        self.init(
            engine: TorrentWrapper(),
            defaults: .standard,
            now: Date.init,
            interfaceResolver: { mode in
                NetworkInterfaceService.shared.resolveBoundInterface(mode: mode)
            },
            completionNotifier: nil,
            observeSystemNotifications: true
        )
    }

    internal init(
        engine: any TorrentEngineProtocol,
        defaults: UserDefaults = .standard,
        now: @escaping () -> Date = Date.init,
        interfaceResolver: ((String) -> String?)? = nil,
        completionNotifier: ((String) -> Void)? = nil,
        observeSystemNotifications: Bool = false
    ) {
        self.wrapper = engine
        self.defaults = defaults
        self.now = now
        self.interfaceResolver = interfaceResolver ?? { mode in
            NetworkInterfaceService.shared.resolveBoundInterface(mode: mode)
        }
        self.completionNotifier = completionNotifier
        self.observeSystemNotifications = observeSystemNotifications

        let initialPayload = effectivePayload()
        wrapper.applySettings(initialPayload)
        lastEngineSettingsSignature = Self.signature(for: initialPayload)

        setupCallbacks()
        if observeSystemNotifications {
            setupObservers()
        }
        updateFileProgressTimerState()
        loadPersistedTorrents()

        if observeSystemNotifications {
            NetworkInterfaceService.shared.onInterfaceTopologyChanged = { [weak self] newVPN, _ in
                Task { @MainActor [weak self] in
                    self?.handleNetworkInterfaceChanged(newVPN: newVPN)
                }
            }
        }
    }

    deinit {
        if observeSystemNotifications {
            if let settingsObserver {
                NotificationCenter.default.removeObserver(settingsObserver)
            }
            NotificationCenter.default.removeObserver(
                self,
                name: NSApplication.willTerminateNotification,
                object: nil
            )
            NotificationCenter.default.removeObserver(
                self,
                name: NSNotification.Name.NSProcessInfoPowerStateDidChange,
                object: nil
            )
            CFNotificationCenterRemoveObserver(
                CFNotificationCenterGetDarwinNotifyCenter(),
                Unmanaged.passUnretained(self).toOpaque(),
                CFNotificationName(kIOPSNotifyPowerSource as CFString),
                nil
            )
        }
        settingsApplyWorkItem?.cancel()
        fileProgressTimer?.invalidate()
        if let token = downloadActivityToken {
            ProcessInfo.processInfo.endActivity(token)
            downloadActivityToken = nil
        }
        wrapper.stopAll()
    }

    // MARK: - Engine lifecycle

    private func setupObservers() {
        settingsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.scheduleEngineSettingsApply()
            }
        }

        NotificationCenter.default.addObserver(
            forName: NSNotification.Name.NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.scheduleEngineSettingsApply()
            }
        }

        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            { _, observer, _, _, _ in
                guard let observer = observer else { return }
                let manager = Unmanaged<TorrentManager>.fromOpaque(observer).takeUnretainedValue()
                DispatchQueue.main.async {
                    manager.scheduleEngineSettingsApply()
                }
            },
            kIOPSNotifyPowerSource as CFString,
            nil,
            .deliverImmediately
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationWillTerminate),
            name: NSApplication.willTerminateNotification,
            object: nil
        )
    }

    @objc private func applicationWillTerminate() {
        shutdown()
    }

    /// UserDefaults posts on every keystroke/slider tick. Debounce briefly so
    /// a partially typed port (e.g. "688" on the way to "6881") or a slider
    /// mid-drag is never applied to the live session.
    private func scheduleEngineSettingsApply() {
        settingsApplyWorkItem?.cancel()

        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.applyEngineSettings()
            }
        }
        settingsApplyWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    private func applyEngineSettings(force: Bool = false) {
        let payload = effectivePayload()
        let signature = Self.signature(for: payload)
        guard force || signature != lastEngineSettingsSignature else { return }
        lastEngineSettingsSignature = signature
        wrapper.applySettings(payload)
    }

    internal func handleNetworkInterfaceChanged(newVPN: NetworkInterfaceInfo?) {
        guard !isShuttingDown else { return }
        let mode = EngineSettings.networkInterfaceMode
        let killSwitch = EngineSettings.killSwitchEnabled
        let bound = interfaceResolver(mode)
        let isInterfaceMissing = (mode == "auto_vpn" && bound == nil) || (mode != "any" && mode != "auto_vpn" && bound == nil)

        if let newVPN = newVPN {
            print("FetchFlow: VPN connected (\(newVPN.displayName)). Switching torrent traffic to VPN...")
            vpnDiagnosticWarning = nil
        } else if killSwitch && isInterfaceMissing {
            if mode == "auto_vpn" {
                print("FetchFlow: VPN disconnected with Kill Switch active. Transfers halted.")
                vpnDiagnosticWarning = "VPN disconnected. Transfers halted by Kill Switch to prevent unencrypted leaks."
            } else {
                print("FetchFlow: Interface '\(mode)' disconnected with Kill Switch active. Transfers halted.")
                vpnDiagnosticWarning = "Interface '\(mode)' disconnected. Transfers halted by Kill Switch to prevent unencrypted leaks."
            }
        } else {
            print("FetchFlow: Network interface changed. Reverting torrent traffic to default network route...")
            vpnDiagnosticWarning = nil
        }

        applyEngineSettings(force: true)
        wrapper.reopenNetworkSockets()
    }

    private func effectivePayload() -> [String: Any] {
        var payload = EngineSettings.enginePayload
        let mode = EngineSettings.networkInterfaceMode
        let killSwitch = EngineSettings.killSwitchEnabled
        let bound = interfaceResolver(mode)
        let isInterfaceMissing = (mode == "auto_vpn" && bound == nil) || (mode != "any" && mode != "auto_vpn" && bound == nil)
        let killSwitchActive = killSwitch && isInterfaceMissing

        payload["boundInterface"] = bound ?? ""
        payload["killSwitchActive"] = killSwitchActive

        return payload
    }

    private static func signature(for payload: [String: Any]) -> String {
        payload
            .map { "\($0.key)=\($0.value)" }
            .sorted()
            .joined(separator: "&")
    }

    private func updateFileProgressTimerState() {
        guard !isShuttingDown else {
            fileProgressTimer?.invalidate()
            fileProgressTimer = nil
            return
        }

        let needsTimer: Bool
        if let hash = selectedInfoHash,
           let item = torrents[hash],
           !item.files.isEmpty,
           (item.state == .downloading || item.state == .checkingFiles) {
            needsTimer = true
        } else {
            needsTimer = false
        }

        if needsTimer && fileProgressTimer == nil {
            fileProgressTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshSelectedFileProgress()
                }
            }
        } else if !needsTimer, let timer = fileProgressTimer {
            timer.invalidate()
            fileProgressTimer = nil
        }
    }

    private func refreshSelectedFileProgress() {
        guard !isShuttingDown,
              let hash = selectedInfoHash,
              var item = torrents[hash],
              !item.files.isEmpty,
              (item.state == .downloading || item.state == .checkingFiles),
              let progress = wrapper.fileProgress(forTorrent: hash) else {
            return
        }

        var changed = false
        for (index, value) in progress.enumerated() where index < item.files.count {
            let newProgress = min(max(value.doubleValue, 0.0), 1.0)
            if abs(item.files[index].progress - newProgress) > 0.0001 {
                item.files[index].progress = newProgress
                changed = true
            }
        }
        if changed {
            torrents[hash] = item
        }
    }

    // MARK: - Callbacks

    private func setupCallbacks() {
        wrapper.setBatchProgressCallback { [weak self] batch in
            guard let self = self else { return }
            MainActor.assumeIsolated {
                self.applyProgressBatch(batch)
            }
        }

        wrapper.setMetadataCallback { [weak self] (infoHash, name, totalSize, rawFiles) in
            guard let self = self else { return }

            MainActor.assumeIsolated {
                let key = infoHash as String
                let previousInclusion = Dictionary(
                    uniqueKeysWithValues: (self.torrents[key]?.files ?? []).map { ($0.index, $0.isIncluded) }
                )

                var fileItems: [TorrentFileItem] = []
                for dict in rawFiles {
                    let idx = (dict["index"] as? NSNumber)?.intValue ?? 0
                    let path = (dict["path"] as? String) ?? ""
                    let size = (dict["size"] as? NSNumber)?.int64Value ?? 0
                    let prog = (dict["progress"] as? NSNumber)?.doubleValue ?? 0.0
                    let priority = (dict["priority"] as? NSNumber)?.intValue ?? 4
                    fileItems.append(TorrentFileItem(
                        index: idx,
                        path: path,
                        size: size,
                        progress: prog,
                        isIncluded: previousInclusion[idx] ?? (priority > 0)
                    ))
                }

                if var item = self.torrents[key] {
                    if !name.isEmpty {
                        item.name = name as String
                    }
                    if totalSize > 0 {
                        item.totalSize = totalSize
                    }
                    item.files = fileItems
                    if !fileItems.isEmpty && fileItems.allSatisfy({ !$0.isIncluded }) {
                        item.state = (item.state == .paused) ? .paused : .skipped
                        item.downloadRate = 0
                    } else if item.state == .skipped {
                        if item.progress >= 1.0 {
                            item.state = .seeding
                        } else {
                            item.state = .downloading
                        }
                    }
                    self.torrents[key] = item
                }
            }
        }

        wrapper.setFinishedCallback { [weak self] (infoHash) in
            guard let self = self else { return }

            MainActor.assumeIsolated {
                let key = infoHash as String
                if var item = self.torrents[key] {
                    if item.isFullySkipped {
                        // Do not notify completion or mark finished for torrents with no files wanted
                        item.state = .skipped
                        item.downloadRate = 0
                        self.torrents[key] = item
                        return
                    }
                    item.state = .finished
                    item.progress = 1.0
                    item.downloadRate = 0
                    item.error = nil
                    self.torrents[key] = item
                    self.notifyCompletion(name: item.name)
                }
                self.recalculateAggregates()
                self.updateBackgroundActivityState()
            }
        }

        wrapper.setErrorCallback { [weak self] (infoHash, error) in
            guard let self = self else { return }

            MainActor.assumeIsolated {
                let key = infoHash as String
                let message = error as String

                if key.isEmpty {
                    self.engineError = message
                    return
                }

                if var item = self.torrents[key] {
                    item.state = .error
                    item.error = message
                    self.torrents[key] = item
                } else {
                    // A failed add, or a delete failure after the row was
                    // already removed. Surface it rather than discarding it.
                    self.engineError = message
                }
                self.updateBackgroundActivityState()
            }
        }

        wrapper.setRemovedCallback { [weak self] (infoHash) in
            guard let self = self else { return }

            MainActor.assumeIsolated {
                self.handleRemoved(infoHash as String)
                self.updateBackgroundActivityState()
            }
        }
    }

    private func applyProgressBatch(_ items: [TorrentProgressItem]) {
        guard !isShuttingDown else { return }
        var hasChanges = false

        for item in items {
            let key = item.infoHash
            let engineState = TorrentState(rawValue: item.state) ?? .downloading

            if var existing = torrents[key] {
                existing.progress = item.progress
                existing.downloadRate = item.downloadRate
                existing.uploadRate = item.uploadRate
                existing.totalDownloaded = item.totalDownloaded
                existing.totalUploaded = item.totalUploaded
                if item.totalSize > 0 {
                    existing.totalSize = item.totalSize
                }
                existing.totalWanted = item.totalWanted
                existing.wantedDownloaded = item.totalWantedDone
                if !item.name.isEmpty && existing.name == existing.infoHash {
                    existing.name = item.name
                }
                existing.numPeers = Int(item.numPeers)
                existing.numSeeds = Int(item.numSeeds)

                if let itemErr = item.errorMessage, !itemErr.isEmpty {
                    existing.error = itemErr
                    existing.state = .error
                } else if existing.isFullySkipped {
                    if engineState == .paused {
                        existing.state = .paused
                    } else {
                        existing.state = .skipped
                    }
                    existing.downloadRate = 0
                    existing.error = nil
                } else if engineState == .error {
                    existing.state = .error
                } else if engineState == .paused, let err = existing.error, !err.isEmpty {
                    existing.state = .error
                } else if existing.state == .error && engineState != .paused {
                    // Retain explicit error until user resumes or rechecks
                    if engineState == .checkingFiles {
                        existing.error = nil
                        existing.state = .checkingFiles
                    }
                } else {
                    if engineState != .error {
                        existing.error = nil
                    }
                    existing.state = engineState
                }
                torrents[key] = existing
                hasChanges = true
            } else {
                let records = loadRawRecords()
                let saved = records[key]
                let savedPriority = saved?.priority ?? "Normal"
                let savedPath = saved?.savePath ?? defaultSaveDirectory.path
                let savedDate = saved?.dateAdded ?? now()

                let newItem = TorrentModel(
                    infoHash: key,
                    name: item.name.isEmpty ? key : item.name,
                    progress: item.progress,
                    downloadRate: item.downloadRate,
                    uploadRate: item.uploadRate,
                    totalDownloaded: item.totalDownloaded,
                    totalUploaded: item.totalUploaded,
                    totalSize: item.totalSize,
                    totalWanted: item.totalWanted,
                    wantedDownloaded: item.totalWantedDone,
                    state: (item.errorMessage != nil && !item.errorMessage!.isEmpty) ? .error : engineState,
                    numPeers: Int(item.numPeers),
                    numSeeds: Int(item.numSeeds),
                    savePath: savedPath,
                    priority: savedPriority,
                    error: item.errorMessage,
                    dateAdded: savedDate
                )
                torrents[key] = newItem
                hasChanges = true
            }
        }

        if hasChanges {
            recalculateAggregates()
            updateBackgroundActivityState()
        }
    }

    private func updateBackgroundActivityState() {
        let hasActiveDownloads = torrents.values.contains {
            $0.state == .downloading || $0.state == .checkingFiles || $0.state == .downloadingMetadata
        }
        if hasActiveDownloads && downloadActivityToken == nil {
            // Drop .latencyCritical so macOS kernel can coalesce timers and scale CPU frequencies for battery efficiency
            downloadActivityToken = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep],
                reason: "FetchFlow active torrent transfer in progress"
            )
        } else if !hasActiveDownloads, let token = downloadActivityToken {
            ProcessInfo.processInfo.endActivity(token)
            downloadActivityToken = nil
        }
        updateFileProgressTimerState()
    }

    private func handleRemoved(_ infoHash: String) {
        torrents.removeValue(forKey: infoHash)
        checkedInfoHashes.remove(infoHash)
        if selectedInfoHash == infoHash {
            selectedInfoHash = torrents.keys.first
        }
        removePersistedTorrent(key: infoHash)
        recalculateAggregates()
    }

    private func notifyCompletion(name: String) {
        guard EngineSettings.notifyOnCompletion else { return }
        if let completionNotifier {
            completionNotifier(name)
            return
        }

        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }

            let content = UNMutableNotificationContent()
            content.title = "Download Complete"
            content.body = name
            content.sound = .default

            let request = UNNotificationRequest(
                identifier: UUID().uuidString,
                content: content,
                trigger: nil
            )
            center.add(request)
        }
    }

    private func recalculateAggregates() {
        var dl: Int64 = 0
        var ul: Int64 = 0
        for item in torrents.values {
            dl += item.downloadRate
            ul += item.uploadRate
        }
        self.totalDownloadRate = dl
        self.totalUploadRate = ul
    }

    public var defaultSaveDirectory: URL {
        EngineSettings.defaultSaveDirectory
    }

    // MARK: - Actions

    @discardableResult
    public func addMagnet(_ magnetURI: String,
                          saveLocation: URL? = nil,
                          dateAdded: Date? = nil,
                          priority: TorrentPriority = .normal) -> String? {
        let trimmed = magnetURI.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            lastAddError = "Magnet link is empty."
            return nil
        }
        let destination = saveLocation ?? defaultSaveDirectory

        if let infoHash = wrapper.addMagnet(trimmed, savePath: destination.path) {
            let key = infoHash as String
            let addedDate = dateAdded ?? now()
            let effectivePriority = priority != .normal ? priority : (torrents[key]?.priorityValue ?? priority)
            if var existing = torrents[key] {
                if priority != .normal && existing.priorityValue == .normal {
                    existing.priority = priority.rawValue
                    wrapper.setQueuePriority(priority.queuePosition, infoHash: key)
                }
                torrents[key] = existing
            } else {
                torrents[key] = TorrentModel(
                    infoHash: key,
                    name: "Fetching metadata...",
                    state: .downloadingMetadata,
                    savePath: destination.path,
                    priority: effectivePriority.rawValue,
                    dateAdded: addedDate
                )
                if effectivePriority != .normal {
                    wrapper.setQueuePriority(effectivePriority.queuePosition, infoHash: key)
                }
            }
            if destination.path != EngineSettings.downloadsDirectory.path {
                EngineSettings.saveFolderBookmark(for: destination)
            }
            persistTorrent(key: key,
                           uri: trimmed,
                           isFile: false,
                           savePath: destination.path,
                           dateAdded: addedDate,
                           priority: effectivePriority)
            lastAddError = nil
            updateBackgroundActivityState()
            return key
        }

        lastAddError = wrapper.lastAddError() ?? "Failed to add magnet link."
        return nil
    }

    @discardableResult
    public func addTorrentFile(_ fileURL: URL,
                               saveLocation: URL? = nil,
                               dateAdded: Date? = nil,
                               priority: TorrentPriority = .normal) -> String? {
        let destination = saveLocation ?? defaultSaveDirectory

        EngineSettings.saveTorrentBookmark(for: fileURL)

        if let infoHash = wrapper.addTorrentFile(fileURL.path, savePath: destination.path) {
            let key = infoHash as String
            let addedDate = dateAdded ?? now()
            let effectivePriority = priority != .normal ? priority : (torrents[key]?.priorityValue ?? priority)
            if var existing = torrents[key] {
                if priority != .normal && existing.priorityValue == .normal {
                    existing.priority = priority.rawValue
                    wrapper.setQueuePriority(priority.queuePosition, infoHash: key)
                }
                torrents[key] = existing
            } else {
                torrents[key] = TorrentModel(
                    infoHash: key,
                    name: fileURL.deletingPathExtension().lastPathComponent,
                    savePath: destination.path,
                    priority: effectivePriority.rawValue,
                    dateAdded: addedDate
                )
                if effectivePriority != .normal {
                    wrapper.setQueuePriority(effectivePriority.queuePosition, infoHash: key)
                }
            }
            if destination.path != EngineSettings.downloadsDirectory.path {
                EngineSettings.saveFolderBookmark(for: destination)
            }
            persistTorrent(key: key,
                           uri: fileURL.path,
                           isFile: true,
                           savePath: destination.path,
                           dateAdded: addedDate,
                           priority: effectivePriority)
            lastAddError = nil
            updateBackgroundActivityState()
            return key
        }

        lastAddError = wrapper.lastAddError() ?? "Failed to parse torrent file."
        return nil
    }

    public func pauseTorrent(_ infoHash: String) {
        wrapper.pauseTorrent(infoHash)
        if var item = torrents[infoHash] {
            item.state = .paused
            item.downloadRate = 0
            item.uploadRate = 0
            item.error = nil
            torrents[infoHash] = item
        }
        recalculateAggregates()
        updateBackgroundActivityState()
    }

    public func resumeTorrent(_ infoHash: String) {
        wrapper.resumeTorrent(infoHash)
        if var item = torrents[infoHash] {
            item.error = nil
            if item.isFullySkipped {
                item.state = .skipped
            } else if item.files.isEmpty {
                item.state = .downloadingMetadata
            } else if item.progress >= 1.0 || (item.totalWanted > 0 && item.wantedDownloaded >= item.totalWanted && !item.files.isEmpty) {
                item.state = .seeding
            } else {
                item.state = .downloading
            }
            torrents[infoHash] = item
            if item.priorityValue != .normal {
                wrapper.setQueuePriority(item.priorityValue.queuePosition, infoHash: infoHash)
            }
        }
        recalculateAggregates()
        updateBackgroundActivityState()
    }

    public func forceRecheck(_ infoHash: String) {
        wrapper.forceRecheck(infoHash)
        if var item = torrents[infoHash] {
            item.state = .checkingFiles
            torrents[infoHash] = item
        }
        updateBackgroundActivityState()
    }

    public func setPriority(_ priority: TorrentPriority, for infoHash: String) {
        guard var item = torrents[infoHash] else { return }
        item.priority = priority.rawValue
        torrents[infoHash] = item

        wrapper.setQueuePriority(priority.queuePosition, infoHash: infoHash)
        updatePersistedPriority(key: infoHash, priority: priority)
    }

    public var hasActiveTorrents: Bool {
        torrents.values.contains { $0.state != .paused && $0.state != .finished && $0.state != .error && $0.state != .skipped }
    }

    public var hasCheckedTorrents: Bool {
        !checkedInfoHashes.isEmpty
    }

    public var checkedTorrents: [TorrentModel] {
        checkedInfoHashes.compactMap { torrents[$0] }
    }

    public var hasActiveCheckedTorrents: Bool {
        checkedTorrents.contains { $0.state != .paused && $0.state != .finished && $0.state != .error && $0.state != .skipped }
    }

    public func toggleCheck(_ infoHash: String) {
        if checkedInfoHashes.contains(infoHash) {
            checkedInfoHashes.remove(infoHash)
        } else {
            checkedInfoHashes.insert(infoHash)
            selectedInfoHash = infoHash
        }
    }

    public func toggleCheckAll(items: [TorrentModel]) {
        let currentItemHashes = Set(items.map { $0.infoHash })
        if checkedInfoHashes.isSuperset(of: currentItemHashes) {
            checkedInfoHashes.subtract(currentItemHashes)
        } else {
            checkedInfoHashes.formUnion(currentItemHashes)
            if let first = items.first {
                selectedInfoHash = first.infoHash
            }
        }
    }

    public func pauseChecked() {
        for hash in Array(checkedInfoHashes) {
            pauseTorrent(hash)
        }
    }

    public func resumeChecked() {
        for hash in Array(checkedInfoHashes) {
            resumeTorrent(hash)
        }
    }

    public func removeChecked(deleteFiles: Bool = false) {
        for hash in Array(checkedInfoHashes) {
            removeTorrent(hash, deleteFiles: deleteFiles)
        }
        checkedInfoHashes.removeAll()
    }

    public func pauseAll() {
        for hash in Array(torrents.keys) {
            pauseTorrent(hash)
        }
    }

    public func resumeAll() {
        for hash in Array(torrents.keys) {
            resumeTorrent(hash)
        }
    }

    public func removeTorrent(_ infoHash: String, deleteFiles: Bool = false) {
        wrapper.removeTorrent(infoHash, deleteFiles: deleteFiles)
        handleRemoved(infoHash)
    }

    public func toggleFileIncluded(infoHash: String, fileIndex: Int) {
        guard var item = torrents[infoHash], fileIndex >= 0, fileIndex < item.files.count else { return }
        let current = item.files[fileIndex].isIncluded
        let newIncluded = !current
        item.files[fileIndex].isIncluded = newIncluded

        if item.files.allSatisfy({ !$0.isIncluded }) {
            item.state = (item.state == .paused) ? .paused : .skipped
            item.downloadRate = 0
        } else if item.state == .skipped {
            if item.progress >= 1.0 {
                item.state = .seeding
            } else {
                item.state = .downloading
            }
        }
        torrents[infoHash] = item

        // 0 = don't download, 4 = default priority in libtorrent
        let priority = newIncluded ? 4 : 0
        wrapper.setFilePriority(Int32(fileIndex), priority: Int32(priority), infoHash: infoHash)
        wrapper.saveResumeData(forTorrent: infoHash)
    }

    public func setAllFilesIncluded(infoHash: String, included: Bool) {
        guard var item = torrents[infoHash], !item.files.isEmpty else { return }
        for i in 0..<item.files.count {
            // Safeguard: Never automatically batch-select risky files
            if included && item.files[i].isRisky {
                item.files[i].isIncluded = false
                wrapper.setFilePriority(Int32(i), priority: 0, infoHash: infoHash)
                continue
            }
            item.files[i].isIncluded = included
            let priority = included ? 4 : 0
            wrapper.setFilePriority(Int32(i), priority: Int32(priority), infoHash: infoHash)
        }
        if included {
            if item.state == .skipped {
                if item.progress >= 1.0 {
                    item.state = .seeding
                } else {
                    item.state = .downloading
                }
            }
        } else {
            item.state = (item.state == .paused) ? .paused : .skipped
            item.downloadRate = 0
        }
        torrents[infoHash] = item
        wrapper.saveResumeData(forTorrent: infoHash)
    }

    public func openInFinder(_ infoHash: String) {
        guard let item = torrents[infoHash] else { return }
        let saveURL = EngineSettings.resolveDirectory(forPath: item.savePath)
        let itemURL = saveURL.appendingPathComponent(item.name)
        if FileManager.default.fileExists(atPath: itemURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([itemURL])
        } else {
            NSWorkspace.shared.open(saveURL)
        }
    }

    public func stopAll() {
        shutdown()
    }

    private func shutdown() {
        guard !isShuttingDown else { return }
        isShuttingDown = true
        fileProgressTimer?.invalidate()
        fileProgressTimer = nil
        if let token = downloadActivityToken {
            ProcessInfo.processInfo.endActivity(token)
            downloadActivityToken = nil
        }
        wrapper.stopAll()
    }

    // MARK: - Filtering

    public var filteredTorrents: [TorrentModel] {
        var items = Array(torrents.values)

        switch activeFilter {
        case .all:
            break
        case .downloading:
            items = items.filter {
                $0.state == .downloading
                    || $0.state == .queued
                    || $0.state == .downloadingMetadata
                    || $0.state == .checkingFiles
            }
        case .completed:
            items = items.filter { $0.state == .finished || $0.state == .seeding }
        case .paused:
            items = items.filter { $0.state == .paused }
        case .active:
            items = items.filter { $0.downloadRate > 0 || $0.uploadRate > 0 }
        }

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !query.isEmpty {
            items = items.filter { $0.name.lowercased().contains(query) || $0.infoHash.lowercased().contains(query) }
        }

        return items.sorted(by: { $0.dateAdded > $1.dateAdded })
    }

    public var selectedTorrent: TorrentModel? {
        if let key = selectedInfoHash {
            return torrents[key]
        }
        return nil
    }

    // MARK: - Persistence

    private func persistTorrent(key: String,
                                uri: String,
                                isFile: Bool,
                                savePath: String,
                                dateAdded: Date? = nil,
                                priority: TorrentPriority? = nil) {
        var records = loadRawRecords()
        let date = records[key]?.dateAdded ?? dateAdded ?? now()
        let savedPriority = priority?.rawValue
            ?? records[key]?.priority
            ?? TorrentPriority.normal.rawValue
        records[key] = SavedTorrentRecord(
            uri: uri,
            isFile: isFile,
            savePath: savePath,
            dateAdded: date,
            priority: savedPriority
        )
        if let data = try? JSONEncoder().encode(records) {
            defaults.set(data, forKey: persistenceKey)
        }
    }

    private func updatePersistedPriority(key: String, priority: TorrentPriority) {
        var records = loadRawRecords()
        guard let record = records[key] else { return }
        records[key] = SavedTorrentRecord(
            uri: record.uri,
            isFile: record.isFile,
            savePath: record.savePath,
            dateAdded: record.dateAdded,
            priority: priority.rawValue
        )
        if let data = try? JSONEncoder().encode(records) {
            defaults.set(data, forKey: persistenceKey)
        }
    }

    private func removePersistedTorrent(key: String) {
        var records = loadRawRecords()
        records.removeValue(forKey: key)
        if let data = try? JSONEncoder().encode(records) {
            defaults.set(data, forKey: persistenceKey)
        }
    }

    private func loadRawRecords() -> [String: SavedTorrentRecord] {
        guard let data = defaults.data(forKey: persistenceKey),
              let dict = try? JSONDecoder().decode([String: SavedTorrentRecord].self, from: data) else {
            return [:]
        }
        return dict
    }

    private func loadPersistedTorrents() {
        let records = loadRawRecords()

        // Restore oldest-first so libtorrent's queue order roughly matches the
        // order in which the user originally added the torrents.
        let ordered = records.sorted {
            ($0.value.dateAdded ?? .distantPast) < ($1.value.dateAdded ?? .distantPast)
        }

        for (oldKey, record) in ordered {
            let saveURL = EngineSettings.resolveDirectory(forPath: record.savePath)

            var newKey: String?
            if record.isFile {
                let fileURL = EngineSettings.resolveFileURL(forPath: record.uri)
                if FileManager.default.fileExists(atPath: fileURL.path) {
                    newKey = addTorrentFile(
                        fileURL,
                        saveLocation: saveURL,
                        dateAdded: record.dateAdded,
                        priority: TorrentPriority(rawValue: record.priority ?? "Normal") ?? .normal
                    )
                }
            } else {
                newKey = addMagnet(
                    record.uri,
                    saveLocation: saveURL,
                    dateAdded: record.dateAdded,
                    priority: TorrentPriority(rawValue: record.priority ?? "Normal") ?? .normal
                )
            }

            // Migrate records written by older builds that used a truncated
            // v2 info hash as the dictionary key.
            if let newKey, newKey != oldKey {
                removePersistedTorrent(key: oldKey)
            }
        }
    }
}
