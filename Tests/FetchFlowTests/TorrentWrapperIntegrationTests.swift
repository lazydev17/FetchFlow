import XCTest
@testable import FetchFlow

@MainActor
final class TorrentWrapperIntegrationTests: XCTestCase {
    private var supportDir: URL!
    private var saveDir: URL!
    private var wrapper: TorrentWrapper!

    override func setUpWithError() throws {
        supportDir = try TestFixtures.makeTemporaryDirectory(prefix: "FetchFlowWrapperTest")
        saveDir = supportDir.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: saveDir, withIntermediateDirectories: true)
        wrapper = TorrentWrapper(supportDirectory: supportDir.path, offlineMode: true)
    }

    override func tearDown() {
        wrapper?.stopAll()
        wrapper = nil
        if let supportDir {
            try? FileManager.default.removeItem(at: supportDir)
        }
    }

    func testApplySettingsAndOfflineKillSwitchBinding() {
        for profile in ["eco", "high", "balanced", "custom"] {
            wrapper.applySettings([
                "performanceProfile": profile,
                "maxGlobalConnections": 120,
                "maxConnectionsPerTorrent": 30,
                "enableDHT": false,
                "enableLSD": false,
                "enableUPnP": false,
            ])
        }
        XCTAssertEqual(wrapper.currentBoundInterface(), "127.0.0.1")
    }

    func testAddMagnetQueuePriorityAndRemoveAreHermetic() {
        XCTAssertNil(wrapper.addMagnet("", savePath: saveDir.path))
        XCTAssertNotNil(wrapper.lastAddError())

        let testMagnet = "magnet:?xt=urn:btih:1111111111111111111111111111111111111111&dn=TestTorrent"
        let infoHash = wrapper.addMagnet(testMagnet, savePath: saveDir.path)
        XCTAssertEqual(infoHash, "1111111111111111111111111111111111111111")
        XCTAssertNil(wrapper.lastAddError())

        if let hash = infoHash {
            wrapper.setQueuePriority(0, infoHash: hash) // High
            wrapper.setQueuePriority(2, infoHash: hash) // Low
            wrapper.setQueuePriority(1, infoHash: hash) // Normal

            let removedExp = expectation(description: "torrent_removed_alert")
            wrapper.setRemovedCallback { removedHash in
                if removedHash == hash {
                    removedExp.fulfill()
                }
            }
            wrapper.removeTorrent(hash, deleteFiles: false)
            wait(for: [removedExp], timeout: 10.0)
        }

        // stopAll must be idempotent
        wrapper.stopAll()
        wrapper.stopAll()
    }

    func testSafeDefaultPrioritiesExcludeRiskyFilesAndResumePersistsAcrossRestarts() async throws {
        let torrentURL = supportDir.appendingPathComponent("SamplePack.torrent")
        try TestFixtures.createMultiFileTorrent(
            at: torrentURL,
            name: "SamplePack",
            files: [
                (["SamplePack", "FeatureFilm.mkv"], 2_000_000_000),
                (["SamplePack", "sample.mkv"], 5_000_000),
                (["SamplePack", "installer.exe"], 500_000),
                (["SamplePack", "notes.txt"], 1024),
            ]
        )

        let metaExp = expectation(description: "Initial metadata callback")
        var initialFiles: [[String: Any]] = []
        wrapper.setMetadataCallback { _, name, _, files in
            XCTAssertEqual(name, "SamplePack")
            initialFiles = files
            metaExp.fulfill()
        }

        let hash = try XCTUnwrap(wrapper.addTorrentFile(torrentURL.path, savePath: saveDir.path))
        await fulfillment(of: [metaExp], timeout: 10.0)

        // Safe defaults select only dominant FeatureFilm.mkv (priority 4) and skip sample, .exe, .txt (priority 0)
        XCTAssertEqual(initialFiles.count, 4)
        XCTAssertEqual((initialFiles[0]["priority"] as? NSNumber)?.intValue, 4)
        XCTAssertEqual((initialFiles[1]["priority"] as? NSNumber)?.intValue, 0)
        XCTAssertEqual((initialFiles[2]["priority"] as? NSNumber)?.intValue, 0)
        XCTAssertEqual((initialFiles[3]["priority"] as? NSNumber)?.intValue, 0)

        // Flip selection: exclude FeatureFilm.mkv, include notes.txt
        wrapper.setFilePriority(0, priority: 0, infoHash: hash)
        wrapper.setFilePriority(3, priority: 4, infoHash: hash)
        // libtorrent applies file_priority asynchronously on its network thread
        try await Task.sleep(for: .milliseconds(250))
        wrapper.stopAll()

        // Verify session.state and .resume files were written on shutdown
        XCTAssertTrue(FileManager.default.fileExists(atPath: supportDir.appendingPathComponent("session.state").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: supportDir.appendingPathComponent("resume/\(hash).resume").path))

        // Restart second engine in same supportDir and verify custom file priorities survived
        let restarted = TorrentWrapper(supportDirectory: supportDir.path, offlineMode: true)
        defer { restarted.stopAll() }

        let restartExp = expectation(description: "Restarted metadata callback")
        var restoredFiles: [[String: Any]] = []
        restarted.setMetadataCallback { _, _, _, files in
            restoredFiles = files
            restartExp.fulfill()
        }

        let reloadedHash = restarted.addTorrentFile(torrentURL.path, savePath: saveDir.path)
        XCTAssertEqual(reloadedHash, hash)
        await fulfillment(of: [restartExp], timeout: 10.0)

        XCTAssertEqual((restoredFiles[0]["priority"] as? NSNumber)?.intValue, 0)
        XCTAssertEqual((restoredFiles[3]["priority"] as? NSNumber)?.intValue, 4)
    }
}
