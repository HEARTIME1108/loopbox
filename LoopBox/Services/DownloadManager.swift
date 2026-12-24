import Foundation
import AVFoundation
import Combine

enum TransferState: String {
    case waiting
    case running
    case paused
    case finished
    case failed

    var title: String {
        switch self {
        case .waiting: return "等待中"
        case .running: return "下载中"
        case .paused: return "已暂停"
        case .finished: return "已完成"
        case .failed: return "失败"
        }
    }

    var isActive: Bool {
        self == .waiting || self == .running || self == .paused
    }
}

struct TransferItem: Identifiable, Equatable {
    var id = UUID()
    var title: String
    var remoteURL: URL
    var folder: String
    var progress: Double = 0
    var receivedBytes: Int64 = 0
    var totalBytes: Int64 = 0
    var state: TransferState = .waiting
    var isHLS: Bool = false
    var errorMessage: String?
    var createdAt: Date = Date()
    var bytesPerSecond: Double = 0

    var percentText: String {
        guard totalBytes > 0 else { return state == .finished ? "100%" : "—" }
        return "\(Int((progress * 100).rounded()))%"
    }

    var speedText: String {
        guard bytesPerSecond > 1 else { return "" }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(bytesPerSecond)) + "/s"
    }

    var sizeText: String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        if totalBytes > 0 {
            return "\(formatter.string(fromByteCount: receivedBytes)) / \(formatter.string(fromByteCount: totalBytes))"
        }
        return formatter.string(fromByteCount: receivedBytes)
    }
}

/// 下载队列：普通文件走 URLSession 直接下载，m3u8 走 AVAssetDownloadURLSession 离线化。
final class DownloadManager: NSObject, ObservableObject {
    static let shared = DownloadManager()

    @Published private(set) var transfers: [TransferItem] = []

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60 * 60 * 6
        config.httpAdditionalHeaders = ["User-Agent": MediaProbe.userAgent]
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()

    private lazy var hlsSession: AVAssetDownloadURLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: "com.example.loopbox.hls")
        return AVAssetDownloadURLSession(configuration: config, assetDownloadDelegate: self, delegateQueue: .main)
    }()

    private var fileTasks: [Int: UUID] = [:]
    private var hlsTasks: [Int: UUID] = [:]
    private var runningTasks: [UUID: URLSessionTask] = [:]
    private var resumeData: [UUID: Data] = [:]
    private var lastSample: [UUID: (time: TimeInterval, bytes: Int64)] = [:]

    var activeCount: Int {
        transfers.filter { $0.state.isActive }.count
    }

    // MARK: - 公共接口

    @discardableResult
    func enqueue(url: URL, title: String, folder: String = "下载") -> UUID {
        let isHLS = url.pathExtension.lowercased() == "m3u8" || url.absoluteString.lowercased().contains(".m3u8")
        var item = TransferItem(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? url.lastPathComponent : title,
            remoteURL: url,
            folder: folder,
            isHLS: isHLS
        )
        if item.title.isEmpty { item.title = "媒体" }
        transfers.insert(item, at: 0)
        start(item.id)
        return item.id
    }

    func pause(_ id: UUID) {
        guard let item = transfers.first(where: { $0.id == id }), item.state == .running else { return }
        update(id) { $0.state = .paused }
        if let task = runningTasks[id] {
            if let downloadTask = task as? URLSessionDownloadTask {
                downloadTask.cancel { [weak self] data in
                    guard let self else { return }
                    if let data {
                        self.resumeData[id] = data
                    }
                }
            } else {
                task.cancel()
            }
        }
        runningTasks[id] = nil
    }

    func resume(_ id: UUID) {
        guard let item = transfers.first(where: { $0.id == id }), item.state == .paused || item.state == .failed else { return }
        start(id)
    }

    func cancel(_ id: UUID) {
        runningTasks[id]?.cancel()
        runningTasks[id] = nil
        resumeData[id] = nil
        update(id) { $0.state = .failed; $0.errorMessage = "已取消" }
    }

    func remove(_ id: UUID) {
        runningTasks[id]?.cancel()
        runningTasks[id] = nil
        resumeData[id] = nil
        transfers.removeAll { $0.id == id }
    }

    func clearFinished() {
        transfers.removeAll { $0.state == .finished || $0.state == .failed }
    }

    // MARK: - 内部

    private func start(_ id: UUID) {
        guard let item = transfers.first(where: { $0.id == id }) else { return }
        if item.isHLS {
            startHLS(id)
        } else {
            startFile(id)
        }
    }

    private func startFile(_ id: UUID) {
        guard let item = transfers.first(where: { $0.id == id }) else { return }
        let task: URLSessionDownloadTask
        if let data = resumeData[id] {
            task = session.downloadTask(withResumeData: data)
            resumeData[id] = nil
        } else {
            var request = URLRequest(url: item.remoteURL)
            request.setValue(MediaProbe.userAgent, forHTTPHeaderField: "User-Agent")
            task = session.downloadTask(with: request)
        }
        task.taskDescription = id.uuidString
        fileTasks[task.taskIdentifier] = id
        runningTasks[id] = task
        update(id) { $0.state = .running; $0.errorMessage = nil }
        task.resume()
    }

    private func startHLS(_ id: UUID) {
        guard let item = transfers.first(where: { $0.id == id }) else { return }
        let asset = AVURLAsset(url: item.remoteURL)
        let options: [String: Any] = [
            AVAssetDownloadTaskMinimumRequiredMediaBitrateKey: 1_500_000
        ]
        guard let task = hlsSession.makeAssetDownloadTask(
            asset: asset,
            assetTitle: hlsFileName(item),
            assetArtworkData: nil,
            options: options
        ) else {
            update(id) { $0.state = .failed; $0.errorMessage = "无法创建离线任务" }
            return
        }
        task.taskDescription = id.uuidString
        hlsTasks[task.taskIdentifier] = id
        runningTasks[id] = task
        update(id) { $0.state = .running; $0.errorMessage = nil }
        task.resume()
    }

    private func update(_ id: UUID, _ body: (inout TransferItem) -> Void) {
        guard let idx = transfers.firstIndex(where: { $0.id == id }) else { return }
        body(&transfers[idx])
    }

    private func safeName(_ item: TransferItem) -> String {
        var name = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { name = "媒体" }
        let ext = item.remoteURL.pathExtension.lowercased()
        let currentExt = (name as NSString).pathExtension.lowercased()
        if !ext.isEmpty && currentExt != ext && !["m3u8", "movpkg"].contains(ext) {
            name += "." + ext
        }
        if (name as NSString).pathExtension.isEmpty {
            name += ".mp4"
        }
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|")
        return name.components(separatedBy: invalid).joined(separator: "-")
    }

    private func hlsFileName(_ item: TransferItem) -> String {
        var name = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { name = "媒体" }
        if !name.lowercased().hasSuffix(".movpkg") { name += ".movpkg" }
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|")
        return name.components(separatedBy: invalid).joined(separator: "-")
    }
}

