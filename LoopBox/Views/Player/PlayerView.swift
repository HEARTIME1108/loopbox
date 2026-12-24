import SwiftUI
import AVKit
import AVFoundation

struct PlayerView: View {
    let item: MediaItem
    var onClose: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var settings: AppSettings

    @StateObject private var model = PlayerModel()
    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    @State private var isExporting = false
    @State private var exportMessage: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            PlayerSurface(player: model.player) { controller in
                model.attachPiP(controller)
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)

            if let error = model.errorMessage {
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.largeTitle)
                    Text(error)
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                }
                .foregroundStyle(.white)
                .padding()
            }

            // 点空白处显示 / 隐藏控制条。放在控制条下层，避免吃掉按钮的点击
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        controlsVisible.toggle()
                    }
                    if controlsVisible { scheduleAutoHide() }
                }

            if controlsVisible {
                controls
                    .transition(.opacity)
            }

            // 常驻退出按钮：控制条自动隐藏时也一直显示，保证任何时候都能返回
            if !controlsVisible {
                VStack {
                    HStack {
                        Button(action: close) {
                            HStack(spacing: 4) {
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 14, weight: .bold))
                                Text("返回")
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .frame(height: 36)
                            .background(.white.opacity(0.18), in: Capsule())
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        Spacer()
                    }
                    Spacer()
                }
                .padding(.leading, 14)
                .padding(.top, 6)
                .transition(.opacity)
            }
        }
        .statusBarHidden()
        .simultaneousGesture(
            DragGesture(minimumDistance: 40)
                .onEnded { value in
                    if value.translation.height > 120 && abs(value.translation.width) < 90 {
                        close()
                    }
                }
        )
        .onAppear {
            model.loop = settings.loopPlayback
            model.onProgress = { seconds in
                library.updateProgress(item, seconds: seconds)
            }
            model.onDuration = { seconds in
                library.updateDuration(item, seconds: seconds)
            }
            model.onEnd = {
                if settings.loopPlayback {
                    model.replay()
                } else {
                    controlsVisible = true
                }
            }
            let start = settings.resumePlayback ? item.progress : 0
            model.load(url: item.url, startAt: start)
            scheduleAutoHide()
        }
        .onDisappear {
            model.saveProgress()
            hideTask?.cancel()
        }
        .alert("提示", isPresented: Binding(
            get: { exportMessage != nil },
            set: { if !$0 { exportMessage = nil } }
        )) {
            Button("好", role: .cancel) { exportMessage = nil }
        } message: {
            Text(exportMessage ?? "")
        }
    }

    private var controls: some View {
        VStack {
            topBar
            Spacer()
            centerButtons
            Spacer()
            bottomBar
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            LinearGradient(
                colors: [.black.opacity(0.55), .clear, .clear, .black.opacity(0.65)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)
        )
        .foregroundStyle(.white)
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button(action: close) {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.down")
                        .font(.headline)
                    Text("完成")
                        .font(.subheadline.weight(.semibold))
                }
                .frame(minWidth: 76, minHeight: 44)
                .contentShape(Rectangle())
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(item.sizeText)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.6))
            }

            Spacer()

            if isExporting {
                ProgressView()
                    .tint(.white)
            }

            Button {
                library.toggleFavorite(item)
            } label: {
                Image(systemName: library.item(with: item.id)?.isFavorite == true ? "star.fill" : "star")
                    .foregroundStyle(library.item(with: item.id)?.isFavorite == true ? .yellow : .white)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
        }
    }

    private func iconButton(_ name: String, size: CGFloat = 18, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: size))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var centerButtons: some View {
        HStack(spacing: 44) {
            Button {
                model.seek(by: -10)
                scheduleAutoHide()
            } label: {
                Image(systemName: "gobackward.10")
                    .font(.system(size: 26))
                    .frame(width: 56, height: 56)
                    .contentShape(Rectangle())
            }

            Button {
                model.togglePlay()
                scheduleAutoHide()
            } label: {
                Image(systemName: model.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 62))
                    .contentShape(Rectangle())
            }

            Button {
                model.seek(by: 10)
                scheduleAutoHide()
            } label: {
                Image(systemName: "goforward.10")
                    .font(.system(size: 26))
                    .frame(width: 56, height: 56)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Text(Self.timeText(model.position))
                    .font(.caption.monospacedDigit())
                    .frame(width: 52, alignment: .leading)

                Slider(
                    value: Binding(
                        get: { min(max(model.position, 0), max(model.duration, 1)) },
                        set: { model.position = $0 }
                    ),
                    in: 0...max(model.duration, 1),
                    onEditingChanged: { editing in
                        if !editing {
                            model.seek(to: model.position)
                            model.saveProgress()
                        }
                    }
                )
                .tint(.white)

                Text(Self.timeText(model.duration))
                    .font(.caption.monospacedDigit())
                    .frame(width: 52, alignment: .trailing)
            }

            HStack(spacing: 14) {
                Menu {
                    ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { value in
                        Button {
                            model.setRate(Float(value))
                        } label: {
                            Text(String(format: "%.2fx", value))
                        }
                    }
                } label: {
                    Text(String(format: "%.2fx", model.rate))
                        .font(.caption.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }

                iconButton(model.loop ? "repeat.1" : "repeat") {
                    model.toggleLoop()
                }
                .foregroundStyle(model.loop ? Color.accentColor : .white)

                iconButton("pip.enter") {
                    model.startPiP()
                }

                Spacer()

                Menu {
                    Button {
                        exportMedia { ShareSheetPresenter.present($0) }
                    } label: {
                        Label("分享视频", systemImage: "square.and.arrow.up")
                    }
                    Button {
                        exportMedia { ShareSheetPresenter.presentSavingToFiles($0) }
                    } label: {
                        Label("保存到文件", systemImage: "folder")
                    }
                    Button {
                        saveMediaToPhotos()
                    } label: {
                        Label("保存到相册", systemImage: "photo.on.rectangle.angled")
                    }
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 18))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func exportMedia(completion: @escaping (URL) -> Void) {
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
                    exportMessage = error.localizedDescription
                }
            }
        }
    }

    private func saveMediaToPhotos() {
        guard !isExporting else { return }
        isExporting = true
        Task {
            do {
                try await MediaExporter.saveToPhotos(item)
                await MainActor.run {
                    isExporting = false
                    exportMessage = "已保存到系统相册"
                }
            } catch {
                await MainActor.run {
                    isExporting = false
                    exportMessage = error.localizedDescription
                }
            }
        }
    }

    private func close() {
        hideTask?.cancel()
        model.player.pause()
        model.saveProgress()
        if let onClose {
            onClose()
        } else {
            dismiss()
        }
        // 兜底：若 SwiftUI 的关闭没有生效，直接在 UIKit 层关掉最上层的全屏控制器
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            PlayerDismissal.dismissTopPresentedIfNeeded()
        }
    }

    private func scheduleAutoHide() {
        hideTask?.cancel()
        guard model.isPlaying else { return }
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if !Task.isCancelled {
                await MainActor.run {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        controlsVisible = false
                    }
                }
            }
        }
    }

    static func timeText(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "00:00" }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }
}

