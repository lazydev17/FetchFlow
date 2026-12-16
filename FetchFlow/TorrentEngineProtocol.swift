import Foundation

@MainActor
protocol TorrentEngineProtocol: AnyObject {
    func setBatchProgressCallback(_ cb: @escaping TorrentBatchProgressBlock)
    func setMetadataCallback(_ cb: @escaping TorrentMetadataBlock)
    func setFinishedCallback(_ cb: @escaping TorrentFinishedBlock)
    func setErrorCallback(_ cb: @escaping TorrentErrorBlock)
    func setRemovedCallback(_ cb: @escaping TorrentRemovedBlock)
    func applySettings(_ settings: [String: Any])
    func addMagnet(_ magnet: String, savePath path: String) -> String?
    func addTorrentFile(_ filePath: String, savePath path: String) -> String?
    func pauseTorrent(_ infoHash: String)
    func resumeTorrent(_ infoHash: String)
    func removeTorrent(_ infoHash: String, deleteFiles: Bool)
    func setFilePriority(_ fileIndex: Int32, priority: Int32, infoHash: String)
    func setQueuePriority(_ priority: Int32, infoHash: String)
    func saveResumeData(forTorrent infoHash: String)
    func forceRecheck(_ infoHash: String)
    func fileProgress(forTorrent infoHash: String) -> [NSNumber]?
    func lastAddError() -> String?
    nonisolated func stopAll()
    func reopenNetworkSockets()
}

extension TorrentWrapper: TorrentEngineProtocol {}
