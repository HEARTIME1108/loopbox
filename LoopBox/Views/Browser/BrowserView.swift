import SwiftUI
import WebKit
import Combine

// MARK: - 书签 / 历史

struct Bookmark: Identifiable, Codable, Hashable {
    var id = UUID()
    var title: String
    var url: String
    var createdAt = Date()
}

struct HistoryEntry: Identifiable, Codable, Hashable {
    var id = UUID()
    var title: String
    var url: String
    var visitedAt = Date()
}

// MARK: - 单个标签页

final class BrowserTab: NSObject, ObservableObject, Identifiable {
    let id = UUID()
    let isPrivate: Bool
    let webView: WKWebView

    @Published var title: String = "新标签页"
    @Published var urlString: String = ""
    @Published var isLoading = false
    @Published var progress: Double = 0
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var foundMedia: [ProbedMedia] = []

    var onVisited: ((BrowserTab, String, String) -> Void)?

    private var observations: [NSKeyValueObservation] = []
    private var proxy: ScriptMessageProxy?

    init(isPrivate: Bool) {
        self.isPrivate = isPrivate

        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        if isPrivate {
            configuration.websiteDataStore = .nonPersistent()
        }

        let controller = WKUserContentController()
        controller.addUserScript(
            WKUserScript(
                source: MediaSnifferJavaScript.source,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
        )
        configuration.userContentController = controller

        webView = WKWebView(frame: .zero, configuration: configuration)

        super.init()

        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true

        let proxy = ScriptMessageProxy(tab: self)
        self.proxy = proxy
        controller.add(proxy, name: "mediaFound")

        observations = [
            webView.observe(\.title, options: [.new]) { [weak self] webView, _ in
                guard let self else { return }
                let value = webView.title ?? ""
                if !value.isEmpty { self.title = value }
            },
            webView.observe(\.url, options: [.new]) { [weak self] webView, _ in
                guard let self else { return }
                if let url = webView.url?.absoluteString, url != self.urlString {
                    self.urlString = url
                }
            },
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] webView, _ in
                self?.progress = webView.estimatedProgress
            },
            webView.observe(\.isLoading, options: [.new]) { [weak self] webView, _ in
                self?.isLoading = webView.isLoading
            },
            webView.observe(\.canGoBack, options: [.new]) { [weak self] webView, _ in
                self?.canGoBack = webView.canGoBack
            },
            webView.observe(\.canGoForward, options: [.new]) { [weak self] webView, _ in
                self?.canGoForward = webView.canGoForward
            }
        ]
    }

    func load(_ url: URL) {
        foundMedia.removeAll()
        webView.load(URLRequest(url: url))
    }

    func reload() {
        webView.reload()
    }

    func goBack() {
        webView.goBack()
    }

    func goForward() {
        webView.goForward()
    }

    fileprivate func handleMessage(_ message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let raw = body["url"] as? String,
              let url = URL(string: raw) else { return }
        var kind = MediaKind.from(fileExtension: url.pathExtension)
        if kind == .other {
            let lower = raw.lowercased()
            if [".mp4", ".m3u8", ".webm", ".mov", ".m4v", ".flv"].contains(where: { lower.contains($0) }) {
                kind = .video
            } else if [".mp3", ".m4a", ".aac"].contains(where: { lower.contains($0) }) {
                kind = .audio
            }
        }
        guard kind == .video || kind == .audio else { return }
        guard !foundMedia.contains(where: { $0.url == url }) else { return }
        let isStream = url.absoluteString.lowercased().contains(".m3u8")
        foundMedia.append(
            ProbedMedia(
                url: url,
                title: title.isEmpty ? url.lastPathComponent : "\(title)-\(foundMedia.count + 1)",
                kind: kind,
                isStream: isStream,
                contentType: nil
            )
        )
        if foundMedia.count > 40 {
            foundMedia.removeFirst(foundMedia.count - 40)
        }
    }

    func rescanMedia() {
        webView.evaluateJavaScript(MediaSnifferJavaScript.source) { [weak self] _, _ in
            self?.webView.evaluateJavaScript("window.__loopboxScan && window.__loopboxScan();", completionHandler: nil)
        }
    }

    /// 网页长截图：按视口高度逐屏滚动截取后拼接
    func captureLongScreenshot(completion: @escaping (UIImage?) -> Void) {
        webView.evaluateJavaScript(MediaSnifferJavaScript.expandForScreenshot) { [weak self] result, _ in
            guard let self else { completion(nil); return }
            let pageHeight = CGFloat((result as? NSNumber)?.doubleValue ?? 0)
            let viewportHeight = self.webView.bounds.height
            let width = self.webView.bounds.width
            guard pageHeight > 10, viewportHeight > 10, width > 10 else {
                completion(nil)
                return
            }

            let totalHeight = min(pageHeight, 20000)
            let originalOffset = self.webView.scrollView.contentOffset
            var offsets: [CGFloat] = []
            var y: CGFloat = 0
            while y < totalHeight {
                offsets.append(y)
                y += viewportHeight - 1
            }

            var tiles: [UIImage] = []

            func finish() {
                let image = BrowserTab.compose(
                    tiles: tiles,
                    viewportHeight: viewportHeight - 1,
                    totalHeight: totalHeight,
                    width: width
                )
                self.webView.scrollView.setContentOffset(originalOffset, animated: false)
                completion(image)
            }

            func step(_ index: Int) {
                if index >= offsets.count {
                    finish()
                    return
                }
                let offset = offsets[index]
                self.webView.scrollView.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
                    let configuration = WKSnapshotConfiguration()
                    configuration.rect = CGRect(
                        x: 0,
                        y: 0,
                        width: width,
                        height: min(viewportHeight, totalHeight - offset)
                    )
                    self.webView.takeSnapshot(with: configuration) { snapshot, _ in
                        if let snapshot {
                            tiles.append(snapshot)
                        }
                        step(index + 1)
                    }
                }
            }

            step(0)
        }
    }

    private static func compose(tiles: [UIImage], viewportHeight: CGFloat, totalHeight: CGFloat, width: CGFloat) -> UIImage? {
        guard !tiles.isEmpty else { return nil }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = UIScreen.main.scale
        let size = CGSize(width: width, height: totalHeight)
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { _ in
            var y: CGFloat = 0
            for tile in tiles {
                let drawHeight = min(viewportHeight, totalHeight - y)
                guard drawHeight > 0 else { break }
                tile.draw(in: CGRect(x: 0, y: y, width: width, height: drawHeight))
                y += viewportHeight
            }
        }
    }
}

