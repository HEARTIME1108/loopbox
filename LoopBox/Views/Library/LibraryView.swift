import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @State private var path: [String] = []

    var body: some View {
        NavigationStack(path: $path) {
            LibraryFolderView(folder: "")
                .navigationDestination(for: String.self) { folder in
                    LibraryFolderView(folder: folder)
                }
        }
    }
}

struct LibraryFolderView: View {
    let folder: String

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var vault: VaultManager

    @State private var searchText = ""
    @State private var showFavoritesOnly = false

    @State private var showImporter = false
    @State private var showPhotoPicker = false
    @State private var photoSelection: [PhotosPickerItem] = []

    @State private var showNewFolderAlert = false
    @State private var newFolderName = ""

    @State private var showVault = false
    @State private var playingItem: MediaItem?
    @State private var previewItem: MediaItem?
    @State private var shareURL: URL?
    @State private var isExporting = false
    @State private var noticeMessage: String?

    @State private var renameTarget: MediaItem?
    @State private var renameText = ""
    @State private var moveTarget: MediaItem?
    @State private var deleteTarget: MediaItem?
    @State private var errorMessage: String?

    private var subfolders: [String] { library.subfolders(of: folder) }

    private var visibleItems: [MediaItem] {
        if showFavoritesOnly { return library.favoriteItems }
        if !searchText.isEmpty { return library.search(searchText) }
        return library.items(in: folder)
    }

