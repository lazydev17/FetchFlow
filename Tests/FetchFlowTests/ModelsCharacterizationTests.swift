import XCTest
@testable import FetchFlow

final class ModelsCharacterizationTests: XCTestCase {
    func testPerformanceProfilePresetsAndLegacyMappings() {
        XCTFail("Intentional Phase 5 failing regression test")
        XCTAssertEqual(PerformanceProfile.allCases.count, 4)

        XCTAssertEqual(PerformanceProfile.fromLegacyString("hotspot"), .eco)
        XCTAssertEqual(PerformanceProfile.fromLegacyString("eco"), .eco)
        XCTAssertEqual(PerformanceProfile.fromLegacyString("ECO"), .eco)
        XCTAssertEqual(PerformanceProfile.fromLegacyString("balanced"), .balanced)
        XCTAssertEqual(PerformanceProfile.fromLegacyString("fiber"), .highPerformance)
        XCTAssertEqual(PerformanceProfile.fromLegacyString("high"), .highPerformance)
        XCTAssertEqual(PerformanceProfile.fromLegacyString("highperformance"), .highPerformance)
        XCTAssertEqual(PerformanceProfile.fromLegacyString("custom"), .custom)
        XCTAssertEqual(PerformanceProfile.fromLegacyString("unknown_profile"), .custom)

        XCTAssertEqual(PerformanceProfile.eco.defaultGlobalConnections, 80)
        XCTAssertEqual(PerformanceProfile.eco.defaultPerTorrentConnections, 25)
        XCTAssertEqual(PerformanceProfile.balanced.defaultGlobalConnections, 200)
        XCTAssertEqual(PerformanceProfile.balanced.defaultPerTorrentConnections, 50)
        XCTAssertEqual(PerformanceProfile.highPerformance.defaultGlobalConnections, 500)
        XCTAssertEqual(PerformanceProfile.highPerformance.defaultPerTorrentConnections, 120)
        XCTAssertEqual(PerformanceProfile.custom.defaultGlobalConnections, 200)
        XCTAssertEqual(PerformanceProfile.custom.defaultPerTorrentConnections, 50)

        for profile in PerformanceProfile.allCases {
            XCTAssertFalse(profile.label.isEmpty)
            XCTAssertFalse(profile.icon.isEmpty)
            XCTAssertFalse(profile.subtitle.isEmpty)
        }
    }

    func testTorrentPriorityQueuePositionsAndBadges() {
        XCTAssertEqual(TorrentPriority.high.queuePosition, 0)
        XCTAssertEqual(TorrentPriority.normal.queuePosition, 1)
        XCTAssertEqual(TorrentPriority.low.queuePosition, 2)

        XCTAssertTrue(TorrentPriority.high.hasBadge)
        XCTAssertEqual(TorrentPriority.high.badgeLabel, "High")
        XCTAssertEqual(TorrentPriority.high.badgeIcon, "chevron.up")

        XCTAssertFalse(TorrentPriority.normal.hasBadge)
        XCTAssertEqual(TorrentPriority.normal.badgeLabel, "Normal")
        XCTAssertEqual(TorrentPriority.normal.badgeIcon, "minus")

        XCTAssertTrue(TorrentPriority.low.hasBadge)
        XCTAssertEqual(TorrentPriority.low.badgeLabel, "Low")
        XCTAssertEqual(TorrentPriority.low.badgeIcon, "chevron.down")
    }

    func testTorrentStateIconsAndRawValues() {
        XCTAssertEqual(TorrentState.allCases.count, 9)
        XCTAssertEqual(TorrentState.skipped.rawValue, "No Files Selected")
        XCTAssertEqual(TorrentState.downloadingMetadata.rawValue, "Fetching Metadata")
        for state in TorrentState.allCases {
            XCTAssertFalse(state.iconName.isEmpty)
            XCTAssertFalse(state.rawValue.isEmpty)
        }
    }

    func testTorrentFileItemClassification() {
        let exe = TorrentFileItem(index: 0, path: "Folder/setup.EXE", size: 1024, progress: 0, isIncluded: false)
        XCTAssertEqual(exe.fileName, "setup.EXE")
        XCTAssertEqual(exe.fileExtension, "exe")
        XCTAssertTrue(exe.isRisky)
        XCTAssertFalse(exe.isVideo)
        XCTAssertFalse(exe.isAudio)
        XCTAssertFalse(exe.isMedia)

        let html = TorrentFileItem(index: 1, path: "readme.html", size: 512, progress: 0, isIncluded: false)
        XCTAssertTrue(html.isRisky)

        let mkv = TorrentFileItem(index: 2, path: "Season1/Episode01.MKV", size: 1_000_000, progress: 0.5, isIncluded: true)
        XCTAssertTrue(mkv.isVideo)
        XCTAssertFalse(mkv.isAudio)
        XCTAssertTrue(mkv.isMedia)
        XCTAssertFalse(mkv.isRisky)

        let flac = TorrentFileItem(index: 3, path: "Album/01.flac", size: 30_000_000, progress: 1.0, isIncluded: true)
        XCTAssertTrue(flac.isAudio)
        XCTAssertFalse(flac.isVideo)
        XCTAssertTrue(flac.isMedia)
        XCTAssertFalse(flac.isRisky)
    }