// MARK: - 播放控制

final class PlayerModel: ObservableObject {
    @Published var isPlaying = false
    @Published var position: Double = 0
    @Published var duration: Double = 0
    @Published var isReady = false
    @Published var errorMessage: String?
    @Published var rate: Float = 1.0
    @Published var loop = false

    let player = AVPlayer()

    var onProgress: ((Double) -> Void)?
    var onDuration: ((Double) -> Void)?
    var onEnd: (() -> Void)?

    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var lastSaved: Double = 0
    private var pipController: AVPictureInPictureController?

    deinit {
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
    }

    func load(url: URL, startAt: Double) {
        let asset = AVURLAsset(url: url)
        let playerItem = AVPlayerItem(asset: asset)
        player.replaceCurrentItem(with: playerItem)
        player.actionAtItemEnd = .pause

        addObservers()

        Task { [weak self] in
            guard let self else { return }
            let loaded = try? await asset.load(.duration)
            let seconds: Double
            if let loaded, loaded.isNumeric {
                seconds = CMTimeGetSeconds(loaded)
            } else {
                seconds = 0
            }
            await MainActor.run {
                if seconds.isFinite && seconds > 0 {
                    self.duration = seconds
                    self.onDuration?(seconds)
                }
                self.isReady = true
                if startAt > 1 {
                    self.seek(to: startAt)
                }
                self.player.play()
                self.player.rate = self.rate
                self.isPlaying = true
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: playerItem,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.isPlaying = false
            if self.loop {
                self.replay()
            } else {
                self.onEnd?()
            }
        }
    }

    private func addObservers() {
        guard timeObserver == nil else { return }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.4, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            guard let self else { return }
            let seconds = CMTimeGetSeconds(time)
            guard seconds.isFinite else { return }
            self.position = seconds
            self.isPlaying = self.player.rate > 0
            if abs(seconds - self.lastSaved) >= 5 {
                self.lastSaved = seconds
                self.onProgress?(seconds)
            }
        }
    }

