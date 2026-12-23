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
