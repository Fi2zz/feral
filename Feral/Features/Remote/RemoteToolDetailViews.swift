import KimiKit
import QuickLook
import SwiftUI
import UIKit

/// 限高可滚动文本块：等宽/正文、64k 截断保护、可选中、复制按钮。
struct RemoteToolTextBlock: View {
    let title: String
    let text: String
    var monospaced: Bool = true
    var maxHeight: CGFloat = 240
    var isError: Bool = false
    let accessibilityPrefix: String

    init(
        title: String,
        text: String,
        monospaced: Bool = true,
        maxHeight: CGFloat = 240,
        isError: Bool = false,
        accessibilityPrefix: String
    ) {
        self.title = title
        self.text = text
        self.monospaced = monospaced
        self.maxHeight = maxHeight
        self.isError = isError
        self.accessibilityPrefix = accessibilityPrefix
    }

    var body: some View {
        let preview = RemoteToolPresentation.truncate(text)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(isError ? Color.red : Color.secondary)
                Spacer(minLength: 4)
                MessageCopyButton(
                    text: text, accessibilityID: "\(accessibilityPrefix).copy"
                )
            }
            ScrollView(.vertical) {
                Text(preview.text)
                    .font(monospaced ? .system(.caption, design: .monospaced) : .callout)
                    .foregroundStyle(isError ? Color.red : Color.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: maxHeight, alignment: .topLeading)
            if let notice = preview.notice {
                Text(notice)
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isError ? Color.red.opacity(0.08) : Color.secondary.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 8)
        )
    }
}

/// 红绿 diff 容器：支持 unified/纯 +/-（RemoteDiffView）并限高滚动 + 复制。
struct RemoteToolDiffBlock: View {
    let diff: String
    let accessibilityPrefix: String

    init(diff: String, accessibilityPrefix: String) {
        self.diff = diff
        self.accessibilityPrefix = accessibilityPrefix
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("差异")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                MessageCopyButton(
                    text: diff, accessibilityID: "\(accessibilityPrefix).copy"
                )
            }
            ScrollView(.vertical) {
                if RemoteToolPresentation.isDiffLike(diff) {
                    RemoteDiffView(text: diff, collapseContext: true)
                } else {
                    let preview = RemoteToolPresentation.truncate(diff)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(preview.text)
                            .font(.system(.caption2, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if let notice = preview.notice {
                            Text(notice)
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                    }
                    .padding(8)
                    .background(.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .frame(maxHeight: 300, alignment: .topLeading)
        }
    }
}

/// Todo 状态图标（清单 sheet 与工具详情共用色语义）。
private func todoStatusIcon(for item: KimiTodoItem) -> some View {
    Group {
        if RemoteTodoFormatting.isDone(item) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        } else if RemoteTodoFormatting.isInProgress(item) {
            Image(systemName: "clock.fill").foregroundStyle(.blue)
        } else {
            Image(systemName: "circle").foregroundStyle(.secondary)
        }
    }
}

/// 工具详情里的 Todo checklist（done 绿勾 / in_progress 蓝高亮 / pending 空心圆）。
struct RemoteToolChecklistView: View {
    let items: [KimiTodoItem]

    init(items: [KimiTodoItem]) {
        self.items = items
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .top, spacing: 8) {
                    todoStatusIcon(for: item)
                        .font(.caption)
                        .frame(width: 18)
                    Text(item.title.isEmpty ? "未命名任务" : item.title)
                        .font(RemoteTodoFormatting.isInProgress(item)
                            ? .caption.weight(.semibold) : .caption)
                        .foregroundStyle(RemoteTodoFormatting.isDone(item)
                            ? Color.secondary : Color.primary)
                        .strikethrough(RemoteTodoFormatting.isDone(item), color: .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 3)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RemoteTodoFormatting.isInProgress(item)
                        ? Color.blue.opacity(0.08) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6)
                )
            }
        }
        .padding(8)
        .background(.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// 工具状态胶囊（等待审批 / 已中断等）。
struct RemoteToolStatusCapsule: View {
    let title: String
    let systemImage: String
    var color: Color = .orange

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(color.opacity(0.12), in: Capsule())
            .accessibilityLabel(title)
    }
}