    func togglePlay() {
        if player.rate > 0 {
            player.pause()
            isPlaying = false
        } else {
            player.play()
            player.rate = rate
            isPlaying = true
        }
    }

    func replay() {
        seek(to: 0)
        player.play()
        player.rate = rate
        isPlaying = true
    }

    func seek(to seconds: Double) {
        let target = CMTime(seconds: max(seconds, 0), preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        position = seconds
    }

    func seek(by delta: Double) {
        seek(to: position + delta)
    }

    func setRate(_ value: Float) {
        rate = value
        if player.rate > 0 {
            player.rate = value
        }
    }

    func toggleLoop() {
        loop.toggle()
    }

    func saveProgress() {
        onProgress?(position)
    }

    func attachPiP(_ controller: AVPictureInPictureController?) {
        pipController = controller
        controller?.canStartPictureInPictureAutomaticallyFromInline = true
    }

    func startPiP() {
        guard let pipController else { return }
        if pipController.isPictureInPictureActive {
            pipController.stopPictureInPicture()
        } else {
            pipController.startPictureInPicture()
        }
    }
}

// MARK: - 播放画面

struct PlayerSurface: UIViewRepresentable {
    let player: AVPlayer
    var onControllerReady: (AVPictureInPictureController?) -> Void

    final class SurfaceView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> SurfaceView {
        let view = SurfaceView()
        view.backgroundColor = .black
        view.isUserInteractionEnabled = false
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect

        var controller: AVPictureInPictureController?
        if AVPictureInPictureController.isPictureInPictureSupported() {
            controller = AVPictureInPictureController(playerLayer: view.playerLayer)
        }
        let ready = controller
        DispatchQueue.main.async {
            onControllerReady(ready)
        }
        return view
    }

    func updateUIView(_ uiView: SurfaceView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
    }
}

// MARK: - 分享

/// 退出播放器的兜底手段：SwiftUI 的状态关闭万一没生效，就从 UIKit 层关掉最上层页面
enum PlayerDismissal {
    static func dismissTopPresentedIfNeeded() {
        guard let scene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive }),
              let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else { return }
        var top = root
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        guard top !== root else { return }
        top.dismiss(animated: true)
    }
}

enum ShareSheetPresenter {
    static func present(_ url: URL) {
        guard let top = topViewController() else { return }
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.popoverPresentationController?.sourceView = top.view
        top.present(controller, animated: true)
    }

    static func presentSavingToFiles(_ url: URL) {
        guard let top = topViewController() else { return }
        let controller = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        top.present(controller, animated: true)
    }

    private static func topViewController() -> UIViewController? {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else {
            return nil
        }
        var top = root
        while let presented = top.presentedViewController {
            top = presented
        }
        return top
    }
}
