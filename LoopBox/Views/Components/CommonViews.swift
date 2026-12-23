import SwiftUI
import UIKit
import AVFoundation
import QuickLook
import CoreImage
import CoreImage.CIFilterBuiltins

// MARK: - 缩略图

final class ThumbnailCache {
    static let shared = ThumbnailCache()

    private let cache = NSCache<NSString, UIImage>()
    private let queue = DispatchQueue(label: "com.example.loopbox.thumbnails", qos: .utility)

    func thumbnail(for item: MediaItem, maxPixel: CGFloat = 400) async -> UIImage? {
        let key = "\(item.path)|\(item.size)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let image: UIImage? = await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: ThumbnailCache.makeThumbnail(item: item, maxPixel: maxPixel))
            }
        }
        if let image {
            cache.setObject(image, forKey: key)
        }
        return image
    }

    private static func makeThumbnail(item: MediaItem, maxPixel: CGFloat) -> UIImage? {
        switch item.kind {
        case .image:
            return downsample(url: item.url, maxPixel: maxPixel)
        case .video:
            let asset = AVURLAsset(url: item.url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
            let time = CMTime(seconds: 1, preferredTimescale: 600)
            guard let cgImage = try? generator.copyCGImage(at: time, actualTime: nil) else { return nil }
            return UIImage(cgImage: cgImage)
        default:
            return nil
        }
    }

    private static func downsample(url: URL, maxPixel: CGFloat) -> UIImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxPixel)
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

struct MediaThumbnail: View {
    let item: MediaItem
    var cornerRadius: CGFloat = 10
    var maxPixel: CGFloat = 400

    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color.secondary.opacity(0.12))
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: item.kind.icon)
                    .font(.system(size: 22))
                    .foregroundStyle(.secondary)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .task(id: item.path) {
            image = await ThumbnailCache.shared.thumbnail(for: item, maxPixel: maxPixel)
        }
    }
}

// MARK: - 文件预览 / 分享

struct QuickLookPreview: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: QLPreviewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - 二维码

struct QRCodeView: View {
    let text: String

    var body: some View {
        Group {
            if let image = QRCodeView.makeImage(text) {
                Image(uiImage: image)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
            } else {
                Color.clear
            }
        }
    }

    static func makeImage(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

// MARK: - 数字密码键盘

struct PasscodeView: View {
    let title: String
    var subtitle: String = ""
    let verify: (String) -> Bool
    let onSuccess: (String) -> Void
    var biometricTitle: String? = nil
    var biometricAction: (() -> Void)? = nil
    var onCancel: (() -> Void)? = nil

    @State private var input = ""
    @State private var errorText: String?

    private let rows: [[String]] = [
        ["1", "2", "3"],
        ["4", "5", "6"],
        ["7", "8", "9"],
        ["⌫", "0", "✓"]
    ]

    var body: some View {
        VStack(spacing: 22) {
            Spacer(minLength: 12)

            VStack(spacing: 8) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(.tint)
                Text(title)
                    .font(.title3.weight(.semibold))
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }

            HStack(spacing: 16) {
                ForEach(Array(0..<max(input.count, 4)), id: \.self) { index in
                    Circle()
                        .fill(index < input.count ? Color.accentColor : Color.secondary.opacity(0.25))
                        .frame(width: 12, height: 12)
                }
            }
            .frame(height: 20)

            Text(errorText ?? " ")
                .font(.footnote)
                .foregroundStyle(.red)

            VStack(spacing: 12) {
                ForEach(rows, id: \.self) { row in
                    HStack(spacing: 12) {
                        ForEach(row, id: \.self) { key in
                            keyButton(key)
                        }
                    }
                }
            }

            if let biometricAction, let biometricTitle {
                Button {
                    biometricAction()
                } label: {
                    Label(biometricTitle, systemImage: "faceid")
                        .font(.subheadline)
                }
                .padding(.top, 4)
            }

            if let onCancel {
                Button("取消", action: onCancel)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 12)
        }
        .padding(20)
        .onAppear { input = ""; errorText = nil }
    }

    private func keyButton(_ key: String) -> some View {
        Button {
            handle(key)
        } label: {
            Text(key)
                .font(key == "⌫" || key == "✓" ? .title3 : .title2.weight(.medium))
                .frame(width: 68, height: 56)
                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .opacity(key == "✓" && input.isEmpty ? 0.4 : 1)
        .accessibilityLabel(key)
    }

    private func handle(_ key: String) {
        switch key {
        case "⌫":
            if !input.isEmpty { input.removeLast() }
            errorText = nil
        case "✓":
            submit()
        default:
            guard input.count < 12 else { return }
            input += key
            errorText = nil
            if input.count >= 12 { submit() }
        }
    }

    private func submit() {
        guard input.count >= 4 else {
            errorText = "至少 4 位"
            return
        }
        if verify(input) {
            let code = input
            input = ""
            onSuccess(code)
        } else {
            errorText = "密码不正确"
            input = ""
        }
    }
}

// MARK: - 设置密码（两步确认）

struct PasscodeSetupView: View {
    let onSave: (String) -> Void
    var onCancel: () -> Void

    @State private var first: String?

    var body: some View {
        if let first {
            PasscodeView(
                title: "再次输入",
                subtitle: "确认刚才设置的密码",
                verify: { $0 == first },
                onSuccess: { _ in onSave(first) },
                onCancel: { self.first = nil }
            )
        } else {
            PasscodeView(
                title: "设置密码",
                subtitle: "用于保护私密空间，至少 4 位数字",
                verify: { $0.count >= 4 },
                onSuccess: { first = $0 },
                onCancel: onCancel
            )
        }
    }
}

// MARK: - 通用占位视图

struct EmptyStateView: View {
    let icon: String
    let title: String
    var message: String = ""

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 40))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.headline)
            if !message.isEmpty {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }
}
