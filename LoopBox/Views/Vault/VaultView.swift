import SwiftUI

struct VaultView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var vault: VaultManager
    @EnvironmentObject private var library: LibraryStore

    @State private var setupMode = false
    @State private var playingItem: MediaItem?
    @State private var previewItem: MediaItem?
    @State private var deleteTarget: MediaItem?
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("私密空间")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("完成") { dismiss() }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        if vault.hasPasscode && vault.isUnlocked {
                            Button {
                                vault.lock()
                            } label: {
                                Image(systemName: "lock.fill")
                            }
                        }
                    }
                }
        }
        .fullScreenCover(item: $playingItem) { item in
            PlayerView(item: item)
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
        .onDisappear {
            if vault.hasPasscode, playingItem == nil, previewItem == nil {
                vault.lock()
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if !vault.hasPasscode {
            setupPrompt
        } else if !vault.isUnlocked {
            PasscodeView(
                title: "解锁私密空间",
                subtitle: "输入密码访问私密文件",
                verify: { vault.verifyAndUnlock($0) },
                onSuccess: { _ in },
                biometricTitle: vault.biometricAvailable ? "使用 Face ID 解锁" : nil,
                biometricAction: {
                    Task { _ = await vault.unlockWithBiometrics() }
                }
            )
        } else {
            vaultGrid
        }
    }

    private var setupPrompt: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 44))
                .foregroundStyle(.tint)
            Text("保护你的私密文件")
                .font(.headline)
            Text("设置一个密码，之后可以把敏感的视频、图片和文档移入这里，并支持 Face ID 解锁。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Button {
                setupMode = true
            } label: {
                Text("设置密码")
                    .frame(maxWidth: 220)
            }
            .buttonStyle(.borderedProminent)
            Spacer()
        }
        .sheet(isPresented: $setupMode) {
            PasscodeSetupView { code in
                if !vault.setPasscode(code) {
                    errorMessage = "设置失败，请重试"
                }
                setupMode = false
            } onCancel: {
                setupMode = false
            }
        }
    }

    private var vaultGrid: some View {
        ScrollView {
            if library.privateItems.isEmpty {
                EmptyStateView(
                    icon: "lock.open",
                    title: "私密空间是空的",
                    message: "在资料库里长按任意文件，选择「移入私密空间」"
                )
                .padding(.top, 40)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 12)], spacing: 14) {
                    ForEach(library.privateItems) { item in
                        Button {
                            if item.kind.isPlayable {
                                playingItem = item
                            } else {
                                previewItem = item
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                MediaThumbnail(item: item)
                                    .aspectRatio(1, contentMode: .fit)
                                Text(item.name)
                                    .font(.caption)
                                    .lineLimit(1)
                                Text(item.sizeText)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button {
                                if item.kind.isPlayable {
                                    playingItem = item
                                } else {
                                    previewItem = item
                                }
                            } label: {
                                Label(item.kind.isPlayable ? "播放" : "预览", systemImage: "play.fill")
                            }
                            Button {
                                do {
                                    try library.moveOutOfVault(item)
                                } catch {
                                    errorMessage = error.localizedDescription
                                }
                            } label: {
                                Label("移出私密空间", systemImage: "lock.open")
                            }
                            Button(role: .destructive) {
                                deleteTarget = item
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
                .padding(16)
            }
        }
    }
}
