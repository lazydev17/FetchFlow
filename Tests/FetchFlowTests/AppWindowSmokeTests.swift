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
}
