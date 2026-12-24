import SwiftUI
import AVFoundation

@main
struct LoopBoxApp: App {
    @StateObject private var settings = AppSettings.shared
    @StateObject private var library = LibraryStore.shared
    @StateObject private var vault = VaultManager.shared
    @StateObject private var downloads = DownloadManager.shared

    init() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: [])
        try? session.setActive(true)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(settings)
                .environmentObject(library)
                .environmentObject(vault)
                .environmentObject(downloads)
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var vault: VaultManager
    @EnvironmentObject private var downloads: DownloadManager
    @Environment(\.scenePhase) private var scenePhase

    @State private var selection: Int = 0
    @State private var isLocked = false

    var body: some View {
        TabView(selection: $selection) {
            LibraryView()
                .tabItem { Label("资料库", systemImage: "square.grid.2x2.fill") }
                .tag(0)

            BrowserView()
                .tabItem { Label("浏览器", systemImage: "safari.fill") }
                .tag(1)

            DownloadView()
                .tabItem { Label("下载", systemImage: "arrow.down.circle.fill") }
                .tag(2)

            TransferView()
                .tabItem { Label("传输", systemImage: "wifi") }
                .tag(3)

            SettingsView()
                .tabItem { Label("设置", systemImage: "gearshape.fill") }
                .tag(4)
        }
        .overlay {
            if isLocked {
                ZStack {
                    Rectangle()
                        .fill(.regularMaterial)
                        .ignoresSafeArea()
                    PasscodeView(
                        title: "解锁 LoopBox",
                        subtitle: "输入密码继续",
                        verify: { vault.verify($0) },
                        onSuccess: { _ in
                            vault.unlock()
                            isLocked = false
                        }
                    )
                }
            }
        }
        .overlay(alignment: .bottom) {
            if !isLocked, let transfer = downloads.transfers.first(where: { $0.state.isActive }) {
                DownloadBanner(transfer: transfer) {
                    selection = 2
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 64)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.22), value: downloads.activeCount)
        .onAppear {
            isLocked = settings.lockOnLaunch && vault.hasPasscode
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background, settings.lockOnLaunch, vault.hasPasscode {
                isLocked = true
                vault.lock()
            }
        }
    }
}

/// 全局下载提示条：只要有任务在跑，任何页面都能看到进度与网速
private struct DownloadBanner: View {
    let transfer: TransferItem
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 4) {
                    Text(transfer.title)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    ProgressView(value: max(transfer.progress, 0.02))
                        .progressViewStyle(.linear)
                }
                Text(transfer.speedText.isEmpty ? transfer.percentText : transfer.speedText)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, alignment: .trailing)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color.secondary.opacity(0.18), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
        }
        .buttonStyle(.plain)
    }
}
