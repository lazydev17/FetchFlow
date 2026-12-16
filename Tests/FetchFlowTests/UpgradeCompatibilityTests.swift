import XCTest
@testable import FetchFlow

@MainActor
final class UpgradeCompatibilityTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        let isolated = try TestFixtures.isolatedDefaults(testName: name)
        defaults = isolated.defaults
        suiteName = isolated.suiteName
        EngineSettings.userDefaults = defaults
        EngineSettings.batteryStateProvider = { false }
    }

    override func tearDown() {
        EngineSettings.userDefaults = .standard
        EngineSettings.batteryStateProvider = { false }
        defaults?.removePersistentDomain(forName: suiteName)
        defaults = nil
    }

    func testSavedTorrentsV1FixtureMigratesTruncatedV2KeyAndPreservesRecords() throws {
        let fixtureURL = try TestFixtures.fixtureURL(named: "saved_torrents_v1_legacy", ext: "json")
        let data = try Data(contentsOf: fixtureURL)
        defaults.set(data, forKey: "SavedTorrentsRecords_v1")

        let engine = MockTorrentEngine()
        let fullV2Hash = "abcdefabcdefabcdefabcdefabcdefabcdefabcdefabcdefabcdefabcdefabcd"
        let legacyV1Hash = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

        var restoredOrder: [String] = []
        engine.magnetHandler = { magnet, _ in
            if magnet.contains("btmh:1220\(fullV2Hash)") {
                restoredOrder.append(fullV2Hash)
                return fullV2Hash
            }
            if magnet.contains("btih:\(legacyV1Hash)") {
                restoredOrder.append(legacyV1Hash)
                return legacyV1Hash
            }
            return nil
        }

        let manager = TorrentManager(
            engine: engine,
            defaults: defaults,
            interfaceResolver: { _ in nil },
            completionNotifier: { _ in },
            observeSystemNotifications: false
        )

        // Both valid magnets restored; missing .torrent file skipped without crashing
        XCTAssertNotNil(manager.torrents[fullV2Hash])
        XCTAssertNotNil(manager.torrents[legacyV1Hash])
        XCTAssertEqual(manager.torrents[fullV2Hash]?.priorityValue, .high)
        XCTAssertEqual(manager.torrents[legacyV1Hash]?.priorityValue, .normal)
        XCTAssertEqual(manager.torrents[fullV2Hash]?.savePath, "/tmp/fetchflow-v1-downloads")

        // Oldest-first restoration: nil dateAdded (.distantPast) comes before explicit timestamp
        XCTAssertEqual(restoredOrder, [legacyV1Hash, fullV2Hash])

        // Verify truncated v2 dictionary key was migrated and old key removed from UserDefaults
        let migratedData = try XCTUnwrap(defaults.data(forKey: "SavedTorrentsRecords_v1"))
        let decoded = try JSONSerialization.jsonObject(with: migratedData) as? [String: Any]
        XCTAssertNil(decoded?["truncatedv2oldkey0000000000000000000000"])
        XCTAssertNotNil(decoded?[fullV2Hash])
        XCTAssertNotNil(decoded?[legacyV1Hash])
        // Missing .torrent file record remains preserved in raw persistence (characterizing current behavior)
        XCTAssertNotNil(decoded?["bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"])
    }

    func testLegacyV100PreferencesFixturePreservesSettingsAndMigratesProfiles() throws {
        let fixtureURL = try TestFixtures.fixtureURL(named: "legacy_preferences_v1_0_0", ext: "json")
        let data = try Data(contentsOf: fixtureURL)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: [String: Any]])

        // 1. Legacy "hotspot" profile fixture with omitted newer keys
        let hotspotDict = try XCTUnwrap(root["v1_0_0_hotspot_minimal"])
        for (key, value) in hotspotDict {
            defaults.set(value, forKey: key)
        }

        XCTAssertEqual(EngineSettings.customSavePath, "/tmp/custom-downloads")
        XCTAssertFalse(EngineSettings.autoStartDownloads)
        XCTAssertFalse(EngineSettings.notifyOnCompletion)
        XCTAssertEqual(EngineSettings.configuredPerformanceProfile, .eco)
        XCTAssertEqual(EngineSettings.maxGlobalConnections, 80)
        XCTAssertEqual(EngineSettings.maxConnectionsPerTorrent, 25)
        // Omitted newer keys take safe defaults without losing old values
        XCTAssertEqual(EngineSettings.networkInterfaceMode, "auto_vpn")
        XCTAssertFalse(EngineSettings.killSwitchEnabled)
        XCTAssertTrue(EngineSettings.autoEcoOnBattery)
        XCTAssertTrue(EngineSettings.mixedModePreferTCP)
        XCTAssertEqual(EngineSettings.enginePayload["maxDownloadRateKB"] as? Int, 2500)
        XCTAssertEqual(EngineSettings.enginePayload["customPort"] as? Int, 51413)

        // 2. Legacy "fiber" profile fixture
        defaults.removePersistentDomain(forName: suiteName)
        let fiberDict = try XCTUnwrap(root["v1_0_0_fiber_minimal"])
        for (key, value) in fiberDict {
            defaults.set(value, forKey: key)
        }
        XCTAssertEqual(EngineSettings.configuredPerformanceProfile, .highPerformance)
        XCTAssertEqual(EngineSettings.maxGlobalConnections, 500)
        XCTAssertEqual(EngineSettings.maxConnectionsPerTorrent, 120)
        XCTAssertEqual(EngineSettings.maxActiveTorrents, 12)
        XCTAssertEqual(EngineSettings.enginePayload["enableDHT"] as? Bool, false)
    }

    func testCorruptedSavedTorrentsDataDoesNotCrashAndFallsBackSafely() {
        defaults.set(Data("not valid json".utf8), forKey: "SavedTorrentsRecords_v1")

        let engine = MockTorrentEngine()
        let manager = TorrentManager(
            engine: engine,
            defaults: defaults,
            interfaceResolver: { _ in nil },
            completionNotifier: { _ in },
            observeSystemNotifications: false
        )

        XCTAssertTrue(manager.torrents.isEmpty)
        XCTAssertTrue(engine.addedMagnets.isEmpty)
        XCTAssertTrue(engine.addedTorrentFiles.isEmpty)
    }

    func testV1SessionStateAndResumeFixturesRestoreWithoutLoss() throws {
        let supportDir = try TestFixtures.makeTemporaryDirectory(prefix: "FetchFlowUpgradeSupport")
        let resumeDir = supportDir.appendingPathComponent("resume", isDirectory: true)
        let downloadsDir = supportDir.appendingPathComponent("downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: resumeDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: supportDir) }

        let torrentFixture = try TestFixtures.fixtureURL(named: "sample_v1_0_0", ext: "torrent")
        let stateFixture = try TestFixtures.fixtureURL(named: "v1_0_0_session", ext: "state")
        let resumeFixture = try TestFixtures.fixtureURL(named: "v1_0_0_sample", ext: "resume")

        let torrentDest = supportDir.appendingPathComponent("sample.torrent")
        try FileManager.default.copyItem(at: torrentFixture, to: torrentDest)
        try FileManager.default.copyItem(at: stateFixture, to: supportDir.appendingPathComponent("session.state"))

        // First boot only to determine infoHash if needed, or copy directly using known infoHash
        let probe = TorrentWrapper(supportDirectory: supportDir.path, offlineMode: true)
        let hash = try XCTUnwrap(probe.addTorrentFile(torrentDest.path, savePath: downloadsDir.path))
        probe.stopAll()

        let targetResume = resumeDir.appendingPathComponent("\(hash).resume")
        try? FileManager.default.removeItem(at: targetResume)
        try FileManager.default.copyItem(at: resumeFixture, to: targetResume)

        let wrapper = TorrentWrapper(supportDirectory: supportDir.path, offlineMode: true)
        let metaExp = expectation(description: "Metadata received from restored v1.0.0 resume fixture")
        var restoredFiles: [[String: Any]] = []
        wrapper.setMetadataCallback { _, _, _, files in
            restoredFiles = files
            metaExp.fulfill()
        }

        let addedHash = wrapper.addTorrentFile(torrentDest.path, savePath: downloadsDir.path)
        XCTAssertEqual(addedHash, hash)
        wait(for: [metaExp], timeout: 10.0)

        // The v1.0.0 resume fixture explicitly saved priority=4 on readme.txt (index 1) and priority=0 on movie.mkv (index 0)
        XCTAssertEqual(restoredFiles.count, 3)
        let priorities = restoredFiles.map { ($0["priority"] as? NSNumber)?.intValue ?? -1 }
        XCTAssertEqual(priorities, [0, 4, 0])

        wrapper.stopAll()
    }
}