extension BrowserTab: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        if let value = webView.title, !value.isEmpty {
            title = value
        }
        if let url = webView.url?.absoluteString {
            urlString = url
            onVisited?(self, title, url)
        }
        rescanMedia()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        isLoading = false
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        isLoading = false
    }
}

extension BrowserTab: WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url {
            webView.load(URLRequest(url: url))
        }
        return nil
    }
}

final class ScriptMessageProxy: NSObject, WKScriptMessageHandler {
    weak var tab: BrowserTab?

    init(tab: BrowserTab) {
        self.tab = tab
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        tab?.handleMessage(message)
    }
}

// MARK: - 浏览器状态

final class BrowserModel: ObservableObject {
    @Published var tabs: [BrowserTab] = []
    @Published var selectedID: UUID?
    @Published var currentURL: String = ""
    @Published var currentTitle: String = ""
    @Published var bookmarks: [Bookmark] = []
    @Published var history: [HistoryEntry] = []

    private let bookmarksKey = "browser.bookmarks"
    private let historyKey = "browser.history"
    private var tabObservers: [UUID: AnyCancellable] = [:]

    init() {
        load()
    }

    var selectedTab: BrowserTab? {
        tabs.first { $0.id == selectedID }
    }

    @discardableResult
    func newTab(isPrivate: Bool, url: URL? = nil) -> BrowserTab {
        let tab = BrowserTab(isPrivate: isPrivate)
        tab.onVisited = { [weak self] tab, title, urlString in
            guard let self else { return }
            if !tab.isPrivate {
                self.recordVisit(title: title, url: urlString)
            }
            if tab.id == self.selectedID {
                self.currentURL = urlString
                self.currentTitle = title
            }
        }
        tabObservers[tab.id] = tab.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        tabs.append(tab)
        select(tab)
        if let url {
            tab.load(url)
        }
        return tab
    }

    func select(_ tab: BrowserTab) {
        selectedID = tab.id
        currentURL = tab.urlString
        currentTitle = tab.title
    }

