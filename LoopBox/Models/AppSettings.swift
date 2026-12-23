import Foundation
import Combine

enum SearchEngine: String, CaseIterable, Identifiable {
    case bing
    case google
    case duckduckgo
    case baidu
    case sogou

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bing: return "Bing"
        case .google: return "Google"
        case .duckduckgo: return "DuckDuckGo"
        case .baidu: return "百度"
        case .sogou: return "搜狗"
        }
    }

    func searchURL(for query: String) -> URL? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&?=#+")
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        let base: String
        switch self {
        case .bing: base = "https://www.bing.com/search?q="
        case .google: base = "https://www.google.com/search?q="
        case .duckduckgo: base = "https://duckduckgo.com/?q="
        case .baidu: base = "https://www.baidu.com/s?wd="
        case .sogou: base = "https://www.sogou.com/web?query="
        }
        return URL(string: base + encoded)
    }
}

enum LibrarySort: String, CaseIterable, Identifiable {
    case dateDesc
    case dateAsc
    case nameAsc
    case nameDesc
    case sizeDesc

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dateDesc: return "最新优先"
        case .dateAsc: return "最早优先"
        case .nameAsc: return "名称 A-Z"
        case .nameDesc: return "名称 Z-A"
        case .sizeDesc: return "体积从大到小"
        }
    }
}

final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private let defaults = UserDefaults.standard

    @Published var searchEngine: SearchEngine {
        didSet { defaults.set(searchEngine.rawValue, forKey: "searchEngine") }
    }
    @Published var librarySort: LibrarySort {
        didSet { defaults.set(librarySort.rawValue, forKey: "librarySort") }
    }
    @Published var gridLayout: Bool {
        didSet { defaults.set(gridLayout, forKey: "gridLayout") }
    }
    @Published var loopPlayback: Bool {
        didSet { defaults.set(loopPlayback, forKey: "loopPlayback") }
    }
    @Published var resumePlayback: Bool {
        didSet { defaults.set(resumePlayback, forKey: "resumePlayback") }
    }
    /// 隐藏资料库中的"私密空间"入口，仅能通过本页进入
    @Published var hideVaultEntry: Bool {
        didSet { defaults.set(hideVaultEntry, forKey: "hideVaultEntry") }
    }
    /// 启动 App 时需要解锁
    @Published var lockOnLaunch: Bool {
        didSet { defaults.set(lockOnLaunch, forKey: "lockOnLaunch") }
    }

    private init() {
        searchEngine = SearchEngine(rawValue: defaults.string(forKey: "searchEngine") ?? "") ?? .bing
        librarySort = LibrarySort(rawValue: defaults.string(forKey: "librarySort") ?? "") ?? .dateDesc
        gridLayout = defaults.object(forKey: "gridLayout") as? Bool ?? true
        loopPlayback = defaults.object(forKey: "loopPlayback") as? Bool ?? false
        resumePlayback = defaults.object(forKey: "resumePlayback") as? Bool ?? true
        hideVaultEntry = defaults.object(forKey: "hideVaultEntry") as? Bool ?? false
        lockOnLaunch = defaults.object(forKey: "lockOnLaunch") as? Bool ?? false
    }
}