/// MCP OAuth 授权链接：始终可复制，公网 https 才给 Safari 打开。
struct RemoteOAuthLinkSection: View {
    let urlString: String
    @State private var copied = false

    init(urlString: String) {
        self.urlString = urlString
    }

    private var isPublic: Bool {
        RemoteToolPresentation.isPublicHTTPSURL(urlString)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("MCP 授权链接", systemImage: "key.horizontal")
                .font(.caption.weight(.semibold))
            Text("请在电脑浏览器中打开完成授权；若链接指向 127.0.0.1 请在电脑本机打开。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button {
                    UIPasteboard.general.string = urlString
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    copied = true
                    _Concurrency.Task {
                        try? await _Concurrency.Task.sleep(for: .seconds(1.2))
                        copied = false
                    }
                } label: {
                    Label(
                        copied ? "已复制" : "复制链接",
                        systemImage: copied ? "checkmark" : "doc.on.doc"
                    )
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.secondary.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("remote.tool.oauth.copy")

                if isPublic,
                   let url = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    Link(destination: url) {
                        Label("在 Safari 打开", systemImage: "safari")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                    }
                    .accessibilityIdentifier("remote.tool.oauth.open")
                }
            }
            Text(urlString)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// 工具 media 横滑缩略图条：内联 base64 直接显示，fileID 走带鉴权懒加载并可全屏预览。
struct RemoteToolMediaStrip: View {
    let media: [KimiToolMediaItem]
    let toolID: String
    let rootSessionID: String?
    let loadMedia: (RemoteImageRef) async -> Data?

    @State private var loadedData: [String: Data] = [:]
    @State private var failedIDs: Set<String> = []
    @State private var viewerTarget: ToolMediaViewerTarget?
    @State private var videoLoadingIndexes: Set<Int> = []
    @State private var videoFailedIndexes: Set<Int> = []
    @State private var quickLookURL: URL?
    @State private var previewTemp = PreviewTempStore()

    init(
        media: [KimiToolMediaItem],
        toolID: String,
        rootSessionID: String?,
        loadMedia: @escaping (RemoteImageRef) async -> Data?
    ) {
        self.media = media
        self.toolID = toolID
        self.rootSessionID = rootSessionID
        self.loadMedia = loadMedia
    }

    private var images: [RemoteImage] {
        RemoteToolPresentation.mediaImages(
            media, toolID: toolID, rootSessionID: rootSessionID
        )
    }

    private var videoItems: [KimiToolMediaItem] {
        media.filter(RemoteToolPresentation.isVideoMedia)
    }