    func close(_ tab: BrowserTab) {
        tabObservers[tab.id] = nil
        tabs.removeAll { $0.id == tab.id }
        if selectedID == tab.id {
            if let next = tabs.last {
                select(next)
            } else {
                selectedID = nil
                currentURL = ""
                currentTitle = ""
            }
        }
    }

    // MARK: 书签

    func isBookmarked(_ urlString: String) -> Bool {
        bookmarks.contains { $0.url == urlString }
    }

    func toggleBookmark(title: String, urlString: String) {
        if let existing = bookmarks.first(where: { $0.url == urlString }) {
            bookmarks.removeAll { $0.id == existing.id }
        } else {
            bookmarks.insert(Bookmark(title: title.isEmpty ? urlString : title, url: urlString), at: 0)
        }
        persist()
    }

    func removeBookmark(_ bookmark: Bookmark) {
        bookmarks.removeAll { $0.id == bookmark.id }
        persist()
    }

    // MARK: 历史

    func recordVisit(title: String, url: String) {
        guard !url.isEmpty, !url.hasPrefix("about:") else { return }
        if history.first?.url == url { return }
        history.insert(HistoryEntry(title: title.isEmpty ? url : title, url: url), at: 0)
        if history.count > 300 {
            history.removeLast(history.count - 300)
        }
        persist()
    }

    func clearHistory() {
        history.removeAll()
        persist()
    }

    // MARK: 持久化

    private func load() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: bookmarksKey),
           let decoded = try? JSONDecoder().decode([Bookmark].self, from: data) {
            bookmarks = decoded
        }
        if let data = defaults.data(forKey: historyKey),
           let decoded = try? JSONDecoder().decode([HistoryEntry].self, from: data) {
            history = decoded
        }
    }

    private func persist() {
        let defaults = UserDefaults.standard
        if let data = try? JSONEncoder().encode(bookmarks) {
            defaults.set(data, forKey: bookmarksKey)
        }
        if let data = try? JSONEncoder().encode(history) {
            defaults.set(data, forKey: historyKey)
        }
    }
}

// MARK: - WKWebView 承载

struct WebViewContainer: UIViewRepresentable {
    let tab: BrowserTab

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .clear
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        let webView = tab.webView
        guard webView.superview !== uiView else { return }
        webView.removeFromSuperview()
        webView.translatesAutoresizingMaskIntoConstraints = false
        uiView.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: uiView.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: uiView.trailingAnchor),
            webView.topAnchor.constraint(equalTo: uiView.topAnchor),
            webView.bottomAnchor.constraint(equalTo: uiView.bottomAnchor)
        ])
    }
}

// MARK: - 浏览器主界面

