import PhotosUI
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 一个远程 session：基线消息 + 实时输出 + 输入框 + 权限/表单卡。
struct RemoteSessionView: View {
    let store: RemoteMonitorStore
    let session: RemoteSession
    var onBack: (() -> Void)? = nil
    var onRepair: (() -> Void)? = nil

    @State private var draft = ""
    @State private var delivery: RemoteDelivery = .steer
    @State private var attachments: [PendingAttachment] = []
    @State private var remoteFiles: [RemoteFileAttachment] = []
    @State private var uploadTasks: [UUID: Task<Void, Never>] = [:]
    @State private var photoSelection: [PhotosPickerItem] = []
    @State private var isPickingPhotos = false
    @State private var isPickingRemoteFiles = false
    @State private var isImportingRemoteFiles = false
    @State private var previewFile: String?
    @State private var previewText: String?
    @State private var quickLookURL: URL?
    @State private var previewTemp = PreviewTempStore()
    @State private var scroll = ChatScrollModel()
    @State private var toast = ChatToastModel()
    @State private var keyboardVisible = false
    /// 远程回答的朗读只做点播，不跟流式自动播报。
    @StateObject private var speaker = TtsSpeaker()
    /// 手动重连时先占住菊花：连接可能瞬时成功/失败，否则 loading 一帧都看不到。
    @State private var isRetrying = false
    @State private var isShowingModelPicker = false
    @StateObject private var voice = VoiceInputController()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ChatSurface(toast: toast) {
            ChatHeader(
                onBack: {
                    if let onBack {
                        onBack()
                    } else {
                        dismiss()
                    }
                },
                backAccessibilityID: "remote.back"
            ) {
                modelButton
            } trailing: {
                connectionStatusButton
                sessionInfoMenu
            }
        } content: {
            ChatScrollSurface(
                signal: scrollSignal,
                resetID: session.id,
                scroll: $scroll,
                bottomAnchorInset: 150
            ) { _ in
                VStack(alignment: .leading, spacing: 0) {
                    earlierMessagesButton
                    RemoteTranscriptView(
                        messages: store.messages,
                        isWorking: store.isSelectedSessionWorking,
                        speaker: speaker,
                        models: store.models,
                        onOpenFile: { file in
                            openFile(file)
                        },
                        onLoadImage: { messageID, imageID in
                            _Concurrency.Task {
                                await store.loadRemoteImage(messageID: messageID, imageID: imageID)
                            }
                        }
                    )
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                }
            }
        } bottom: {
            ChatBottomBar(
                notice: speaker.notice,
                onDismissNotice: { speaker.clearNotice() },
                spacing: 8
            ) {
                bottomBanners
            } composer: {
                composer
            }
            .padding(.top, 6)
            .padding(.bottom, 8)
        }
        .voiceModeOverlay(voice, title: session.model ?? "电脑")
        .photosPicker(
            isPresented: $isPickingPhotos,
            selection: $photoSelection,
            maxSelectionCount: ImageLoader.maxImages,
            matching: .images
        )
        .onChange(of: photoSelection) { _, items in
            guard !items.isEmpty else { return }
            let remaining = max(0, ImageLoader.maxImages - imageCount)
            let picked = Array(items.prefix(remaining))
            photoSelection = []
            _Concurrency.Task { await addImages(picked) }
        }
        .sheet(isPresented: $isPickingRemoteFiles) {
            NavigationStack {
                RemoteFileTreeView(
                    store: store,
                    directory: session.directory,
                    mode: .pick,
                    onPick: insertRemoteMention
                )
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            }
        }
        .fileImporter(
            isPresented: $isImportingRemoteFiles,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                importRemoteFiles(urls)
            case .failure(let error):
                showToast(error.localizedDescription)
            }
        }
        .task {
            voice.onTranscript = { transcript in
                draft = transcript
                send(nil, text: transcript)
            }
            voice.onTranscriptForEditing = { transcript in
                draft = transcript
            }
            // 直接打开会话时 store 还没连；连接就在这个页面里发生，不挡在入口前。
            if store.phase == .idle {
                await store.connect()
            }
            await store.select(session.id)
            await store.loadControlCatalog()
            await store.loadMentionFiles(directory: session.directory)
        }
        .onDisappear {
            store.setDetailVisible(false)
            voice.cancel()
            speaker.stop()
        }
        .onChange(of: voice.alert) { _, alert in
            guard let alert else { return }
            showToast("\(alert.title)：\(alert.message)")
            voice.dismissAlert()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { speaker.stop() }
        }
        .onChange(of: store.sendError) { _, error in
            guard let error else { return }
            showToast(error)
            store.clearSendError()
        }
        .onChange(of: session.id) { _, _ in
            speaker.stop()
        }
        .onReceive(NotificationCenter.default.publisher(
            for: UIResponder.keyboardWillShowNotification
        )) { _ in
            keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(
            for: UIResponder.keyboardWillHideNotification
        )) { _ in
            keyboardVisible = false
        }
        .sheet(item: Binding(
            get: { previewFile.map(PreviewFile.init) },
            set: { if $0 == nil { previewFile = nil } }
        )) { item in
            NavigationStack {
                ScrollView {
                    Text(previewText ?? "读取中…")
                        .font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .textSelection(.enabled)
                }
                .navigationTitle(item.path)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        CloseButton { previewFile = nil }
                    }
                }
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

    private struct PreviewFile: Identifiable {
        let id = UUID()
        let path: String
    }

    @ViewBuilder
    private var earlierMessagesButton: some View {
        if store.earlierMessagesCursor != nil {
            Button {
                _Concurrency.Task { await store.loadEarlierMessages() }
            } label: {
                HStack(spacing: 6) {
                    if store.isLoadingEarlier {
                        ProgressView().controlSize(.small)
                    }
                    Text(store.isLoadingEarlier ? "加载中…" : "加载更早的消息")
                        .font(.caption)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            .buttonStyle(.plain)
            .disabled(store.isLoadingEarlier)
        }
    }

    /// 连接中显示菊花；失败/断开显示刷新；已连接不占位。
    @ViewBuilder
    private var connectionStatusButton: some View {
        if isRetrying || store.phase == .idle || store.phase == .connecting {
            ProgressView()
                .controlSize(.small)
                .frame(width: 44, height: 44)
                .accessibilityLabel("正在连接")
                .accessibilityIdentifier("remote.connecting")
        } else if store.phase == .connected {
            EmptyView()
        } else {
            GlassCircleButton(systemImage: "arrow.clockwise", label: "刷新连接") {
                retryConnection()
            }
            .accessibilityIdentifier("remote.refreshConnection")
        }
    }

    private func retryConnection() {
        guard !isRetrying else { return }
        if store.phase == .unauthorized, let onRepair {
            onRepair()
            return
        }
        isRetrying = true
        _Concurrency.Task {
            let started = ContinuousClock.now
            await store.retry()
            // 网络失败往往瞬时返回；保证菊花至少可见一小段时间。
            let minimum = Duration.milliseconds(600)
            let elapsed = ContinuousClock.now - started
            if elapsed < minimum {
                try? await Task.sleep(for: minimum - elapsed)
            }
            isRetrying = false
        }
    }

    private var currentSession: RemoteSession? {
        store.sessions.first { $0.id == session.id }
    }

    /// 当前会话的模型 ref；会话来自导航路径，切换后以 store 里的最新值为准。
    private var currentModelRef: String? {
        currentSession?.model ?? session.model
    }

    /// 当前会话的思考强度；nil 是模型默认。
    private var currentModelVariant: String? {
        if let currentSession { return currentSession.modelVariant }
        return session.modelVariant
    }

    private var currentModelInfo: RemoteModelInfo? {
        store.models.first { $0.matches(currentModelRef) }
    }

    private var currentModelTitle: String {
        if let model = currentModelInfo {
            return model.name
        }
        // 目录还没到或找不到时也不要露出 provider 前缀。
        if let ref = currentModelRef, !ref.isEmpty {
            return ref.split(separator: "/", maxSplits: 1).last.map(String.init) ?? ref
        }
        return "模型"
    }

    private var modelButton: some View {
        ModelPillButton(title: currentModelTitle, isPresented: $isShowingModelPicker) {
            modelPickerPanel
                .task {
                    if store.models.isEmpty, store.phase == .connected {
                        await store.loadControlCatalog()
                    }
                }
        }
        .accessibilityIdentifier("remote.model")
    }

    private var modelPickerPanel: some View {
        VStack(spacing: 0) {
            if store.models.isEmpty {
                Text("没有读到可选模型。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 20)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(store.models.enumerated()), id: \.element.id) { index, model in
                            modelRow(model)
                            if index < store.models.count - 1 {
                                Divider()
                                    .padding(.leading, 18)
                            }
                        }
                    }
                }
                .frame(maxHeight: 360)
                Divider()
                thinkingRow
            }
        }
        .frame(width: 320)
        .padding(.vertical, 8)
    }

    /// 当前模型在这台电脑上支持的思考强度。
    private var thinkingRow: some View {
        HStack {
            Text("思考强度")
            Spacer(minLength: 8)
            if let model = currentModelInfo, !model.variants.isEmpty {
                Picker("思考强度", selection: thinkingBinding) {
                    Text("默认").tag(String?.none)
                    ForEach(RemoteModelVariant.sorted(model.variants), id: \.self) { variant in
                        Text(RemoteModelVariant.label(variant))
                            .tag(Optional(variant))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .tint(.secondary)
            } else {
                Text("不适用")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    private var thinkingBinding: Binding<String?> {
        Binding(
            get: { currentModelVariant },
            set: { selectVariant($0) }
        )
    }

    private func modelRow(_ model: RemoteModelInfo) -> some View {
        Button {
            selectModel(model)
        } label: {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.name)
                        .font(.subheadline.weight(.semibold))
                    Text(model.id)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                if model.matches(currentModelRef) {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.tint)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.name)
    }

    private func selectModel(_ model: RemoteModelInfo) {
        isShowingModelPicker = false
        guard !store.activeSessionIDs.contains(session.id) else {
            blockModelSwitch()
            return
        }
        // 新模型也支持当前档位时沿用，和 OpenCode 的模型切换一致。
        let variant = currentModelVariant.flatMap {
            model.variants.contains($0) ? $0 : nil
        }
        _Concurrency.Task { await store.switchModel(model, variant: variant) }
    }

    private func selectVariant(_ variant: String?) {
        guard let model = currentModelInfo else { return }
        guard !store.activeSessionIDs.contains(session.id) else {
            isShowingModelPicker = false
            blockModelSwitch()
            return
        }
        _Concurrency.Task { await store.switchModel(model, variant: variant) }
    }

    private func blockModelSwitch() {
        isShowingModelPicker = false
        showToast("请先停止当前会话，再切换模型或思考强度。")
    }

    private func showToast(_ message: String) {
        toast.show(message)
    }

    /// 「已用 / 上限 · 百分比」；还不知道模型上限时只显示已用。
    private var contextText: String? {
        guard let usage = store.contextUsage else { return nil }
        let used = Self.compactTokens(usage.tokens)
        guard let limit = store.contextLimit else { return used }
        let percent = limit > 0
            ? Int((Double(usage.tokens) / Double(limit) * 100).rounded())
            : 0
        return "\(used) / \(Self.compactTokens(limit)) · \(percent)%"
    }

    private var contextColor: Color {
        guard let limit = store.contextLimit, limit > 0,
              let used = store.contextUsage?.tokens
        else { return .secondary }
        let ratio = Double(used) / Double(limit)
        if ratio >= 0.95 { return .red }
        if ratio >= 0.8 { return .orange }
        return .secondary
    }

    private var contextAccessibilityLabel: String {
        guard let usage = store.contextUsage else { return "上下文用量" }
        guard let limit = store.contextLimit else {
            return "上下文已用 \(usage.tokens)"
        }
        return "上下文已用 \(usage.tokens)，上限 \(limit)，剩余 \(max(0, limit - usage.tokens))"
    }

    private static func compactTokens(_ value: Int) -> String {
        if value >= 1_000_000 {
            return String(format: "%.1fM", Double(value) / 1_000_000)
        }
        if value >= 1_000 {
            return String(format: "%.0fk", Double(value) / 1_000)
        }
        return "\(value)"
    }

    private var sessionInfoMenu: some View {
        Menu {
            Section("会话") {
                if currentModelRef != nil {
                    Label(currentModelTitle, systemImage: "cpu")
                }
                if let agent = session.agent {
                    Label(agent, systemImage: "person.crop.circle")
                }
                if let cost = session.cost, cost > 0 {
                    Label(String(format: "$%.2f", cost), systemImage: "creditcard")
                }
                if let contextText {
                    Label {
                        Text(contextText)
                            .monospacedDigit()
                    } icon: {
                        Image(systemName: "gauge.with.dots.needle.67percent")
                            .foregroundStyle(contextColor)
                    }
                    .accessibilityLabel(contextAccessibilityLabel)
                }
                Label(
                    (session.directory as NSString).lastPathComponent.isEmpty
                        ? session.directory
                        : (session.directory as NSString).lastPathComponent,
                    systemImage: "folder"
                )
                Button {
                    UIPasteboard.general.string = session.id
                } label: {
                    Label("复制会话 ID", systemImage: "doc.on.doc")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
                .glassSurface(in: Circle(), interactive: true)
        }
        .tint(.primary)
        .accessibilityLabel("会话信息")
    }

    @ViewBuilder
    private var bottomBanners: some View {
        ForEach(store.pendingPermissions) { request in
            RemotePermissionCard(request: request, isSubagent: request.sessionID != store.selectedSessionID) { decision in
                _Concurrency.Task {
                    await store.replyPermission(request, decision: decision)
                }
            }
        }

        ForEach(store.pendingForms) { form in
            RemoteFormCard(form: form, isSubagent: form.sessionID != store.selectedSessionID) { answer in
                _Concurrency.Task {
                    await store.replyForm(form, answer: answer)
                }
            } onCancel: {
                _Concurrency.Task { await store.cancelForm(form) }
            }
        }
        .padding(.horizontal, 12)

        if let pendingError = store.pendingError {
            HStack(spacing: 8) {
                Text(pendingError)
                    .font(.caption)
                    .foregroundStyle(.orange)
                Spacer(minLength: 8)
                Button("重试") {
                    _Concurrency.Task { await store.refresh() }
                }
                .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 16)
        }

        if !store.inbox.isEmpty {
            RemoteInboxRows(items: store.inbox) { id in
                _Concurrency.Task { await store.cancelInbox(id) }
            }
            .padding(.horizontal, 12)
        }

        if !store.outbox.isEmpty {
            RemoteOutboxRows(items: store.outbox) { id in
                _Concurrency.Task { await store.retryOutbox(id) }
            } onCancel: { id in
                store.cancelOutbox(id)
            }
            .padding(.horizontal, 12)
        }
    }

    private var composer: some View {
        ChatComposer(
            text: $draft,
            isSending: store.isSelectedSessionWorking,
            isSearching: false,
            keyboardVisible: keyboardVisible,
            attachments: attachments,
            imagesAllowed: true,
            voice: voice,
            onRemoveAttachment: { id in attachments.removeAll { $0.id == id } },
            onPickPhotos: { isPickingPhotos = true },
            onPickFiles: {},
            onSend: { send(nil) },
            onStop: { _Concurrency.Task { await store.stop() } },
            onPasteImages: { addPastedImages($0) },
            isRemote: true,
            commands: store.commands,
            mentionFiles: store.mentionFiles.filter { !$0.isDirectory },
            remoteFiles: remoteFiles,
            allowsRemoteUpload: store.supportsFileUpload,
            onRemoveRemoteFile: removeRemoteFile,
            onRetryRemoteFile: retryRemoteFile,
            onPickRemoteFiles: { isPickingRemoteFiles = true },
            onUploadRemoteFiles: { isImportingRemoteFiles = true },
            onSendDelivery: { send($0) }
        )
    }

    /// 最后一条消息的“内容指纹”。流式 delta 只改文本，不会改数组身份，
    /// 用它保证每次增量都能触发滚动。
    private var scrollSignal: String {
        let last = store.messages.last
        return [
            String(store.messages.count),
            last?.id ?? "",
            String(last?.text.count ?? 0),
            String(last?.reasoning.count ?? 0),
            String(last?.tools.count ?? 0),
            store.isSelectedSessionWorking ? "working" : "idle",
        ].joined(separator: "|")
    }

    private func send(_ selectedDelivery: RemoteDelivery?, text explicitText: String? = nil) {
        guard !remoteFiles.contains(where: \.blocksSend) else {
            showToast("等文件上传完成再发。")
            return
        }
        let text = explicitText ?? draft
        let images = pendingImages
        let files = remoteFiles.compactMap(\.reference)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !images.isEmpty || !files.isEmpty else { return }
        scroll.userDidSend()
        draft = ""
        attachments = []
        remoteFiles = []
        uploadTasks.removeAll()
        _Concurrency.Task {
            await store.send(
                text, images: images, files: files, delivery: selectedDelivery
            )
        }
    }

    private func openFile(_ file: String) {
        if !file.hasPrefix("/"), RemoteFileTree.isText(path: file) {
            previewFile = file
            previewText = nil
            _Concurrency.Task {
                do {
                    previewText = try await store.readFile(
                        directory: session.directory, path: file
                    )
                } catch {
                    previewText = Self.message(error)
                }
            }
            return
        }
        _Concurrency.Task {
            do {
                let data = try await store.readFileData(
                    directory: session.directory, path: file
                )
                previewTemp.cleanup()
                let url = try previewTemp.write(
                    data, name: (file as NSString).lastPathComponent
                )
                quickLookURL = url
            } catch {
                showToast(Self.message(error))
            }
        }
    }

    private func insertRemoteMention(_ path: String) {
        let token = "@\(path)"
        guard !draft.split(separator: " ").contains(where: { String($0) == token }) else { return }
        if draft.isEmpty {
            draft = token + " "
        } else {
            draft += " " + token + " "
        }
    }

    private func importRemoteFiles(_ urls: [URL]) {
        let remaining = max(0, 10 - remoteFiles.count)
        if urls.count > remaining {
            showToast("一次最多上传 10 个文件。")
        }
        for url in urls.prefix(remaining) {
            let accessed = url.startAccessingSecurityScopedResource()
            let values = try? url.resourceValues(forKeys: [.fileSizeKey])
            let size = values?.fileSize.map { Int64($0) }
            if accessed { url.stopAccessingSecurityScopedResource() }
            if let size, size > 100 * 1024 * 1024 {
                showToast("\(url.lastPathComponent) 超过 100 MB。")
                continue
            }
            let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
                ?? "application/octet-stream"
            let attachment = RemoteFileAttachment(
                name: url.lastPathComponent,
                mime: mime,
                sourceURL: url,
                byteCount: size,
                status: .uploading(sent: 0)
            )
            remoteFiles.append(attachment)
            startRemoteUpload(attachment.id)
        }
    }

    private func startRemoteUpload(_ id: UUID) {
        guard let index = remoteFiles.firstIndex(where: { $0.id == id }),
              let url = remoteFiles[index].sourceURL else { return }
        let name = remoteFiles[index].name
        updateRemoteFile(id) { $0.status = .uploading(sent: 0) }
        let task = Task {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
               Int64(size) > 100 * 1024 * 1024 {
                updateRemoteFile(id) { $0.status = .failed("文件超过 100 MB") }
                return
            }
            do {
                let path = try await store.uploadFile(
                    directory: session.directory, sourceURL: url, name: name
                ) { sent in
                    _Concurrency.Task { @MainActor in
                        updateRemoteFile(id) { $0.status = .uploading(sent: sent) }
                    }
                }
                updateRemoteFile(id) {
                    $0.absolutePath = path
                    $0.status = .ready
                }
            } catch is CancellationError {
                // 取消/移除由 removeRemoteFile 处理。
            } catch {
                updateRemoteFile(id) {
                    $0.status = .failed(Self.message(error))
                }
            }
            uploadTasks[id] = nil
        }
        uploadTasks[id] = task
    }

    private func retryRemoteFile(_ id: UUID) {
        startRemoteUpload(id)
    }

    private func removeRemoteFile(_ id: UUID) {
        uploadTasks[id]?.cancel()
        uploadTasks[id] = nil
        remoteFiles.removeAll { $0.id == id }
    }

    private func updateRemoteFile(_ id: UUID, _ change: (inout RemoteFileAttachment) -> Void) {
        guard let index = remoteFiles.firstIndex(where: { $0.id == id }) else { return }
        change(&remoteFiles[index])
    }

    private static func message(_ error: any Error) -> String {
        (error as? RemoteError)?.message ?? error.localizedDescription
    }

    private var imageCount: Int {
        attachments.filter(\.isImage).count
    }

    private var pendingImages: [RemoteImage] {
        attachments.compactMap { attachment in
            guard case let .image(_, data, mimeType) = attachment else { return nil }
            return RemoteImage(
                id: attachment.id.uuidString, data: data, mime: mimeType, name: nil
            )
        }
    }

    @MainActor
    private func addImages(_ items: [PhotosPickerItem]) async {
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
            do {
                attachments.append(try ImageLoader.load(data: data))
            } catch {
                showToast(error.localizedDescription)
            }
        }
    }

    /// 粘贴板里的图片；和相册选择共用数量上限与压缩链路。
    private func addPastedImages(_ images: [UIImage]) {
        let remaining = max(0, ImageLoader.maxImages - imageCount)
        guard remaining > 0 else {
            showToast("最多只能带 \(ImageLoader.maxImages) 张图片。")
            return
        }
        for image in images.prefix(remaining) {
            do {
                attachments.append(try ImageLoader.load(image: image))
            } catch {
                showToast(error.localizedDescription)
            }
        }
    }
}
