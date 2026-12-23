import AppKit
import XCTest
@testable import FetchFlow

@MainActor
final class AppWindowSmokeTests: XCTestCase {
    func testHostApplicationHasMainWindowAndSettingsWindowOpensAndCloses() async throws {
        XCTAssertFalse(NSApp.windows.isEmpty, "Host app should create at least one main window on launch")

        let countBefore = NSApp.windows.count
        SettingsWindowController.show(tab: .network)
        try await Task.sleep(for: .milliseconds(50))

        let settingsWindow = NSApp.windows.first {
            $0.frameAutosaveName == "FetchFlowSettingsWindow" || $0.title == "Settings" || $0.title == "Network"
        }
        XCTAssertNotNil(
            settingsWindow,
            "SettingsWindowController.show should open Settings window (found: \(NSApp.windows.map(\.title)))"
        )
        XCTAssertGreaterThanOrEqual(NSApp.windows.count, countBefore)
        settingsWindow?.close()
    }

    func testLaunchTestConfigurationIsDisabledForNormalAppLaunch() {
        XCTAssertNil(LaunchTestConfiguration.resolve(environment: [:], arguments: []))
    }

    func testUITestModeDefaultsToEphemeralIsolation() {
        let tempDirectory = URL(fileURLWithPath: "/tmp/fetchflow-test-directory", isDirectory: true)
        let configuration = LaunchTestConfiguration.resolve(
            environment: [:],
            arguments: ["-FetchFlowUITestMode"],
            processIdentifier: 4242,
            temporaryDirectory: tempDirectory
        )

        XCTAssertEqual(configuration?.defaultsSuiteName, "com.ios.FetchFlow.test-host.4242")
        XCTAssertEqual(configuration?.resetsDefaults, true)
        XCTAssertEqual(configuration?.usesOfflineEngine, true)
        XCTAssertNil(configuration?.downloadDirectoryPath)
        XCTAssertEqual(
            configuration?.supportDirectoryPath,
            tempDirectory.appendingPathComponent("FetchFlowTestHost-4242", isDirectory: true).path
        )
    }

    func testExplicitUITestIsolationHonorsSupportAndDefaultsSuite() {
        let configuration = LaunchTestConfiguration.resolve(
            environment: [
                "FETCHFLOW_SUPPORT_DIR": "/tmp/fetchflow-ui-support",
                "FETCHFLOW_TEST_DEFAULTS_SUITE": "com.ios.FetchFlow.ui-tests.suite",
            ],
            arguments: ["-FetchFlowUITestMode"],
            processIdentifier: 4242
        )

        XCTAssertEqual(configuration?.defaultsSuiteName, "com.ios.FetchFlow.ui-tests.suite")
        XCTAssertEqual(configuration?.resetsDefaults, false)
        XCTAssertEqual(configuration?.supportDirectoryPath, "/tmp/fetchflow-ui-support")
    }

    func testBlankExplicitUITestEnvironmentValuesFallBackSafely() {
        let configuration = LaunchTestConfiguration.resolve(
            environment: [
                "FETCHFLOW_SUPPORT_DIR": "   ",
                "FETCHFLOW_TEST_DEFAULTS_SUITE": "\n",
            ],
            arguments: ["-FetchFlowUITestMode"],
            processIdentifier: 7,
            temporaryDirectory: URL(fileURLWithPath: "/tmp/fetchflow-test-blank", isDirectory: true)
        )

        XCTAssertEqual(configuration?.defaultsSuiteName, "com.ios.FetchFlow.test-host.7")
        XCTAssertEqual(configuration?.resetsDefaults, true)
        XCTAssertEqual(configuration?.supportDirectoryPath, "/tmp/fetchflow-test-blank/FetchFlowTestHost-7")
    }

    func testUnitTestHostStillUsesTestConfiguration() {
        let configuration = LaunchTestConfiguration.resolve(
            environment: ["XCTestConfigurationFilePath": "/tmp/test.xctestconfiguration"],
            arguments: [],
            processIdentifier: 99
        )

        XCTAssertEqual(configuration?.defaultsSuiteName, "com.ios.FetchFlow.test-host.99")
        XCTAssertEqual(configuration?.resetsDefaults, true)
    }

    func testE2EStorageIsolationUsesRealEngineWithIsolatedPaths() {
        let configuration = LaunchTestConfiguration.resolve(
            environment: [
                "FETCHFLOW_E2E_STORAGE_ISOLATION": "1",
                "FETCHFLOW_TEST_DEFAULTS_SUITE": "com.ios.FetchFlow.e2e.suite",
                "FETCHFLOW_SUPPORT_DIR": "/tmp/fetchflow-e2e-support",
                "FETCHFLOW_E2E_DOWNLOAD_DIR": "/Users/example/Downloads/fetchflow-e2e",
            ],
            arguments: [],
            processIdentifier: 55
        )

        XCTAssertEqual(configuration?.defaultsSuiteName, "com.ios.FetchFlow.e2e.suite")
        XCTAssertEqual(configuration?.resetsDefaults, false)
        XCTAssertEqual(configuration?.supportDirectoryPath, "/tmp/fetchflow-e2e-support")
        XCTAssertEqual(configuration?.usesOfflineEngine, false)
        XCTAssertEqual(configuration?.downloadDirectoryPath, "/Users/example/Downloads/fetchflow-e2e")
    }

    func testUpdaterTestEnvironmentDetection() {
        XCTAssertTrue(
            UpdaterViewModel.isTestEnvironment(
                environment: ["XCTestConfigurationFilePath": "/tmp/test.xctestconfiguration"],
                arguments: []
            )
        )
        XCTAssertTrue(
            UpdaterViewModel.isTestEnvironment(environment: [:], arguments: ["-FetchFlowUITestMode"])
        )
        XCTAssertTrue(
            UpdaterViewModel.isTestEnvironment(
                environment: ["FETCHFLOW_E2E_STORAGE_ISOLATION": "1"],
                arguments: []
            )
        )
        XCTAssertFalse(
            UpdaterViewModel.isTestEnvironment(
                environment: ["FETCHFLOW_SUPPORT_DIR": "/Users/example/Downloads/FetchFlowSmoke"],
                arguments: []
            ),
            "Release smoke must keep the real updater path enabled"
        )
    }

    func testE2EStorageIsolationWithoutExplicitPathsRemainsIsolatedAndOnline() {
        let configuration = LaunchTestConfiguration.resolve(
            environment: ["FETCHFLOW_E2E_STORAGE_ISOLATION": "1"],
            arguments: [],
            processIdentifier: 56,
            temporaryDirectory: URL(fileURLWithPath: "/tmp/fetchflow-e2e-default", isDirectory: true)
        )

        XCTAssertEqual(configuration?.defaultsSuiteName, "com.ios.FetchFlow.e2e.56")
        XCTAssertEqual(configuration?.resetsDefaults, true)
        XCTAssertEqual(configuration?.usesOfflineEngine, false)
        XCTAssertEqual(configuration?.supportDirectoryPath, "/tmp/fetchflow-e2e-default/FetchFlowE2E-56")
        XCTAssertNil(configuration?.downloadDirectoryPath)
    }
}