struct BrowserView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager

    @StateObject private var model = BrowserModel()

    @State private var addressText = ""
    @State private var showTabs = false
    @State private var showMedia = false
    @State private var showBookmarks = false
    @State private var showHistory = false
    @State private var message: String?
    @State private var isProbingPage = false

    var body: some View {
        VStack(spacing: 0) {
            addressBar
            if let tab = model.selectedTab, tab.isLoading {
                ProgressView(value: max(tab.progress, 0.05))
                    .progressViewStyle(.linear)
                    .scaleEffect(x: 1, y: 0.6, anchor: .center)
            }
            ZStack {
                ForEach(model.tabs) { tab in
                    WebViewContainer(tab: tab)
                        .opacity(tab.id == model.selectedID ? 1 : 0)
                        .allowsHitTesting(tab.id == model.selectedID)
                }
                if model.tabs.isEmpty {
                    EmptyStateView(icon: "safari", title: "新建一个标签页开始浏览", message: "支持标签页、书签、历史记录与无痕模式")
                }
                if let tab = model.selectedTab, tab.id == model.selectedID, !tab.foundMedia.isEmpty {
                    VStack {
                        Spacer()
                        Button {
                            showMedia = true
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.down.circle.fill")
                                Text("发现 \(tab.foundMedia.count) 个视频，点击下载")
                                    .font(.footnote.weight(.semibold))
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(.regularMaterial, in: Capsule())
                            .overlay(Capsule().stroke(Color.accentColor.opacity(0.35), lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                        .padding(.bottom, 14)
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            bottomBar
        }
        .onAppear {
            if model.tabs.isEmpty {
                let tab = model.newTab(isPrivate: false)
                tab.load(URL(string: "https://www.bing.com")!)
            }
        }
        .onChange(of: model.currentURL) { _, newValue in
            addressText = newValue
        }
        .sheet(isPresented: $showTabs) {
            tabsSheet
        }
        .sheet(isPresented: $showMedia, onDismiss: nil) {
            mediaSheet
        }
        .onChange(of: showMedia) { _, newValue in
            if newValue { fillMediaIfNeeded() }
        }
        .sheet(isPresented: $showBookmarks) {
            bookmarksSheet
        }
        .sheet(isPresented: $showHistory) {
            historySheet
        }
        .alert("提示", isPresented: Binding(
            get: { message != nil },
            set: { if !$0 { message = nil } }
        )) {
            Button("好", role: .cancel) { message = nil }
        } message: {
            Text(message ?? "")
        }
    }

    // MARK: 地址栏

    private var addressBar: some View {
        HStack(spacing: 8) {
            Button {
                model.selectedTab?.reload()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 15))
            }
            .disabled(model.selectedTab == nil)

            HStack(spacing: 6) {
                Image(systemName: model.selectedTab?.isPrivate == true ? "eyeglasses" : "globe")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)

                TextField("搜索或输入网址", text: $addressText)
                    .textFieldStyle(.plain)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .onSubmit { navigate() }

                if !addressText.isEmpty {
                    Button {
                        addressText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            Button {
                model.selectedTab?.rescanMedia()
                showMedia = true
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "arrow.down.to.line")
                        .font(.system(size: 15))
                    if let count = model.selectedTab?.foundMedia.count, count > 0 {
                        Text("\(count)")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(3)
                            .background(Color.accentColor, in: Circle())
                            .offset(x: 8, y: -8)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var bottomBar: some View {
        HStack {
            Button {
                model.selectedTab?.goBack()
            } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(model.selectedTab?.canGoBack != true)

            Spacer()

            Button {
                model.selectedTab?.goForward()
            } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(model.selectedTab?.canGoForward != true)

            Spacer()

            Button {
                let tab = model.newTab(isPrivate: true)
                tab.load(URL(string: "https://www.bing.com")!)
            } label: {
                Image(systemName: "eyeglasses")
            }

            Spacer()

            Button {
                showTabs = true
            } label: {
                ZStack {
                    Image(systemName: "square.on.square")
                    Text("\(model.tabs.count)")
                        .font(.system(size: 10, weight: .bold))
                        .offset(y: -1)
                }
            }

            Spacer()

            Menu {
                Button {
                    guard let tab = model.selectedTab else { return }
                    model.toggleBookmark(title: tab.title, urlString: tab.urlString)
                } label: {
                    Label(
                        model.isBookmarked(model.currentURL) ? "取消书签" : "加入书签",
                        systemImage: model.isBookmarked(model.currentURL) ? "bookmark.slash" : "bookmark"
                    )
                }
                Button {
                    showBookmarks = true
                } label: {
                    Label("书签列表", systemImage: "book")
                }
                Button {
                    showHistory = true
                } label: {
                    Label("历史记录", systemImage: "clock.arrow.circlepath")
                }
                Divider()
                Button {
                    captureLongScreenshot()
                } label: {
                    Label("整页长截图", systemImage: "text.viewfinder")
                }
                Button {
                    if let tab = model.selectedTab, let url = tab.webView.url {
                        UIPasteboard.general.string = url.absoluteString
                        message = "链接已复制"
                    }
                } label: {
                    Label("复制链接", systemImage: "doc.on.doc")
                }
                Divider()
                Button(role: .destructive) {
                    if let tab = model.selectedTab { model.close(tab) }
                } label: {
                    Label("关闭当前标签页", systemImage: "xmark.square")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
        }
        .font(.system(size: 18))
        .padding(.horizontal, 26)
        .padding(.vertical, 10)
        .background(.bar)
    }

    // MARK: 弹窗内容

    private var tabsSheet: some View {
        NavigationStack {
            List {
                ForEach(model.tabs) { tab in
                    Button {
                        model.select(tab)
                        showTabs = false
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: tab.isPrivate ? "eyeglasses" : "globe")
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(tab.title)
                                    .font(.subheadline)
                                    .lineLimit(1)
                                Text(tab.urlString)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if tab.id == model.selectedID {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                            }
                        }
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            model.close(tab)
                        } label: {
                            Label("关闭", systemImage: "xmark")
                        }
                    }
                }
            }
            .navigationTitle("标签页")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { showTabs = false }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        _ = model.newTab(isPrivate: false)
                        showTabs = false
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func fillMediaIfNeeded() {
        guard let tab = model.selectedTab, tab.foundMedia.isEmpty, !isProbingPage else { return }
        guard let url = URL(string: model.currentURL), let scheme = url.scheme?.lowercased(), scheme.hasPrefix("http") else { return }
        isProbingPage = true
        Task {
            let found = (try? await MediaProbe.probe(url)) ?? []
            await MainActor.run {
                isProbingPage = false
                if tab.foundMedia.isEmpty, !found.isEmpty {
                    tab.foundMedia = found
                }
            }
        }
    }

    private var mediaSheet: some View {
        NavigationStack {
            List {
                if let items = model.selectedTab?.foundMedia, !items.isEmpty {
                    ForEach(items) { media in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(media.title)
                                .font(.subheadline)
                                .lineLimit(1)
                            Text(media.url.absoluteString)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                            HStack {
                                Text(media.isStream ? "HLS 流" : media.kind.title)
                                    .font(.caption2)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.secondary.opacity(0.15), in: Capsule())
                                Spacer()
                                Button {
                                    downloads.enqueue(
                                        url: media.url,
                                        title: media.title,
                                        folder: "下载"
                                    )
                                    message = "已加入下载队列"
                                } label: {
                                    Label("下载", systemImage: "arrow.down.circle")
                                        .font(.caption)
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                } else {
                    EmptyStateView(
                        icon: "antenna.radiowaves.left.and.right",
                        title: "还没检测到媒体",
                        message: "在网页里点击播放视频，稍等几秒再看这里"
                    )
                }
            }
            .navigationTitle("页面媒体")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showMedia = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var bookmarksSheet: some View {
        NavigationStack {
            List {
                if model.bookmarks.isEmpty {
                    EmptyStateView(icon: "bookmark", title: "还没有书签")
                }
                ForEach(model.bookmarks) { bookmark in
                    Button {
                        _ = model.newTab(isPrivate: false, url: URL(string: bookmark.url))
                        showBookmarks = false
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(bookmark.title)
                                .font(.subheadline)
                                .lineLimit(1)
                            Text(bookmark.url)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            model.removeBookmark(bookmark)
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                }
            }
            .navigationTitle("书签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showBookmarks = false }
                }
            }
        }
    }

    private var historySheet: some View {
        NavigationStack {
            List {
                if model.history.isEmpty {
                    EmptyStateView(icon: "clock", title: "没有历史记录")
                }
                ForEach(model.history) { entry in
                    Button {
                        _ = model.newTab(isPrivate: false, url: URL(string: entry.url))
                        showHistory = false
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.title)
                                .font(.subheadline)
                                .lineLimit(1)
                            Text(entry.url)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
            }
            .navigationTitle("历史记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("清空", role: .destructive) { model.clearHistory() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showHistory = false }
                }
            }
        }
    }

    // MARK: 动作

    private func navigate() {
        let text = addressText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let target: URL?
        if let url = MediaProbe.normalizedURL(from: text), text.contains(".") && !text.contains(" ") {
            target = url
        } else {
            target = settings.searchEngine.searchURL(for: text)
        }
        guard let target else { return }
        if let tab = model.selectedTab {
            tab.load(target)
        } else {
            model.newTab(isPrivate: false, url: target)
        }
    }

    private func captureLongScreenshot() {
        guard let tab = model.selectedTab else { return }
        tab.captureLongScreenshot { image in
            guard let image else {
                message = "截图失败，请等页面加载完成再试"
                return
            }
            try? library.createFolder(named: "截图", in: "")
            do {
                _ = try library.addImage(
                    image,
                    name: "网页截图-\(Int(Date().timeIntervalSince1970)).jpg",
                    folder: "截图"
                )
                message = "长截图已保存到 资料库/截图"
            } catch {
                message = error.localizedDescription
            }
        }
    }
}
