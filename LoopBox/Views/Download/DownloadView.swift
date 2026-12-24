import SwiftUI

struct DownloadView: View {
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var library: LibraryStore

    @State private var linkText = ""
    @State private var results: [ProbedMedia] = []
    @State private var isProbing = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    linkCard
                    if !results.isEmpty {
                        resultSection
                    }
                    transferSection
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .navigationTitle("下载")
            .navigationBarTitleDisplayMode(.inline)
            .alert("出错了", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("好", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    // MARK: - 链接解析

    private var linkCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("从链接保存")
                .font(.subheadline.weight(.semibold))

            HStack(spacing: 8) {
                TextField("粘贴视频或媒体链接", text: $linkText, axis: .vertical)
                    .textFieldStyle(.plain)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .lineLimit(1...3)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                PasteButton(payloadType: String.self) { strings in
                    if let first = strings.first {
                        linkText = first
                    }
                }
                .labelStyle(.iconOnly)
                .buttonBorderShape(.roundedRectangle)
            }

            HStack(spacing: 10) {
                Button {
                    probe()
                } label: {
                    HStack(spacing: 6) {
                        if isProbing {
                            ProgressView().controlSize(.small)
                        }
                        Text(isProbing ? "检测中…" : "检测媒体")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isProbing || linkText.trimmingCharacters(in: .whitespaces).isEmpty)

                Button {
                    if let url = MediaProbe.normalizedURL(from: linkText) {
                        downloads.enqueue(url: url, title: url.lastPathComponent, folder: "下载")
                        linkText = ""
                    }
                } label: {
                    Text("直接下载")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(linkText.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            Text("支持直链视频 / 音频，以及绝大多数网页里的 mp4、m3u8 媒体。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var resultSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("检测到 \(results.count) 个媒体")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button("全部下载") {
                    for media in results {
                        downloads.enqueue(url: media.url, title: media.title, folder: "下载")
                    }
                    results = []
                }
                .font(.caption)
            }

            ForEach(results) { media in
                HStack(spacing: 10) {
                    Image(systemName: media.kind.icon)
                        .foregroundStyle(.tint)
                        .frame(width: 22)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(media.title)
                            .font(.subheadline)
                            .lineLimit(1)
                        Text(media.url.absoluteString)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 6)
                    Button {
                        downloads.enqueue(url: media.url, title: media.title, folder: "下载")
                    } label: {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.title3)
                    }
                    .buttonStyle(.plain)
                }
                .padding(10)
                .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }

    // MARK: - 下载队列

    private var transferSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("下载队列")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if !downloads.transfers.isEmpty {
                    Button("清理已完成") {
                        downloads.clearFinished()
                    }
                    .font(.caption)
                }
            }

            if downloads.transfers.isEmpty {
                EmptyStateView(icon: "arrow.down.circle", title: "队列是空的", message: "粘贴链接开始下载")
            } else {
                ForEach(downloads.transfers) { transfer in
                    transferRow(transfer)
                }
            }
        }
    }

    private func transferRow(_ transfer: TransferItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: icon(for: transfer))
                    .foregroundStyle(color(for: transfer))
                VStack(alignment: .leading, spacing: 2) {
                    Text(transfer.title)
                        .font(.subheadline)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(detailText(for: transfer))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        if transfer.state == .running, !transfer.speedText.isEmpty {
                            Text(transfer.speedText)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tint)
                        }
                    }
                }
                Spacer()
                controls(for: transfer)
            }

            if transfer.state.isActive {
                ProgressView(value: max(transfer.progress, 0.02))
                    .progressViewStyle(.linear)
            }
            if let error = transfer.errorMessage, transfer.state == .failed {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
        }
        .padding(12)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder
    private func controls(for transfer: TransferItem) -> some View {
        HStack(spacing: 14) {
            switch transfer.state {
            case .running:
                Button {
                    downloads.pause(transfer.id)
                } label: {
                    Image(systemName: "pause.circle")
                }
            case .paused, .failed:
                Button {
                    downloads.resume(transfer.id)
                } label: {
                    Image(systemName: "play.circle")
                }
            case .waiting:
                ProgressView().controlSize(.small)
            case .finished:
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
            if transfer.state != .finished {
                Button(role: .destructive) {
                    downloads.remove(transfer.id)
                } label: {
                    Image(systemName: "xmark.circle")
                }
            } else {
                Button {
                    downloads.remove(transfer.id)
                } label: {
                    Image(systemName: "trash")
                }
                .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 18))
    }

    private func detailText(for transfer: TransferItem) -> String {
        switch transfer.state {
        case .finished:
            return "已完成 · \(transfer.sizeText)"
        case .failed:
            return "失败"
        case .paused:
            return "已暂停 · \(transfer.percentText) · \(transfer.sizeText)"
        case .waiting:
            return "等待中"
        case .running:
            return "\(transfer.percentText) · \(transfer.sizeText)"
        }
    }

    private func icon(for transfer: TransferItem) -> String {
        switch transfer.state {
        case .finished: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.circle.fill"
        case .paused: return "pause.circle.fill"
        default: return transfer.isHLS ? "waveform.path" : "arrow.down.circle.fill"
        }
    }

    private func color(for transfer: TransferItem) -> Color {
        switch transfer.state {
        case .finished: return .green
        case .failed: return .red
        default: return .accentColor
        }
    }

    private func probe() {
        guard let url = MediaProbe.normalizedURL(from: linkText) else {
            errorMessage = "链接格式不正确"
            return
        }
        isProbing = true
        results = []
        Task {
            do {
                let found = try await MediaProbe.probe(url)
                await MainActor.run {
                    results = found
                    isProbing = false
                    if found.isEmpty { errorMessage = "没有检测到媒体" }
                }
            } catch {
                await MainActor.run {
                    isProbing = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}
