import Foundation
import XCTest
@testable import FetchFlow

@MainActor
final class MockTorrentEngine: TorrentEngineProtocol {
    var batchProgressCallback: TorrentBatchProgressBlock?
    var metadataCallback: TorrentMetadataBlock?
    var finishedCallback: TorrentFinishedBlock?
    var errorCallback: TorrentErrorBlock?
    var removedCallback: TorrentRemovedBlock?

    var appliedSettings: [[String: Any]] = []
    var addedMagnets: [(magnet: String, savePath: String)] = []
    var addedTorrentFiles: [(filePath: String, savePath: String)] = []
    var pausedHashes: [String] = []
    var resumedHashes: [String] = []
    var removedTorrents: [(infoHash: String, deleteFiles: Bool)] = []
    struct RecordedFilePriority: Equatable {
        let fileIndex: Int32
        let priority: Int32
        let infoHash: String
    }

    var filePriorities: [RecordedFilePriority] = []
    var queuePriorities: [(priority: Int32, infoHash: String)] = []
    var savedResumeDataHashes: [String] = []
    var forceRecheckedHashes: [String] = []
    var reopenSocketCallCount = 0
    nonisolated(unsafe) var stopAllCallCount = 0

    var nextMagnetInfoHash: String? = "1111111111111111111111111111111111111111"
    var nextTorrentFileInfoHash: String? = "2222222222222222222222222222222222222222"
    var magnetHandler: ((String, String) -> String?)?
    var torrentFileHandler: ((String, String) -> String?)?
    var simulatedLastAddError: String?
    var simulatedFileProgress: [String: [NSNumber]] = [:]

    func setBatchProgressCallback(_ cb: @escaping TorrentBatchProgressBlock) {
        batchProgressCallback = cb
    }

    func setMetadataCallback(_ cb: @escaping TorrentMetadataBlock) {
        metadataCallback = cb
    }

    func setFinishedCallback(_ cb: @escaping TorrentFinishedBlock) {
        finishedCallback = cb
    }

    func setErrorCallback(_ cb: @escaping TorrentErrorBlock) {
        errorCallback = cb
    }

    func setRemovedCallback(_ cb: @escaping TorrentRemovedBlock) {
        removedCallback = cb
    }

    func applySettings(_ settings: [String: Any]) {
        appliedSettings.append(settings)
    }

    func addMagnet(_ magnet: String, savePath path: String) -> String? {
        addedMagnets.append((magnet, path))
        if let magnetHandler {
            return magnetHandler(magnet, path)
        }
        return nextMagnetInfoHash
    }

    func addTorrentFile(_ filePath: String, savePath path: String) -> String? {
        addedTorrentFiles.append((filePath, path))
        if let torrentFileHandler {
            return torrentFileHandler(filePath, path)
        }
        return nextTorrentFileInfoHash
    }

    func pauseTorrent(_ infoHash: String) {
        pausedHashes.append(infoHash)
    }

    func resumeTorrent(_ infoHash: String) {
        resumedHashes.append(infoHash)
    }

    func removeTorrent(_ infoHash: String, deleteFiles: Bool) {
        removedTorrents.append((infoHash, deleteFiles))
    }

    func setFilePriority(_ fileIndex: Int32, priority: Int32, infoHash: String) {
        filePriorities.append(RecordedFilePriority(fileIndex: fileIndex, priority: priority, infoHash: infoHash))
    }

    func setQueuePriority(_ priority: Int32, infoHash: String) {
        queuePriorities.append((priority, infoHash))
    }

    func saveResumeData(forTorrent infoHash: String) {
        savedResumeDataHashes.append(infoHash)
    }

    func forceRecheck(_ infoHash: String) {
        forceRecheckedHashes.append(infoHash)
    }

    func fileProgress(forTorrent infoHash: String) -> [NSNumber]? {
        simulatedFileProgress[infoHash]
    }

    func lastAddError() -> String? {
        simulatedLastAddError
    }

    nonisolated func stopAll() {
        stopAllCallCount += 1
    }

    func reopenNetworkSockets() {
        reopenSocketCallCount += 1
    }
}

enum TestFixtures {
    static func isolatedDefaults(testName: String) throws -> (defaults: UserDefaults, suiteName: String) {
        let sanitized = testName.replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "_", options: .regularExpression)
        let suiteName = "com.ios.FetchFlow.tests.\(sanitized).\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    static func makeTemporaryDirectory(prefix: String = "FetchFlowTests") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func fixtureURL(named name: String, ext: String) throws -> URL {
        let bundle = Bundle(for: MockTorrentEngine.self)
        if let direct = bundle.url(forResource: name, withExtension: ext) {
            return direct
        }
        if let nested = bundle.url(forResource: name, withExtension: ext, subdirectory: "Fixtures") {
            return nested
        }
        throw XCTSkip("Fixture \(name).\(ext) not found in bundle \(bundle.bundlePath)")
    }

    /// Generates a minimal valid multi-file v1 `.torrent` file using bencode.
    static func createMultiFileTorrent(
        at url: URL,
        name: String,
        files: [(path: [String], length: Int)]
    ) throws {
        let pieceLength = 16384
        let totalLength = files.reduce(0) { $0 + $1.length }
        let pieceCount = max(1, (totalLength + pieceLength - 1) / pieceLength)
        let piecesData = Data(repeating: 0xAB, count: pieceCount * 20)

        var encodedFiles = Data("l".utf8)
        for file in files {
            encodedFiles.append(contentsOf: "d6:lengthi\(file.length)e4:pathl".utf8)
            for component in file.path {
                let utf8 = Data(component.utf8)
                encodedFiles.append(contentsOf: "\(utf8.count):".utf8)
                encodedFiles.append(utf8)
            }
            encodedFiles.append(contentsOf: "ee".utf8)
        }
        encodedFiles.append(contentsOf: "e".utf8)

        let nameData = Data(name.utf8)
        var infoDict = Data("d5:files".utf8)
        infoDict.append(encodedFiles)
        infoDict.append(contentsOf: "4:name\(nameData.count):".utf8)
        infoDict.append(nameData)
        infoDict.append(contentsOf: "12:piece lengthi\(pieceLength)e6:pieces\(piecesData.count):".utf8)
        infoDict.append(piecesData)
        infoDict.append(contentsOf: "e".utf8)

        var root = Data("d4:info".utf8)
        root.append(infoDict)
        root.append(contentsOf: "e".utf8)

        try root.write(to: url, options: .atomic)
    }
}