    private var title: String {
        if showFavoritesOnly { return "收藏" }
        if !searchText.isEmpty { return "搜索" }
        return folder.isEmpty ? "资料库" : (folder as NSString).lastPathComponent
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if !subfolders.isEmpty && searchText.isEmpty && !showFavoritesOnly {
                    folderSection
                }

                if visibleItems.isEmpty {
                    EmptyStateView(
                        icon: "tray",
                        title: searchText.isEmpty ? "这里还没有文件" : "没有匹配的结果",
                        message: searchText.isEmpty
                            ? "从链接下载、导入文件，或在浏览器里保存视频"
                            : "换个关键词再试试"
                    )
                } else if settings.gridLayout {
                    gridSection
                } else {
                    listSection
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索文件")
        .toolbar { toolbarContent }
        .photosPicker(
            isPresented: $showPhotoPicker,
            selection: $photoSelection,
            maxSelectionCount: 20,
            matching: .any(of: [.images, .videos])
        )
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            handleImport(result)
        }
        .onChange(of: photoSelection) { _, newValue in
            guard !newValue.isEmpty else { return }
            Task { await importPhotos(newValue) }
        }
        .sheet(isPresented: $showVault) {
            VaultView()
        }
        .fullScreenCover(item: $playingItem) { item in
            PlayerView(item: item, onClose: {
                playingItem = nil
            })
        }
        .sheet(item: $previewItem) { item in
            NavigationStack {
                QuickLookPreview(url: item.url)
                    .ignoresSafeArea()
                    .navigationTitle(item.name)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("完成") { previewItem = nil }
                        }
                    }
            }
        }
        .sheet(isPresented: Binding(
            get: { shareURL != nil },
            set: { if !$0 { shareURL = nil } }
        )) {
            if let shareURL {
                ShareSheet(items: [shareURL])
            }
        }
        .alert("新建文件夹", isPresented: $showNewFolderAlert) {
            TextField("文件夹名称", text: $newFolderName)
            Button("取消", role: .cancel) { newFolderName = "" }
            Button("创建") { createFolder() }
        }
        .alert("重命名", isPresented: Binding(
            get: { renameTarget != nil },
            set: { if !$0 { renameTarget = nil } }
        )) {
            TextField("新名称", text: $renameText)
            Button("取消", role: .cancel) { renameTarget = nil }
            Button("保存") { commitRename() }
        }
        .confirmationDialog("移动到文件夹", isPresented: Binding(
            get: { moveTarget != nil },
            set: { if !$0 { moveTarget = nil } }
        ), titleVisibility: .visible) {
            Button("资料库根目录") { move(to: "") }
            ForEach(library.folders.sorted(), id: \.self) { target in
                Button(target) { move(to: target) }
            }
            Button("取消", role: .cancel) { moveTarget = nil }
        }
        .confirmationDialog("确定删除？", isPresented: Binding(
            get: { deleteTarget != nil },
            set: { if !$0 { deleteTarget = nil } }
        ), titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let item = deleteTarget { library.delete(item) }
                deleteTarget = nil
            }
            Button("取消", role: .cancel) { deleteTarget = nil }
        } message: {
            Text("删除后无法恢复。")
        }
        .alert("出错了", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .alert("完成", isPresented: Binding(
            get: { noticeMessage != nil },
            set: { if !$0 { noticeMessage = nil } }
        )) {
            Button("好", role: .cancel) { noticeMessage = nil }
        } message: {
            Text(noticeMessage ?? "")
        }
        .overlay {
            if isExporting {
                ZStack {
                    Color.black.opacity(0.25).ignoresSafeArea()
                    ProgressView("正在导出视频…")
                        .padding(20)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
            }
        }
    }

    // MARK: - 子视图

    @ViewBuilder
    private var folderSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("文件夹")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)

            ForEach(subfolders, id: \.self) { name in
                NavigationLink(value: childPath(name)) {
                    HStack(spacing: 12) {
                        Image(systemName: "folder.fill")
                            .foregroundStyle(.tint)
                            .font(.system(size: 18))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name)
                                .font(.subheadline.weight(.medium))
                            Text("\(library.itemCount(in: childPath(name))) 个文件")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 12)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button(role: .destructive) {
                        library.deleteFolder(childPath(name))
                    } label: {
                        Label("删除文件夹", systemImage: "trash")
                    }
                }
            }
        }
    }

    private var gridSection: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 12)], spacing: 14) {
            ForEach(visibleItems) { item in
                Button {
                    open(item)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        MediaThumbnail(item: item)
                            .aspectRatio(1, contentMode: .fit)
                            .overlay(alignment: .bottomLeading) {
                                kindBadge(item)
                                    .padding(6)
                            }
                            .overlay(alignment: .topTrailing) {
                                if item.isFavorite {
                                    Image(systemName: "star.fill")
                                        .font(.caption)
                                        .foregroundStyle(.yellow)
                                        .padding(6)
                                }
                            }
                        Text(item.name)
                            .font(.caption)
                            .lineLimit(1)
                        Text(item.sizeText)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .contextMenu { contextMenu(for: item) }
            }
        }
    }

    private var listSection: some View {
        VStack(spacing: 0) {
            ForEach(visibleItems) { item in
                Button {
                    open(item)
                } label: {
                    HStack(spacing: 12) {
                        MediaThumbnail(item: item, cornerRadius: 8, maxPixel: 160)
                            .frame(width: 52, height: 52)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.name)
                                .font(.subheadline)
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                Text(item.kind.title)
                                Text("·")
                                Text(item.sizeText)
                                if item.progress > 1 {
                                    Text("·")
                                    Text("已看 \(Int(item.progressRatio * 100))%")
                                }
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if item.isFavorite {
                            Image(systemName: "star.fill")
                                .font(.caption)
                                .foregroundStyle(.yellow)
                        }
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 8)
                }
                .buttonStyle(.plain)
                .contextMenu { contextMenu(for: item) }
                Divider()
            }
        }
    }

    private func kindBadge(_ item: MediaItem) -> some View {
        Text(item.kind.title)
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(.ultraThinMaterial, in: Capsule())
    }

    @ViewBuilder
    private func contextMenu(for item: MediaItem) -> some View {
        Button {
            open(item)
        } label: {
            Label(item.kind.isPlayable ? "播放" : "预览", systemImage: item.kind.isPlayable ? "play.fill" : "eye")
        }
        Button {
            withAnimation { library.toggleFavorite(item) }
        } label: {
            Label(item.isFavorite ? "取消收藏" : "收藏", systemImage: item.isFavorite ? "star.slash" : "star")
        }
        Button {
            renameText = (item.name as NSString).deletingPathExtension
            renameTarget = item
        } label: {
            Label("重命名", systemImage: "pencil")
        }
        Button {
            moveTarget = item
        } label: {
            Label("移动到", systemImage: "folder")
        }
        Button {
            export(item) { shareURL = $0 }
        } label: {
            Label("分享", systemImage: "square.and.arrow.up")
        }
        Button {
            export(item) { ShareSheetPresenter.presentSavingToFiles($0) }
        } label: {
            Label("保存到文件", systemImage: "folder")
        }
        if item.kind == .video || item.kind == .image {
            Button {
                saveToPhotos(item)
            } label: {
                Label("保存到相册", systemImage: "photo.on.rectangle.angled")
            }
        }
        Button {
            moveToVault(item)
        } label: {
            Label("移入私密空间", systemImage: "lock.fill")
        }
        Divider()
        Button(role: .destructive) {
            deleteTarget = item
        } label: {
            Label("删除", systemImage: "trash")
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            if !settings.hideVaultEntry {
                Button {
                    showVault = true
                } label: {
                    Image(systemName: "lock.shield")
                }
            }
        }

        ToolbarItem(placement: .topBarTrailing) {
            Button {
                withAnimation { settings.gridLayout.toggle() }
            } label: {
                Image(systemName: settings.gridLayout ? "list.bullet" : "square.grid.2x2")
            }
        }

        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button {
                    showNewFolderAlert = true
                } label: {
                    Label("新建文件夹", systemImage: "folder.badge.plus")
                }
                Button {
                    showImporter = true
                } label: {
                    Label("从文件导入", systemImage: "doc.badge.plus")
                }
                Button {
                    showPhotoPicker = true
                } label: {
                    Label("从相册导入", systemImage: "photo.badge.plus")
                }
                Divider()
                Button {
                    withAnimation { showFavoritesOnly.toggle() }
                } label: {
                    Label(showFavoritesOnly ? "显示全部" : "只看收藏", systemImage: "star")
                }
                Menu {
                    ForEach(LibrarySort.allCases) { sort in
                        Button {
                            settings.librarySort = sort
                        } label: {
                            Text(sort.title)
                        }
                    }
                } label: {
                    Label("排序：\(settings.librarySort.title)", systemImage: "arrow.up.arrow.down")
                }
                Divider()
                Button {
                    showVault = true
                } label: {
                    Label("私密空间", systemImage: "lock.shield")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
        }
    }

    // MARK: - 动作

    private func childPath(_ name: String) -> String {
        folder.isEmpty ? name : folder + "/" + name
    }

    private func open(_ item: MediaItem) {
        if item.kind.isPlayable {
            playingItem = item
        } else {
            previewItem = item
        }
    }

    private func createFolder() {
        let name = newFolderName
        newFolderName = ""
        do {
            try library.createFolder(named: name, in: folder)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func commitRename() {
        guard let item = renameTarget else { return }
        let text = renameText
        renameTarget = nil
        do {
            try library.rename(item, to: text)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func move(to target: String) {
        guard let item = moveTarget else { return }
        moveTarget = nil
        do {
            try library.move(item, toFolder: target)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func moveToVault(_ item: MediaItem) {
        do {
            try library.moveToVault(item)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func export(_ item: MediaItem, completion: @escaping (URL) -> Void) {
        guard !isExporting else { return }
        isExporting = true
        Task {
            do {
                let url = try await MediaExporter.fileURL(for: item)
                await MainActor.run {
                    isExporting = false
                    completion(url)
                }
            } catch {
                await MainActor.run {
                    isExporting = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func saveToPhotos(_ item: MediaItem) {
        guard !isExporting else { return }
        isExporting = true
        Task {
            do {
                try await MediaExporter.saveToPhotos(item)
                await MainActor.run {
                    isExporting = false
                    noticeMessage = "已保存到系统相册"
                }
            } catch {
                await MainActor.run {
                    isExporting = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    try library.addFile(from: url, name: url.lastPathComponent, folder: folder)
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        case .failure(let error):
            errorMessage = error.localizedDescription
        }
    }

    private func importPhotos(_ selection: [PhotosPickerItem]) async {
        for pickerItem in selection {
            guard let data = try? await pickerItem.loadTransferable(type: Data.self) else { continue }
            let ext = pickerItem.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
            let stamp = Int(Date().timeIntervalSince1970)
            let name = "相册-\(stamp)-\(UUID().uuidString.prefix(4)).\(ext)"
            do {
                _ = try library.addData(data, name: name, folder: folder)
            } catch {
                await MainActor.run { errorMessage = error.localizedDescription }
            }
        }
        await MainActor.run { photoSelection = [] }
    }
}
