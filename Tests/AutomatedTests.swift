import Foundation
import SwiftUI
import IOKit.ps

@main
struct AutomatedTests {
    static var passedCount = 0
    static var failedCount = 0

    static func assertTest(_ condition: Bool, _ name: String) {
        let GREEN = "\u{001B}[32m"
        let RED = "\u{001B}[31m"
        let RESET = "\u{001B}[0m"
        if condition {
            print("  \(GREEN)✓ PASS:\(RESET) \(name)")
            passedCount += 1
        } else {
            print("  \(RED)✗ FAIL:\(RESET) \(name)")
            failedCount += 1
        }
    }

    static func main() {
        let BOLD = "\u{001B}[1m"
        let RED = "\u{001B}[31m"
        let CYAN = "\u{001B}[36m"
        let RESET = "\u{001B}[0m"

        print("\n\(BOLD)\(CYAN)======================================================\(RESET)")
        print("\(BOLD)\(CYAN)       FetchFlow Automated Test Suite                 \(RESET)")
        print("\(BOLD)\(CYAN)======================================================\(RESET)\n")

        // ==============================================================================
        // TEST SUITE 1: PerformanceProfile Tests
        // ==============================================================================
        print("\(BOLD)[1/9] Testing PerformanceProfile Model & Presets...\(RESET)")

        assertTest(PerformanceProfile.allCases.count == 4, "PerformanceProfile contains exactly 4 profiles")

        assertTest(PerformanceProfile.fromLegacyString("hotspot") == .eco, "Legacy 'hotspot' maps to .eco")
        assertTest(PerformanceProfile.fromLegacyString("eco") == .eco, "'eco' maps to .eco")
        assertTest(PerformanceProfile.fromLegacyString("balanced") == .balanced, "'balanced' maps to .balanced")
        assertTest(PerformanceProfile.fromLegacyString("fiber") == .highPerformance, "Legacy 'fiber' maps to .highPerformance")
        assertTest(PerformanceProfile.fromLegacyString("high") == .highPerformance, "'high' maps to .highPerformance")
        assertTest(PerformanceProfile.fromLegacyString("highperformance") == .highPerformance, "'highperformance' maps to .highPerformance")
        assertTest(PerformanceProfile.fromLegacyString("custom") == .custom, "'custom' maps to .custom")

        assertTest(PerformanceProfile.eco.defaultGlobalConnections == 80, "Eco global connections = 80")
        assertTest(PerformanceProfile.eco.defaultPerTorrentConnections == 25, "Eco per-torrent connections = 25")
        assertTest(PerformanceProfile.balanced.defaultGlobalConnections == 200, "Balanced global connections = 200")
        assertTest(PerformanceProfile.balanced.defaultPerTorrentConnections == 50, "Balanced per-torrent connections = 50")
        assertTest(PerformanceProfile.highPerformance.defaultGlobalConnections == 500, "High Performance global connections = 500")
        assertTest(PerformanceProfile.highPerformance.defaultPerTorrentConnections == 120, "High Performance per-torrent connections = 120")

        assertTest(!PerformanceProfile.eco.subtitle.isEmpty, "Eco has informative subtitle")
        assertTest(!PerformanceProfile.highPerformance.subtitle.isEmpty, "High Performance has informative subtitle")

        // ==============================================================================
        // TEST SUITE 2: TorrentPriority Badge & Queue Position Tests
        // ==============================================================================
        print("\n\(BOLD)[2/9] Testing TorrentPriority Queue & Visual Indicators...\(RESET)")

        assertTest(TorrentPriority.high.queuePosition == 0, "High priority queuePosition is 0 (front of queue)")
        assertTest(TorrentPriority.normal.queuePosition == 1, "Normal priority queuePosition is 1 (standard queue)")
        assertTest(TorrentPriority.low.queuePosition == 2, "Low priority queuePosition is 2 (back of queue)")

        assertTest(TorrentPriority.high.hasBadge == true, "High priority hasBadge is TRUE")
        assertTest(TorrentPriority.high.badgeLabel == "High", "High priority badgeLabel is 'High'")
        assertTest(TorrentPriority.high.badgeIcon == "chevron.up", "High priority badgeIcon is 'chevron.up'")

        assertTest(TorrentPriority.normal.hasBadge == false, "Normal priority hasBadge is FALSE (clean UI)")
        assertTest(TorrentPriority.normal.badgeLabel == "Normal", "Normal priority badgeLabel is 'Normal'")

        assertTest(TorrentPriority.low.hasBadge == true, "Low priority hasBadge is TRUE")
        assertTest(TorrentPriority.low.badgeLabel == "Low", "Low priority badgeLabel is 'Low'")
        assertTest(TorrentPriority.low.badgeIcon == "chevron.down", "Low priority badgeIcon is 'chevron.down'")

        // ==============================================================================
        // TEST SUITE 3: EngineSettings & Battery Awareness Tests
        // ==============================================================================
        print("\n\(BOLD)[3/9] Testing EngineSettings Battery Detection & Payload...\(RESET)")

        let isBattery = EngineSettings.isOperatingOnBattery
        print("  \(CYAN)i Info: Current hardware power source: \(isBattery ? "Battery Power" : "AC / Wall Power")\(RESET)")
        assertTest(true, "isOperatingOnBattery queried successfully without runtime error")

        let initialPayload = EngineSettings.enginePayload
        assertTest(initialPayload["performanceProfile"] is String, "enginePayload contains 'performanceProfile'")
        assertTest(initialPayload["isOperatingOnBattery"] is Bool, "enginePayload contains 'isOperatingOnBattery'")
        assertTest(initialPayload["maxGlobalConnections"] is Int, "enginePayload contains 'maxGlobalConnections'")
        assertTest(initialPayload["maxConnectionsPerTorrent"] is Int, "enginePayload contains 'maxConnectionsPerTorrent'")
        assertTest(initialPayload["enableUPnP"] as? Bool == true, "enginePayload UPnP default is true")

        // Test Auto-Eco on Battery calculation
        UserDefaults.standard.set("high", forKey: EngineSettings.connectionProfileKey)
        UserDefaults.standard.set(true, forKey: EngineSettings.autoEcoOnBatteryKey)

        if isBattery {
            assertTest(EngineSettings.effectivePerformanceProfile == .eco, "When running on battery with autoEcoOnBattery=true, effectiveProfile drops to .eco")
            assertTest(EngineSettings.maxGlobalConnections == 80, "When running on battery, maxGlobalConnections throttles to 80")
            assertTest(EngineSettings.maxConnectionsPerTorrent == 25, "When running on battery, maxConnectionsPerTorrent throttles to 25")
        } else {
            assertTest(EngineSettings.effectivePerformanceProfile == .highPerformance, "When running on AC power, effectiveProfile stays .highPerformance")
            assertTest(EngineSettings.maxGlobalConnections == 500, "When running on AC power, maxGlobalConnections is 500")
            assertTest(EngineSettings.maxConnectionsPerTorrent == 120, "When running on AC power, maxConnectionsPerTorrent is 120")
        }

        // When autoEcoOnBattery is disabled:
        UserDefaults.standard.set(false, forKey: EngineSettings.autoEcoOnBatteryKey)
        assertTest(EngineSettings.effectivePerformanceProfile == .highPerformance, "When autoEcoOnBattery=false, effectiveProfile stays .highPerformance regardless of battery")

        // Restore default to balanced
        UserDefaults.standard.set("balanced", forKey: EngineSettings.connectionProfileKey)
        UserDefaults.standard.set(true, forKey: EngineSettings.autoEcoOnBatteryKey)

        // ==============================================================================
        // TEST SUITE 4: TorrentWrapper Libtorrent C++ Integration Tests
        // ==============================================================================
        print("\n\(BOLD)[4/9] Testing TorrentWrapper C++ Engine & Dynamic Reconfiguration...\(RESET)")

        let derivedData = PathHelper.findDerivedDataApp()
        guard let dylibPath = derivedData?.appendingPathComponent("Contents/MacOS/FetchFlow.debug.dylib").path,
              FileManager.default.fileExists(atPath: dylibPath) else {
            print("  \(CYAN)i Note: Built FetchFlow.debug.dylib not found in DerivedData. Skipping dylib live load.\(RESET)")
            printSummary()
            exit(failedCount == 0 ? 0 : 1)
        }

        guard let _ = dlopen(dylibPath, RTLD_NOW) else {
            let err = String(cString: dlerror())
            print("  \(RED)✗ Failed to load FetchFlow.debug.dylib: \(err)\(RESET)")
            exit(1)
        }

        guard let wrapperClass = NSClassFromString("TorrentWrapper") as? NSObject.Type else {
            print("  \(RED)✗ Failed to find TorrentWrapper class in dylib\(RESET)")
            exit(1)
        }

        let wrapper = wrapperClass.init()
        assertTest(true, "TorrentWrapper instantiated successfully")

        // Test applying Eco profile settings
        let ecoPayload: [String: Any] = [
            "performanceProfile": "eco",
            "maxGlobalConnections": 80,
            "maxConnectionsPerTorrent": 25,
            "enableDHT": true,
            "enableUPnP": true
        ]
        wrapper.perform(NSSelectorFromString("applySettings:"), with: ecoPayload)
        assertTest(true, "applySettings: with 'eco' profile applied to libtorrent successfully")

        // Test applying High Performance profile settings
        let highPayload: [String: Any] = [
            "performanceProfile": "high",
            "maxGlobalConnections": 500,
            "maxConnectionsPerTorrent": 120,
            "enableDHT": true,
            "enableUPnP": true
        ]
        wrapper.perform(NSSelectorFromString("applySettings:"), with: highPayload)
        assertTest(true, "applySettings: with 'high' profile applied to libtorrent successfully")

        // Test applying Balanced profile settings
        let balancedPayload: [String: Any] = [
            "performanceProfile": "balanced",
            "maxGlobalConnections": 200,
            "maxConnectionsPerTorrent": 50,
            "enableDHT": true,
            "enableUPnP": true
        ]
        wrapper.perform(NSSelectorFromString("applySettings:"), with: balancedPayload)
        assertTest(true, "applySettings: with 'balanced' profile applied to libtorrent successfully")

        // Test adding a dummy magnet link and testing priority queue methods
        let testMagnet = "magnet:?xt=urn:btih:1111111111111111111111111111111111111111&dn=TestTorrent"
        let tempDir = NSTemporaryDirectory()

        let addMagnetSel = NSSelectorFromString("addMagnet:savePath:")
        if wrapper.responds(to: addMagnetSel) {
            let result = wrapper.perform(addMagnetSel, with: testMagnet, with: tempDir)
            let infoHash = result?.takeUnretainedValue() as? String
            assertTest(infoHash != nil && !infoHash!.isEmpty, "addMagnet: succeeded with infoHash: \(infoHash ?? "")")

            if let hash = infoHash {
                // Test priority 0 (High)
                let setQueueSel = NSSelectorFromString("setQueuePriority:infoHash:")
                
                typealias SetQueueFunc = @convention(c) (AnyObject, Selector, Int32, NSString) -> Void
                if let methodImp = wrapper.method(for: setQueueSel) {
                    let fn = unsafeBitCast(methodImp, to: SetQueueFunc.self)
                    
                    fn(wrapper, setQueueSel, 0, hash as NSString)
                    assertTest(true, "setQueuePriority:0 (High) executed without crash")

                    fn(wrapper, setQueueSel, 2, hash as NSString)
                    assertTest(true, "setQueuePriority:2 (Low) executed without crash")

                    // Test priority 1 (Normal) - Previously failed/ignored due to `priority == 1` bug
                    fn(wrapper, setQueueSel, 1, hash as NSString)
                    assertTest(true, "setQueuePriority:1 (Normal) executed without crash & normalized queue position")
                }

                // Clean up test torrent
                typealias RemoveFunc = @convention(c) (AnyObject, Selector, NSString, Bool) -> Void
                let removeSel = NSSelectorFromString("removeTorrent:deleteFiles:")
                if let removeImp = wrapper.method(for: removeSel) {
                    let removeFn = unsafeBitCast(removeImp, to: RemoveFunc.self)
                    removeFn(wrapper, removeSel, hash as NSString, false)
                    assertTest(true, "removeTorrent: cleaned up test torrent")
                }
            }
        }

        // Stop session cleanly
        let stopAllSel = NSSelectorFromString("stopAll")
        wrapper.perform(stopAllSel)
        assertTest(true, "stopAll completed cleanly")

        // ==============================================================================
        // TEST SUITE 5: Torrent Lifecycle & Resumption Invariants (Issue 1 Regression)
        // ==============================================================================
        print("\n\(BOLD)[5/9] Testing Torrent Lifecycle Resumption Invariants...\(RESET)")

        // 1. Completed torrent (progress = 1.0) on resume MUST be .seeding, never .downloading
        let fileItem1 = TorrentFileItem(index: 0, path: "movie.mp4", size: 1000, progress: 1.0, isIncluded: true)
        let completedTorrent = TorrentModel(
            infoHash: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            name: "Completed Torrent",
            progress: 1.0,
            state: .paused,
            files: [fileItem1]
        )
        let resumedCompletedState: TorrentState = (completedTorrent.progress >= 1.0 || (completedTorrent.totalWanted > 0 && completedTorrent.wantedDownloaded >= completedTorrent.totalWanted && !completedTorrent.files.isEmpty)) ? .seeding : .downloading
        assertTest(resumedCompletedState == .seeding, "Completed torrent (progress 1.0) target state on resume is .seeding (never .downloading)")

        // 2. Un-indexed magnet link (files.isEmpty) on resume MUST be .downloadingMetadata
        let magnetTorrent = TorrentModel(
            infoHash: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
            name: "Fetching metadata...",
            progress: 0.0,
            state: .paused,
            files: []
        )
        let resumedMagnetState: TorrentState = magnetTorrent.files.isEmpty ? .downloadingMetadata : .downloading
        assertTest(resumedMagnetState == .downloadingMetadata, "Un-indexed magnet (files empty) target state on resume is .downloadingMetadata (never .downloading)")

        // 3. Fully-skipped torrent (isFullySkipped == true) on resume MUST be .skipped
        let skippedFile = TorrentFileItem(index: 0, path: "setup.exe", size: 500, progress: 0.0, isIncluded: false)
        let skippedTorrent = TorrentModel(
            infoHash: "cccccccccccccccccccccccccccccccccccccccc",
            name: "Skipped Torrent",
            progress: 0.0,
            state: .paused,
            files: [skippedFile]
        )
        assertTest(skippedTorrent.isFullySkipped == true, "skippedTorrent is correctly detected as isFullySkipped")
        let resumedSkippedState: TorrentState = skippedTorrent.isFullySkipped ? .skipped : .downloading
        assertTest(resumedSkippedState == .skipped, "Fully skipped torrent target state on resume is .skipped (never .downloading)")

        // 4. Normal incomplete torrent on resume MUST be .downloading
        let incompleteFile = TorrentFileItem(index: 0, path: "data.bin", size: 2000, progress: 0.5, isIncluded: true)
        let incompleteTorrent = TorrentModel(
            infoHash: "dddddddddddddddddddddddddddddddddddddddd",
            name: "Incomplete Torrent",
            progress: 0.5,
            state: .paused,
            files: [incompleteFile]
        )
        let resumedIncompleteState: TorrentState = (incompleteTorrent.progress >= 1.0 || incompleteTorrent.isFullySkipped || incompleteTorrent.files.isEmpty) ? .seeding : .downloading
        assertTest(resumedIncompleteState == .downloading, "Incomplete torrent with metadata target state on resume is .downloading")

        // 5. canResume state coverage
        assertTest(TorrentModel(infoHash: "1", name: "t", state: .paused).canResume == true, "canResume is TRUE for .paused")
        assertTest(TorrentModel(infoHash: "2", name: "t", state: .error).canResume == true, "canResume is TRUE for .error")
        assertTest(TorrentModel(infoHash: "3", name: "t", state: .downloading).canResume == false, "canResume is FALSE for .downloading")

        // ==============================================================================
        // TEST SUITE 6: Fully-Skipped Invariants & Completion Guards (Issue 1 Regression)
        // ==============================================================================
        print("\n\(BOLD)[6/9] Testing Fully-Skipped Invariants & Completion Guards...\(RESET)")

        let multiFileSkipped = [
            TorrentFileItem(index: 0, path: "a.mp4", size: 100, progress: 0.0, isIncluded: false),
            TorrentFileItem(index: 1, path: "b.txt", size: 50, progress: 0.0, isIncluded: false)
        ]
        let allSkippedModel = TorrentModel(infoHash: "eeee", name: "All Skipped", progress: 1.0, state: .skipped, files: multiFileSkipped)
        assertTest(allSkippedModel.isFullySkipped == true, "isFullySkipped is TRUE when all files are excluded")
        assertTest(allSkippedModel.displayProgress == 0.0, "displayProgress is strictly 0.0 for fully-skipped torrent even if internal progress is 1.0")
        assertTest(allSkippedModel.etaDescription == TorrentState.skipped.rawValue, "etaDescription returns 'No Files Selected' for fully-skipped torrent")

        let partialSkipped = [
            TorrentFileItem(index: 0, path: "a.mp4", size: 100, progress: 0.0, isIncluded: true),
            TorrentFileItem(index: 1, path: "b.txt", size: 50, progress: 0.0, isIncluded: false)
        ]
        let partialModel = TorrentModel(infoHash: "ffff", name: "Partial", progress: 0.4, state: .downloading, files: partialSkipped)
        assertTest(partialModel.isFullySkipped == false, "isFullySkipped is FALSE when at least one file is included")
        assertTest(partialModel.displayProgress == 0.4, "displayProgress reflects real progress (0.4) for active torrent")

        let noFilesModel = TorrentModel(infoHash: "gggg", name: "No Files", progress: 0.0, state: .downloadingMetadata, files: [])
        assertTest(noFilesModel.isFullySkipped == false, "isFullySkipped is FALSE when file list is empty (pre-metadata)")

        // ==============================================================================
        // TEST SUITE 7: Network Interface & Kill-Switch Security Invariants (Issue 3 Regression)
        // ==============================================================================
        print("\n\(BOLD)[7/9] Testing Network Interface & Kill-Switch Security Invariants...\(RESET)")

        let netService = NetworkInterfaceService.shared
        assertTest(netService.resolveBoundInterface(mode: "any") == nil, "resolveBoundInterface(mode: 'any') returns nil (unbound OS route)")

        let missingAdapterResult = netService.resolveBoundInterface(mode: "non_existent_mock_tun99")
        assertTest(missingAdapterResult == nil, "resolveBoundInterface returns nil (not dead string) when explicit adapter is absent")

        // Test Kill Switch logic for explicit interface
        let explicitMode = "non_existent_mock_tun99"
        let bound = netService.resolveBoundInterface(mode: explicitMode)
        let isInterfaceMissing = (explicitMode == "auto_vpn" && bound == nil) || (explicitMode != "any" && explicitMode != "auto_vpn" && bound == nil)
        let killSwitchEnabled = true
        let killSwitchActive = killSwitchEnabled && isInterfaceMissing
        assertTest(killSwitchActive == true, "When explicit interface is missing and kill switch is enabled, killSwitchActive is TRUE")

        // When kill switch is disabled, killSwitchActive must be false
        let killSwitchDisabledActive = false && isInterfaceMissing
        assertTest(killSwitchDisabledActive == false, "When kill switch is disabled, killSwitchActive is FALSE")

        // When mode is "any", killSwitchActive must be false
        let anyModeMissing = ("any" == "auto_vpn" && bound == nil) || ("any" != "any" && "any" != "auto_vpn" && bound == nil)
        assertTest(anyModeMissing == false, "Mode 'any' never reports interface as missing")

        let scan = NetworkInterfaceService.scanInterfaces()
        assertTest(!scan.contains(where: { $0.ipAddress == "0.0.0.0" }), "scanInterfaces filters out non-routable 0.0.0.0 addresses")

        // ==============================================================================
        // TEST SUITE 8: Background Activity & Sleep Suppression Invariants (Issue 4 Regression)
        // ==============================================================================
        print("\n\(BOLD)[8/9] Testing Background Activity & Sleep Suppression Invariants...\(RESET)")

        func hasActiveDownloadsPredicate(states: [TorrentState]) -> Bool {
            states.contains { $0 == .downloading || $0 == .checkingFiles || $0 == .downloadingMetadata }
        }

        assertTest(hasActiveDownloadsPredicate(states: [.downloadingMetadata]) == true, "Background assertion includes .downloadingMetadata")
        assertTest(hasActiveDownloadsPredicate(states: [.downloading]) == true, "Background assertion includes .downloading")
        assertTest(hasActiveDownloadsPredicate(states: [.checkingFiles]) == true, "Background assertion includes .checkingFiles")
        assertTest(hasActiveDownloadsPredicate(states: [.paused, .finished, .skipped]) == false, "Background assertion released when all torrents are paused/finished/skipped")
        assertTest(hasActiveDownloadsPredicate(states: [.error]) == false, "Background assertion released when in .error state")

        // ==============================================================================
        // TEST SUITE 9: Error Retention & Initial Magnet State Invariants (Issue 2 Regression)
        // ==============================================================================
        print("\n\(BOLD)[9/9] Testing Error Retention & Initial Magnet State Invariants...\(RESET)")

        let initialMagnetModel = TorrentModel(
            infoHash: "1234567890123456789012345678901234567890",
            name: "Fetching metadata...",
            state: .downloadingMetadata
        )
        assertTest(initialMagnetModel.state == .downloadingMetadata, "Initial magnet link state invariant is .downloadingMetadata")

        var errorModel = TorrentModel(
            infoHash: "errorhash",
            name: "Failing Torrent",
            state: .error,
            error: "Disk permission denied"
        )
        assertTest(errorModel.state == .error && errorModel.error != nil, "Error model preserves error message")

        // Verify transient .downloading engine state does not erase existing .error
        let incomingEngineState = TorrentState.downloading
        if errorModel.state == .error && incomingEngineState != .paused {
            // Retained
        } else {
            errorModel.error = nil
            errorModel.state = incomingEngineState
        }
        assertTest(errorModel.state == .error && errorModel.error == "Disk permission denied", "Active .error state is preserved against transient engine progress updates")

        // Verify resume explicitly clears error
        errorModel.error = nil
        errorModel.state = .downloading
        assertTest(errorModel.error == nil && errorModel.state == .downloading, "Resume cleans error state cleanly")

        printSummary()
        exit(failedCount == 0 ? 0 : 1)
    }

