import Foundation
import UIKit
import Combine

/// 本地资料库：负责文件落盘、元数据索引、文件夹组织、私密空间隔离。
final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()

    @Published private(set) var items: [MediaItem] = []
    @Published private(set) var folders: [String] = []

    /// Documents/Media —— 普通资料库根目录
    let mediaRoot: URL
    /// Application Support/Vault —— 私密空间根目录
    let vaultRoot: URL
    /// Wi-Fi 传输 / 外部导入的暂存目录
    let inboxRoot: URL

    private let indexFile: URL

    private struct Index: Codable {
        var items: [MediaItem]
        var folders: [String]
    }

    private init() {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]

        mediaRoot = docs.appendingPathComponent("Media", isDirectory: true)
        vaultRoot = support.appendingPathComponent("Vault", isDirectory: true)
        inboxRoot = support.appendingPathComponent("Inbox", isDirectory: true)
        indexFile = support.appendingPathComponent("library.json")

        for dir in [mediaRoot, vaultRoot, inboxRoot] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        load()
        reconcile()
    }

    // MARK: - 查询

    func items(in folder: String, includePrivate: Bool = false) -> [MediaItem] {
        sorted(items.filter { $0.folder == folder && (includePrivate || !$0.isPrivate) })
    }

    var favoriteItems: [MediaItem] {
        sorted(items.filter { $0.isFavorite && !$0.isPrivate })
    }

    var privateItems: [MediaItem] {
        sorted(items.filter { $0.isPrivate })
    }

    func search(_ keyword: String) -> [MediaItem] {
        let text = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        return sorted(items.filter { !$0.isPrivate && $0.name.localizedCaseInsensitiveContains(text) })
    }

    /// 当前目录的直接子文件夹（仅返回叶子名称）
    func subfolders(of folder: String) -> [String] {
        folders
            .filter { parentPath(of: $0) == folder }
            .compactMap { $0.split(separator: "/").last.map(String.init) }
            .sorted()
    }

    func itemCount(in folder: String) -> Int {
        items.filter { !$0.isPrivate && $0.folder == folder }.count
    }

    var totalBytes: Int64 {
        items.reduce(0) { $0 + $1.size }
    }

    func item(with id: UUID) -> MediaItem? {
        items.first { $0.id == id }
    }

    // MARK: - 文件夹

    @discardableResult
    func createFolder(named rawName: String, in parent: String) throws -> String {
        let name = sanitize(rawName).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { throw LibraryError.invalidName }
        let path = parent.isEmpty ? name : parent + "/" + name
        if folders.contains(path) { return path }
        folders.append(path)
        folders.sort()
        try? FileManager.default.createDirectory(
            at: mediaRoot.appendingPathComponent(path, isDirectory: true),
            withIntermediateDirectories: true
        )
        save()
        return path
    }

    func deleteFolder(_ path: String) {
        let removedIDs = items.filter { $0.folder == path || $0.folder.hasPrefix(path + "/") }.map(\.id)
        for id in removedIDs {
            if let item = item(with: id) { delete(item) }
        }
        folders.removeAll { $0 == path || $0.hasPrefix(path + "/") }
        try? FileManager.default.removeItem(at: mediaRoot.appendingPathComponent(path, isDirectory: true))
        save()
    }

    // MARK: - 新增

    @discardableResult
    func addFile(
        from source: URL,
        name: String? = nil,
        folder: String = "",
        isPrivate: Bool = false,
        sourceURL: String? = nil
    ) throws -> MediaItem {
        let fm = FileManager.default
        let dir = directory(for: folder, isPrivate: isPrivate)
        let suggested = sanitize(name ?? source.lastPathComponent)
        let dest = uniqueDestination(in: dir, preferredName: suggested)

        try fm.copyItem(at: source, to: dest)
        if !isPrivate { ensureFolders(for: folder) }

        let item = MediaItem(
            name: dest.lastPathComponent,
            path: dest.path,
            kind: MediaKind.from(fileExtension: dest.pathExtension),
            size: sizeOfFile(at: dest),
            createdAt: Date(),
            sourceURL: sourceURL,
            folder: isPrivate ? "" : folder,
            isPrivate: isPrivate
        )
        items.append(item)
        save()
        return item
    }

    @discardableResult
    func addData(_ data: Data, name: String, folder: String = "", isPrivate: Bool = false) throws -> MediaItem {
        let dir = directory(for: folder, isPrivate: isPrivate)
        let dest = uniqueDestination(in: dir, preferredName: sanitize(name))
        try data.write(to: dest, options: .atomic)
        if !isPrivate { ensureFolders(for: folder) }

        let item = MediaItem(
            name: dest.lastPathComponent,
            path: dest.path,
            kind: MediaKind.from(fileExtension: dest.pathExtension),
            size: Int64(data.count),
            createdAt: Date(),
            folder: isPrivate ? "" : folder,
            isPrivate: isPrivate
        )
        items.append(item)
        save()
        return item
    }

    @discardableResult
    func addImage(_ image: UIImage, name: String, folder: String = "") throws -> MediaItem {
        guard let data = image.jpegData(compressionQuality: 0.9) else {
            throw LibraryError.writeFailed
        }
        return try addData(data, name: name, folder: folder)
    }

    // MARK: - 修改

    func rename(_ item: MediaItem, to newName: String) throws {
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        let clean = sanitize(newName).trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty else { throw LibraryError.invalidName }

        let current = items[idx]
        let currentURL = current.url
        let ext = currentURL.pathExtension
        var finalName = clean
        if !ext.isEmpty && (clean as NSString).pathExtension.lowercased() != ext.lowercased() {
            finalName = clean + "." + ext
        }
        let dir = currentURL.deletingLastPathComponent()
        let dest = uniqueDestination(in: dir, preferredName: finalName)

        try FileManager.default.moveItem(at: currentURL, to: dest)
        items[idx].name = dest.lastPathComponent
        items[idx].path = dest.path
        save()
    }

    func move(_ item: MediaItem, toFolder folder: String) throws {
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        let current = items[idx]
        let dir = directory(for: folder, isPrivate: current.isPrivate)
        let dest = uniqueDestination(in: dir, preferredName: current.name)
        try FileManager.default.moveItem(at: current.url, to: dest)
        items[idx].path = dest.path
        items[idx].name = dest.lastPathComponent
        items[idx].folder = current.isPrivate ? "" : folder
        save()
    }

    func toggleFavorite(_ item: MediaItem) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[idx].isFavorite.toggle()
        save()
    }

    func updateProgress(_ item: MediaItem, seconds: Double) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[idx].progress = seconds
        save()
    }

    func updateDuration(_ item: MediaItem, seconds: Double) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }), seconds > 0 else { return }
        items[idx].duration = seconds
        save()
    }

    func delete(_ item: MediaItem) {
        try? FileManager.default.removeItem(at: item.url)
        items.removeAll { $0.id == item.id }
        save()
    }

    // MARK: - 私密空间

    func moveToVault(_ item: MediaItem) throws -> MediaItem {
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return item }
        let current = items[idx]
        guard !current.isPrivate else { return current }
        let dest = uniqueDestination(in: vaultRoot, preferredName: current.name)
        try FileManager.default.moveItem(at: current.url, to: dest)
        items[idx].path = dest.path
        items[idx].name = dest.lastPathComponent
        items[idx].folder = ""
        items[idx].isPrivate = true
        save()
        return items[idx]
    }

    func moveOutOfVault(_ item: MediaItem, toFolder folder: String = "") throws {
        guard let idx = items.firstIndex(where: { $0.id == item.id }), items[idx].isPrivate else { return }
        let current = items[idx]
        let dir = directory(for: folder, isPrivate: false)
        let dest = uniqueDestination(in: dir, preferredName: current.name)
        try FileManager.default.moveItem(at: current.url, to: dest)
        items[idx].path = dest.path
        items[idx].name = dest.lastPathComponent
        items[idx].folder = folder
        items[idx].isPrivate = false
        save()
    }

    // MARK: - 内部

    private func sorted(_ list: [MediaItem]) -> [MediaItem] {
        switch AppSettings.shared.librarySort {
        case .dateDesc: return list.sorted { $0.createdAt > $1.createdAt }
        case .dateAsc: return list.sorted { $0.createdAt < $1.createdAt }
        case .nameAsc: return list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .nameDesc: return list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedDescending }
        case .sizeDesc: return list.sorted { $0.size > $1.size }
        }
    }

    private func parentPath(of path: String) -> String {
        let parts = path.split(separator: "/")
        guard parts.count > 1 else { return "" }
        return parts.dropLast().joined(separator: "/")
    }

    private func directory(for folder: String, isPrivate: Bool) -> URL {
        if isPrivate { return vaultRoot }
        let url = folder.isEmpty
            ? mediaRoot
            : mediaRoot.appendingPathComponent(folder, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// 下载 / 传输进来的文件可能落到新目录，这里补齐文件夹索引，保证界面上能看到入口
    private func ensureFolders(for folder: String) {
        guard !folder.isEmpty else { return }
        var trail: [String] = []
        for part in folder.split(separator: "/") {
            trail.append(String(part))
            let path = trail.joined(separator: "/")
            if !folders.contains(path) {
                folders.append(path)
            }
        }
        folders.sort()
    }

    private func sanitize(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|")
        let cleaned = name.components(separatedBy: invalid).joined(separator: "-")
        return cleaned.isEmpty ? "未命名" : cleaned
    }

    private func uniqueDestination(in dir: URL, preferredName: String) -> URL {
        let base = (preferredName as NSString).deletingPathExtension
        let ext = (preferredName as NSString).pathExtension
        var candidate = dir.appendingPathComponent(preferredName)
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let name = ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)"
            candidate = dir.appendingPathComponent(name)
            counter += 1
        }
        return candidate
    }

    func sizeOfFile(at url: URL) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            let attrs = try? fm.attributesOfItem(atPath: url.path)
            return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        }
        var total: Int64 = 0
        if let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let fileURL as URL in enumerator {
                let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                total += Int64(size)
            }
        }
        return total
    }

    private func load() {
        guard let data = try? Data(contentsOf: indexFile),
              let index = try? JSONDecoder().decode(Index.self, from: data) else {
            items = []
            folders = []
            return
        }
        items = index.items
        folders = index.folders
    }

    private func save() {
        let index = Index(items: items, folders: folders)
        guard let data = try? JSONEncoder().encode(index) else { return }
        try? data.write(to: indexFile, options: .atomic)
    }

    private func reconcile() {
        let fm = FileManager.default
        items.removeAll { !fm.fileExists(atPath: $0.path) }
        save()
    }
}

enum LibraryError: LocalizedError {
    case invalidName
    case writeFailed

    var errorDescription: String? {
        switch self {
        case .invalidName: return "名称不能为空"
        case .writeFailed: return "写入文件失败"
        }
    }
}
