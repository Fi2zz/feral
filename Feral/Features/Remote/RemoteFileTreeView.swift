import QuickLook
import SwiftUI
import UniformTypeIdentifiers

enum RemoteFileTreeMode: Equatable {
    case browse
    case pick
}

/// 一屏内展开/收起的文件树。browse 用于预览/下载，pick 用于插入 `@path`。
struct RemoteFileTreeView: View {
    let store: RemoteMonitorStore
    let directory: String
    let mode: RemoteFileTreeMode
    var onPick: (String) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @State private var model: RemoteFileTreeModel
    @State private var preview: PreviewFile?
    @State private var share: SharePayload?
    @State private var operationError: String?
    @State private var isDownloadingAll = false
    @State private var showsDownloadConfirmation = false
    @State private var showsHiddenAndIgnored = false
    @State private var quickLookURL: URL?
    @State private var previewTemp = PreviewTempStore()

    private static let maxPreviewBytes: Int64 = 2 * 1024 * 1024

    init(
        store: RemoteMonitorStore,
        directory: String,
        mode: RemoteFileTreeMode,
        onPick: @escaping (String) -> Void = { _ in }
    ) {
        self.store = store
        self.directory = directory
        self.mode = mode
        self.onPick = onPick
        _model = State(initialValue: RemoteFileTreeModel(store: store, directory: directory))
    }

