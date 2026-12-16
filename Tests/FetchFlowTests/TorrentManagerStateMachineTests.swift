import XCTest
@testable import FetchFlow

@MainActor
final class TorrentManagerStateMachineTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var engine: MockTorrentEngine!
    private var notifiedNames: [String] = []
    private var resolvedInterface: String?
    private var currentNow = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUpWithError() throws {
        let isolated = try TestFixtures.isolatedDefaults(testName: name)
        defaults = isolated.defaults
        suiteName = isolated.suiteName
        EngineSettings.userDefaults = defaults
        EngineSettings.batteryStateProvider = { false }

        engine = MockTorrentEngine()
        notifiedNames = []
        resolvedInterface = nil
        currentNow = Date(timeIntervalSince1970: 1_700_000_000)
    }

    override func tearDown() {
        EngineSettings.userDefaults = .standard
        EngineSettings.batteryStateProvider = { false }
        defaults?.removePersistentDomain(forName: suiteName)
        defaults = nil
        engine = nil
    }

    private func makeManager() -> TorrentManager {
        TorrentManager(
            engine: engine,
            defaults: defaults,
            now: { [unowned self] in self.currentNow },
            interfaceResolver: { [unowned self] mode in
                mode == "any" ? nil : self.resolvedInterface
            },
            completionNotifier: { [unowned self] name in
                self.notifiedNames.append(name)
            },
            observeSystemNotifications: false
        )
    }

    func testAddMagnetInitializesDownloadingMetadataAndRejectsEmpty() {
        let manager = makeManager()

        XCTAssertNil(manager.addMagnet("   \n\t "))
        XCTAssertEqual(manager.lastAddError, "Magnet link is empty.")
        XCTAssertTrue(engine.addedMagnets.isEmpty)

        engine.nextMagnetInfoHash = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        let key = manager.addMagnet("  magnet:?xt=urn:btih:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa  ", priority: .high)
        XCTAssertEqual(key, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        XCTAssertNil(manager.lastAddError)

        let item = manager.torrents["aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"]
        XCTAssertEqual(item?.state, .downloadingMetadata)
        XCTAssertEqual(item?.name, "Fetching metadata...")
        XCTAssertEqual(item?.priorityValue, .high)
        XCTAssertEqual(item?.dateAdded, currentNow)
        XCTAssertTrue(manager.hasActiveBackgroundActivityAssertion)
        XCTAssertEqual(engine.queuePriorities.last?.priority, TorrentPriority.high.queuePosition)
    }

    func testAddMagnetFailureSurfacesEngineError() {
        let manager = makeManager()
        engine.nextMagnetInfoHash = nil
        engine.simulatedLastAddError = "Invalid magnet URI"

        XCTAssertNil(manager.addMagnet("magnet:?invalid"))
        XCTAssertEqual(manager.lastAddError, "Invalid magnet URI")
    }

    func testDuplicateAddPreservesOriginalDateAddedAndUpgradesNormalPriority() {
        let manager = makeManager()
        let hash = "1111111111111111111111111111111111111111"
        engine.nextMagnetInfoHash = hash

        let firstDate = Date(timeIntervalSince1970: 1_700_000_000)
        currentNow = firstDate
        XCTAssertEqual(manager.addMagnet("magnet:?xt=urn:btih:\(hash)", priority: .normal), hash)

        currentNow = Date(timeIntervalSince1970: 1_700_005_000)
        XCTAssertEqual(manager.addMagnet("magnet:?xt=urn:btih:\(hash)", priority: .high), hash)

        XCTAssertEqual(manager.torrents[hash]?.dateAdded, firstDate)
        XCTAssertEqual(manager.torrents[hash]?.priorityValue, .high)
    }

    func testResumeTorrentInvariantsAcrossAllLifecycleStates() {
        let manager = makeManager()

        // 1. Completed torrent -> .seeding (never .downloading)
        let completedHash = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        manager.torrents[completedHash] = TorrentModel(
            infoHash: completedHash,
            name: "Done",
            progress: 1.0,
            state: .paused,
            priority: TorrentPriority.high.rawValue,
            files: [TorrentFileItem(index: 0, path: "movie.mp4", size: 1000, progress: 1.0, isIncluded: true)]
        )
        manager.resumeTorrent(completedHash)
        XCTAssertEqual(manager.torrents[completedHash]?.state, .seeding)
        XCTAssertEqual(engine.queuePriorities.last?.infoHash, completedHash)

        // 2. Un-indexed magnet -> .downloadingMetadata
        let magnetHash = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        manager.torrents[magnetHash] = TorrentModel(
            infoHash: magnetHash,
            name: "Magnet",
            progress: 0.0,
            state: .paused,
            files: []
        )
        manager.resumeTorrent(magnetHash)
        XCTAssertEqual(manager.torrents[magnetHash]?.state, .downloadingMetadata)

        // 3. Fully skipped -> .skipped
        let skippedHash = "cccccccccccccccccccccccccccccccccccccccc"
        manager.torrents[skippedHash] = TorrentModel(
            infoHash: skippedHash,
            name: "Skipped",
            progress: 0.0,
            state: .paused,
            files: [TorrentFileItem(index: 0, path: "setup.exe", size: 500, progress: 0.0, isIncluded: false)]
        )
        manager.resumeTorrent(skippedHash)
        XCTAssertEqual(manager.torrents[skippedHash]?.state, .skipped)

        // 4. Incomplete with metadata and error -> clears error and sets .downloading
        let incompleteHash = "dddddddddddddddddddddddddddddddddddddddd"
        manager.torrents[incompleteHash] = TorrentModel(
            infoHash: incompleteHash,
            name: "Incomplete",
            progress: 0.5,
            state: .error,
            files: [TorrentFileItem(index: 0, path: "data.bin", size: 2000, progress: 0.5, isIncluded: true)],
            error: "Disk full"
        )
        manager.resumeTorrent(incompleteHash)
        XCTAssertEqual(manager.torrents[incompleteHash]?.state, .downloading)
        XCTAssertNil(manager.torrents[incompleteHash]?.error)
    }

    func testFinishedCallbackNotifiesNormalButBlocksFullySkipped() {
        let manager = makeManager()

        let skippedHash = "1111111111111111111111111111111111111111"
        manager.torrents[skippedHash] = TorrentModel(
            infoHash: skippedHash,
            name: "AllSkipped",
            progress: 0.0,
            state: .skipped,
            files: [TorrentFileItem(index: 0, path: "virus.exe", size: 100, progress: 0.0, isIncluded: false)]
        )
        engine.finishedCallback?(skippedHash)
        XCTAssertEqual(manager.torrents[skippedHash]?.state, .skipped)
        XCTAssertEqual(manager.torrents[skippedHash]?.progress, 0.0)
        XCTAssertTrue(notifiedNames.isEmpty)

        let normalHash = "2222222222222222222222222222222222222222"
        manager.torrents[normalHash] = TorrentModel(
            infoHash: normalHash,
            name: "LinuxISO",
            progress: 0.99,
            downloadRate: 500_000,
            state: .downloading,
            files: [TorrentFileItem(index: 0, path: "ubuntu.iso", size: 1000, progress: 0.99, isIncluded: true)]
        )
        engine.finishedCallback?(normalHash)
        XCTAssertEqual(manager.torrents[normalHash]?.state, .finished)
        XCTAssertEqual(manager.torrents[normalHash]?.progress, 1.0)
        XCTAssertEqual(manager.torrents[normalHash]?.downloadRate, 0)
        XCTAssertEqual(notifiedNames, ["LinuxISO"])
    }

    func testErrorRetentionAgainstTransientProgressBatches() {
        let manager = makeManager()
        let hash = "3333333333333333333333333333333333333333"
        manager.torrents[hash] = TorrentModel(infoHash: hash, name: "Broken", state: .downloading)

        engine.errorCallback?(hash, "Permission denied")
        XCTAssertEqual(manager.torrents[hash]?.state, .error)
        XCTAssertEqual(manager.torrents[hash]?.error, "Permission denied")
        XCTAssertFalse(manager.hasActiveBackgroundActivityAssertion)

        // Transient progress batch reporting Downloading must not erase existing error
        let item = TorrentProgressItem()
        item.infoHash = hash
        item.name = "Broken"
        item.progress = 0.25
        item.state = TorrentState.downloading.rawValue
        engine.batchProgressCallback?([item])

        XCTAssertEqual(manager.torrents[hash]?.state, .error)
        XCTAssertEqual(manager.torrents[hash]?.error, "Permission denied")

        // Force recheck clears error and enters .checkingFiles
        let recheckItem = TorrentProgressItem()
        recheckItem.infoHash = hash
        recheckItem.name = "Broken"
        recheckItem.state = TorrentState.checkingFiles.rawValue
        engine.batchProgressCallback?([recheckItem])

        XCTAssertEqual(manager.torrents[hash]?.state, .checkingFiles)
        XCTAssertNil(manager.torrents[hash]?.error)
        XCTAssertTrue(manager.hasActiveBackgroundActivityAssertion)
    }

    func testFileSelectionAndRiskyFileSafeguard() {
        let manager = makeManager()
        let hash = "4444444444444444444444444444444444444444"
        manager.torrents[hash] = TorrentModel(
            infoHash: hash,
            name: "Pack",
            progress: 0.2,
            state: .downloading,
            files: [
                TorrentFileItem(index: 0, path: "movie.mkv", size: 1000, progress: 0.2, isIncluded: true),
                TorrentFileItem(index: 1, path: "payload.exe", size: 50, progress: 0.0, isIncluded: false),
            ]
        )

        // Deselect movie.mkv -> all files excluded -> .skipped
        manager.toggleFileIncluded(infoHash: hash, fileIndex: 0)
        XCTAssertEqual(manager.torrents[hash]?.state, .skipped)
        XCTAssertEqual(manager.torrents[hash]?.downloadRate, 0)

        // Select All must re-enable movie.mkv while keeping payload.exe excluded
        manager.setAllFilesIncluded(infoHash: hash, included: true)
        XCTAssertEqual(manager.torrents[hash]?.files[0].isIncluded, true)
        XCTAssertEqual(manager.torrents[hash]?.files[1].isIncluded, false)
        XCTAssertEqual(manager.torrents[hash]?.state, .downloading)

        // Deselect All transitions to .skipped
        manager.setAllFilesIncluded(infoHash: hash, included: false)
        XCTAssertEqual(manager.torrents[hash]?.state, .skipped)
        XCTAssertFalse(engine.savedResumeDataHashes.isEmpty)
    }

    func testBackgroundAssertionTracksActiveStatesAndReleasesOnPause() {
        let manager = makeManager()
        let hash = "5555555555555555555555555555555555555555"
        engine.nextMagnetInfoHash = hash

        _ = manager.addMagnet("magnet:?xt=urn:btih:\(hash)")
        XCTAssertTrue(manager.hasActiveBackgroundActivityAssertion)

        manager.pauseTorrent(hash)
        XCTAssertEqual(manager.torrents[hash]?.state, .paused)
        XCTAssertFalse(manager.hasActiveBackgroundActivityAssertion)

        manager.forceRecheck(hash)
        XCTAssertEqual(manager.torrents[hash]?.state, .checkingFiles)
        XCTAssertTrue(manager.hasActiveBackgroundActivityAssertion)
    }

    func testFilteringSearchingAndBulkCheckedOperations() {
        let manager = makeManager()
        let t1 = TorrentModel(infoHash: "aaa1", name: "Ubuntu Desktop", downloadRate: 100, state: .downloading, dateAdded: Date(timeIntervalSince1970: 100))
        let t2 = TorrentModel(infoHash: "bbb2", name: "Fedora Server", state: .paused, dateAdded: Date(timeIntervalSince1970: 200))
        let t3 = TorrentModel(infoHash: "ccc3", name: "Debian Live", progress: 1.0, uploadRate: 50, state: .seeding, dateAdded: Date(timeIntervalSince1970: 300))
        manager.torrents = ["aaa1": t1, "bbb2": t2, "ccc3": t3]

        XCTAssertEqual(manager.filteredTorrents.map(\.infoHash), ["ccc3", "bbb2", "aaa1"])

        manager.activeFilter = .downloading
        XCTAssertEqual(manager.filteredTorrents.map(\.infoHash), ["aaa1"])

        manager.activeFilter = .completed
        XCTAssertEqual(manager.filteredTorrents.map(\.infoHash), ["ccc3"])

        manager.activeFilter = .paused
        XCTAssertEqual(manager.filteredTorrents.map(\.infoHash), ["bbb2"])

        manager.activeFilter = .active
        XCTAssertEqual(manager.filteredTorrents.map(\.infoHash), ["ccc3", "aaa1"])

        manager.activeFilter = .all
        manager.searchText = "bbb2"
        XCTAssertEqual(manager.filteredTorrents.map(\.infoHash), ["bbb2"])
        manager.searchText = ""

        manager.toggleCheckAll(items: [t1, t2])
        XCTAssertEqual(manager.checkedInfoHashes, Set(["aaa1", "bbb2"]))
        manager.pauseChecked()
        XCTAssertEqual(manager.torrents["aaa1"]?.state, .paused)
        manager.removeChecked(deleteFiles: false)
        XCTAssertNil(manager.torrents["aaa1"])
        XCTAssertNil(manager.torrents["bbb2"])
        XCTAssertTrue(manager.checkedInfoHashes.isEmpty)
    }

    func testVpnDisconnectWithKillSwitchHaltsTrafficAndSetsWarning() {
        defaults.set("utun4", forKey: EngineSettings.networkInterfaceModeKey)
        defaults.set(true, forKey: EngineSettings.killSwitchEnabledKey)
        resolvedInterface = "utun4"

        let manager = makeManager()
        XCTAssertNil(manager.vpnDiagnosticWarning)
        XCTAssertEqual(engine.appliedSettings.last?["killSwitchActive"] as? Bool, false)
        XCTAssertEqual(engine.appliedSettings.last?["boundInterface"] as? String, "utun4")

        // Simulate VPN interface disconnecting
        resolvedInterface = nil
        manager.handleNetworkInterfaceChanged(newVPN: nil)

        XCTAssertNotNil(manager.vpnDiagnosticWarning)
        XCTAssertEqual(engine.appliedSettings.last?["killSwitchActive"] as? Bool, true)
        XCTAssertEqual(engine.appliedSettings.last?["boundInterface"] as? String, "")
        XCTAssertEqual(engine.reopenSocketCallCount, 1)

        // Simulate VPN reconnecting
        let vpn = NetworkInterfaceInfo(name: "utun4", displayName: "VPN Tunnel (utun4)", ipAddress: "10.66.0.2", isVPN: true, isPointToPoint: true)
        resolvedInterface = "utun4"
        manager.handleNetworkInterfaceChanged(newVPN: vpn)

        XCTAssertNil(manager.vpnDiagnosticWarning)
        XCTAssertEqual(engine.appliedSettings.last?["killSwitchActive"] as? Bool, false)
        XCTAssertEqual(engine.appliedSettings.last?["boundInterface"] as? String, "utun4")
        XCTAssertEqual(engine.reopenSocketCallCount, 2)
    }

    func testAddTorrentFilePersistencePriorityUpdateAndRemoval() throws {
        let manager = makeManager()
        let tempDir = try TestFixtures.makeTemporaryDirectory(prefix: "FetchFlowAddFile")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let torrentFile = tempDir.appendingPathComponent("Ubuntu.torrent")
        try Data("dummy".utf8).write(to: torrentFile)

        let hash = "6666666666666666666666666666666666666666"
        engine.nextTorrentFileInfoHash = hash

        let returnedHash = manager.addTorrentFile(torrentFile, saveLocation: tempDir, priority: .low)
        XCTAssertEqual(returnedHash, hash)
        XCTAssertEqual(manager.torrents[hash]?.name, "Ubuntu")
        XCTAssertEqual(manager.torrents[hash]?.priorityValue, .low)

        // Updating priority updates model, engine queue, and persisted record
        manager.setPriority(.high, for: hash)
        XCTAssertEqual(manager.torrents[hash]?.priorityValue, .high)
        XCTAssertEqual(engine.queuePriorities.last?.priority, TorrentPriority.high.queuePosition)

        // Removing clears in-memory state, selection, and persisted record
        manager.selectedInfoHash = hash
        manager.toggleCheck(hash)
        manager.removeTorrent(hash, deleteFiles: true)

        XCTAssertNil(manager.torrents[hash])
        XCTAssertFalse(manager.checkedInfoHashes.contains(hash))
        XCTAssertNil(manager.selectedInfoHash)
        XCTAssertEqual(engine.removedTorrents.last?.infoHash, hash)
        XCTAssertEqual(engine.removedTorrents.last?.deleteFiles, true)

        let savedData = try XCTUnwrap(defaults.data(forKey: "SavedTorrentsRecords_v1"))
        let decoded = try JSONSerialization.jsonObject(with: savedData) as? [String: Any]
        XCTAssertNil(decoded?[hash])
    }

    func testMetadataCallbackTransitionsAndPausedFileTogglePreservation() {
        let manager = makeManager()
        let hash = "7777777777777777777777777777777777777777"
        engine.nextMagnetInfoHash = hash
        _ = manager.addMagnet("magnet:?xt=urn:btih:\(hash)")

        // Metadata with all files excluded transitions downloadingMetadata -> skipped
        engine.metadataCallback?(hash, "RiskyOnly", 500, [
            ["index": 0, "path": "setup.exe", "size": 500, "progress": 0.0, "priority": 0],
        ])
        XCTAssertEqual(manager.torrents[hash]?.name, "RiskyOnly")
        XCTAssertEqual(manager.torrents[hash]?.state, .skipped)

        // Pause torrent, then toggle file inclusion: paused state must be preserved
        manager.pauseTorrent(hash)
        XCTAssertEqual(manager.torrents[hash]?.state, .paused)

        manager.toggleFileIncluded(infoHash: hash, fileIndex: 0)
        XCTAssertEqual(manager.torrents[hash]?.files[0].isIncluded, true)
        XCTAssertEqual(manager.torrents[hash]?.state, .paused)
    }

    func testAggregatesAndBundleInfoCharacterization() {
        let manager = makeManager()
        let item1 = TorrentProgressItem()
        item1.infoHash = "aaaa"
        item1.name = "A"
        item1.downloadRate = 1500
        item1.uploadRate = 300
        item1.state = TorrentState.downloading.rawValue

        let item2 = TorrentProgressItem()
        item2.infoHash = "bbbb"
        item2.name = "B"
        item2.downloadRate = 500
        item2.uploadRate = 700
        item2.state = TorrentState.seeding.rawValue

        engine.batchProgressCallback?([item1, item2])
        XCTAssertEqual(manager.totalDownloadRate, 2000)
        XCTAssertEqual(manager.totalUploadRate, 1000)

        let appBundle = Bundle(for: TorrentManager.self)
        XCTAssertEqual(appBundle.bundleIdentifier, "com.ios.FetchFlow")
        let feedURL = appBundle.object(forInfoDictionaryKey: "SUFeedURL") as? String
        XCTAssertTrue(feedURL?.contains("appcast.xml") == true)
        let publicKey = appBundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String
        XCTAssertFalse(publicKey?.isEmpty ?? true)
    }
}
