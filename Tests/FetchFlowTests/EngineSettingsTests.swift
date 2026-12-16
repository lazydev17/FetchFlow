import XCTest
@testable import FetchFlow

final class EngineSettingsTests: XCTestCase {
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

    func testDefaultSettingsAndPayloadShape() {
        XCTAssertTrue(EngineSettings.autoEcoOnBattery)
        XCTAssertEqual(EngineSettings.customSavePath, "")
        XCTAssertTrue(EngineSettings.autoStartDownloads)
        XCTAssertTrue(EngineSettings.notifyOnCompletion)
        XCTAssertEqual(EngineSettings.maxActiveTorrents, 5)
        XCTAssertEqual(EngineSettings.networkInterfaceMode, "auto_vpn")
        XCTAssertFalse(EngineSettings.killSwitchEnabled)
        XCTAssertEqual(EngineSettings.configuredPerformanceProfile, .balanced)
        XCTAssertEqual(EngineSettings.effectivePerformanceProfile, .balanced)
        XCTAssertEqual(EngineSettings.maxGlobalConnections, 200)
        XCTAssertEqual(EngineSettings.maxConnectionsPerTorrent, 50)
        XCTAssertTrue(EngineSettings.mixedModePreferTCP)

        let payload = EngineSettings.enginePayload
        XCTAssertEqual(payload["performanceProfile"] as? String, "balanced")
        XCTAssertEqual(payload["isOperatingOnBattery"] as? Bool, false)
        XCTAssertEqual(payload["maxGlobalConnections"] as? Int, 200)
        XCTAssertEqual(payload["maxConnectionsPerTorrent"] as? Int, 50)
        XCTAssertEqual(payload["enableUPnP"] as? Bool, true)
        XCTAssertEqual(payload["enableDHT"] as? Bool, true)
        XCTAssertEqual(payload["enableLSD"] as? Bool, true)
    }

    func testAutoEcoOnBatteryThrottlesOnBatteryAndRestoresOnAC() {
        defaults.set("high", forKey: EngineSettings.connectionProfileKey)
        defaults.set(true, forKey: EngineSettings.autoEcoOnBatteryKey)

        // AC power keeps high performance
        EngineSettings.batteryStateProvider = { false }
        XCTAssertEqual(EngineSettings.effectivePerformanceProfile, .highPerformance)
        XCTAssertEqual(EngineSettings.maxGlobalConnections, 500)
        XCTAssertEqual(EngineSettings.maxConnectionsPerTorrent, 120)

        // Battery power throttles to eco
        EngineSettings.batteryStateProvider = { true }
        XCTAssertEqual(EngineSettings.effectivePerformanceProfile, .eco)
        XCTAssertEqual(EngineSettings.maxGlobalConnections, 80)
        XCTAssertEqual(EngineSettings.maxConnectionsPerTorrent, 25)

        // Disabling autoEcoOnBattery preserves configured profile on battery
        defaults.set(false, forKey: EngineSettings.autoEcoOnBatteryKey)
        XCTAssertEqual(EngineSettings.effectivePerformanceProfile, .highPerformance)
        XCTAssertEqual(EngineSettings.maxGlobalConnections, 500)
        XCTAssertEqual(EngineSettings.maxConnectionsPerTorrent, 120)
    }

    func testCustomProfileClampsLimitsAndIgnoresAutoEco() {
        defaults.set("custom", forKey: EngineSettings.connectionProfileKey)
        defaults.set(true, forKey: EngineSettings.autoEcoOnBatteryKey)
        EngineSettings.batteryStateProvider = { true }

        defaults.set(5, forKey: EngineSettings.maxGlobalConnectionsKey)
        defaults.set(1, forKey: EngineSettings.maxConnectionsPerTorrentKey)
        defaults.set(0, forKey: EngineSettings.maxActiveTorrentsKey)

        XCTAssertEqual(EngineSettings.effectivePerformanceProfile, .custom)
        XCTAssertEqual(EngineSettings.maxGlobalConnections, 20)
        XCTAssertEqual(EngineSettings.maxConnectionsPerTorrent, 5)
        XCTAssertEqual(EngineSettings.maxActiveTorrents, 1)

        defaults.set(9999, forKey: EngineSettings.maxGlobalConnectionsKey)
        defaults.set(9999, forKey: EngineSettings.maxConnectionsPerTorrentKey)
        defaults.set(999, forKey: EngineSettings.maxActiveTorrentsKey)

        XCTAssertEqual(EngineSettings.maxGlobalConnections, 2000)
        XCTAssertEqual(EngineSettings.maxConnectionsPerTorrent, 500)
        XCTAssertEqual(EngineSettings.maxActiveTorrents, 50)
    }

    func testEnginePayloadSignatureDetectsChangesAndIgnoresUnrelatedKeys() {
        let baseline = EngineSettings.enginePayloadSignature
        defaults.set("unrelatedValue", forKey: "SavedTorrentsRecords_v1")
        XCTAssertEqual(EngineSettings.enginePayloadSignature, baseline)

        defaults.set(true, forKey: EngineSettings.killSwitchEnabledKey)
        XCTAssertNotEqual(EngineSettings.enginePayloadSignature, baseline)
    }

    func testDefaultSaveDirectoryFallsBackToDownloadsAndUsesCustomPath() {
        XCTAssertEqual(EngineSettings.defaultSaveDirectory, EngineSettings.downloadsDirectory)

        defaults.set("/tmp/fetchflow-custom-save", forKey: EngineSettings.customSavePathKey)
        XCTAssertEqual(EngineSettings.defaultSaveDirectory.path, "/tmp/fetchflow-custom-save")
    }
}
