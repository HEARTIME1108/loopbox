import SwiftUI
import UIKit

struct TransferView: View {
    @StateObject private var server = WiFiTransferServer.shared
    @EnvironmentObject private var library: LibraryStore

    @State private var deleteTarget: MediaItem?
    @State private var shareItem: MediaItem?

    private var receivedItems: [MediaItem] {
        library.items(in: server.transferFolder)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    statusCard
                    if server.isRunning, let address = server.address {
                        qrCard(address)
                        instructionCard
                    }
                    filesSection
                }
                .padding(16)
            }
            .navigationTitle("无线传输")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $shareItem) { item in
                ShareSheet(items: [item.url])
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
            }
        }
    }

    private var statusCard: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(server.isRunning ? Color.green.opacity(0.15) : Color.secondary.opacity(0.15))
                        .frame(width: 46, height: 46)
                    Image(systemName: "wifi")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(server.isRunning ? .green : .secondary)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(server.isRunning ? "传输已开启" : "传输未开启")
                        .font(.subheadline.weight(.semibold))
                    Text(server.isRunning ? "手机与电脑需连接同一 Wi-Fi" : "开启后用电脑浏览器访问")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Button {
                if server.isRunning {
                    server.stop()
                } else {
                    server.start()
                }
            } label: {
                Text(server.isRunning ? "停止传输" : "开始传输")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)

            if let error = server.lastError {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.red)
            }

            if server.receivedCount > 0 {
                Text("本次已接收 \(server.receivedCount) 个文件")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func qrCard(_ address: String) -> some View {
        VStack(spacing: 12) {
            QRCodeView(text: address)
                .frame(width: 168, height: 168)
                .padding(12)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            HStack(spacing: 8) {
                Text(address)
                    .font(.system(.subheadline, design: .monospaced))
                    .textSelection(.enabled)
                Button {
                    UIPasteboard.general.string = address
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 14))
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(18)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var instructionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("怎么用")
                .font(.subheadline.weight(.semibold))
            instructionRow("1", "让电脑连接和手机相同的 Wi-Fi")
            instructionRow("2", "在电脑浏览器里输入上面的地址，或扫二维码")
            instructionRow("3", "拖拽文件到网页即可上传到手机")
            instructionRow("4", "在网页文件列表里点击文件名即可下载到电脑")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func instructionRow(_ index: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(index)
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 18, height: 18)
                .background(Color.accentColor, in: Circle())
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var filesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("接收到的文件")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(receivedItems.count) 个")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if receivedItems.isEmpty {
                EmptyStateView(icon: "tray.and.arrow.down", title: "还没有收到文件", message: "上传的文件会出现在这里，也可以分享或删除")
            } else {
                ForEach(receivedItems) { item in
                    HStack(spacing: 12) {
                        MediaThumbnail(item: item, cornerRadius: 8, maxPixel: 160)
                            .frame(width: 44, height: 44)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.name)
                                .font(.subheadline)
                                .lineLimit(1)
                            Text("\(item.kind.title) · \(item.sizeText)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Menu {
                            Button {
                                shareItem = item
                            } label: {
                                Label("分享", systemImage: "square.and.arrow.up")
                            }
                            Button(role: .destructive) {
                                deleteTarget = item
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 6)
                    Divider()
                }
            }
        }
        .padding(16)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