    func testTorrentModelProgressSkippedAndMagnetURI() {
        let skippedFiles = [
            TorrentFileItem(index: 0, path: "a.mp4", size: 100, progress: 0.0, isIncluded: false),
            TorrentFileItem(index: 1, path: "b.txt", size: 50, progress: 0.0, isIncluded: false),
        ]
        let skipped = TorrentModel(infoHash: "eeee", name: "All Skipped", progress: 1.0, state: .skipped, files: skippedFiles)
        XCTAssertTrue(skipped.isFullySkipped)
        XCTAssertEqual(skipped.displayProgress, 0.0)
        XCTAssertEqual(skipped.formattedProgress, "0.0%")
        XCTAssertEqual(skipped.etaDescription, TorrentState.skipped.rawValue)

        let partial = TorrentModel(
            infoHash: "ffff",
            name: "Partial",
            progress: 0.4,
            state: .downloading,
            files: [
                TorrentFileItem(index: 0, path: "a.mp4", size: 100, progress: 0.4, isIncluded: true),
                TorrentFileItem(index: 1, path: "b.txt", size: 50, progress: 0.0, isIncluded: false),
            ]
        )
        XCTAssertFalse(partial.isFullySkipped)
        XCTAssertEqual(partial.displayProgress, 0.4, accuracy: 0.0001)
        XCTAssertEqual(partial.formattedProgress, "40.0%")

        let emptyFiles = TorrentModel(infoHash: "gggg", name: "No Files", progress: 0.0, state: .downloadingMetadata, files: [])
        XCTAssertFalse(emptyFiles.isFullySkipped)

        // v1 (40-char) vs v2 (64-char) magnet links
        let v1 = TorrentModel(infoHash: String(repeating: "a", count: 40), name: "My ISO")
        XCTAssertEqual(v1.magnetURI, "magnet:?xt=urn:btih:\(String(repeating: "a", count: 40))&dn=My%20ISO")

        let v2Hash = String(repeating: "b", count: 64)
        let v2 = TorrentModel(infoHash: v2Hash, name: "V2Release")
        XCTAssertEqual(v2.magnetURI, "magnet:?xt=urn:btmh:1220\(v2Hash)&dn=V2Release")
    }

    func testCanResumeRatioRatesAndETA() {
        for state in TorrentState.allCases {
            let model = TorrentModel(infoHash: "hash", name: "Test", state: state)
            let expected = (state == .paused || state == .error)
            XCTAssertEqual(model.canResume, expected, "Unexpected canResume for \(state)")
        }

        let zeroDownload = TorrentModel(infoHash: "h1", name: "t", totalDownloaded: 0, totalUploaded: 500)
        XCTAssertEqual(zeroDownload.ratioDescription, "0.000")
        XCTAssertEqual(zeroDownload.formattedDownloadRate, "0 KB/s")
        XCTAssertEqual(zeroDownload.formattedUploadRate, "0 KB/s")
        XCTAssertEqual(zeroDownload.formattedTotalSize, "Calculating...")

        let active = TorrentModel(
            infoHash: "h2",
            name: "t",
            downloadRate: 2048,
            uploadRate: 1024,
            totalDownloaded: 1000,
            totalUploaded: 2500,
            totalSize: 10_000,
            totalWanted: 5000,
            wantedDownloaded: 2000,
            state: .downloading
        )
        XCTAssertEqual(active.ratioDescription, "2.500")
        XCTAssertEqual(active.etaDescription, "1s left")

        let slow = TorrentModel(
            infoHash: "h3",
            name: "t",
            downloadRate: 512,
            totalSize: 10_000,
            state: .downloading
        )
        XCTAssertEqual(slow.etaDescription, "Downloading")

        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let dated = TorrentModel(infoHash: "h4", name: "t", dateAdded: fixedDate)
        let shortFormatter = DateFormatter()
        shortFormatter.dateFormat = "d MMM"
        let fullFormatter = DateFormatter()
        fullFormatter.dateFormat = "d MMM yyyy, h:mm a"
        XCTAssertEqual(dated.shortDateAdded, shortFormatter.string(from: fixedDate))
        XCTAssertEqual(dated.fullDateAdded, fullFormatter.string(from: fixedDate))
    }

    func testTorrentFilterCases() {
        XCTAssertEqual(TorrentFilter.allCases.count, 5)
        for filter in TorrentFilter.allCases {
            XCTAssertFalse(filter.iconName.isEmpty)
            XCTAssertFalse(filter.rawValue.isEmpty)
        }
    }
}
