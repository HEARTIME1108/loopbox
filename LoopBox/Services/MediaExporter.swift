import Foundation
import AVFoundation
import Photos
import UIKit

/// 把 App 内部的离线包整理成系统可识别、可预览、可保存的真实媒体文件。
@MainActor
enum MediaExporter {
    private static var cache: [String: URL] = [:]

    static func fileURL(for item: MediaItem) async throws -> URL {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: item.path, isDirectory: &isDirectory)
        guard exists else { throw MediaExportError.fileMissing }

        let needsExport = isDirectory.boolValue || item.fileExtension == "movpkg"
        guard needsExport else { return item.url }
        guard item.kind == .video || item.kind == .audio else { throw MediaExportError.unsupported }

        if let cached = cache[item.path], FileManager.default.fileExists(atPath: cached.path) {
            return cached
        }

        let asset = AVURLAsset(url: item.url)
        guard let session = AVAssetExportSession(
            asset: asset,
            presetName: AVAssetExportPresetHighestQuality
        ) else {
            throw MediaExportError.exportFailed
        }

        let outputType: AVFileType
        let pathExtension: String
        if session.supportedFileTypes.contains(.mp4) {
            outputType = .mp4
            pathExtension = "mp4"
        } else if session.supportedFileTypes.contains(.mov) {
            outputType = .mov
            pathExtension = "mov"
        } else {
            throw MediaExportError.unsupported
        }

        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("LoopBox-Export-\(UUID().uuidString)")
            .appendingPathExtension(pathExtension)
        session.outputURL = output
        session.outputFileType = outputType
        session.shouldOptimizeForNetworkUse = true

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            session.exportAsynchronously {
                switch session.status {
                case .completed:
                    continuation.resume()
                case .cancelled:
                    continuation.resume(throwing: MediaExportError.cancelled)
                default:
                    continuation.resume(throwing: session.error ?? MediaExportError.exportFailed)
                }
            }
        }

        cache[item.path] = output
        return output
    }

    static func saveToPhotos(_ item: MediaItem) async throws {
        guard item.kind == .video || item.kind == .image else {
            throw MediaExportError.unsupported
        }
        let url = try await fileURL(for: item)
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw MediaExportError.photoPermissionDenied
        }

        try await PHPhotoLibrary.shared().performChanges {
            if item.kind == .video {
                PHAssetChangeRequest.creationRequestForResourceFromVideo(atFileURL: url)
            } else {
                PHAssetChangeRequest.creationRequestForResourceFromImage(atFileURL: url)
            }
        }
    }
}

enum MediaExportError: LocalizedError {
    case fileMissing
    case unsupported
    case exportFailed
    case cancelled
    case photoPermissionDenied

    var errorDescription: String? {
        switch self {
        case .fileMissing: return "原始文件不存在，无法导出"
        case .unsupported: return "这个格式暂时无法导出为系统可保存的视频"
        case .exportFailed: return "视频导出失败，请重试"
        case .cancelled: return "已取消导出"
        case .photoPermissionDenied: return "请在系统设置中允许 LoopBox 添加照片和视频"
        }
    }
}
