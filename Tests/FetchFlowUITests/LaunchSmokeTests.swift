import XCTest

final class LaunchSmokeTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testAppLaunchesShowsMainWindowAndTerminates() throws {
        let supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FetchFlowUITests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: supportDir)
        }

        let app = XCUIApplication()
        app.launchArguments = ["-FetchFlowUITestMode"]
        app.launchEnvironment["FETCHFLOW_SUPPORT_DIR"] = supportDir.path
        app.launch()

        XCTAssertTrue(
            app.wait(for: .runningForeground, timeout: 20),
            "Expected FetchFlow to reach runningForeground state"
        )

        let mainWindow = app.windows.firstMatch
        XCTAssertTrue(
            mainWindow.waitForExistence(timeout: 20),
            "Expected main FetchFlow window to appear on launch"
        )

        app.terminate()
        XCTAssertTrue(
            app.wait(for: .notRunning, timeout: 10),
            "Expected FetchFlow to terminate cleanly"
        )
    }
}
