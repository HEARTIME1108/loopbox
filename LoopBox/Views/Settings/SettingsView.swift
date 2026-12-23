import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var vault: VaultManager
    @EnvironmentObject private var library: LibraryStore

    @State private var showPasscodeSetup = false
    @State private var showVault = false
    @State private var showClearHistoryConfirm = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                browserSection
                librarySection
                playbackSection
                vaultSection
                storageSection
                aboutSection
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showPasscodeSetup) {
                PasscodeSetupView { code in
                    if vault.setPasscode(code) {
                        message = "密码已设置"
                    } else {
                        message = "设置失败，请重试"
                    }
                    showPasscodeSetup = false
                } onCancel: {
                    showPasscodeSetup = false
                }
            }
            .sheet(isPresented: $showVault) {
                VaultView()
            }
            .confirmationDialog("清空浏览历史？", isPresented: $showClearHistoryConfirm, titleVisibility: .visible) {
                Button("清空", role: .destructive) {
                    UserDefaults.standard.removeObject(forKey: "browser.history")
                    message = "历史记录已清空"
                }
                Button("取消", role: .cancel) {}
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
    }

    // MARK: - 分区

    private var browserSection: some View {
        Section {
            Picker("搜索引擎", selection: $settings.searchEngine) {
                ForEach(SearchEngine.allCases) { engine in
                    Text(engine.title).tag(engine)
                }
            }
            Button("清空浏览历史") {
                showClearHistoryConfirm = true
            }
            .foregroundStyle(.red)
        } header: {
            Text("浏览器")
        } footer: {
            Text("无痕标签页不会写入浏览历史，站点数据也不会持久化保存。")
        }
    }

    private var librarySection: some View {
        Section {
            Picker("默认排序", selection: $settings.librarySort) {
                ForEach(LibrarySort.allCases) { sort in
                    Text(sort.title).tag(sort)
                }
            }
            Toggle("网格视图", isOn: $settings.gridLayout)
        } header: {
            Text("资料库")
        }
    }

    private var playbackSection: some View {
        Section {
            Toggle("循环播放", isOn: $settings.loopPlayback)
            Toggle("自动续播", isOn: $settings.resumePlayback)
        } header: {
            Text("播放")
        } footer: {
            Text("自动续播会记住上次看到的位置，下次打开继续播放。")
        }
    }

    private var vaultSection: some View {
        Section {
            if vault.hasPasscode {
                Button("修改密码") {
                    showPasscodeSetup = true
                }
                Button("关闭密码保护", role: .destructive) {
                    vault.removePasscode()
                    settings.lockOnLaunch = false
                    message = "密码保护已关闭"
                }
            } else {
                Button("设置私密空间密码") {
                    showPasscodeSetup = true
                }
            }

            Toggle("启动时锁定 App", isOn: $settings.lockOnLaunch)
                .disabled(!vault.hasPasscode)

            Toggle("在资料库隐藏入口", isOn: $settings.hideVaultEntry)

            Button("进入私密空间") {
                if vault.hasPasscode {
                    showVault = true
                } else {
                    showPasscodeSetup = true
                }
            }
        } header: {
            Text("私密空间")
        } footer: {
            Text(vault.biometricAvailable
                 ? "已检测到 Face ID / Touch ID，可在解锁时使用。"
                 : "当前设备未启用生物识别，或尚未在系统中录入。")
        }
    }

    private var storageSection: some View {
        Section {
            HStack {
                Text("已占用空间")
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: library.totalBytes, countStyle: .file))
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text("文件数量")
                Spacer()
                Text("\(library.items.count)")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text("私密文件")
                Spacer()
                Text("\(library.privateItems.count)")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("存储")
        } footer: {
            Text("所有文件都保存在本机 App 沙盒内，卸载 App 会一并删除。")
        }
    }

    private var aboutSection: some View {
        Section {
            HStack {
                Text("版本")
                Spacer()
                Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text("账号")
                Spacer()
                Text("无需登录")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text("广告")
                Spacer()
                Text("无")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("关于 LoopBox")
        } footer: {
            Text("LoopBox 把从链接保存、离线播放、私密浏览、本地资料库、私密空间和 Wi-Fi 传输放在一个 App 里。请只下载你有权保存的内容。")
        }
    }
}