    var body: some View {
        Group {
            if !images.isEmpty || !videoItems.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("媒体")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(images.enumerated()), id: \.offset) { index, image in
                                imageCard(image, index: index)
                            }
                            ForEach(Array(videoItems.enumerated()), id: \.offset) { index, item in
                                videoCard(item, index: index)
                            }
                        }
                    }
                }
            }
        }
        .fullScreenCover(item: $viewerTarget) { target in
            ImageViewerSheet(
                images: target.images,
                initialIndex: target.initialIndex
            ) { viewer in
                guard let fileID = viewer.remoteFileID, !fileID.isEmpty else { return nil }
                let sid = viewer.sessionID ?? rootSessionID ?? ""
                let ref = RemoteImageRef(
                    sessionID: sid, fileID: fileID,
                    mime: "image/jpeg", name: viewer.filename
                )
                if let data = await loadMedia(ref), !data.isEmpty {
                    loadedData[viewer.id] = data
                    return data
                }
                return nil
            }
        }
        .quickLookPreview($quickLookURL)
        .onChange(of: quickLookURL) { _, url in
            if url == nil { previewTemp.cleanup() }
        }
        .onDisappear {
            if quickLookURL == nil { previewTemp.cleanup() }
        }
    }

    private func viewerImages() -> [ViewerImage] {
        images.map { image in
            let data = image.data ?? loadedData[image.id]
            return ViewerImage(
                id: image.id,
                localData: data,
                remoteFileID: image.remote?.fileID,
                sessionID: image.remote?.sessionID ?? rootSessionID,
                filename: image.name ?? image.remote?.name
            )
        }
    }

    private func imageCard(_ image: RemoteImage, index: Int) -> some View {
        let data = image.data ?? loadedData[image.id]
        return Button {
            viewerTarget = ToolMediaViewerTarget(
                images: viewerImages(),
                initialIndex: index
            )
        } label: {
            ZStack {
                if let data, let uiImage = UIImage(data: data) {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFill()
                } else if failedIDs.contains(image.id) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .frame(width: 120, height: 120)
            .background(.secondary.opacity(0.08))
            .clipShape(.rect(cornerRadius: 12))
            .clipped()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(data == nil ? "查看图片（加载中）" : "查看图片")
        .accessibilityIdentifier("remote.tool.media.\(image.id)")
        .task(id: image.id) {
            guard image.data == nil, let ref = image.remote,
                  loadedData[image.id] == nil, !failedIDs.contains(image.id)
            else { return }
            if let data = await loadMedia(ref), !data.isEmpty {
                loadedData[image.id] = data
            } else {
                failedIDs.insert(image.id)
            }
        }
    }

    private func videoCard(_ item: KimiToolMediaItem, index: Int) -> some View {
        let isLoading = videoLoadingIndexes.contains(index)
        let failed = videoFailedIndexes.contains(index)
        return Button {
            openVideo(item, index: index)
        } label: {
            VStack(spacing: 4) {
                if isLoading {
                    ProgressView().controlSize(.small)
                } else if failed {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                } else {
                    Image(systemName: "play.rectangle.fill")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
                Text("视频 \(index + 1)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(width: 120, height: 120)
            .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("视频附件")
        .accessibilityHint("点按下载并用 QuickLook 播放")
    }

    private func openVideo(_ item: KimiToolMediaItem, index: Int) {
        guard !videoLoadingIndexes.contains(index) else { return }
        videoFailedIndexes.remove(index)
        let inline = item.decodedBase64Data
        let fileID = item.fileID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard (inline?.isEmpty == false) || !fileID.isEmpty else {
            videoFailedIndexes.insert(index)
            return
        }
        videoLoadingIndexes.insert(index)
        let rootSessionID = self.rootSessionID
        let mediaType = item.mediaType
        let loadMedia = self.loadMedia
        _Concurrency.Task { @MainActor in
            let data: Data?
            if let inline, !inline.isEmpty {
                data = inline
            } else {
                let ref = RemoteImageRef(
                    sessionID: rootSessionID ?? "", fileID: fileID,
                    mime: mediaType ?? "video/mp4", name: nil
                )
                data = await loadMedia(ref)
            }
            videoLoadingIndexes.remove(index)
            guard let data, !data.isEmpty else {
                videoFailedIndexes.insert(index)
                return
            }
            do {
                previewTemp.cleanup()
                let name: String
                if mediaType?.lowercased().hasPrefix("video/") == true { name = "video.mp4" }
                else if mediaType?.lowercased().contains("quicktime") == true { name = "video.mov" }
                else { name = "video.mp4" }
                quickLookURL = try previewTemp.write(data, name: name)
            } catch {
                videoFailedIndexes.insert(index)
            }
        }
    }
}

private struct ToolMediaViewerTarget: Identifiable {
    let id = UUID()
    let images: [ViewerImage]
    let initialIndex: Int
}