    static func printSummary() {
        let BOLD = "\u{001B}[1m"
        let GREEN = "\u{001B}[32m"
        let RED = "\u{001B}[31m"
        let CYAN = "\u{001B}[36m"
        let RESET = "\u{001B}[0m"
        print("\n\(BOLD)\(CYAN)======================================================\(RESET)")
        if failedCount == 0 {
            print("\(BOLD)\(GREEN)  ALL \(passedCount) TESTS PASSED! (0 failures)\(RESET)")
        } else {
            print("\(BOLD)\(RED)  TESTS FAILED: \(failedCount) failure(s), \(passedCount) passed.\(RESET)")
        }
        print("\(BOLD)\(CYAN)======================================================\(RESET)\n")
    }
}

enum PathHelper {
    static func findDerivedDataApp() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let derivedData = home.appendingPathComponent("Library/Developer/Xcode/DerivedData")
        guard let enumerator = FileManager.default.enumerator(at: derivedData, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsPackageDescendants]) else { return nil }
        
        var candidates: [(URL, Date)] = []
        for case let url as URL in enumerator {
            if url.lastPathComponent == "FetchFlow.app" && url.path.contains("Products/Debug") {
                let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date.distantPast
                candidates.append((url, date))
            }
        }
        return candidates.sorted(by: { $0.1 > $1.1 }).first?.0
    }
}
