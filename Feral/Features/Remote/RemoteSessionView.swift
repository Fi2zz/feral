import FeralSharedUI
import FeralSharedVoice
import FeralSharedCore
import KimiKit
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
    @State private var previewTruncated = false
    @State private var previewLine: Int?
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
    @State private var isShowingThinkingSheet = false
    @State private var isShowingPermissionSheet = false
    @State private var pendingAutoPermissionConfirm = false
    @State private var showingAutoPermissionConfirm = false
    @State private var isShowingCommandsSheet = false
    @State private var isShowingCompactSheet = false
    @State private var compactInstruction = ""
    @State private var selectedSkill: KimiSkill?
    @State private var pendingQueueEditID: String?
    @State private var pendingTakeoverOutboxID: String?
    @State private var mentionSearchTask: Task<Void, Never>?
    @State private var isContinuing = false
    @State private var shareMarkdownText: String?
    @State private var isShowingTodoSheet = false
    @State private var isShowingGoalDetail = false
    @State private var isShowingNewGoalSheet = false
    @State private var isShowingContextSheet = false
    @State private var isShowingGitAndChanges = false
    @State private var sessionWarnings: [String] = []
    @State private var formCollection = RemoteRequestCollectionState()
    @State private var formSheetDismissed = false
    @State private var pendingUndoMessage: RemoteMessage?
    @AppStorage("feral.remote.runningSendMode") private var runningSendMode = "steer"
    @State private var openedSubagent: RemoteSubagentTarget?
    @State private var openedBtw: BtwSheetTarget?
    @State private var showingRenameSession = false
    @State private var renameSessionTitle = ""
    @State private var isShowingPromptHistory = false
    @State private var feedbackDetailTarget: FeedbackDetailTarget?
    @State private var loadedDraftScope: String?
    @State private var draftSaveTask: Task<Void, Never>?
    @State private var isSwitchingSessionDraft = false
    @State private var shareFilePayload: ShareFilePayload?
    @StateObject private var voice = VoiceInputController()
    @State private var boundVoiceKey: VoiceSessionKey?
    @State private var voiceAwakeToken = UUID()
    @Environment(\.scenePhase) private var scenePhase

    private var liveSession: RemoteSession {
        store.selectedSessionID == session.id ? (store.selectedSession ?? session) : session
    }

    private var draftScopeKey: String {
        RemoteDraftScope.sessionKey(session.id)
    }

    private var worktreePollingKey: String {
        [
            session.id,
            liveSession.worktreeDetail?.setup?.status ?? "",
            store.selectedSessionID == session.id ? "selected" : "",
            scenePhase == .active ? "active" : "inactive",
        ].joined(separator: "|")
    }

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
                    if !sessionWarnings.isEmpty {
                        SessionWarningsBar(warnings: sessionWarnings) {
                            sessionWarnings = []
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                    }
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
                        },
                        continueHint: showsContinueBar
                            ? KimiCommandRouter.continueHint(for: store.currentTurnOutcome)
                            : nil,
                        isContinuing: isContinuing,
                        onContinue: showsContinueBar ? { continueCurrentSession() } : nil,
                        sessionID: session.id,
                        onUndoMessage: store.supportsKimiInteractions
                            && store.selectedSessionID == session.id
                            ? { message in pendingUndoMessage = message } : nil,
                        onQuoteMessage: { text in
                            appendDraftBelow(Self.quotedDraftText(text))
                        },
                        onDownloadFile: { file in
                            await downloadAttachment(file)
                        },
                        loadToolMedia: { ref in
                            await store.loadMediaData(
                                sessionID: ref.sessionID, fileID: ref.fileID
                            )
                        },
                        loadRemoteImageData: { sid, fileID in
                            await store.loadMediaData(sessionID: sid, fileID: fileID)
                        },
                        resolveLinkMetadata: resolveLinkMetadata,
                        turnFilesState: { turn in
                            store.turnFilesViewState(sessionID: session.id, turn: turn)
                        },
                        onLoadTurnFiles: { turn in
                            _Concurrency.Task {
                                await store.loadTurnDiffSummary(
                                    sessionID: session.id, turn: turn
                                )
                            }
                        },
                        loadTurnFileDiff: { turn, change in
                            try await store.turnFileDiffLinesAndPatch(
                                sessionID: session.id, turn: turn, change: change
                            )
                        },
                        onForkTurn: store.supportsKimiInteractions
                            && store.selectedSessionID == session.id
                            ? { turnNumber in forkFromTurn(turnNumber) } : nil,
                        supportsFeedback: store.canUseKimiFeedback,
                        feedbackState: { turn in
                            store.kimiFeedbackState(
                                sessionID: session.id,
                                turnID: turn.sourceTurnID ?? turn.id
                            )
                        },
                        onFeedbackUp: { turn in
                            handleFeedback(turn, rating: "up")
                        },
                        onFeedbackDown: { turn in
                            handleFeedback(turn, rating: "down")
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
                VStack(alignment: .leading, spacing: 6) {
                    if let notice = KimiLongTextPolicy.notice(for: draft) {
                        Text(notice.message)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(.secondary.opacity(0.1), in: Capsule())
                            .padding(.horizontal, 16)
                            .accessibilityIdentifier("remote.longPasteNotice")
                    }
                    kimiComposerHeader
                    composer
                }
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
        .sheet(isPresented: formSheetPresented) {
            pendingFormSheetContent
        }
        .onChange(of: store.pendingForms.map(\.id)) { oldIDs, newIDs in
            formCollection.prune(validIDs: Set(newIDs))
            if RemoteRequestPresentation.formSheetDismissalResets(oldIDs: oldIDs, newIDs: newIDs) {
                formSheetDismissed = false
            }
        }
        .sheet(item: $openedSubagent) { target in
            RemoteSubagentSheet(store: store, target: target)
        }
        .sheet(item: $openedBtw, onDismiss: { openedBtw = nil }) { target in
            BtwChatSheet(
                server: store.server,
                rootSessionID: session.id,
                btwAgentID: target.agentID,
                initialQuestion: target.initialQuestion,
                store: store
            )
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
        .sheet(isPresented: $isShowingThinkingSheet) {
            KimiThinkingSheet(
                options: currentModelInfo?.variants ?? [],
                selected: currentThinkingValue,
                onSelect: { option in
                    _Concurrency.Task { await store.switchThinkingEffort(option) }
                }
            )
        }
        .sheet(isPresented: $isShowingPermissionSheet, onDismiss: {
            if pendingAutoPermissionConfirm {
                pendingAutoPermissionConfirm = false
                showingAutoPermissionConfirm = true
            }
        }) {
            KimiPermissionSheet(current: store.currentPermissionMode) { mode in
                if mode == "auto" {
                    pendingAutoPermissionConfirm = true
                    isShowingPermissionSheet = false
                } else {
                    _Concurrency.Task { await store.switchPermissionMode(mode) }
                    isShowingPermissionSheet = false
                }
            }
        }
        .confirmationDialog(
            "切换到完全自动模式？",
            isPresented: $showingAutoPermissionConfirm,
            titleVisibility: .visible
        ) {
            Button("仍要切换", role: .destructive) {
                _Concurrency.Task { await store.switchPermissionMode("auto") }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(KimiPermissionModeOption.autoStrongConfirmationMessage)
        }
        .sheet(isPresented: $isShowingCommandsSheet) {
            KimiCommandsSheet(
                sections: KimiCommandRouter.menuSections(
                    skills: store.skills,
                    experimentalTower: store.kimiExperimentalTowerEnabled
                ),
                onSelectBuiltin: { item in
                    isShowingCommandsSheet = false
                    if item.acceptsInput {
                        draft = item.title + " "
                    } else if let action = item.action {
                        _Concurrency.Task {
                            await store.performSlashAction(
                                action, sessionID: session.id,
                                onDraftText: { appendDraftBelow($0) },
                                onOpenedSession: { created in onSessionCreated(created) }
                            )
                        }
                    }
                },
                onSelectSkill: { skill in
                    selectedSkill = skill
                    isShowingCommandsSheet = false
                }
            )
        }
        .sheet(isPresented: $isShowingCompactSheet) {
            KimiCompactSheet(instruction: $compactInstruction) {
                let instruction = compactInstruction
                compactInstruction = ""
                isShowingCompactSheet = false
                _Concurrency.Task { await store.compactContext(instruction: instruction) }
            }
        }
        .sheet(isPresented: $isShowingTodoSheet) {
            TodoChecklistSheet(items: store.currentTodos)
        }
        .sheet(isPresented: $isShowingGoalDetail) {
            if let goal = store.currentGoal {
                GoalDetailSheet(
                    goal: goal,
                    onEdit: { await store.editGoal(objective: $0) },
                    onCancel: { await store.controlGoal("cancel") }
                )
            }
        }
        .sheet(isPresented: $isShowingNewGoalSheet) {
            NewGoalSheet(
                permissionMode: store.currentPermissionMode,
                onCreate: { await store.createGoal(objective: $0) },
                onCancelExistingGoal: { await store.controlGoal("cancel") }
            )
        }
        .sheet(isPresented: $isShowingContextSheet) {
            ContextBreakdownSheet(store: store, sessionID: session.id)
        }
        .sheet(isPresented: $isShowingGitAndChanges) {
            GitAndChangesSheet(
                store: store, sessionID: session.id, directory: session.directory
            )
        }
        .sheet(isPresented: $isShowingPromptHistory) {
            PromptHistorySheet(store: store, sessionID: session.id) { text in
                appendDraftBelow(text)
            }
        }
        .sheet(item: $feedbackDetailTarget) { target in
            KimiFeedbackDetailsSheet { reasons, content in
                await store.submitKimiFeedbackDetails(
                    sessionID: session.id, turnID: target.turnID,
                    reasons: reasons, content: content
                )
            }
        }
        .sheet(item: $shareFilePayload) { payload in
            RemoteShareSheet(items: [payload.url])
        }
        .alert("重命名会话", isPresented: $showingRenameSession) {
            TextField("标题", text: $renameSessionTitle)
            Button("取消", role: .cancel) {}
            Button("保存") {
                let title = renameSessionTitle
                _Concurrency.Task {
                    await store.renameSession(liveSession, title: title)
                }
            }
        }
        .alert(
            "撤回从这里开始？",
            isPresented: Binding(
                get: { pendingUndoMessage != nil },
                set: { if !$0 { pendingUndoMessage = nil } }
            ),
            presenting: pendingUndoMessage
        ) { message in
            Button("撤回", role: .destructive) {
                pendingUndoMessage = nil
                _Concurrency.Task {
                    _ = await store.undoFromMessage(
                        message, onDraftText: { appendDraftBelow($0) }
                    )
                }
            }
            Button("取消", role: .cancel) { pendingUndoMessage = nil }
        } message: { _ in
            Text("撤销后，这条消息及之后的会话内容会从上下文中移除，这条消息的原文会放回输入框；已修改的文件和代码不受影响。")
        }
        .confirmationDialog(
            "编辑排队消息",
            isPresented: Binding(
                get: { pendingQueueEditID != nil },
                set: { if !$0 { pendingQueueEditID = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingQueueEditID
        ) { id in
            Button("撤回并编辑") {
                pendingQueueEditID = nil
                _Concurrency.Task {
                    if let text = await store.takeBackQueuedItem(id) {
                        appendDraftBelow(text)
                    }
                }
            }
            Button("取消", role: .cancel) { pendingQueueEditID = nil }
        } message: { _ in
            Text("撤回这条排队消息并放回输入框编辑？")
        }
        .alert(
            "接管并重发",
            isPresented: Binding(
                get: { pendingTakeoverOutboxID != nil },
                set: { if !$0 { pendingTakeoverOutboxID = nil } }
            )
        ) {
            Button("接管并重发", role: .destructive) {
                if let id = pendingTakeoverOutboxID {
                    pendingTakeoverOutboxID = nil
                    _Concurrency.Task { await store.takeoverAndRetryOutbox(id) }
                }
            }
            Button("取消", role: .cancel) { pendingTakeoverOutboxID = nil }
        } message: {
            Text("会话仍被占用。如果另一个 Kimi Code 进程仍在运行，接管可能会导致会话记录错乱。确定要接管吗？")
        }
        .sheet(
            isPresented: Binding(
                get: { shareMarkdownText != nil },
                set: { if !$0 { shareMarkdownText = nil } }
            )
        ) {
            RemoteShareSheet(items: [shareMarkdownText ?? ""])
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
            if store.supportsKimiInteractions {
                await store.loadSkills(sessionID: session.id)
                if let kimi = store.diagnosticsAPI.kimiFeature,
                   !Task.isCancelled, store.selectedSessionID == session.id {
                    let loaded = (try? await kimi.sessionWarnings(
                        server: store.server, sessionID: session.id
                    )) ?? []
                    if !Task.isCancelled, store.selectedSessionID == session.id {
                        sessionWarnings = loaded
                    }
                }
            }
            await loadDraftIfNeeded()
        }
        .task(id: worktreePollingKey) {
            guard store.supportsKimiInteractions,
                  store.selectedSessionID == session.id,
                  liveSession.worktreeDetail?.setup?.status == "running"
            else { return }
            while !_Concurrency.Task.isCancelled {
                try? await _Concurrency.Task.sleep(for: .seconds(3))
                if _Concurrency.Task.isCancelled { return }
                guard store.selectedSessionID == session.id else { return }
                if scenePhase != .active { continue }
                await store.refreshSession(session.id)
                let status = store.sessions.first(where: { $0.id == session.id })?
                    .worktreeDetail?.setup?.status
                if status != "running" { return }
            }
        }
        .onDisappear {
            store.setDetailVisible(false)
            flushDraftOnDisappear()
            mentionSearchTask?.cancel()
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
        .onChange(of: store.pendingDraftText) { _, text in
            guard let text, store.selectedSessionID == session.id else { return }
            appendDraftBelow(text)
            store.clearPendingDraftText()
        }
        .onChange(of: store.pendingUndoMessage) { _, pending in
            guard pending != nil else { return }
            if let message = store.consumePendingUndoMessage() {
                pendingUndoMessage = message
            }
        }
        .onChange(of: store.pendingFeedbackDetailTurnID) { _, turnID in
            guard turnID != nil else { return }
            if let id = store.consumePendingFeedbackDetailTurnID() {
                feedbackDetailTarget = FeedbackDetailTarget(turnID: id)
            }
        }
        .onChange(of: store.requestsModelPicker) { _, requested in
            guard requested else { return }
            isShowingModelPicker = true
            store.dismissModelPickerRequest()
        }
        .onChange(of: store.shareMarkdownPayload) { _, payload in
            guard let payload else { return }
            shareMarkdownText = payload
            _ = store.consumeShareMarkdownPayload()
        }
        .onChange(of: draft) { _, text in
            scheduleDraftSave()
            guard store.supportsKimiInteractions,
                  let query = KimiMentionQuery.activeQuery(in: text)
            else { return }
            mentionSearchTask?.cancel()
            let directory = session.directory
            mentionSearchTask = Task {
                try? await Task.sleep(for: .milliseconds(70))
                guard !Task.isCancelled else { return }
                await store.loadMentionFiles(directory: directory, query: query)
            }
        }
        .onChange(of: selectedServerFiles) { _, _ in
            scheduleDraftSave()
        }
        .onChange(of: session.id) { oldID, _ in
            resetForSessionChange(previousSessionID: oldID)
        }
        .observesKeyboardVisibility($keyboardVisible)
        .sheet(item: Binding(
            get: { previewFile.map(RemoteFilePreviewRequest.init) },
            set: { if $0 == nil { previewFile = nil } }
        )) { item in
            RemoteFilePreviewSheet(
                path: item.path,
                content: previewContent,
                isTruncated: previewTruncated,
                focusLine: previewLine,
                onDownloadFull: {
                    let path = item.path
                    previewFile = nil
                    _Concurrency.Task {
                        try? await _Concurrency.Task.sleep(for: .milliseconds(300))
                        await openQuickLookFileAsync(path)
                    }
                }
            ) {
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

    private var showsContinueBar: Bool {
        store.selectedSessionID == session.id
            && store.canContinueCurrentSession
            && !store.isSelectedSessionWorking
    }

    private func continueCurrentSession() {
        guard !isContinuing else { return }
        isContinuing = true
        _Concurrency.Task {
            await store.continueCurrentSession()
            isContinuing = false
        }
    }

    private func appendDraftBelow(_ text: String) {
        draft = RemoteOutboxEditMerge.textBelow(existing: draft, restored: text)
    }

    static func quotedDraftText(_ text: String) -> String {
        let quoted = text.components(separatedBy: "\n")
            .map { $0.isEmpty ? ">" : "> \($0)" }
            .joined(separator: "\n")
        return quoted + "\n\n"
    }

    private func downloadAttachment(_ file: RemoteFileReference) async {
        guard let fileID = file.fileID, !fileID.isEmpty else {
            if !file.path.isEmpty { openFile(file.path) }
            return
        }
        let sessionID = session.id
        let trimmedName = file.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawName = trimmedName.isEmpty
            ? (file.path as NSString).lastPathComponent
            : file.name
        let safeName = RemoteKimiExport.safeAttachmentFilename(rawName)
        do {
            let data = try await store.downloadRemoteFile(
                fileID: fileID, sessionID: sessionID
            )
            previewTemp.cleanup()
            let url = try previewTemp.write(data, name: safeName)
            quickLookURL = url
        } catch {
            showToast(RemoteKimiExport.attachmentErrorMessage(error))
        }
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

    /// 当前思考档：优先 store 的实时值，回退模型默认档/首个可用档。
    private var currentThinkingValue: String? {
        guard let model = currentModelInfo else {
            return store.currentThinkingEffort ?? currentModelVariant
        }
        if let stored = store.currentThinkingEffort ?? currentModelVariant,
           model.variants.contains(stored) {
            return stored
        }
        if let fallback = model.defaultEffort, !fallback.isEmpty,
           model.variants.isEmpty || model.variants.contains(fallback) {
            return fallback
        }
        return model.variants.first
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

    @ViewBuilder
    private var modelPickerPanel: some View {
        Group {
            if store.supportsKimiInteractions {
                KimiModelPickerPanel(
                    models: store.models,
                    selectedModelID: currentModelInfo?.id,
                    selectedThinking: currentThinkingValue,
                    onSelectModel: { model in selectModel(model) },
                    onSelectThinking: { option in
                        _Concurrency.Task { await store.switchThinkingEffort(option) }
                    }
                )
            } else {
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
            }
        }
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
        // 新模型支持当前档位时沿用；否则 Kimi 带上新模型默认档，避免旧 effort 不被支持。
        let currentThinking = store.currentThinkingEffort ?? currentModelVariant
        let variant: String?
        if let currentThinking, model.variants.contains(currentThinking) {
            variant = currentThinking
        } else if let fallback = model.defaultEffort, !fallback.isEmpty,
                  model.variants.isEmpty || model.variants.contains(fallback) {
            variant = fallback
        } else {
            variant = nil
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
                await store.send(to: session.id, text: value, onUserMessageAppended: { messageID in
                    scroll.userDidSend()
                    scroll.pinToTop(messageID)
                })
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

    private func resetForSessionChange(previousSessionID: String? = nil) {
        isSwitchingSessionDraft = true
        let oldText = draft
        let oldFiles = currentUploadedDraftFiles()
        draftSaveTask?.cancel()
        draftSaveTask = nil
        if let previousSessionID, !previousSessionID.isEmpty {
            let previousScope = loadedDraftScope
                ?? RemoteDraftScope.sessionKey(previousSessionID)
            _Concurrency.Task {
                await store.saveDraft(scopeKey: previousScope, text: oldText, files: oldFiles)
            }
        }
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
        previewTruncated = false
        previewLine = nil
        isShowingGitAndChanges = false
        quickLookURL = nil
        previewTemp.cleanup()
        isShowingModelPicker = false
        isShowingThinkingSheet = false
        isShowingPermissionSheet = false
        pendingAutoPermissionConfirm = false
        showingAutoPermissionConfirm = false
        isShowingCommandsSheet = false
        isShowingCompactSheet = false
        compactInstruction = ""
        selectedSkill = nil
        pendingQueueEditID = nil
        pendingTakeoverOutboxID = nil
        mentionSearchTask?.cancel()
        mentionSearchTask = nil
        isContinuing = false
        shareMarkdownText = nil
        isShowingTodoSheet = false
        isShowingGoalDetail = false
        isShowingNewGoalSheet = false
        isShowingContextSheet = false
        sessionWarnings = []
        pendingUndoMessage = nil
        isShowingNewSession = false
        showingProjectMenu = false
        openedSubagent = nil
        openedBtw = nil
        isRetrying = false
        voice.cancel()
        speaker.stop()
        loadDraftForNewSession()
    }

    private func loadDraftForNewSession() {
        let newScope = RemoteDraftScope.sessionKey(session.id)
        loadedDraftScope = newScope
        _Concurrency.Task {
            let record = await store.loadDraft(scopeKey: newScope)
            await MainActor.run {
                guard loadedDraftScope == newScope, draft.isEmpty else {
                    isSwitchingSessionDraft = false
                    return
                }
                draft = record?.text ?? ""
                if let files = record?.files, selectedServerFiles.isEmpty {
                    selectedServerFiles = files
                }
                isSwitchingSessionDraft = false
            }
        }
    }

    private func loadDraftIfNeeded() async {
        let scope = RemoteDraftScope.sessionKey(session.id)
        guard loadedDraftScope != scope else { return }
        loadedDraftScope = scope
        let record = await store.loadDraft(scopeKey: scope)
        await MainActor.run {
            guard loadedDraftScope == scope, store.selectedSessionID == session.id else { return }
            if draft.isEmpty {
                draft = record?.text ?? ""
            }
            if selectedServerFiles.isEmpty, let files = record?.files {
                selectedServerFiles = files
            }
        }
    }

    private func currentUploadedDraftFiles() -> [RemoteFileReference] {
        (remoteFiles.compactMap(\.reference) + selectedServerFiles).filter { file in
            guard let fileID = file.fileID else { return false }
            return !fileID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private func scheduleDraftSave() {
        guard loadedDraftScope != nil, !isSwitchingSessionDraft else { return }
        draftSaveTask?.cancel()
        let scope = loadedDraftScope ?? draftScopeKey
        let text = draft
        let files = currentUploadedDraftFiles()
        draftSaveTask = _Concurrency.Task {
            try? await _Concurrency.Task.sleep(for: .milliseconds(300))
            guard !_Concurrency.Task.isCancelled else { return }
            await store.saveDraft(scopeKey: scope, text: text, files: files)
        }
    }

    private func flushDraftOnDisappear() {
        guard let scope = loadedDraftScope else { return }
        draftSaveTask?.cancel()
        draftSaveTask = nil
        let text = draft
        let files = currentUploadedDraftFiles()
        _Concurrency.Task {
            await store.saveDraft(scopeKey: scope, text: text, files: files)
        }
    }

    private func clearDraftForCurrentScope() {
        draftSaveTask?.cancel()
        draftSaveTask = nil
        let scope = draftScopeKey
        loadedDraftScope = scope
        _Concurrency.Task {
            await store.clearDraft(scopeKey: scope)
        }
    }

    private func handleFeedback(_ turn: RemoteTurn, rating: String) {
        let turnID = turn.sourceTurnID ?? turn.id
        let replyID = turn.assistants.last?.id
        _Concurrency.Task {
            if rating == "up" {
                let result = await store.toggleKimiFeedbackUp(
                    sessionID: session.id, turnID: turnID, replyID: replyID
                )
                if case let .failed(message) = result { showToast(message) }
            } else {
                let result = await store.toggleKimiFeedbackDown(
                    sessionID: session.id, turnID: turnID, replyID: replyID
                )
                if case .down = result {
                    feedbackDetailTarget = FeedbackDetailTarget(turnID: turnID)
                } else if case let .failed(message) = result {
                    showToast(message)
                }
            }
        }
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
                    if store.supportsKimiInteractions {
                        Button {
                            isShowingContextSheet = true
                        } label: {
                            Label {
                                Text(contextText)
                                    .monospacedDigit()
                            } icon: {
                                Image(systemName: "gauge.with.dots.needle.67percent")
                                    .foregroundStyle(contextColor)
                            }
                        }
                        .accessibilityLabel(contextAccessibilityLabel)
                        .accessibilityIdentifier("remote.contextMenu")
                    } else {
                        Label {
                            Text(contextText)
                                .monospacedDigit()
                        } icon: {
                            Image(systemName: "gauge.with.dots.needle.67percent")
                                .foregroundStyle(contextColor)
                        }
                        .accessibilityLabel(contextAccessibilityLabel)
                    }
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
                if store.supportsKimiInteractions {
                    Button {
                        isShowingGitAndChanges = true
                    } label: {
                        Label("代码与 Git 变更…", systemImage: "arrow.triangle.branch")
                    }
                    .disabled(store.phase != .connected)
                    .accessibilityIdentifier("remote.gitChangesMenu")
                }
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
            if store.supportsKimiInteractions {
                Section("上下文与技能") {
                    Button {
                        openBtw(question: nil)
                    } label: {
                        Label("旁路速问（不打断当前任务）", systemImage: "bubble.left.and.bubble.right")
                    }
                    .disabled(store.phase != .connected)
                    .accessibilityIdentifier("remote.btwMenu")
                    Button {
                        isShowingNewGoalSheet = true
                    } label: {
                        Label("设定目标…", systemImage: "target")
                    }
                    .accessibilityIdentifier("remote.goalMenu")
                    Button {
                        isShowingCompactSheet = true
                    } label: {
                        Label("压缩上下文", systemImage: "rectangle.compress.vertical")
                    }
                    .accessibilityIdentifier("remote.compactMenu")
                    Button {
                        isShowingCommandsSheet = true
                    } label: {
                        Label("命令与技能", systemImage: "terminal")
                    }
                    Button {
                        isShowingPromptHistory = true
                    } label: {
                        Label("历史输入", systemImage: "clock.arrow.circlepath")
                    }
                    .accessibilityIdentifier("remote.promptHistoryMenu")
                    if store.kimiExperimentalTowerEnabled {
                        Toggle(isOn: Binding(
                            get: { store.currentTowerMode == true },
                            set: { enabled in _Concurrency.Task { await store.setTowerMode(enabled) } }
                        )) {
                            Label("Tower 模式", systemImage: "square.stack.3d.down.right")
                        }
                    }
                }
                Section("会话操作") {
                    Button {
                        renameSessionTitle = liveSession.displayTitle
                        showingRenameSession = true
                    } label: {
                        Label("重命名会话", systemImage: "pencil")
                    }
                    .disabled(store.phase != .connected)
                    .accessibilityIdentifier("remote.renameMenu")
                    Button {
                        _Concurrency.Task { _ = await store.generateSessionTitle(sessionID: session.id) }
                    } label: {
                        Label("智能生成标题", systemImage: "wand.and.stars")
                    }
                    .disabled(store.phase != .connected)
                    .accessibilityIdentifier("remote.generateTitleMenu")
                    Button {
                        _Concurrency.Task {
                            if let forked = await store.forkSessionFromTurn(
                                sessionID: session.id, turnNumber: nil
                            ) {
                                onSessionCreated(forked)
                            }
                        }
                    } label: {
                        Label("Fork 当前会话", systemImage: "arrow.triangle.branch")
                    }
                    .disabled(store.phase != .connected)
                    .accessibilityIdentifier("remote.forkSessionMenu")
                    Button {
                        _Concurrency.Task {
                            await store.archiveSession(
                                liveSession, archived: !isCurrentSessionArchived
                            )
                        }
                    } label: {
                        Label(isCurrentSessionArchived ? "取消归档" : "归档会话",
                              systemImage: isCurrentSessionArchived
                                ? "tray.and.arrow.up" : "archivebox")
                    }
                    .disabled(store.phase != .connected)
                    Button {
                        _Concurrency.Task {
                            shareMarkdownText = await store.shareMarkdown(for: liveSession)
                        }
                    } label: {
                        Label("分享 Markdown", systemImage: "square.and.arrow.up")
                    }
                    Button {
                        _Concurrency.Task {
                            guard let data = await store.exportDiagnosticZip(liveSession) else {
                                showToast(store.sessionActionError ?? "导出诊断包失败")
                                return
                            }
                            do {
                                let url = try RemoteKimiExport.writeDiagnosticZip(
                                    data,
                                    title: liveSession.displayTitle,
                                    sessionID: liveSession.id
                                )
                                shareFilePayload = ShareFilePayload(url: url)
                            } catch {
                                showToast("导出诊断包失败：\(error.localizedDescription)")
                            }
                        }
                    } label: {
                        Label("导出诊断包 (.zip，含日志)", systemImage: "archivebox")
                    }
                    .accessibilityIdentifier("remote.exportZipMenu")
                    Button {
                        _Concurrency.Task { _ = await store.reloadSessionConfig(sessionID: session.id) }
                    } label: {
                        Label("重新加载会话配置", systemImage: "arrow.clockwise")
                    }
                    .disabled(store.phase != .connected || isCurrentSessionArchived)
                    .accessibilityIdentifier("remote.reloadSessionMenu")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 18, weight: .medium))
        }
        .accessibilityLabel("会话信息")
    }

    private var isCurrentSessionArchived: Bool {
        store.archivedSessions.contains { $0.id == session.id }
    }

    private var formSheetPresented: Binding<Bool> {
        Binding(
            get: { !store.pendingForms.isEmpty && !formSheetDismissed },
            set: { isPresented in formSheetDismissed = !isPresented }
        )
    }

    private var pendingFormSheetContent: some View {
        RemotePendingFormSheet(
            forms: store.pendingForms,
            selectedSessionID: store.selectedSessionID,
            collection: $formCollection,
            onReplyForm: { form, answer in
                _Concurrency.Task { await store.replyForm(form, answer: answer) }
            },
            onCancelForm: { form in
                _Concurrency.Task { await store.cancelForm(form) }
            },
            onMinimize: { formSheetDismissed = true }
        )
    }

    private var reopenQuestionsCapsule: some View {
        Button {
            formSheetDismissed = false
        } label: {
            Label(reopenQuestionsTitle, systemImage: "questionmark.bubble.fill")
                .font(.subheadline)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.secondary.opacity(0.1), in: Capsule())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .accessibilityIdentifier("remote.reopenQuestionSheet")
    }

    private var reopenQuestionsTitle: String {
        guard store.pendingForms.count == 1 else {
            return "查看待回答问题 (\(store.pendingForms.count))"
        }
        return store.pendingForms.first?.title ?? "查看问题"
    }

    @ViewBuilder
    private var bottomBanners: some View {
        if let worktree = liveSession.worktreeDetail {
            WorktreeStatusCard(
                store: store,
                session: liveSession,
                worktree: worktree
            ) { text in
                appendDraftBelow(text)
            }
            .padding(.horizontal, 12)
        }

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
            forms: [],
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

        if formSheetDismissed, !store.pendingForms.isEmpty {
            reopenQuestionsCapsule
        }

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
            RemoteInboxRows(
                items: store.inbox,
                showsKimiChrome: store.supportsKimiInteractions,
                supportsQueueActions: store.supportsKimiInteractions && store.canUseQueueFrames,
                onSteer: { id in
                    _Concurrency.Task { await store.steerQueuedPrompts([id]) }
                },
                onEdit: { id in
                    pendingQueueEditID = id
                },
                onMove: { id, direction in
                    _Concurrency.Task { _ = await store.moveInboxItem(id, direction: direction) }
                },
                onCancel: { id in
                    _Concurrency.Task { await store.cancelInbox(id) }
                }
            )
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
            } onTakeover: { id in
                pendingTakeoverOutboxID = id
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

        kimiStatusBanners
    }

    /// 实时状态横幅：Retry / Notice / Goal 紧凑排列在输入框正上方。
    @ViewBuilder
    private var kimiStatusBanners: some View {
        if store.supportsKimiInteractions, store.selectedSessionID == session.id {
            let retry = store.currentRetryText
            let notice = store.latestNotice?.sessionID == session.id ? store.latestNotice : nil
            let goal = store.currentGoal
            if retry != nil || notice != nil || goal != nil {
                VStack(alignment: .leading, spacing: 6) {
                    if let retry {
                        RemoteRetryBanner(text: retry)
                    }
                    if let notice {
                        RemoteNoticeBannerView(
                            notice: notice,
                            showsModelSwitch: Self.noticeSuggestsModelSwitch(notice)
                                || store.currentMissingModel != nil,
                            onDismiss: { store.dismissNotice() },
                            onSwitchModel: { isShowingModelPicker = true }
                        )
                        .id(notice.id)
                    }
                    if let goal {
                        GoalStatusBar(
                            goal: goal,
                            onPause: {
                                _Concurrency.Task { await store.controlGoal("pause") }
                            },
                            onResume: {
                                _Concurrency.Task { await store.controlGoal("resume") }
                            },
                            onOpenDetail: { isShowingGoalDetail = true }
                        )
                    }
                }
                .padding(.horizontal, 12)
            }
        }
    }

    private static func noticeSuggestsModelSwitch(_ notice: RemoteNoticeBanner) -> Bool {
        notice.code == "model_not_configured" || notice.code == "model.not_configured"
    }

    @ViewBuilder
    private var kimiComposerHeader: some View {
        if store.supportsKimiInteractions, store.selectedSessionID == session.id {
            VStack(alignment: .leading, spacing: 6) {
                if openedBtw == nil,
                   let activeBtw = store.activeBtwHandles(for: session.id).last {
                    Button {
                        openedBtw = BtwSheetTarget(
                            agentID: activeBtw.agentID, initialQuestion: nil
                        )
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "lock.fill")
                                .font(.caption2)
                            Text("旁路对话进行中 · 点开继续")
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.secondary.opacity(0.1), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 16)
                    .accessibilityIdentifier("remote.btwCapsule")
                }

                if let skill = selectedSkill {
                    HStack(spacing: 6) {
                        Image(systemName: "wand.and.stars")
                        Text("Skill · \(skill.name)")
                            .font(.caption.weight(.semibold))
                        if !skill.source.isEmpty {
                            Text(skill.source)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 6)
                        Button {
                            selectedSkill = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("取消选中技能")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.secondary.opacity(0.1), in: Capsule())
                    .padding(.horizontal, 16)
                    .accessibilityIdentifier("remote.skillChip")
                }

                if store.currentCompacting {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("正在压缩上下文…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 16)
                }
                if store.currentPendingCompaction != nil {
                    HStack(spacing: 6) {
                        Image(systemName: "clock")
                        Text("已预约本轮后压缩")
                            .font(.caption)
                        Button("取消") {
                            _Concurrency.Task { await store.cancelScheduledCompaction() }
                        }
                        .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if let model = currentModelInfo, !model.variants.isEmpty {
                            Button {
                                isShowingThinkingSheet = true
                            } label: {
                                chipLabel(
                                    "思考 · \(KimiCommandRouter.thinkingTitle(currentThinkingValue))",
                                    systemImage: "sparkles"
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("remote.kimi.thinking")
                        }

                        Button {
                            isShowingPermissionSheet = true
                        } label: {
                            chipLabel(
                                "权限 · \(KimiPermissionModeOption.title(for: store.currentPermissionMode))",
                                systemImage: "lock.shield"
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("remote.kimi.permission")

                        planChip

                        Button {
                            isShowingCommandsSheet = true
                        } label: {
                            chipLabel("命令与技能", systemImage: "terminal")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("remote.kimi.commands")

                        if store.kimiExperimentalTowerEnabled {
                            towerChip
                        }

                        if !store.currentTodos.isEmpty {
                            TodoProgressCapsule(items: store.currentTodos) {
                                isShowingTodoSheet = true
                            }
                        }

                        if let usage = store.contextUsage {
                            contextChip(usage: usage)
                        }

                        if isSessionWorking {
                            runningSendModeControl
                        }
                    }
                    .padding(.horizontal, 12)
                }
            }
        }
    }

    private func chipLabel(
        _ title: String, systemImage: String, active: Bool = false, tint: Color = .secondary
    ) -> some View {
        Label(title, systemImage: systemImage)
            .font(.caption.weight(.medium))
            .lineLimit(1)
            .foregroundStyle(active ? tint : Color.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                active ? tint.opacity(0.16) : Color.secondary.opacity(0.1),
                in: Capsule()
            )
    }

    private func contextChip(usage: RemoteContextUsage) -> some View {
        let percent = RemoteContextFormatting.percent(
            used: usage.tokens, limit: store.contextLimit
        )
        let tint: Color = (percent ?? 0) >= 95
            ? .red : ((percent ?? 0) >= 80 ? .orange : .secondary)
        return Button {
            isShowingContextSheet = true
        } label: {
            chipLabel(
                RemoteContextFormatting.chipTitle(
                    used: usage.tokens, limit: store.contextLimit
                ),
                systemImage: "gauge.with.dots.needle.67percent",
                active: (percent ?? 0) >= 80,
                tint: tint
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(contextAccessibilityLabel)
        .accessibilityIdentifier("remote.kimi.context")
    }

    private var planChip: some View {
        let active = store.currentPlanMode == true
        return Button {
            _Concurrency.Task { await store.setPlanMode(!active) }
        } label: {
            chipLabel("计划", systemImage: "checklist", active: active, tint: .indigo)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("计划模式")
        .accessibilityValue(active ? "已开启" : "已关闭")
        .accessibilityIdentifier("remote.kimi.plan")
    }

    private var towerChip: some View {
        let active = store.currentTowerMode == true
        return Button {
            _Concurrency.Task { await store.setTowerMode(!active) }
        } label: {
            chipLabel("Tower", systemImage: "square.stack.3d.down.right", active: active, tint: .purple)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("remote.kimi.tower")
    }

    private var runningSendModeControl: some View {
        HStack(spacing: 2) {
            runningSendModeButton("插话", value: "steer")
            runningSendModeButton("排队", value: "queue")
        }
        .padding(2)
        .background(.secondary.opacity(0.1), in: Capsule())
        .accessibilityIdentifier("remote.runningSendMode")
    }

    private func runningSendModeButton(_ title: String, value: String) -> some View {
        let active = runningSendMode == value
        return Button {
            runningSendMode = value
        } label: {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(active ? Color.primary : Color.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(active ? Color(uiColor: .systemBackground) : Color.clear, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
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
            commands: normalizedComposerCommands,
            mentionFiles: store.mentionFiles.filter { !$0.isDirectory },
            onPickMentionFile: store.supportsKimiInteractions
                ? { file in insertRemoteMention(file.path) }
                : nil,
            remoteFiles: remoteFiles,
            allowsRemoteUpload: store.supportsFileUpload,
            onRemoveRemoteFile: removeRemoteFile,
            onRetryRemoteFile: retryRemoteFile,
            onPickRemoteFiles: { isPickingRemoteFiles = true },
            onUploadRemoteFiles: { isImportingRemoteFiles = true },
            onSendDelivery: { choice in
                runningSendMode = choice.rawValue
                send(choice)
            },
            onShowPromptHistory: store.supportsKimiInteractions
                ? { isShowingPromptHistory = true } : nil
        )
    }

    /// `ChatComposer` 会在命令名前拼 `/`；Kimi 桥接命令本身带前导 `/`，展示前统一去掉避免 `//`。
    private var normalizedComposerCommands: [RemoteCommand] {
        store.commands.map { command in
            RemoteCommand(
                name: command.name.hasPrefix("/")
                    ? String(command.name.dropFirst())
                    : command.name,
                description: command.description
            )
        }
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
        if store.supportsKimiInteractions,
           let limitMessage = KimiLongTextPolicy.overLimitMessage(for: text, gates: store.kimiGates) {
            showToast(limitMessage)
            return
        }
        let images = pendingImages + restoredOutboxImages
        let files = remoteFiles.compactMap(\.reference) + restoredOutboxFiles + selectedServerFiles
        if let skill = selectedSkill, store.supportsKimiInteractions {
            guard images.isEmpty, files.isEmpty else {
                showToast("技能消息暂不支持图片或文件附件。")
                return
            }
            if let selectedDelivery { runningSendMode = selectedDelivery.rawValue }
            let args = text
            let plan = KimiCommandRouter.skillInvocationPlan(skill: skill, args: args)
            draft = ""
            attachments = []
            remoteFiles = []
            restoredOutboxFiles = []
            selectedServerFiles = []
            restoredOutboxImages = []
            editingOutboxIDs = []
            uploadTasks.removeAll()
            selectedSkill = nil
            clearDraftForCurrentScope()
            _Concurrency.Task {
                do {
                    _ = try await store.activateSkill(
                        sessionID: session.id, skill: skill, args: args
                    )
                } catch {
                    selectedSkill = skill
                    switch plan {
                    case .activate:
                        if !args.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            appendDraftBelow(args)
                        }
                    case .prompt:
                        // 带参数技能失败：store 会把 args 写入 pendingDraftText 交由 onChange 回填。
                        if store.pendingDraftText == nil {
                            appendDraftBelow(args)
                        }
                    }
                    showToast(Self.message(error))
                }
            }
            return
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !images.isEmpty || !files.isEmpty else { return }
        // `/btw [问题]`：由浮层接管（复用活跃旁路或新建并自动发问），不走普通 outbox。
        if store.supportsKimiInteractions,
           images.isEmpty, files.isEmpty, editingOutboxIDs.isEmpty,
           let parsed = KimiCommandRouter.parseSlashInput(text, skills: store.skills),
           case let .btw(question) = parsed.action {
            draft = ""
            attachments = []
            remoteFiles = []
            restoredOutboxFiles = []
            selectedServerFiles = []
            restoredOutboxImages = []
            uploadTasks.removeAll()
            clearDraftForCurrentScope()
            openBtw(question: question)
            return
        }
        var delivery = selectedDelivery
        if let selectedDelivery {
            runningSendMode = selectedDelivery.rawValue
        } else if isSessionWorking {
            delivery = runningSendMode == "queue" ? .queue : .steer
        }
        let replacingIDs = Array(editingOutboxIDs)
        draft = ""
        attachments = []
        remoteFiles = []
        restoredOutboxFiles = []
        selectedServerFiles = []
        restoredOutboxImages = []
        editingOutboxIDs = []
        uploadTasks.removeAll()
        clearDraftForCurrentScope()
        _Concurrency.Task {
            await store.sendDraft(RemoteSendDraft(
                sessionID: session.id, text: text, images: images,
                files: files, delivery: delivery
            ), onUserMessageAppended: { messageID in
                scroll.userDidSend()
                scroll.pinToTop(messageID)
            }, replacingOutboxIDs: replacingIDs,
               onDraftText: { appendDraftBelow($0) },
               onOpenedSession: { created in onSessionCreated(created) })
        }
    }

    private func openBtw(question: String?) {
        guard store.supportsKimiInteractions,
              store.server.provider == .kimiCode,
              store.selectedSessionID == session.id
        else { return }
        let trimmed = question?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let initial = trimmed.isEmpty ? nil : trimmed
        store.clearPendingBtwInitialText()
        if let existing = store.activeBtwHandles(for: session.id).last {
            openedBtw = BtwSheetTarget(agentID: existing.agentID, initialQuestion: initial)
            return
        }
        _Concurrency.Task {
            if let handle = await store.createBtwSession(
                sessionID: session.id, initialQuestion: initial
            ) {
                openedBtw = BtwSheetTarget(
                    agentID: handle.agentID, initialQuestion: initial
                )
            }
        }
    }

    private func forkFromTurn(_ turnNumber: Int) {
        _Concurrency.Task {
            if let forked = await store.forkSessionFromTurn(
                sessionID: session.id, turnNumber: turnNumber
            ) {
                onSessionCreated(forked)
            }
        }
    }

    private func resolveLinkMetadata(_ url: URL) async -> RemoteLinkMetadata? {
        guard let kimi = store.diagnosticsAPI.kimiFeature else { return nil }
        let server = store.server
        let gates = store.kimiGates
        // 元数据还没加载（版本未知）时不要写负缓存；已知 <2.11 才由 cache 记 unsupported。
        guard gates.serverVersion != nil else { return nil }
        let canUseMetadata = gates.canUseURLMetadata
        return await UrlTitleCache.shared.resolve(
            serverID: server.id,
            url: url.absoluteString,
            canUseMetadata: canUseMetadata
        ) { raw in
            let result = try await kimi.urlMetadata(server: server, url: raw)
            return (title: result.title, siteName: result.siteName)
        }
    }

    private func openFile(_ file: String) {
        // 按扩展名判断文本/代码/Markdown（绝对路径也先走文本预览）；图片/视频/PDF 等走二进制 QuickLook。
        if RemoteFileTree.isText(path: file) {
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
        previewTruncated = false
        previewLine = nil
        let readPath = Self.resolvedReadPath(
            file, directory: session.directory, provider: store.server.provider
        )
        _Concurrency.Task {
            do {
                let result = try await store.readTextFile(
                    directory: session.directory, path: readPath
                )
                previewContent = .text(result.text)
                previewTruncated = result.truncated
            } catch {
                previewContent = .failure(Self.message(error))
                previewTruncated = false
            }
        }
    }

    private func openQuickLookFile(_ file: String) {
        _Concurrency.Task {
            await openQuickLookFileAsync(file)
        }
    }

    private func openQuickLookFileAsync(_ file: String) async {
        let readPath = Self.resolvedReadPath(
            file, directory: session.directory, provider: store.server.provider
        )
        do {
            let data = try await store.readFileData(
                directory: session.directory, path: readPath
            )
            previewTemp.cleanup()
            let url = try previewTemp.write(
                data, name: RemoteKimiExport.safeAttachmentFilename(
                    (file as NSString).lastPathComponent
                )
            )
            quickLookURL = url
        } catch {
            showToast(RemoteKimiExport.attachmentErrorMessage(error))
        }
    }

    /// Kimi 的 fs:content 接口需要项目内绝对路径；OpenCode 保持相对路径。
    static func resolvedReadPath(
        _ file: String, directory: String, provider: RemoteProvider
    ) -> String {
        RemoteFileTree.resolvedReadPath(file, directory: directory, provider: provider)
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
            // Kimi 走 type:'file' 附件块，不再往正文塞重复的 @absPath。
            return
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
        if remoteFiles[index].reference?.fileID != nil {
            scheduleDraftSave()
        }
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

private struct BtwSheetTarget: Identifiable {
    let id = UUID()
    let agentID: String
    let initialQuestion: String?
}

private struct FeedbackDetailTarget: Identifiable {
    let id = UUID()
    let turnID: String
}

private struct ShareFilePayload: Identifiable {
    let id = UUID()
    let url: URL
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
