import Foundation

enum MediaKind: String, Codable, CaseIterable, Identifiable {
    case video
    case audio
    case image
    case document
    case other

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .video: return "play.rectangle.fill"
        case .audio: return "music.note"
        case .image: return "photo.fill"
        case .document: return "doc.text.fill"
        case .other: return "doc.fill"
        }
    }

    var title: String {
        switch self {
        case .video: return "视频"
        case .audio: return "音频"
        case .image: return "图片"
        case .document: return "文档"
        case .other: return "其他"
        }
    }

    static func from(fileExtension pathExtension: String) -> MediaKind {
        switch pathExtension.lowercased() {
        case "mp4", "mov", "m4v", "mkv", "webm", "avi", "ts", "flv", "3gp", "movpkg":
            return .video
        case "mp3", "m4a", "aac", "wav", "flac", "caf", "ogg", "opus":
            return .audio
        case "jpg", "jpeg", "png", "gif", "heic", "heif", "webp", "tiff", "bmp":
            return .image
        case "pdf", "txt", "md", "json", "csv", "rtf", "html", "htm", "xml", "doc", "docx",
             "xls", "xlsx", "ppt", "pptx", "zip", "epub":
            return .document
        default:
            return .other
        }
    }

    var isPlayable: Bool { self == .video || self == .audio }
}

struct MediaItem: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    /// 磁盘绝对路径。私密文件位于 App 的 Vault 目录，普通文件位于 Documents/Media。
    var path: String
    var kind: MediaKind
    var size: Int64 = 0
    var createdAt: Date = Date()
    var sourceURL: String?
    /// 逻辑所在文件夹，根目录为空字符串，子目录形如 "旅行/日本"。
    var folder: String = ""
    var isFavorite: Bool = false
    var isPrivate: Bool = false
    /// 上次播放位置（秒）
    var progress: Double = 0
    /// 媒体总时长（秒）
    var duration: Double = 0

    var url: URL { URL(fileURLWithPath: path) }
    var fileExtension: String { url.pathExtension.lowercased() }

    var sizeText: String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: size)
    }

    var createdText: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy/MM/dd HH:mm"
        return formatter.string(from: createdAt)
    }

    var progressRatio: Double {
        guard duration > 1 else { return 0 }
        return min(max(progress / duration, 0), 1)
    }
}