    var body: some View {
        List {
            ForEach(model.rows) { row in
                fileRow(row)
                    .listRowSeparator(.visible)
            }

            if !model.isLoading, model.rows.isEmpty, model.error == nil {
                ContentUnavailableView(
                    "这个目录没有文件",
                    systemImage: "folder",
                    description: Text("换一个目录或刷新试试。")
                )
                .listRowBackground(Color.clear)
            }

            if model.isTruncated {
                Section {
                    Text("文件过多，仅显示前 5000 项。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            if let error = model.error ?? operationError {
                Section {
                    Text(error)
                        .font(.callout)
                        .foregroundStyle(.red)
                    Button("重试") {
                        operationError = nil
                        _Concurrency.Task { await model.load() }
                    }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("全部文件 (\(model.fileCount))")
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if model.isLoading && model.rows.isEmpty {
                ProgressView()
            }
        }
        .task { await model.load() }
        .refreshable { await model.load() }
        .onDisappear {
            model.cancel()
            if quickLookURL == nil { previewTemp.cleanup() }
        }
        .onChange(of: quickLookURL) { _, url in
            if url == nil { previewTemp.cleanup() }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Toggle(
                        "显示隐藏/忽略文件",
                        isOn: Binding(
                            get: { showsHiddenAndIgnored },
                            set: { value in
                                showsHiddenAndIgnored = value
                                _Concurrency.Task {
                                    await model.setShowsHiddenAndIgnored(value)
                                }
                            }
                        )
                    )
                } label: {
                    Image(systemName: showsHiddenAndIgnored ? "eye" : "eye.slash")
                }
                .accessibilityLabel(
                    showsHiddenAndIgnored ? "隐藏隐藏和忽略文件" : "显示隐藏和忽略文件"
                )
            }

            if mode == .browse {
                if store.supportsRawDownload {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            requestDownloadAll()
                        } label: {
                            if isDownloadingAll {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "arrow.down.to.line")
                            }
                        }
                        .disabled(model.fileCount == 0 || isDownloadingAll)
                        .accessibilityLabel("下载全部文件")
                    }
                }
            } else {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .confirmationDialog(
            "下载全部文件？",
            isPresented: $showsDownloadConfirmation,
            titleVisibility: .visible
        ) {
            Button("下载") {
                _Concurrency.Task { await downloadAll() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("共 \(model.fileCount) 个文件，会逐个读取到本机再分享。")
        }
        .sheet(item: $preview) { item in
            RemoteFilePreviewSheet(
                path: item.path,
                content: .text(item.text),
                isTruncated: item.isTruncated,
                onDownloadFull: {
                    preview = nil
                    _Concurrency.Task {
                        try? await _Concurrency.Task.sleep(for: .milliseconds(300))
                        await quickLook(item.node)
                    }
                }
            ) {
                preview = nil
            }
        }
        .sheet(item: $share) { payload in
            RemoteShareSheet(items: payload.items)
        }
        .quickLookPreview($quickLookURL)
    }

    private func fileRow(_ row: RemoteFileRow) -> some View {
        Button {
            activate(row.node)
        } label: {
            HStack(spacing: 12) {
                if row.node.isDirectory {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(model.expanded.contains(row.node.id) ? 90 : 0))
                        .frame(width: 10)
                } else {
                    Color.clear.frame(width: 10, height: 1)
                }

                Image(systemName: icon(for: row.node))
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(.secondary)
                    .frame(width: 26)

                VStack(alignment: .leading, spacing: 2) {
                    Text(row.node.name)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let subtitle = model.sizeText(for: row.node), !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 8)

                if let gitStatus = row.node.gitStatus, !row.node.isDirectory,
                   !gitStatus.isEmpty {
                    Text(RemoteGitPresentation.badgeText(gitStatus))
                        .font(.system(.caption2, design: .monospaced).weight(.bold))
                        .foregroundStyle(gitColor(gitStatus))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(gitColor(gitStatus).opacity(0.12), in: Capsule())
                        .accessibilityLabel("Git 状态 \(gitStatus)")
                }
            }
            .padding(.leading, CGFloat(row.depth) * 16)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onAppear {
            guard !row.node.isDirectory, row.node.byteCount == nil else { return }
            _Concurrency.Task { await model.loadSize(row.node) }
        }
        .contextMenu {
            if !row.node.isDirectory {
                Button {
                    previewFile(row.node)
                } label: {
                    Label("预览", systemImage: "doc.text.magnifyingglass")
                }
                if store.supportsRawDownload {
                    Button {
                        _Concurrency.Task { await download(row.node) }
                    } label: {
                        Label("下载", systemImage: "arrow.down.to.line")
                    }
                }
            }
            if mode == .pick, !row.node.isDirectory {
                Button {
                    pick(row.node)
                } label: {
                    Label("插入 @", systemImage: "at")
                }
            }
        }
    }

    private func activate(_ node: RemoteFileNode) {
        if node.isDirectory {
            _Concurrency.Task { await model.toggle(node) }
            return
        }
        if mode == .pick {
            pick(node)
            return
        }
        previewFile(node)
    }

    private func pick(_ node: RemoteFileNode) {
        onPick(node.path)
        dismiss()
    }

    private func previewFile(_ node: RemoteFileNode) {
        guard RemoteFileTree.isText(path: node.path) else {
            guard store.supportsRawDownload else {
                operationError = "这台电脑只能预览文本文件。"
                return
            }
            _Concurrency.Task { await quickLook(node) }
            return
        }
        _Concurrency.Task {
            do {
                let path = readPath(node)
                let size: Int64?
                if let known = node.byteCount {
                    size = known
                } else {
                    size = try? await store.fileSize(directory: directory, path: path)
                }
                if let size, size > Self.maxPreviewBytes {
                    operationError = "文件太大，改用下载。"
                    return
                }
                let result = try await store.readTextFile(
                    directory: directory, path: path
                )
                preview = PreviewFile(
                    path: node.path, text: result.text,
                    isTruncated: result.truncated, node: node
                )
            } catch {
                operationError = Self.message(error)
            }
        }
    }

    private func gitColor(_ status: String) -> Color {
        switch RemoteGitPresentation.badgeKind(status) {
        case .modified: return .orange
        case .added: return .green
        case .deleted: return .red
        case .renamed: return .purple
        case .untracked: return .blue
        case .conflicted: return .red
        case .unknown: return .secondary
        }
    }

    private func readPath(_ node: RemoteFileNode) -> String {
        store.server.provider == .kimiCode ? node.absolutePath : node.path
    }

    private func quickLook(_ node: RemoteFileNode) async {
        do {
            let data = try await store.readFileData(
                directory: directory, path: readPath(node)
            )
            previewTemp.cleanup()
            let url = try previewTemp.write(data, name: node.name)
            quickLookURL = url
            operationError = nil
        } catch {
            operationError = Self.message(error)
        }
    }

    private func download(_ node: RemoteFileNode) async {
        do {
            let data = try await store.readFileData(directory: directory, path: readPath(node))
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("feral-file-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(node.name.isEmpty ? "file" : node.name)
            try data.write(to: url)
            share = SharePayload(items: [url])
            operationError = nil
        } catch {
            operationError = Self.message(error)
        }
    }

    private func requestDownloadAll() {
        let files = allFiles(model.nodes)
        let total = files.compactMap(\.byteCount).reduce(0, +)
        if files.count > 20 || total > 100 * 1024 * 1024 {
            showsDownloadConfirmation = true
        } else {
            _Concurrency.Task { await downloadAll() }
        }
    }

    private func downloadAll() async {
        guard !isDownloadingAll else { return }
        isDownloadingAll = true
        defer { isDownloadingAll = false }

        let files = allFiles(model.nodes)
        guard !files.isEmpty else { return }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("feral-files-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            operationError = Self.message(error)
            return
        }

        var urls: [URL] = []
        var failures = 0
        for chunk in stride(from: 0, to: files.count, by: 4).map({
            Array(files[$0..<min($0 + 4, files.count)])
        }) {
            await withTaskGroup(of: (RemoteFileNode, Data?).self) { group in
                for node in chunk {
                    let path = readPath(node)
                    group.addTask {
                        let data = try? await store.readFileData(
                            directory: directory, path: path
                        )
                        return (node, data)
                    }
                }
                for await (node, data) in group {
                    guard let data else {
                        failures += 1
                        continue
                    }
                    let target = root.appendingPathComponent(node.path)
                    do {
                        try FileManager.default.createDirectory(
                            at: target.deletingLastPathComponent(),
                            withIntermediateDirectories: true
                        )
                        try data.write(to: target)
                        urls.append(target)
                    } catch {
                        failures += 1
                    }
                }
            }
        }

        if urls.isEmpty {
            operationError = "没有文件下载成功。"
        } else {
            if failures > 0 { operationError = "\(failures) 个文件下载失败。" }
            share = SharePayload(items: urls)
        }
    }

    private func allFiles(_ nodes: [RemoteFileNode]) -> [RemoteFileNode] {
        nodes.flatMap { node in
            node.isDirectory ? allFiles(node.children ?? []) : [node]
        }
    }

    private func icon(for node: RemoteFileNode) -> String {
        guard !node.isDirectory else { return "folder" }
        let ext = (node.path as NSString).pathExtension
        guard let type = UTType(filenameExtension: ext) else { return "doc" }
        if type.conforms(to: .image) { return "photo" }
        if type.conforms(to: .movie) || type.conforms(to: .audio) { return "play.rectangle" }
        if type.conforms(to: .archive) { return "archivebox" }
        if type.conforms(to: .sourceCode) { return "chevron.left.forwardslash.chevron.right" }
        if type.conforms(to: .text) { return "doc.text" }
        return "doc"
    }

    private static func message(_ error: any Error) -> String {
        (error as? RemoteError)?.message ?? error.localizedDescription
    }

    private struct PreviewFile: Identifiable {
        let id = UUID()
        let path: String
        let text: String
        let isTruncated: Bool
        let node: RemoteFileNode
    }

    private struct SharePayload: Identifiable {
        let id = UUID()
        let items: [Any]
    }
}
