import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 一个远程 session：基线消息 + 实时输出 + 输入框 + 权限/表单卡。
struct RemoteSessionView: View {
    let store: RemoteMonitorStore
    let session: RemoteSession
    var onRepair: (() -> Void)? = nil
    var onSessionCreated: (RemoteSession) -> Void = { _ in }

    @State private var draft = ""
    @State private var delivery: RemoteDelivery = .steer
    @State private var attachments: [PendingAttachment] = []
    @State private var editingAttachmentID: UUID?
    @State private var remoteFiles: [RemoteFileAttachment] = []
    @State private var restoredOutboxFiles: [RemoteFileReference] = []
    @State private var selectedServerFiles: [RemoteFileReference] = []
    @State private var restoredOutboxImages: [RemoteImage] = []
    @State private var editingOutboxIDs: Set<String> = []
    @State private var uploadTasks: [UUID: Task<Void, Never>] = [:]
    @State private var isPickingPhotos = false
    @State private var isPickingRemoteFiles = false
    @State private var isShowingNewSession = false
    @State private var showingProjectMenu = false
    @State private var projectCapsuleFrame: CGRect = .zero
    @State private var showingCreateProjectForm = false
    @State private var isBrowsingProjectFiles = false
    @State private var isImportingRemoteFiles = false
    @State private var previewFile: String?
    @State private var previewContent: RemoteFilePreviewContent = .loading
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
    @State private var openedSubagent: RemoteSubagentTarget?
    @StateObject private var voice = VoiceInputController()
    @State private var boundVoiceKey: VoiceSessionKey?
    @State private var voiceAwakeToken = UUID()
    @Environment(\.scenePhase) private var scenePhase

    private var voiceSessionKey: VoiceSessionKey {
        .remote(serverID: store.server.id, sessionID: session.id)
    }

