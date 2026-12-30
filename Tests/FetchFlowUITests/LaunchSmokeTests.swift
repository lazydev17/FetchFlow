import AppKit
import CryptoKit
import XCTest

private struct SettingsTabExpectation {
    let tab: String
    let title: String
    let control: String
}

private struct LocalTransferContext: Decodable {
    let info_hash: String
    let magnet: String
    let payload_name: String
    let payload_sha256: String
    let payload_size: Int
    let download_directory: String
    let support_directory: String
}

final class LaunchSmokeTests: XCTestCase {
    private var testDirectory: URL!
    private var supportDirectory: URL!
    private var defaultsSuite: String!

    override func setUpWithError() throws {
        continueAfterFailure = false
        testDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FetchFlowUITests-\(UUID().uuidString)", isDirectory: true)
        supportDirectory = testDirectory.appendingPathComponent("support", isDirectory: true)
        try FileManager.default.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
        defaultsSuite = "com.ios.FetchFlow.ui-tests.\(UUID().uuidString)"
    }

    override func tearDownWithError() throws {
        if let testDirectory {
            try? FileManager.default.removeItem(at: testDirectory)
        }
    }

    @MainActor
    private func launchTestApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-FetchFlowUITestMode"]
        app.launchEnvironment["FETCHFLOW_SUPPORT_DIR"] = supportDirectory.path
        app.launchEnvironment["FETCHFLOW_TEST_DEFAULTS_SUITE"] = defaultsSuite
        app.launch()
        XCTAssertTrue(
            app.wait(for: .runningForeground, timeout: 20),
            "Expected FetchFlow to reach runningForeground state"
        )
        XCTAssertTrue(
            app.windows.firstMatch.waitForExistence(timeout: 20),
            "Expected main FetchFlow window to appear on launch"
        )
        return app
    }

    @MainActor
    private func terminate(_ app: XCUIApplication) {
        app.terminate()
        XCTAssertTrue(
            app.wait(for: .notRunning, timeout: 10),
            "Expected FetchFlow to terminate cleanly"
        )
    }

    private func element(_ app: XCUIApplication, identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func openAddTorrentSheet(_ app: XCUIApplication) {
        let addButton = element(app, identifier: "addTorrentButton")
        XCTAssertTrue(addButton.waitForExistence(timeout: 10), "Add Torrent toolbar button should exist")
        for _ in 0..<3 {
            app.activate()
            addButton.click()
            if element(app, identifier: "magnetField").waitForExistence(timeout: 5) {
                return
            }
        }
        XCTFail("Add Torrent sheet should present the magnet field")
    }

    private func waitForStatus(_ app: XCUIApplication, infoHash: String, containing text: String, timeout: TimeInterval = 15) -> Bool {
        let status = element(app, identifier: "torrentStatus-\(infoHash)")
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS[c] %@ OR value CONTAINS[c] %@", text, text),
            object: status
        )
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    private func waitForStatus(_ app: XCUIApplication, infoHash: String, containingAny terms: [String], timeout: TimeInterval = 15) -> Bool {
        let status = element(app, identifier: "torrentStatus-\(infoHash)")
        let predicates = terms.map {
            NSPredicate(format: "label CONTAINS[c] %@ OR value CONTAINS[c] %@", $0, $0)
        }
        let predicate = NSCompoundPredicate(orPredicateWithSubpredicates: predicates)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: status)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    private func sha256Hex(of url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // macOS can present this after resume, while the test is polling the file
    // rather than synthesizing an event (which would trigger an interruption monitor).
    @MainActor
    private func allowLocalNetworkIfPresented() {
        let center = XCUIApplication(bundleIdentifier: "com.apple.UserNotificationCenter")
        for dialog in center.windows.allElementsBoundByIndex + center.alerts.allElementsBoundByIndex
        where acceptLocalNetworkDialog(dialog) {
            return
        }
    }

    private func acceptLocalNetworkDialog(_ dialog: XCUIElement) -> Bool {
        let message = dialog.staticTexts.matching(
            NSPredicate(format: "(label CONTAINS %@ AND label CONTAINS[c] %@) OR (value CONTAINS %@ AND value CONTAINS[c] %@)",
                        "FetchFlow", "local network", "FetchFlow", "local network")
        ).firstMatch
        guard message.exists else { return false }
        let allow = dialog.buttons["Allow"]
        guard allow.exists && allow.isHittable else { return false }
        allow.click()
        print("Accepted FetchFlow Local Network permission through the system UI")
        return true
    }

    @MainActor
    private func waitForFileHash(_ url: URL, expected: String, timeout: TimeInterval = 60) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        var nextPermissionCheck = Date.distantPast
        while Date() < deadline {
            if Date() >= nextPermissionCheck {
                allowLocalNetworkIfPresented()
                nextPermissionCheck = Date().addingTimeInterval(2)
            }
            if sha256Hex(of: url) == expected {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return sha256Hex(of: url) == expected
    }

    @MainActor
    func testAppLaunchesShowsMainWindowAndTerminates() throws {
        let app = launchTestApp()
        terminate(app)
    }

    @MainActor
    func testToolbarAndAddTorrentSheetCancelAndInvalidMagnetValidation() throws {
        let app = launchTestApp()
        defer { if app.state != .notRunning { app.terminate() } }

        openAddTorrentSheet(app)
        element(app, identifier: "cancelAddTorrentButton").click()
        XCTAssertTrue(
            element(app, identifier: "addTorrentButton").waitForExistence(timeout: 5),
            "Cancelling the sheet should return to the main window"
        )
        XCTAssertFalse(element(app, identifier: "magnetField").exists, "Sheet should be dismissed after Cancel")

        openAddTorrentSheet(app)
        let magnetField = element(app, identifier: "magnetField")
        magnetField.click()
        magnetField.typeText("not-a-magnet")
        element(app, identifier: "submitAddTorrentButton").click()
        XCTAssertTrue(
            element(app, identifier: "addTorrentErrorLabel").waitForExistence(timeout: 10),
            "Invalid magnet input should display the sheet validation error"
        )
        element(app, identifier: "cancelAddTorrentButton").click()
        terminate(app)
    }

    @MainActor
    func testAddValidMagnetShowsRowAndPauseResumeRemoveFlows() throws {
        let app = launchTestApp()
        defer { if app.state != .notRunning { app.terminate() } }

        let hash = "1111111111111111111111111111111111111111"
        let magnet = "magnet:?xt=urn:btih:\(hash)&dn=UITestTorrent"
        openAddTorrentSheet(app)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(magnet, forType: .string)
        element(app, identifier: "pasteMagnetButton").click()
        let magnetField = element(app, identifier: "magnetField")
        XCTAssertTrue(magnetField.waitForExistence(timeout: 5))
        XCTAssertEqual(magnetField.value as? String, magnet, "Paste button should populate the magnet field")
        element(app, identifier: "submitAddTorrentButton").click()

        let rowName = element(app, identifier: "torrentName-\(hash)")
        XCTAssertTrue(rowName.waitForExistence(timeout: 15), "Valid magnet should add a torrent row")
        XCTAssertFalse(element(app, identifier: "magnetField").exists, "Sheet should dismiss after valid add")

        let checkbox = element(app, identifier: "torrentCheckbox-\(hash)")
        XCTAssertTrue(checkbox.waitForExistence(timeout: 5), "Torrent row checkbox should exist")
        checkbox.click()

        let playPause = element(app, identifier: "playPauseButton")
        XCTAssertTrue(playPause.waitForExistence(timeout: 5))
        playPause.click()
        playPause.click()

        let deleteButton = element(app, identifier: "deleteSelectedButton")
        XCTAssertTrue(deleteButton.waitForExistence(timeout: 5), "Selecting a row should expose the Delete button")
        deleteButton.click()
        let cancel = app.sheets.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), "Remove confirmation should offer Cancel")
        cancel.click()
        XCTAssertTrue(rowName.waitForExistence(timeout: 5), "Cancelling removal should keep the torrent row")

        deleteButton.click()
        let remove = app.sheets.buttons["Remove from Client"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 5), "Remove confirmation should offer Remove from Client")
        remove.click()
        let rowDisappeared = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: rowName
        )
        XCTAssertEqual(XCTWaiter().wait(for: [rowDisappeared], timeout: 10), .completed)
        terminate(app)
    }

    @MainActor
    func testFilterMenuInteraction() throws {
        let app = launchTestApp()
        defer { if app.state != .notRunning { app.terminate() } }

        let filterMenu = element(app, identifier: "filterMenu")
        XCTAssertTrue(filterMenu.waitForExistence(timeout: 10))
        filterMenu.click()
        let pausedItem = app.menuItems["Paused"].firstMatch
        XCTAssertTrue(pausedItem.waitForExistence(timeout: 5), "Filter menu should offer Paused")
        pausedItem.click()
        XCTAssertTrue(filterMenu.waitForExistence(timeout: 5))
        let labelUpdated = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@ OR title CONTAINS %@", "Paused", "Paused"),
            object: filterMenu
        )
        XCTAssertEqual(
            XCTWaiter().wait(for: [labelUpdated], timeout: 5),
            .completed,
            "Selecting a filter should update the toolbar filter label; got label=\(filterMenu.label) title=\(filterMenu.title)"
        )
        terminate(app)
    }

    @MainActor
    func testSettingsTabsAndPersistedToggleAcrossRelaunch() throws {
        var app = launchTestApp()
        defer { if app.state != .notRunning { app.terminate() } }

        let settingsMenuItem = app.menuBars.menuItems["Settings"].firstMatch
        XCTAssertTrue(settingsMenuItem.waitForExistence(timeout: 5), "Settings menu item should exist")
        settingsMenuItem.click()
        let settingsWindow = app.windows.matching(identifier: "settingsWindow").firstMatch
        XCTAssertTrue(settingsWindow.waitForExistence(timeout: 10), "Settings menu command should open the Settings window")
        app.activate()

        let tabExpectations = [
            SettingsTabExpectation(tab: "settingsTab-bandwidth", title: "Bandwidth", control: "limitDownloadRateToggle"),
            SettingsTabExpectation(tab: "settingsTab-network", title: "Network", control: "killSwitchToggle"),
            SettingsTabExpectation(tab: "settingsTab-about", title: "About", control: "aboutVersionLabel"),
            SettingsTabExpectation(tab: "settingsTab-general", title: "General", control: "autoStartDownloadsToggle"),
        ]
        for expectation in tabExpectations {
            let tab = element(app, identifier: expectation.tab)
            XCTAssertTrue(tab.waitForExistence(timeout: 5), "Missing settings tab \(expectation.tab)")
            tab.click()
            XCTAssertTrue(
                element(app, identifier: expectation.control).waitForExistence(timeout: 5),
                "Expected \(expectation.control) after selecting \(expectation.tab)"
            )
            XCTAssertEqual(settingsWindow.title, expectation.title)
        }

        let toggle = element(app, identifier: "autoStartDownloadsToggle")
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "Auto-start downloads toggle should exist")
        let originalValue = String(describing: toggle.value ?? "")
        toggle.click()
        let toggled = XCTNSPredicateExpectation(
            predicate: NSPredicate { object, _ in
                guard let element = object as? XCUIElement else { return false }
                return String(describing: element.value ?? "") != originalValue
            },
            object: toggle
        )
        XCTAssertEqual(XCTWaiter().wait(for: [toggled], timeout: 5), .completed, "Toggle value should change")
        let toggledValue = String(describing: toggle.value ?? "")
        XCTAssertNotEqual(toggledValue, originalValue)

        settingsWindow.buttons[XCUIIdentifierCloseWindow].click()
        terminate(app)

        app = launchTestApp()
        let relaunchedSettingsMenuItem = app.menuBars.menuItems["Settings"].firstMatch
        XCTAssertTrue(relaunchedSettingsMenuItem.waitForExistence(timeout: 5))
        relaunchedSettingsMenuItem.click()
        XCTAssertTrue(app.windows.matching(identifier: "settingsWindow").firstMatch.waitForExistence(timeout: 10))
        app.activate()
        let persistedToggle = element(app, identifier: "autoStartDownloadsToggle")
        XCTAssertTrue(persistedToggle.waitForExistence(timeout: 5))
        XCTAssertEqual(String(describing: persistedToggle.value ?? ""), toggledValue)
        terminate(app)
    }

    @MainActor
    func testCheckForUpdatesMenuItemExistsAndIsDisabledInUITestMode() throws {
        let app = launchTestApp()
        defer { if app.state != .notRunning { app.terminate() } }

        let updatesItem = app.menuBars.menuItems["Check for Updates"].firstMatch
        XCTAssertTrue(updatesItem.waitForExistence(timeout: 5), "Check for Updates menu item should exist")
        XCTAssertFalse(updatesItem.isEnabled, "Updater should remain disabled in UI test mode")
        terminate(app)
    }

    @MainActor
    func testReleaseConfigurationRealAppLaunchUI() throws {
        #if DEBUG
        throw XCTSkip("Run only from the Release configuration smoke job")
        #else
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let supportPathFile = repoRoot.appendingPathComponent("build/ci/release-ui-support.txt")
        let releaseSupportPath: String
        if let storedPath = try? String(contentsOf: supportPathFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !storedPath.isEmpty {
            releaseSupportPath = storedPath
        } else {
            releaseSupportPath = supportDirectory.path
        }

        let app = XCUIApplication()
        app.launchEnvironment["FETCHFLOW_SUPPORT_DIR"] = releaseSupportPath
        app.launch()
        XCTAssertTrue(
            app.wait(for: .runningForeground, timeout: 20),
            "Expected real Release app to reach runningForeground state"
        )
        XCTAssertTrue(
            app.windows.firstMatch.waitForExistence(timeout: 20),
            "Expected real Release app main window to appear"
        )

        let addButton = element(app, identifier: "addTorrentButton")
        XCTAssertTrue(addButton.waitForExistence(timeout: 10), "Real Release app should expose Add Torrent")
        addButton.click()
        XCTAssertTrue(
            element(app, identifier: "magnetField").waitForExistence(timeout: 10),
            "Real Release app should present Add Torrent sheet"
        )
        element(app, identifier: "cancelAddTorrentButton").click()

        let settingsMenuItem = app.menuBars.menuItems["Settings"].firstMatch
        XCTAssertTrue(settingsMenuItem.waitForExistence(timeout: 5), "Real Release app should expose Settings menu")
        settingsMenuItem.click()
        XCTAssertTrue(
            app.windows.matching(identifier: "settingsWindow").firstMatch.waitForExistence(timeout: 10),
            "Real Release app should open Settings window"
        )
        terminate(app)
        #endif
    }

    @MainActor
    func testLocalLoopbackTorrentTransferE2E() throws {
        #if DEBUG
        throw XCTSkip("Run from the Release local-transfer E2E gate")
        #else
        let monitor = addUIInterruptionMonitor(withDescription: "FetchFlow Local Network permission") { dialog in
            self.acceptLocalNetworkDialog(dialog)
        }
        defer { removeUIInterruptionMonitor(monitor) }
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let contextURL = repoRoot.appendingPathComponent("build/e2e/run/context.json")
        guard FileManager.default.fileExists(atPath: contextURL.path) else {
            XCTFail("Missing \(contextURL.path); run this test via scripts/e2e-local-transfer.sh")
            return
        }
        let context = try JSONDecoder().decode(LocalTransferContext.self, from: Data(contentsOf: contextURL))
        let downloadDirectory = URL(fileURLWithPath: context.download_directory, isDirectory: true)
        let e2eSupportDirectory = URL(fileURLWithPath: context.support_directory, isDirectory: true)

        func launchE2EApp() -> XCUIApplication {
            let app = XCUIApplication()
            app.launchArguments = []
            app.launchEnvironment["FETCHFLOW_E2E_STORAGE_ISOLATION"] = "1"
            app.launchEnvironment["FETCHFLOW_TEST_DEFAULTS_SUITE"] = defaultsSuite
            app.launchEnvironment["FETCHFLOW_SUPPORT_DIR"] = e2eSupportDirectory.path
            app.launchEnvironment["FETCHFLOW_E2E_DOWNLOAD_DIR"] = downloadDirectory.path
            app.launch()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
            XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 20))
            return app
        }

        var app = launchE2EApp()
        defer { if app.state != .notRunning { app.terminate() } }

        openAddTorrentSheet(app)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(context.magnet, forType: .string)
        element(app, identifier: "pasteMagnetButton").click()
        let magnetField = element(app, identifier: "magnetField")
        XCTAssertTrue(magnetField.waitForExistence(timeout: 5))
        XCTAssertEqual(magnetField.value as? String, context.magnet)
        element(app, identifier: "submitAddTorrentButton").click()

        let rowName = element(app, identifier: "torrentName-\(context.info_hash)")
        XCTAssertTrue(rowName.waitForExistence(timeout: 20), "Local magnet should add a torrent row")
        let status = element(app, identifier: "torrentStatus-\(context.info_hash)")
        XCTAssertTrue(status.waitForExistence(timeout: 10), "Torrent status should be exposed")

        let payloadURL = downloadDirectory.appendingPathComponent(context.payload_name)
        let startDeadline = Date().addingTimeInterval(20)
        while Date() < startDeadline {
            if let attrs = try? FileManager.default.attributesOfItem(atPath: payloadURL.path),
               let size = attrs[.size] as? NSNumber, size.intValue > 0 {
                break
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: payloadURL.path), "Download should create payload file")
        let prePauseStatus = status.label
        XCTAssertFalse(
            prePauseStatus.localizedCaseInsensitiveContains("Completed")
                || prePauseStatus.localizedCaseInsensitiveContains("Seeding"),
            "Pause should happen before the throttled local transfer completes; got \(prePauseStatus)"
        )

        let checkbox = element(app, identifier: "torrentCheckbox-\(context.info_hash)")
        XCTAssertTrue(checkbox.waitForExistence(timeout: 5))
        checkbox.click()
        let playPause = element(app, identifier: "playPauseButton")
        XCTAssertTrue(playPause.waitForExistence(timeout: 5))
        playPause.click()
        XCTAssertTrue(waitForStatus(app, infoHash: context.info_hash, containing: "Paused"), "Selected torrent should pause")
        let pausedStatus = status.label + " " + String(describing: status.value ?? "")
        XCTAssertFalse(pausedStatus.contains("100%"), "Must pause an incomplete download, not a seeding torrent")
        let resumed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS[c] %@", "Resume"),
            object: playPause
        )
        XCTAssertEqual(XCTWaiter().wait(for: [resumed], timeout: 5), .completed)
        playPause.click()

        // Allow the real engine's peer reconnect backoff plus the throttled
        // transfer time; never retry the test or substitute a completed file.
        let matches = waitForFileHash(payloadURL, expected: context.payload_sha256, timeout: 180)
        if !matches {
            let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            screenshot.lifetime = .keepAlways
            add(screenshot)
            let detail = XCTAttachment(string: "Status: \(status.label)\nExpected: \(context.payload_sha256)\nActual: \(sha256Hex(of: payloadURL) ?? "unreadable")\n\(app.debugDescription)")
            detail.lifetime = .keepAlways
            add(detail)
        }
        XCTAssertTrue(matches, "Downloaded payload should match the seeder checksum")
        app.activate()
        XCTAssertTrue(
            waitForStatus(app, infoHash: context.info_hash, containingAny: ["Completed", "Seeding"], timeout: 20),
            "Torrent should reach completed state in the UI"
        )

        terminate(app)
        app = launchE2EApp()
        XCTAssertTrue(
            element(app, identifier: "torrentName-\(context.info_hash)").waitForExistence(timeout: 20),
            "Relaunch should restore the torrent row from persisted state"
        )
        XCTAssertTrue(
            waitForStatus(app, infoHash: context.info_hash, containingAny: ["Completed", "Seeding"], timeout: 20),
            "Relaunch should restore completed torrent state"
        )
        XCTAssertEqual(sha256Hex(of: payloadURL), context.payload_sha256)
        terminate(app)
        #endif
    }
}