// MARK: - 普通下载

extension DownloadManager: URLSessionDownloadDelegate {
    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let id = fileTasks[downloadTask.taskIdentifier] else { return }
        let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : 0

        let now = Date().timeIntervalSince1970
        var speed: Double = 0
        if let prev = lastSample[id] {
            let elapsed = now - prev.time
            if elapsed >= 0.5 {
                speed = Double(totalBytesWritten - prev.bytes) / elapsed
                lastSample[id] = (now, totalBytesWritten)
            } else {
                speed = transfers.first(where: { $0.id == id })?.bytesPerSecond ?? 0
            }
        } else {
            lastSample[id] = (now, totalBytesWritten)
        }

        update(id) { item in
            item.receivedBytes = totalBytesWritten
            item.totalBytes = expected
            item.progress = expected > 0 ? min(Double(totalBytesWritten) / Double(expected), 0.999) : 0
            item.bytesPerSecond = max(speed, 0)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = fileTasks[downloadTask.taskIdentifier],
              let item = transfers.first(where: { $0.id == id }) else { return }

        do {
            let stored = try LibraryStore.shared.addFile(
                from: location,
                name: safeName(item),
                folder: item.folder,
                sourceURL: item.remoteURL.absoluteString
            )
            update(id) { transfer in
                transfer.state = .finished
                transfer.progress = 1
                transfer.totalBytes = stored.size
                transfer.receivedBytes = stored.size
                transfer.bytesPerSecond = 0
            }
            lastSample[id] = nil
        } catch {
            update(id) { transfer in
                transfer.state = .failed
                transfer.errorMessage = error.localizedDescription
            }
        }
        fileTasks[downloadTask.taskIdentifier] = nil
        runningTasks[id] = nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let id = fileTasks[task.taskIdentifier] {
            fileTasks[task.taskIdentifier] = nil
            runningTasks[id] = nil
            guard let error = error as NSError? else { return }
            if error.code == NSURLErrorCancelled { return }
            let current = transfers.first(where: { $0.id == id })?.state
            guard current == .running || current == .waiting else { return }
            update(id) { item in
                item.state = .failed
                item.errorMessage = error.localizedDescription
            }
        }

        if let id = hlsTasks[task.taskIdentifier] {
            hlsTasks[task.taskIdentifier] = nil
            runningTasks[id] = nil
            guard let error = error as NSError?, error.code != NSURLErrorCancelled else { return }
            let current = transfers.first(where: { $0.id == id })?.state
            guard current == .running || current == .waiting else { return }
            update(id) { item in
                item.state = .failed
                item.errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - HLS 离线

extension DownloadManager: AVAssetDownloadDelegate {
    func urlSession(
        _ session: URLSession,
        assetDownloadTask: AVAssetDownloadTask,
        didLoad timeRange: CMTimeRange,
        totalTimeRangesLoaded loadedTimeRanges: [NSValue],
        timeRangeExpectedToLoad: CMTimeRange
    ) {
        guard let id = hlsTasks[assetDownloadTask.taskIdentifier] else { return }
        let expected = CMTimeGetSeconds(timeRangeExpectedToLoad.duration)
        guard expected > 0 else { return }
        var loaded: Double = 0
        for value in loadedTimeRanges {
            loaded += CMTimeGetSeconds(value.timeRangeValue.duration)
        }
        let ratio = min(max(loaded / expected, 0), 0.999)
        update(id) { item in
            item.progress = ratio
            item.state = .running
        }
    }

    func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = hlsTasks[assetDownloadTask.taskIdentifier],
              let item = transfers.first(where: { $0.id == id }) else { return }
        do {
            let stored = try LibraryStore.shared.addFile(
                from: location,
                name: hlsFileName(item),
                folder: item.folder,
                sourceURL: item.remoteURL.absoluteString
            )
            update(id) { transfer in
                transfer.state = .finished
                transfer.progress = 1
                transfer.totalBytes = stored.size
                transfer.receivedBytes = stored.size
                transfer.bytesPerSecond = 0
            }
            lastSample[id] = nil
        } catch {
            update(id) { transfer in
                transfer.state = .failed
                transfer.errorMessage = error.localizedDescription
            }
        }
        hlsTasks[assetDownloadTask.taskIdentifier] = nil
        runningTasks[id] = nil
    }
}