    var body: some View {
        ChatSurface(toast: toast) {
            ChatScrollSurface(
                signal: scrollSignal,
                resetID: session.id,
                scroll: $scroll,
                bottomAnchorInset: 150
            ) { _ in
                VStack(alignment: .leading, spacing: 0) {
                    earlierMessagesButton
                    RemoteTranscriptView(
                        messages: sessionMessages,
                        isWorking: isSessionWorking,
                        isLoading: isLoadingSession,
                        speaker: speaker,
                        models: store.models,
                        onOpenFile: { file in
                            openFile(file)
                        },
                        onLoadImage: { messageID, imageID in
                            _Concurrency.Task {
                                await store.loadRemoteImage(messageID: messageID, imageID: imageID)
                            }
                        },
                        pinnedID: scroll.pinnedID,
                        supportsSubagentSessions: store.capabilities.subagentSessions,
                        subagentCards: { turn in
                            store.subagentCards(parentSessionID: session.id, tools: turn.tools)
                        },
                        onOpenSubagent: { card in
                            openSubagent(card, parentSessionID: session.id)
                        },
                        turnDocuments: { turn in
                            store.turnDocuments(
                                sessionID: session.id,
                                directory: session.directory,
                                turn: turn
                            )
                        },
                        onLoadTurnDocuments: { turn in
                            guard let userMessageID = turn.userMessageID else { return }
                            _Concurrency.Task {
                                await store.loadTurnDiff(
                                    sessionID: session.id, userMessageID: userMessageID
                                )
                            }
                        },
                        onOpenDocument: { document in
                            openDocument(document)
                        },
                        onOpenAllFiles: {
                            isBrowsingProjectFiles = true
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
        // 远程会话使用系统导航栏：模型和右侧两个按钮放进 toolbar。
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            remoteToolbar
        }
        .voiceModeOverlay(voice, title: session.model ?? "电脑")
        .photoAttachmentPicker(
            isPresented: $isPickingPhotos,
            attachments: $attachments,
            editingAttachmentID: $editingAttachmentID,
            onError: showToast
        )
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
        .sheet(isPresented: $isShowingNewSession) {
            RemoteProjectPickerSheet(store: store) { created in
                isShowingNewSession = false
                onSessionCreated(created)
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showingCreateProjectForm) {
            NavigationStack {
                RemoteProjectCreateForm(store: store) { created in
                    showingCreateProjectForm = false
                    onSessionCreated(created)
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        CloseButton { showingCreateProjectForm = false }
                    }
                }
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .overlay {
            if showingProjectMenu {
                RemoteProjectMenuOverlay(
                    store: store,
                    anchorFrame: projectCapsuleFrame,
                    onDismiss: { showingProjectMenu = false },
                    onSessionCreated: { created in onSessionCreated(created) },
                    onNewProject: { showingCreateProjectForm = true }
                )
                .transition(.opacity)
            }
        }
        .sheet(item: $openedSubagent) { target in
            RemoteSubagentSheet(store: store, target: target)
        }
        .sheet(isPresented: $isBrowsingProjectFiles) {
            NavigationStack {
                RemoteFileTreeView(
                    store: store, directory: session.directory, mode: .browse
                )
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        CloseButton { isBrowsingProjectFiles = false }
                    }
                }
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
        .task(id: session.id) {
            configureVoiceForSession()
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
            ScreenAwakeController.shared.release(voiceAwakeToken)
        }
        .onChange(of: voice.phase) { _, phase in
            if phase == .idle { ScreenAwakeController.shared.release(voiceAwakeToken) }
            else { ScreenAwakeController.shared.hold(voiceAwakeToken) }
        }
        .onChange(of: voice.alert) { _, alert in
            guard let alert else { return }
            showToast("\(alert.title)：\(alert.message)")
            voice.dismissAlert()
        }
        .onChange(of: scenePhase) { _, phase in
            ScreenAwakeController.shared.setForegroundActive(phase == .active)
            if phase != .active { voice.cancel(); speaker.stop() }
        }
        .onChange(of: store.sendError) { _, error in
            guard let error else { return }
            showToast(error)
            store.clearSendError()
        }
        .onChange(of: store.commandNotice) { _, notice in
            guard let notice else { return }
            showToast(notice)
            store.clearCommandNotice()
        }
        .onChange(of: session.id) { _, _ in
            resetForSessionChange()
        }
        .observesKeyboardVisibility($keyboardVisible)
        .sheet(item: Binding(
            get: { previewFile.map(RemoteFilePreviewRequest.init) },
            set: { if $0 == nil { previewFile = nil } }
        )) { item in
            RemoteFilePreviewSheet(path: item.path, content: previewContent) {
                previewFile = nil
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

    /// 只展示当前路由会话的消息，避免进入新会话的第一帧闪出上一个会话的内容。
    private var sessionMessages: [RemoteMessage] {
        store.selectedSessionID == session.id ? store.messages : []
    }

    private var isSessionWorking: Bool {
        store.selectedSessionID == session.id && store.isSelectedSessionWorking
    }

    /// 首屏加载消息时显示 loading；.task 还没执行 select 前也算加载中，
    /// 不要先露出「等待输出…」或空白。
    private var isLoadingSession: Bool {
        guard sessionMessages.isEmpty else { return false }
        return store.selectedSessionID != session.id
            || store.isLoadingDetail
            || store.phase == .idle
            || store.phase == .connecting
    }

    private var showsConnectionStatus: Bool {
        isRetrying || store.presentedBannerPhase != nil
    }

    /// 模型药丸最多占多宽。按屏幕宽度扣掉返回键、右侧按钮和间距后再分配，
    /// 尽量占满剩余空间，同时避免长模型名把连接状态 / 刷新按钮挤出导航栏。
    private var modelButtonMaxWidth: CGFloat {
        RemoteToolbarLayout.modelButtonMaxWidth(
            screenWidth: UIScreen.main.bounds.width,
            showsConnectionStatus: showsConnectionStatus
        )
    }

    /// 模型按钮用 leading 固定在最左；右侧只剩一个图标时由系统画成圆形，
    /// 连接状态按钮在场时两者自动合并成一个胶囊。
    @ToolbarContentBuilder
    private var remoteToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            modelButton
        }
        .sharedBackgroundVisibility(.hidden)

        if showsConnectionStatus {
            ToolbarItem(placement: .topBarTrailing) {
                connectionStatusButton
            }
        }

        ToolbarItem(placement: .topBarTrailing) {
            Button {
                isShowingNewSession = true
            } label: {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(store.phase != .connected)
            .accessibilityLabel("新会话")
            .accessibilityIdentifier("remote.newSession")
        }

        ToolbarItem(placement: .topBarTrailing) {
            moreMenu
        }
    }

    @ViewBuilder
    private var earlierMessagesButton: some View {
        if store.selectedSessionID == session.id,
           store.canLoadEarlierMessages {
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

    /// 连接中显示菊花；失败/断开显示刷新；已连接只剩三点按钮，尺寸和刷新按钮一致。
    @ViewBuilder
    private var connectionStatusButton: some View {
        if isRetrying || store.presentedBannerPhase == .connecting {
            ProgressView()
                .controlSize(.small)
                .frame(width: 44, height: 44)
                .accessibilityLabel("正在连接")
                .accessibilityIdentifier("remote.connecting")
        } else if store.presentedBannerPhase == .unauthorized, let onRepair {
            Button(action: onRepair) {
                Image(systemName: "person.crop.circle.badge.exclamationmark")
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("重新登录")
        } else if store.presentedBannerPhase == nil || store.phase == .connected {
            EmptyView()
        } else {
            Button {
                retryConnection()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("刷新连接")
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
        let title = store.swarmModeEnabled ? "\(currentModelTitle) · Swarm" : currentModelTitle
        return ModelPillButton(title: title, isPresented: $isShowingModelPicker) {
            modelPickerPanel
        }
        // 先用 maxWidth 截断超长模型名，再 fixedSize 保住药丸的自然宽度；
        // 只 fixedSize 不限宽会把右侧的刷新按钮挤出导航栏。
        .frame(maxWidth: modelButtonMaxWidth)
        .fixedSize()
        .accessibilityIdentifier("remote.model")
    }

    private var modelPickerPanel: some View {
        ModelPickerPanel(
            models: store.models.map(\.pickerOption),
            selectedModelID: currentModelInfo?.id,
            selectedEffortID: currentModelInfo == nil ? nil : currentModelVariant,
            emptyMessage: "没有读到可选模型。",
            swarmEnabled: store.swarmModeSupported ? Binding(
                get: { store.swarmModeEnabled },
                set: { enabled in _Concurrency.Task { await store.setSwarmMode(enabled) } }
            ) : nil,
            onSelectModel: { option in
                guard let model = store.models.first(where: { $0.id == option.id }) else { return }
                selectModel(model)
            },
            onSelectEffort: selectVariant
        )
        .task {
            if store.models.isEmpty, store.phase == .connected {
                await store.loadControlCatalog()
            }
        }
    }

    private func selectModel(_ model: RemoteModelInfo) {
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

    private func selectVariant(_ variant: String?) -> Bool {
        guard let model = currentModelInfo else { return false }
        guard !store.activeSessionIDs.contains(session.id) else {
            blockModelSwitch()
            return false
        }
        _Concurrency.Task { await store.switchModel(model, variant: variant) }
        return true
    }

    private func configureVoiceForSession() {
        ScreenAwakeController.shared.setForegroundActive(scenePhase == .active)
        voice.onRecordingStarted = { boundVoiceKey = voiceSessionKey }
        voice.onTranscript = { deliverRemoteVoice($0, forEditing: false) }
        voice.onTranscriptForEditing = { deliverRemoteVoice($0, forEditing: true) }
    }

    private func deliverRemoteVoice(_ text: String, forEditing: Bool) {
        let result = VoiceTranscriptDelivery.decision(query: .init(
            text: text, boundKey: boundVoiceKey, currentKey: voiceSessionKey,
            forEditing: forEditing
        ))
        switch result {
        case let .send(value):
            draft = ""
            _Concurrency.Task {
                await store.send(to: session.id, text: value) { messageID in
                    scroll.userDidSend()
                    scroll.pinToTop(messageID)
                }
            }
        case let .keepDraft(value): draft = value
        case .discardAndNotify:
            showToast("已取消切走后完成的语音输入，避免发错会话")
        }
    }

    private func blockModelSwitch() {
        showToast("请先停止当前会话，再切换模型或思考强度。")
    }

    private func showToast(_ message: String) {
        toast.show(message)
    }

    private func resetForSessionChange() {
        boundVoiceKey = nil
        configureVoiceForSession()
        uploadTasks.values.forEach { $0.cancel() }
        uploadTasks.removeAll()
        draft = ""
        attachments = []
        editingAttachmentID = nil
        remoteFiles = []
        restoredOutboxFiles = []
        selectedServerFiles = []
        restoredOutboxImages = []
        editingOutboxIDs = []
        previewFile = nil
        previewContent = .loading
        quickLookURL = nil
        previewTemp.cleanup()
        isShowingModelPicker = false
        isShowingNewSession = false
        showingProjectMenu = false
        openedSubagent = nil
        isRetrying = false
        voice.cancel()
        speaker.stop()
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

    private var moreMenu: some View {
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
                Button {
                    isBrowsingProjectFiles = true
                } label: {
                    Label("查看项目文件", systemImage: "folder")
                }
                .disabled(store.phase != .connected)
                .accessibilityIdentifier("remote.browseProjectFiles")
                if store.swarmModeSupported {
                    Toggle(isOn: Binding(
                        get: { store.swarmModeEnabled },
                        set: { enabled in _Concurrency.Task { await store.setSwarmMode(enabled) } }
                    )) {
                        Label("Swarm 模式", systemImage: "square.stack.3d.up")
                    }
                    .accessibilityIdentifier("remote.swarmMenuToggle")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 18, weight: .medium))
        }
        .accessibilityLabel("会话信息")
    }

    @ViewBuilder
    private var bottomBanners: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                showingProjectMenu.toggle()
            }
        } label: {
            Label("项目", systemImage: "folder")
                .font(.subheadline)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.secondary.opacity(0.1), in: Capsule())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .disabled(store.phase != .connected)
        .accessibilityIdentifier("remote.composerProjectCapsule")
        .background(
            GeometryReader { geo in
                Color.clear
                    .onChange(of: geo.frame(in: .global), initial: true) { _, frame in
                        projectCapsuleFrame = frame
                    }
            }
        )

        if store.capabilities.subagentSessions {
            let summary = store.subagentBarSummary
            if summary.waiting > 0 || summary.active > 0 {
                RemoteSubagentBarView(summary: summary)
                    .padding(.horizontal, 12)
            }
        }

        RemotePendingRequestList(
            permissions: store.pendingPermissions,
            forms: store.pendingForms,
            selectedSessionID: store.selectedSessionID,
            supportsKimiActions: store.supportsKimiInteractions,
            onReplyPermission: { request, reply in
                _Concurrency.Task {
                    await store.replyPermission(
                        request, decision: reply.decision, message: reply.message
                    )
                }
            },
            onCancelPermission: { request in
                _Concurrency.Task { await store.replyPermissionLater(request) }
            },
            onPlanAction: { request, action in
                await store.replyKimiApprovalBody(
                    request, body: RemoteRequestPresentation.planBody(for: action)
                )
            },
            onGoalStartAction: { request, action in
                await store.replyKimiApprovalBody(
                    request, body: RemoteRequestPresentation.goalStartBody(for: action)
                )
            },
            onReplyForm: { form, answer in
                _Concurrency.Task { await store.replyForm(form, answer: answer) }
            },
            onCancelForm: { form in
                _Concurrency.Task { await store.cancelForm(form) }
            }
        )
        .id(session.id)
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
            } onEdit: { id in
                guard let item = store.outbox.first(where: { $0.id == id }) else { return }
                draft = RemoteOutboxEditMerge.text(existing: draft, restored: item.text)
                for file in item.files where !restoredOutboxFiles.contains(where: { $0.id == file.id }) {
                    restoredOutboxFiles.append(file)
                }
                for image in item.images where !restoredOutboxImages.contains(where: { $0.id == image.id }) {
                    restoredOutboxImages.append(image)
                }
                editingOutboxIDs.insert(item.id)
            }
            .padding(.horizontal, 12)
        }

        if !selectedServerFiles.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(selectedServerFiles) { file in
                        Button { selectedServerFiles.removeAll { $0.id == file.id } } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "doc")
                                Text(file.name)
                                Text("×")
                            }
                        }
                        .font(.caption)
                        .buttonStyle(.bordered)
                    }
                }
            }
            .padding(.horizontal, 16)
        }

        if !restoredOutboxFiles.isEmpty || !restoredOutboxImages.isEmpty {
            HStack {
                Text("已恢复 \(restoredOutboxFiles.count + restoredOutboxImages.count) 个附件")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Button("移除恢复附件") {
                    restoredOutboxFiles = []
                    restoredOutboxImages = []
                }
                .font(.caption2)
            }
            .padding(.horizontal, 16)
        }
    }

    private var composer: some View {
        ChatComposer(
            text: $draft,
            isSending: store.isSelectedSessionWorking,
            isStopping: store.stoppingSessionIDs.contains(session.id),
            isSearching: false,
            keyboardVisible: keyboardVisible,
            attachments: attachments,
            imagesAllowed: true,
            voice: voice,
            onRemoveAttachment: { id in attachments.removeAll { $0.id == id } },
            onEditAttachment: { editingAttachmentID = $0 },
            onPickPhotos: { isPickingPhotos = true },
            onPickFiles: {},
            onSend: { send(nil) },
            onStop: { _Concurrency.Task { await store.stop() } },
            onPasteImages: { attachments.appendPastedImages($0, onError: showToast) },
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
        let last = sessionMessages.last
        return [
            String(sessionMessages.count),
            last?.id ?? "",
            String(last?.text.count ?? 0),
            String(last?.reasoning.count ?? 0),
            String(last?.tools.count ?? 0),
            isSessionWorking ? "working" : "idle",
        ].joined(separator: "|")
    }

    private func send(_ selectedDelivery: RemoteDelivery?, text explicitText: String? = nil) {
        guard !remoteFiles.contains(where: \.blocksSend) else {
            showToast("等文件上传完成再发。")
            return
        }
        let text = explicitText ?? draft
        let images = pendingImages + restoredOutboxImages
        let files = remoteFiles.compactMap(\.reference) + restoredOutboxFiles + selectedServerFiles
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !images.isEmpty || !files.isEmpty else { return }
        let replacingIDs = Array(editingOutboxIDs)
        draft = ""
        attachments = []
        remoteFiles = []
        restoredOutboxFiles = []
        selectedServerFiles = []
        restoredOutboxImages = []
        editingOutboxIDs = []
        uploadTasks.removeAll()
        _Concurrency.Task {
            await store.sendDraft(RemoteSendDraft(
                sessionID: session.id, text: text, images: images,
                files: files, delivery: selectedDelivery
            ), onUserMessageAppended: { messageID in
                scroll.userDidSend()
                scroll.pinToTop(messageID)
            }, replacingOutboxIDs: replacingIDs)
        }
    }

    private func openFile(_ file: String) {
        if !file.hasPrefix("/"), RemoteFileTree.isText(path: file) {
            openTextFile(file)
        } else {
            openQuickLookFile(file)
        }
    }

    private func openDocument(_ document: RemoteDocumentFile) {
        if document.prefersTextPreview {
            openTextFile(document.path)
        } else {
            openQuickLookFile(document.path)
        }
    }

    private func openTextFile(_ file: String) {
        previewFile = file
        previewContent = .loading
        let readPath = Self.resolvedReadPath(
            file, directory: session.directory, provider: store.server.provider
        )
        _Concurrency.Task {
            do {
                previewContent = .text(try await store.readFile(
                    directory: session.directory, path: readPath
                ))
            } catch {
                previewContent = .failure(Self.message(error))
            }
        }
    }

    private func openQuickLookFile(_ file: String) {
        let readPath = Self.resolvedReadPath(
            file, directory: session.directory, provider: store.server.provider
        )
        _Concurrency.Task {
            do {
                let data = try await store.readFileData(
                    directory: session.directory, path: readPath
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

    /// Kimi 的 fs:content 接口需要项目内绝对路径；OpenCode 保持相对路径。
    static func resolvedReadPath(
        _ file: String, directory: String, provider: RemoteProvider
    ) -> String {
        guard !file.hasPrefix("/"), provider == .kimiCode else {
            return file
        }
        return (directory as NSString).appendingPathComponent(file)
    }

    private func openSubagent(_ card: RemoteSubagentCardModel, parentSessionID: String) {
        guard let childID = card.sessionID, !childID.isEmpty else { return }
        let directory = store.subagentSessions[childID]?.directory ?? session.directory
        openedSubagent = RemoteSubagentTarget(
            parentSessionID: parentSessionID,
            toolID: card.id,
            sessionID: childID,
            fallbackTitle: card.title,
            fallbackDetail: card.detail,
            fallbackAgent: card.agent,
            fallbackDirectory: directory
        )
    }

    private func insertRemoteMention(_ path: String) {
        if store.server.provider == .kimiCode {
            let absolute = path.hasPrefix("/")
                ? path : (session.directory as NSString).appendingPathComponent(path)
            let clean = (absolute as NSString).standardizingPath
            let mime = UTType(filenameExtension: (clean as NSString).pathExtension)?
                .preferredMIMEType ?? "application/octet-stream"
            let ref = RemoteFileReference(
                name: (clean as NSString).lastPathComponent, mime: mime, path: clean
            )
            if !selectedServerFiles.contains(where: { $0.path == clean }) {
                selectedServerFiles.append(ref)
            }
        }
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
                let reference = try await store.uploadAttachment(
                    directory: session.directory, sourceURL: url, name: name
                ) { sent in
                    _Concurrency.Task { @MainActor in
                        updateRemoteFile(id) { $0.status = .uploading(sent: sent) }
                    }
                }
                updateRemoteFile(id) {
                    $0.absolutePath = reference.path
                    $0.uploadedReference = reference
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

    private var pendingImages: [RemoteImage] {
        attachments.compactMap { attachment in
            guard case let .image(_, data, mimeType) = attachment else { return nil }
            return RemoteImage(
                id: attachment.id.uuidString, data: data, mime: mimeType, name: nil
            )
        }
    }

}

/// 远程会话导航栏的宽度分配：模型药丸尽量占满左侧剩余空间，给右侧按钮让位。
enum RemoteToolbarLayout {
    /// 两个常驻右侧按钮（新会话、更多）加返回键、间距和边距的固定占用。
    static let chromeWidth: CGFloat = 218
    /// 连接状态出现时右侧多一个按钮。
    static let connectionStatusWidth: CGFloat = 44
    /// 模型药丸的可读宽度范围：太窄认不出模型名，太宽会挤掉右侧按钮。
    static let modelButtonWidthRange: ClosedRange<CGFloat> = 100...200
    /// 屏幕宽度异常时，按最窄的 iPhone 兜底。
    static let fallbackScreenWidth: CGFloat = 375

    static func modelButtonMaxWidth(
        screenWidth: CGFloat,
        showsConnectionStatus: Bool
    ) -> CGFloat {
        let width = screenWidth > 0 ? screenWidth : fallbackScreenWidth
        let reserved = chromeWidth + (showsConnectionStatus ? connectionStatusWidth : 0)
        return min(
            modelButtonWidthRange.upperBound,
            max(modelButtonWidthRange.lowerBound, width - reserved)
        )
    }
}

extension RemoteModelInfo {
    /// 远程模型 → 共享选择面板的展示条目。
    var pickerOption: ModelPickerOption {
        let variants = ModelPickerEffort.sorted(variants)
        let efforts: [ModelPickerEffort] = variants.isEmpty ? [] : (
            [ModelPickerEffort(id: nil, title: "默认")]
                + variants.map {
                    ModelPickerEffort(id: $0, title: ModelPickerEffort.label($0))
                }
        )
        return ModelPickerOption(
            id: id,
            title: name,
            subtitle: id,
            efforts: efforts
        )
    }
}
