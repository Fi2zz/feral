import Foundation
import KimiKit
import Observation
import UniformTypeIdentifiers

nonisolated enum RemoteErrorScope: Sendable {
    case root
    case subagent
}

struct RemoteSendDraft {
    var sessionID: String
    var text: String
    var images: [RemoteImage] = []
    var files: [RemoteFileReference] = []
    var delivery: RemoteDelivery? = nil
    var skills: [KimiSkillRef] = []
}

/// 子代理会话的消息转录只在当前进程内存；不落盘。
nonisolated struct RemoteSubagentTranscript: Equatable, Sendable {
    var messages: [RemoteMessage] = []
    var isLoaded = false
    var isLoading = false
    var error: String?
    /// 服务端删除了这个子会话：保留已加载消息作为快照，但不再拉取和实时更新。
    var isUnavailable = false
}

/// 一台已配对电脑的远程界面状态。所有远程数据只在内存里，server 是唯一真相。
@MainActor
@Observable
final class RemoteMonitorStore {
    enum Phase: Equatable {
        case idle
        case connecting
        case connected
        case disconnected(String)
        case unauthorized
    }

    private(set) var phase: Phase = .idle {
        didSet { phaseDidChange() }
    }
    private(set) var presentedBannerPhase: Phase?
    private var connectedOnce = false
    private var outageStartedAt: Date?
    private var bannerTask: Task<Void, Never>?
    private let bannerGrace: TimeInterval
    private(set) var server: RemoteServer
    private(set) var serverInfo: RemoteServerInfo?
    private(set) var capabilities: RemoteCapabilities
    private(set) var sessions: [RemoteSession] = []
    private(set) var archivedSessions: [RemoteSession] = []
    private(set) var projects: [RemoteProject] = []
    private(set) var showsArchived = false
    private(set) var sessionActionError: String?
    private(set) var commands: [RemoteCommand] = []
    private(set) var models: [RemoteModelInfo] = []
    private(set) var agents: [RemoteAgentInfo] = []
    private(set) var mcpServers: [RemoteMCPServer] = []
    private(set) var controlError: String?
    private(set) var mentionFiles: [RemoteFileEntry] = []
    private(set) var shells: [RemoteShell] = []
    private(set) var jobs: [RemoteJob] = []
    private(set) var shellOutputs: [String: String] = [:]
    private(set) var outbox: [RemoteOutboxItem] = []
    private(set) var isShowingCached = false
    private(set) var pinnedSessionIDs: Set<String> = []
    private(set) var pinnedProjectIDs: Set<String> = []
    private(set) var mutedSessionIDs: Set<String> = []
    private(set) var activeSessionIDs: Set<String> = []
    private(set) var stoppingSessionIDs: Set<String> = []
    private var stopTokens: [String: UUID] = [:]
    private var stopTasks: [String: Task<Void, Never>] = [:]
    private let stopTimeout: TimeInterval
    private(set) var messages: [RemoteMessage] = []
    private(set) var earlierMessagesCursor: String?
    private(set) var isLoadingEarlier = false
    /// 当前选中会话是否正在拉取最新一页消息。
    private(set) var isLoadingDetail = false
    private(set) var detailLoadError: String?
    private(set) var connectionTimings: [RemoteConnectionTiming] = []
    private var detailLoadingSessionID: String?
    private var modelsLoadTask: Task<Void, Never>?
    private var sessionPagesTask: Task<Void, Never>?

    func retryDetail() async {
        guard let sessionID = selectedSessionID else { return }
        await loadDetail(sessionID, generation: generation)
    }

    func waitForModelsLoad() async {
        await modelsLoadTask?.value
    }
    private var detailLoadToken = 0
    /// 当前会话是否已经从最新一页拿到过起始游标。
    private var cursorInitialized = false
    /// 已经翻到历史尽头；后续刷新最新页不能把按钮重新带回来。
    private var historyExhausted = false
    private(set) var contextUsage: RemoteContextUsage?
    private(set) var selectedSessionID: String?
    private(set) var todoBySession: [String: [KimiTodoItem]] = [:]
    private(set) var subagentTodos: [String: [KimiTodoItem]] = [:]
    private(set) var goalBySession: [String: KimiGoal] = [:]
    private(set) var planModeBySession: [String: Bool] = [:]
    private(set) var permissionModeBySession: [String: String] = [:]
    private(set) var thinkingBySession: [String: String] = [:]
    private(set) var compactingBySession: [String: Bool] = [:]
    private(set) var pendingCompactionBySession: [String: PendingCompactionState] = [:]
    private(set) var missingModelBySession: [String: String] = [:]
    private(set) var towerModeBySession: [String: Bool] = [:]
    private(set) var agentStatusBySession: [String: String] = [:]
    private(set) var retryBySession: [String: String] = [:]
    private(set) var lastTurnOutcomeBySession: [String: KimiTurnOutcomeState] = [:]
    private(set) var latestNotice: RemoteNoticeBanner?
    private(set) var endedAgentIDs: Set<String> = []
    private(set) var backgroundSessionIDs: Set<String> = []
    private var profileRevisionBySession: [String: Int] = [:]
    private(set) var inbox: [RemoteInboxItem] = []
    private(set) var skillsBySession: [String: [KimiSkill]] = [:]
    private(set) var kimiGates: KimiKit.KimiGates = KimiKit.KimiGates(
        capabilities: nil, serverVersion: nil
    )
    private(set) var pendingBtwInitialText: String?
    private(set) var btwHandlesBySession: [String: [KimiBtwHandle]] = [:]
    private var presentedBtwAgentID: String?
    private(set) var turnDiffSummaries: [String: KimiTurnDiffSummary] = [:]
    private(set) var turnDiffLoadingKeys: Set<String> = []
    private(set) var turnDiffLoadedKeys: Set<String> = []
    private(set) var turnDiffErrors: [String: String] = [:]
    private var turnDiffPreloadTask: Task<Void, Never>?
    private var pendingTurnDiffPreloadSessionID: String?
    private(set) var pendingDraftText: String?
    private(set) var pendingUndoMessage: RemoteMessage?
    private(set) var pendingFeedbackDetailTurnID: String?
    private(set) var shareMarkdownPayload: String?
    private(set) var requestsModelPicker = false
    private(set) var kimiAuthStatus: KimiAuthServerStatus?
    private(set) var kimiMCPEntries: [KimiMCPEntry] = []
    private(set) var kimiFeedbackByTurn: [String: KimiFeedbackState] = [:]
    private(set) var importableSessions: [KimiSession] = []
    private(set) var importableSessionsLoading = false
    private(set) var importableSessionsError: String?
    private(set) var worktreePollingSessionIDs: Set<String> = []
    private var confirmedInbox: [RemoteInboxItem] = []
    private var queueMoveChain: Task<Void, Never>?
    private(set) var pendingPermissions: [RemotePermissionRequest] = []
    private(set) var pendingForms: [RemoteFormRequest] = []
    private(set) var pendingError: String?
    private(set) var attentionSessionIDs: Set<String> = []
    private(set) var sendError: String?
    private(set) var isDetailVisible = false
    private(set) var subagentSessions: [String: RemoteSession] = [:]
    private(set) var subagentTranscripts: [String: RemoteSubagentTranscript] = [:]
    private(set) var subagentActivity: [String: String] = [:]
    private(set) var swarmModeEnabled = false
    private(set) var commandNotice: String?
    private var swarmProfileRevision: Int?
    private var pendingSwarmToken: UUID?

    var swarmModeSupported: Bool { server.provider == .kimiCode }

    var skills: [KimiSkill] {
        selectedSessionID.flatMap { skillsBySession[$0] } ?? []
    }
    var kimiExperimentalTowerEnabled: Bool {
        kimiGates.experimentalFlags["tower"] == true
    }
    var canUseQueueFrames: Bool { kimiGates.canUseQueueFrames }
    var canUseContinue: Bool { kimiGates.canUseContinue }
    var canUseSkills: Bool { kimiGates.canUseSkills }

    func clearPendingDraftText() {
        pendingDraftText = nil
    }

    func consumePendingUndoMessage() -> RemoteMessage? {
        defer { pendingUndoMessage = nil }
        return pendingUndoMessage
    }

    func clearPendingUndoMessage() {
        pendingUndoMessage = nil
    }

    func consumePendingFeedbackDetailTurnID() -> String? {
        defer { pendingFeedbackDetailTurnID = nil }
        return pendingFeedbackDetailTurnID
    }

    func clearPendingBtwInitialText() {
        pendingBtwInitialText = nil
    }

    func dismissModelPickerRequest() {
        requestsModelPicker = false
    }

    func consumeShareMarkdownPayload() -> String? {
        defer { shareMarkdownPayload = nil }
        return shareMarkdownPayload
    }

    func clearCommandNotice() {
        commandNotice = nil
    }

    func removeAbortedOptimisticMessage(_ id: String, sessionID: String) {
        guard messages.contains(where: { $0.id == id }) else { return }
        messages.removeAll { $0.id == id }
        if sessionID == selectedSessionID {
            cache.saveMessages(messages, sessionID: sessionID)
        }
    }

    func showCommandNotice(_ message: String) {
        commandNotice = message
    }
    /// 每次成功连接递增；打开的子代理 sheet 靠它重连后重拉最新页。
    private(set) var connectionGeneration = 0
    private(set) var subagentError: String?

    let api: any RemoteAPI
    let cache: RemoteCache
    let btwStore: KimiBtwSessionStore
    let turnDiffStore: KimiTurnDiffStore
    let draftStore: RemoteDraftStore
    let promptHistoryStore: PromptHistoryStore
    let pendingDeepLinkStore: KimiPendingDeepLinkStore
    let outboxRetryDelays: [TimeInterval]
    let outboxCoordinator = RemoteOutboxCoordinator()
    var kimiPutUnavailable = false
    var promptUploadUnavailable = false
    private let defaults: UserDefaults
    private let persistServer: @Sendable (RemoteServer) -> Void
    private let sleep: @Sendable (TimeInterval) async -> Void
    private let uiPreferencesClientID: String
    private var uiPreferencesRevision = 0
    private var uiPreferencesSyncTask: Task<Void, Never>?
    private var kimiAuthStatusTask: Task<Void, Never>?
    private var uiPreferencesPatchDisabled = false
    private var eventTask: Task<Void, Never>?
    private var liveStopTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var refreshQueued = false
    private var refreshDebounceTask: Task<Void, Never>?
    private var pendingRefreshTask: Task<Void, Never>?
    private var pendingRefreshScheduled = false
    private var pendingRefreshInFlight = false
    private var pendingRefreshDirty = false
    private var pendingRefreshRunID: UUID?
    private var pendingRequestSeq = 0
    private var recentlyResolvedRequestIDs: [String: Date] = [:]
    private let resolvedRequestTTL: TimeInterval = 5
    private var turnsRemovedSyncTask: Task<Void, Never>?
    private var modelsRefreshTask: Task<Void, Never>?
    private var generation = 0
    private var retryAttempt = 0
    private var isVisible = true
    private var isShutDown = false
    private var shutdownTask: Task<Void, Never>?
    /// WS 单调修订计数：HTTP loadDetail / refresh 发起前捕获，返回后若已变化则跳过旧快照覆盖。
    private var detailRevision = 0
    private var listRevision = 0
    private var parentIDs: [String: String?] = [:]
    private var subagentFamilyGeneration = 0
    private var subagentRefreshToken = 0
    private var deletedSubagentIDs: Set<String> = []
    private var subagentDiscoveryTask: Task<Void, Never>?
    private var loadingSubagentMetadata: Set<String> = []
    private var loadingSubagentTranscripts: Set<String> = []
    private var pendingSubagentReloads: Set<String> = []
    private var imageCache: [String: Data] = [:]
    private var imageCacheOrder: [String] = []
    private var loadingImageKeys: Set<String> = []
    private let imageCacheLimit = 32 * 1024 * 1024
    private enum TurnDiffSupport {
        case unknown
        case supported
        case unsupported
    }

    private var turnDiffSupport: TurnDiffSupport = .unknown
    private var turnDiffFiles: [String: [String]] = [:]
    private var turnDiffAttempted: Set<String> = []
    private var turnDiffProbe: Task<Bool, Never>?

    init(
        server: RemoteServer,
        api: (any RemoteAPI)? = nil,
        cache: RemoteCache? = nil,
        defaults: UserDefaults = .standard,
        persistServer: @escaping @Sendable (RemoteServer) -> Void = { server in
            _ = try? RemoteServerStore().upsert(server)
        },
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { seconds in
            try? await Task.sleep(for: .seconds(seconds))
        },
        stopTimeout: TimeInterval = 20,
        outboxRetryDelays: [TimeInterval] = [1, 2, 4, 8, 15],
        bannerGrace: TimeInterval = RemoteConnectionBannerPolicy.graceSeconds,
        btwStore: KimiBtwSessionStore? = nil,
        turnDiffStore: KimiTurnDiffStore? = nil,
        draftStore: RemoteDraftStore? = nil,
        promptHistoryStore: PromptHistoryStore? = nil,
        pendingDeepLinkStore: KimiPendingDeepLinkStore? = nil
    ) {
        self.server = server
        self.capabilities = .forProvider(server.provider)
        self.api = api ?? RemoteAPIFactory.make(for: server)
        self.cache = cache ?? RemoteCache(serverID: server.id)
        self.defaults = defaults
        self.btwStore = btwStore ?? KimiBtwSessionStore(defaults: defaults)
        self.turnDiffStore = turnDiffStore ?? KimiTurnDiffStore()
        self.draftStore = draftStore ?? RemoteDraftStore.shared
        self.promptHistoryStore = promptHistoryStore ?? PromptHistoryStore.shared
        self.pendingDeepLinkStore = pendingDeepLinkStore ?? .shared
        self.uiPreferencesClientID = KimiDeviceIdentity.current(in: defaults)
        self.persistServer = persistServer
        self.sleep = sleep
        self.stopTimeout = stopTimeout
        self.outboxRetryDelays = outboxRetryDelays
        self.bannerGrace = bannerGrace
        self.models = self.cache.loadModels() ?? []
        self.outbox = Self.migratedOutbox(self.cache.loadOutbox(), provider: server.provider)
        self.pinnedSessionIDs = Set(defaults.stringArray(forKey: "feral.remote.pins.\(server.id)") ?? [])
        self.pinnedProjectIDs = Set(defaults.stringArray(forKey: "feral.remote.projectPins.\(server.id)") ?? [])
        self.mutedSessionIDs = Set(defaults.stringArray(forKey: "feral.remote.muted.\(server.id)") ?? [])
    }

    var diagnosticsAPI: any RemoteAPI { api }

    var supportsKimiInteractions: Bool { api.kimiFeature != nil }

    func kimiLiveStatusSnapshot() async -> KimiLiveStatus? {
        await api.kimiFeature?.liveStatusSnapshot()
    }

    private func phaseDidChange() {
        switch phase {
        case .idle:
            bannerTask?.cancel()
            bannerTask = nil
            outageStartedAt = nil
            presentedBannerPhase = nil
        case .connected:
            connectedOnce = true
            bannerTask?.cancel()
            bannerTask = nil
            outageStartedAt = nil
            presentedBannerPhase = nil
        case .unauthorized:
            bannerTask?.cancel()
            bannerTask = nil
            outageStartedAt = nil
            presentedBannerPhase = .unauthorized
        case .connecting, .disconnected:
            if !connectedOnce {
                presentedBannerPhase = phase
                return
            }
            if outageStartedAt == nil {
                outageStartedAt = Date()
                scheduleBannerProjection()
            }
            let elapsed = Date().timeIntervalSince(outageStartedAt ?? Date())
            presentedBannerPhase = RemoteConnectionBannerPolicy.visiblePhase(
                phase: phase, connectedOnce: connectedOnce,
                outageElapsed: elapsed, grace: bannerGrace
            )
        }
    }

    private func scheduleBannerProjection() {
        bannerTask?.cancel()
        let grace = bannerGrace
        bannerTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(grace))
            guard !Task.isCancelled, let self else { return }
            let elapsed = self.outageStartedAt.map {
                max(grace, Date().timeIntervalSince($0))
            }
            self.presentedBannerPhase = RemoteConnectionBannerPolicy.visiblePhase(
                phase: self.phase, connectedOnce: self.connectedOnce,
                outageElapsed: elapsed, grace: grace
            )
        }
    }

    var catchUpSessions: [RemoteSession] {
        sessions.filter { $0.isUnread || attentionSessionIDs.contains($0.id) }
    }

    /// 至少有两条历史消息才露出「加载更早的消息」，避免刚开一个空会话就出现入口。
    var canLoadEarlierMessages: Bool {
        earlierMessagesCursor != nil && messages.count >= 2
    }

    func isPinned(_ id: String) -> Bool { pinnedSessionIDs.contains(id) }
    func isProjectPinned(_ id: String) -> Bool { pinnedProjectIDs.contains(id) }
    func isMuted(_ id: String) -> Bool { mutedSessionIDs.contains(id) }

    func togglePin(_ id: String) {
        let willPin = !pinnedSessionIDs.contains(id)
        if pinnedSessionIDs.contains(id) { pinnedSessionIDs.remove(id) }
        else { pinnedSessionIDs.insert(id) }
        persistPinnedSessions()
        sessions.sort(by: Self.sessionOrder(pinned: pinnedSessionIDs))
        scheduleKimiPinPreferencePatch(sessionID: id, pinned: willPin)
    }

    private func persistPinnedSessions() {
        defaults.set(Array(pinnedSessionIDs), forKey: "feral.remote.pins.\(server.id)")
    }

    private func scheduleKimiPinPreferencePatch(sessionID: String, pinned: Bool) {
        guard server.provider == .kimiCode,
              phase == .connected,
              kimiGates.canUseUIPreferences,
              !uiPreferencesPatchDisabled,
              let kimi = api.kimiFeature
        else { return }
        let op = KimiUIPreferencesSupport.toggleOp(sessionID: sessionID, pinned: pinned)
        let serverSnapshot = server
        let clientID = uiPreferencesClientID
        Task { @MainActor [weak self] in
            do {
                let revision = try await kimi.patchUIPreferences(
                    server: serverSnapshot, ops: [op], clientID: clientID
                )
                guard let self, self.server.id == serverSnapshot.id else { return }
                self.uiPreferencesRevision = max(self.uiPreferencesRevision, revision)
            } catch {
                guard let self, self.server.id == serverSnapshot.id else { return }
                if !Self.isCancellation(error) {
                    self.uiPreferencesPatchDisabled = true
                }
            }
        }
    }

    func toggleProjectPin(_ id: String) {
        if pinnedProjectIDs.contains(id) { pinnedProjectIDs.remove(id) }
        else { pinnedProjectIDs.insert(id) }
        defaults.set(Array(pinnedProjectIDs), forKey: "feral.remote.projectPins.\(server.id)")
    }

    func toggleMute(_ id: String) {
        if mutedSessionIDs.contains(id) { mutedSessionIDs.remove(id) }
        else { mutedSessionIDs.insert(id) }
        defaults.set(Array(mutedSessionIDs), forKey: "feral.remote.muted.\(server.id)")
    }

    func searchSessions(_ query: String) async -> [RemoteSession] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, phase == .connected else { return sessions }
        return (try? await api.searchSessions(server: server, query: trimmed)) ?? []
    }


    var selectedSession: RemoteSession? {
        guard let selectedSessionID else { return nil }
        return sessions.first { $0.id == selectedSessionID }
    }

    /// 当前上下文用量的模型上限：优先 WS 帧里的 maxTokens，再非空 modelID 匹配，最后退回当前会话模型。
    var contextLimit: Int? {
        guard let usage = contextUsage else { return nil }
        if let maxTokens = usage.maxTokens, maxTokens > 0 { return maxTokens }
        if let modelID = usage.modelID, !modelID.isEmpty {
            let matches: (RemoteModelInfo) -> Bool = { model in
                model.modelID == modelID
                    || model.explicitID == modelID
                    || (model.catalogID != nil && model.catalogID == modelID)
            }
            if let limit = (models.first {
                usage.modelProviderID != nil && $0.providerID == usage.modelProviderID && matches($0)
            } ?? models.first(where: matches))?.contextLimit, limit > 0 {
                return limit
            }
        }
        if let sessionModel = selectedSession?.model, !sessionModel.isEmpty {
            return models.first(where: { $0.matches(sessionModel) })?.contextLimit
        }
        return nil
    }

    static let maxOutboxAutoAttempts = 5

    var currentTodos: [KimiTodoItem] {
        selectedSessionID.flatMap { todoBySession[$0] } ?? []
    }
    var currentGoal: KimiGoal? {
        selectedSessionID.flatMap { goalBySession[$0] }
    }
    var currentPlanMode: Bool? {
        selectedSessionID.flatMap { planModeBySession[$0] }
    }
    var currentPermissionMode: String? {
        selectedSessionID.flatMap { permissionModeBySession[$0] }
    }
    var currentThinkingEffort: String? {
        selectedSessionID.flatMap { thinkingBySession[$0] }
    }
    var currentThinking: String? { currentThinkingEffort }
    var currentCompacting: Bool {
        selectedSessionID.flatMap { compactingBySession[$0] } ?? false
    }
    var currentPendingCompaction: PendingCompactionState? {
        selectedSessionID.flatMap { pendingCompactionBySession[$0] }
    }
    var currentPendingCompactionPromptID: String? { currentPendingCompaction?.promptID }
    var currentPendingCompactionInstruction: String? { currentPendingCompaction?.instruction }
    var currentMissingModel: String? {
        selectedSessionID.flatMap { missingModelBySession[$0] }
    }
    var currentTowerMode: Bool? {
        selectedSessionID.flatMap { towerModeBySession[$0] }
    }
    var currentAgentStatus: String? {
        selectedSessionID.flatMap { agentStatusBySession[$0] }
    }
    var currentRetryText: String? {
        selectedSessionID.flatMap { retryBySession[$0] }
    }
    var currentTurnOutcome: KimiTurnOutcomeState? {
        selectedSessionID.flatMap { lastTurnOutcomeBySession[$0] }
    }
    var canContinueCurrentSession: Bool {
        guard let sessionID = selectedSessionID,
              !isSelectedSessionWorking,
              let outcome = lastTurnOutcomeBySession[sessionID]
        else { return false }
        return outcome.isContinuable
    }

    /// K8 兼容别名（新 UI 建议绑定上面的 current*/字典属性）。
    var kimiTodos: [KimiTodoItem] { currentTodos }
    var kimiGoal: KimiGoal? { currentGoal }
    var kimiPlanMode: Bool? { currentPlanMode }
    var kimiCompacting: Bool { currentCompacting }
    var kimiPendingCompactionPromptID: String? { currentPendingCompaction?.promptID }
    var kimiRetryMessage: String? { currentRetryText }
    var kimiLastNotice: String? { latestNotice?.displayText }

    func dismissNotice() {
        latestNotice = nil
    }

    var isSelectedSessionWorking: Bool {
        guard let selectedSessionID else { return false }
        return activeSessionIDs.contains(selectedSessionID)
    }

    // MARK: - Lifecycle

    func connect() async {
        guard !isShutDown else { return }
        if let task = liveStopTask {
            await task.value
            liveStopTask = nil
        }
        generation += 1
        let current = generation
        reconnectTask?.cancel()
        reconnectTask = nil
        eventTask?.cancel()
        eventTask = nil
        refreshDebounceTask?.cancel()
        refreshDebounceTask = nil
        refreshTask?.cancel()
        refreshTask = nil
        refreshQueued = false
        invalidatePendingRefreshState()
        profileRevisionBySession = [:]
        uiPreferencesSyncTask?.cancel()
        uiPreferencesSyncTask = nil
        kimiAuthStatusTask?.cancel()
        kimiAuthStatusTask = nil
        uiPreferencesRevision = 0
        uiPreferencesPatchDisabled = false
        phase = .connecting
        sendError = nil
        connectionTimings = []
        modelsLoadTask?.cancel()
        modelsLoadTask = nil
        sessionPagesTask?.cancel()
        sessionPagesTask = nil
        if let cached = cache.loadSessions(), sessions.isEmpty {
            applySessions(cached)
            if server.provider == .kimiCode {
                backgroundSessionIDs = Set(cached.filter { $0.activity == "background" }.map(\.id))
            }
            isShowingCached = true
        }

        do {
            let infoStart = Date()
            let (address, info) = try await chooseAddress()
            guard current == generation else { return }
            recordTiming(
                stage: "info", label: "连接探测 (meta/info)", start: infoStart,
                detail: URL(string: address)?.host ?? address
            )
            server = server.choosing(address)
            serverInfo = info
            kimiGates = info.kimiGates
            if server.provider == .kimiCode {
                capabilities = capabilities.applyingKimiGates(info.kimiGates)
            }
            persistServer(server)

            let loaded: [RemoteSession]
            var moreCursor: String?
            let sessionsStart = Date()
            if server.provider == .kimiCode {
                let page = try await api.sessionsPage(server: server, cursor: nil, pageSize: 100)
                guard current == generation else { return }
                loaded = page.items
                moreCursor = page.nextCursor
                mergeAdditionalSessions(loaded)
                applyKimiSessionActivity(from: loaded)
            } else {
                async let sessionsTask = api.sessions(server: server)
                async let activeTask = api.activeSessionIDs(server: server)
                let pair = try await (sessionsTask, activeTask)
                guard current == generation else { return }
                loaded = pair.0
                applySessions(loaded)
                applyActiveSessionIDs(pair.1)
                backgroundSessionIDs = []
            }
            recordTiming(
                stage: "sessions", label: "会话首屏列表", start: sessionsStart,
                detail: "\(loaded.count) 条"
            )
            phase = .connected
            connectionGeneration += 1
            retryAttempt = 0
            isShowingCached = false
            cache.saveSessions(sessions)
            startEvents(generation: current)
            startModelsLoad(generation: current, directory: selectedSession?.directory)
            startKimiPostConnectTasks(generation: current)
            if let moreCursor, server.provider == .kimiCode {
                startRemainingSessionPages(
                    from: moreCursor, firstItems: loaded, generation: current
                )
            }
            if let selectedSessionID {
                await loadDetail(selectedSessionID, generation: current)
            }
            await flushOutbox()
        } catch {
            guard current == generation else { return }
            if Self.isCancellation(error) {
                phase = .idle
                scheduleReconnect()
                return
            }
            let remote = (error as? RemoteError) ?? RemoteError(error.localizedDescription)
            if remote.statusCode == 401 {
                phase = .unauthorized
            } else {
                phase = .disconnected(remote.message)
                scheduleReconnect()
            }
        }
    }

    /// Computer 界面激活时调用：已经连接或正在连接时不重复重建连接，
    /// 避免返回列表等重新激活场景闪一下「正在连接电脑」。
    func activate() async {
        guard !isShutDown else { return }
        isVisible = true
        guard phase != .connected, phase != .connecting else { return }
        retryAttempt = 0
        await connect()
    }

    func retry() async {
        isVisible = true
        retryAttempt = 0
        await connect()
    }

    func beginShutdown() {
        guard shutdownTask == nil else { return }
        isShutDown = true
        disconnect()
        let stopTask = liveStopTask
        shutdownTask = Task { @MainActor [weak self] in
            await stopTask?.value
            self?.liveStopTask = nil
        }
    }

    func shutdown() async {
        beginShutdown()
        await shutdownTask?.value
    }

    func disconnect() {
        isVisible = false
        suspend()
        let api = self.api
        liveStopTask = Task { await api.stopLive() }
        uiPreferencesSyncTask?.cancel()
        uiPreferencesSyncTask = nil
        kimiAuthStatusTask?.cancel()
        kimiAuthStatusTask = nil
        capabilities = .forProvider(server.provider)
        kimiAuthStatus = nil
        kimiMCPEntries = []
        importableSessions = []
        importableSessionsError = nil
        clearSubagentFamily()
        parentIDs = [:]
        messages = []
        inbox = []
        pendingPermissions = []
        pendingForms = []
        selectedSessionID = nil
        earlierMessagesCursor = nil
        isLoadingEarlier = false
        cursorInitialized = false
        historyExhausted = false
        contextUsage = nil
        clearKimiState()
        backgroundSessionIDs = []
        pendingUndoMessage = nil
        pendingFeedbackDetailTurnID = nil
        sendError = nil
    }

    func setVisible(_ visible: Bool) async {
        guard isVisible != visible else { return }
        isVisible = visible
        if visible {
            await connect()
        } else {
            suspend()
            if let task = liveStopTask {
                await task.value
                liveStopTask = nil
            }
            await api.stopLive()
        }
    }

    /// 进后台只断开连接，保留选中会话和最后的消息；回前台再重连。
    private func suspend() {
        generation += 1
        eventTask?.cancel()
        eventTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        subagentDiscoveryTask?.cancel()
        subagentDiscoveryTask = nil
        refreshDebounceTask?.cancel()
        refreshDebounceTask = nil
        refreshTask?.cancel()
        refreshTask = nil
        refreshQueued = false
        invalidatePendingRefreshState()
        pendingRefreshInFlight = false
        pendingRefreshRunID = nil
        turnsRemovedSyncTask?.cancel()
        turnsRemovedSyncTask = nil
        modelsRefreshTask?.cancel()
        modelsRefreshTask = nil
        modelsLoadTask?.cancel()
        modelsLoadTask = nil
        sessionPagesTask?.cancel()
        sessionPagesTask = nil
        uiPreferencesSyncTask?.cancel()
        uiPreferencesSyncTask = nil
        kimiAuthStatusTask?.cancel()
        kimiAuthStatusTask = nil
        profileRevisionBySession = [:]
        cancelDetailLoading()
        detailLoadError = nil
        phase = .idle
        activeSessionIDs = []
        backgroundSessionIDs = []
        swarmProfileRevision = nil
    }

    func refresh() async {
        guard phase == .connected else { return }
        if let task = refreshTask {
            refreshQueued = true
            await task.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            repeat {
                self.refreshQueued = false
                await self.performRefresh()
            } while self.refreshQueued && !Task.isCancelled
            self.refreshTask = nil
        }
        refreshTask = task
        await task.value
    }

    private func performRefresh() async {
        guard phase == .connected else { return }
        let listRevisionAtStart = listRevision
        do {
            if server.provider == .kimiCode {
                let page = try await api.sessionsPage(server: server, cursor: nil, pageSize: 100)
                guard phase == .connected else { return }
                mergeAdditionalSessions(page.items)
                applyKimiSessionActivity(from: sessions)
                cache.saveSessions(sessions)
                if let next = page.nextCursor, sessionPagesTask == nil {
                    startRemainingSessionPages(
                        from: next, firstItems: page.items, generation: generation
                    )
                }
            } else {
                async let sessionsTask = api.sessions(server: server)
                async let activeTask = api.activeSessionIDs(server: server)
                let (loaded, active) = try await (sessionsTask, activeTask)
                guard phase == .connected else { return }
                if listRevision == listRevisionAtStart {
                    applySessions(loaded)
                    applyActiveSessionIDs(active)
                    backgroundSessionIDs = []
                }
            }
            if let selectedSessionID {
                await loadDetail(selectedSessionID, generation: generation)
            }
        } catch {
            let remote = (error as? RemoteError) ?? RemoteError(error.localizedDescription)
            if remote.statusCode == 401 { phase = .unauthorized }
        }
    }

    private func scheduleRefreshDebounced() {
        guard phase == .connected else { return }
        // OpenCode 保持原有立即刷新行为（仅由 in-flight 去重合并）；Kimi 被动刷新走 0.3s 防抖。
        guard server.provider == .kimiCode else {
            Task { [weak self] in await self?.refresh() }
            return
        }
        refreshDebounceTask?.cancel()
        refreshDebounceTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(300))
            } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.refreshDebounceTask = nil
            await self.refresh()
        }
    }

    func select(_ sessionID: String) async {
        selectedSessionID = sessionID
        isDetailVisible = true
        earlierMessagesCursor = nil
        isLoadingEarlier = false
        cursorInitialized = false
        historyExhausted = false
        contextUsage = nil
        invalidatePendingRefreshState()
        turnsRemovedSyncTask?.cancel()
        turnsRemovedSyncTask = nil
        resetKimiTransientState()
        sendError = nil
        pendingError = nil
        swarmModeEnabled = false
        swarmProfileRevision = nil
        pendingSwarmToken = nil
        messages = cache.loadMessages(sessionID: sessionID)?.map(\.message) ?? []
        inbox = cache.loadInbox(sessionID: sessionID) ?? []
        confirmedInbox = inbox
        pendingPermissions = []
        pendingForms = []
        pendingTurnDiffPreloadSessionID = nil
        clearSubagentFamily()
        parentIDs = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0.parentID) })
        let alreadyLoadingSame = isLoadingDetail && detailLoadingSessionID == sessionID
        if alreadyLoadingSame {
            await api.focusSession(sessionID)
        } else {
            detailLoadError = nil
            let loadingToken = beginDetailLoading(sessionID: sessionID)
            await api.focusSession(sessionID)
            await loadDetail(
                sessionID, generation: generation, loadingToken: loadingToken
            )
        }
        applyOutboxToMessages()
        await markViewedIfNeeded()
    }

    func setDetailVisible(_ visible: Bool) {
        isDetailVisible = visible
    }

    // MARK: - Session management

    func loadProjects() async {
        guard phase == .connected else { return }
        do {
            projects = try await api.projects(server: server)
            sessionActionError = nil
        } catch {
            if let message = Self.visibleMessage(error) { sessionActionError = message }
        }
    }

    func browseDirectories(path: String?) async throws -> RemoteDirectoryPage {
        try await api.browseDirectories(server: server, path: path)
    }

    func createDirectory(path: String) async throws -> String {
        try await api.createDirectory(server: server, path: path)
    }

    func createSessionWithoutProject() async -> RemoteSession? {
        guard phase == .connected else { return nil }
        do {
            let page = try await api.browseDirectories(server: server, path: nil)
            return await createSession(directory: page.path)
        } catch {
            if let message = Self.visibleMessage(error) { sessionActionError = message }
            return nil
        }
    }

    func createProjectAndSession(root: String, name: String?) async -> RemoteSession? {
        guard phase == .connected else { return nil }
        let normalized = URL(fileURLWithPath: root).standardizedFileURL.path
        guard !normalized.isEmpty else { return nil }
        if server.provider == .kimiCode {
            let ready = await ensureProjectRegistered(root: normalized, name: name)
            guard ready else { return nil }
        }
        return await createSession(directory: normalized)
    }

    private func ensureProjectRegistered(root: String, name: String?) async -> Bool {
        let exists = projects.contains {
            URL(fileURLWithPath: $0.directory).standardizedFileURL.path == root
        }
        if exists { return true }
        do {
            _ = try await api.registerProject(server: server, root: root, name: name)
            await loadProjects()
            sessionActionError = nil
            return true
        } catch {
            if let message = Self.visibleMessage(error) { sessionActionError = message }
            return false
        }
    }

    func setShowsArchived(_ shows: Bool) async {
        showsArchived = shows
        guard shows else { return }
        do { archivedSessions = try await api.archivedSessions(server: server) }
        catch { if let message = Self.visibleMessage(error) { sessionActionError = message } }
    }

    func createSession(directory: String) async -> RemoteSession? {
        await ensureModelsForNewSession()
        let previous = previousModelForNewSession()
        do {
            var created = try await api.createSession(server: server, directory: directory)
            if let previous {
                // 新会话沿用上一次使用的模型；失败也不挡创建，留给电脑默认。
                let variant = previous.variant.flatMap {
                    previous.model.variants.contains($0) ? $0 : nil
                }
                do {
                    try await api.switchModel(
                        server: server, sessionID: created.id,
                        model: previous.model, variant: variant
                    )
                    created.model = previous.model.id
                    created.modelVariant = variant
                } catch {
                    // 创建已经成功，模型沿用服务器的默认值。
                }
            }
            upsertSession(created)
            sessionActionError = nil
            return created
        } catch {
            if let message = Self.visibleMessage(error) { sessionActionError = message }
            return nil
        }
    }

    private func ensureModelsForNewSession() async {
        guard models.isEmpty else { return }
        if let modelsLoadTask { await modelsLoadTask.value }
        guard models.isEmpty else { return }
        if let loaded = try? await api.models(
            server: server, directory: selectedSession?.directory
        ), !loaded.isEmpty {
            models = loaded
            cache.saveModels(loaded)
        }
    }

    /// 新会话的模型：优先用最近一次手动切换的模型，否则用最近会话的模型。
    private func previousModelForNewSession() -> (model: RemoteModelInfo, variant: String?)? {
        let storedID = defaults.string(forKey: "feral.remote.lastModel.\(server.id)")
        if let storedID, !storedID.isEmpty,
           let model = models.first(where: { $0.matches(storedID) }) {
            let stored = defaults.string(forKey: "feral.remote.lastModelVariant.\(server.id)") ?? ""
            return (model, stored.isEmpty ? nil : stored)
        }
        guard let last = sessions
            .filter({ $0.model != nil })
            .max(by: { $0.updatedAt < $1.updatedAt }),
            let model = models.first(where: { $0.matches(last.model) })
        else { return nil }
        return (model, last.modelVariant)
    }

    func renameSession(_ session: RemoteSession, title: String) async {
        do {
            try await api.renameSession(server: server, sessionID: session.id, title: title)
            if let index = sessions.firstIndex(where: { $0.id == session.id }) {
                sessions[index].title = title
            }
            if let index = archivedSessions.firstIndex(where: { $0.id == session.id }) {
                archivedSessions[index].title = title
            }
            sessionActionError = nil
        } catch {
            if let message = Self.visibleMessage(error) { sessionActionError = message }
        }
    }

    func deleteSession(_ session: RemoteSession) async {
        do {
            try await api.deleteSession(server: server, sessionID: session.id)
            removeLocal(session.id)
            await clearDraft(scopeKey: RemoteDraftScope.sessionKey(session.id))
            sessionActionError = nil
        } catch {
            if let message = Self.visibleMessage(error) { sessionActionError = message }
        }
    }

    func archiveSession(_ session: RemoteSession, archived: Bool) async {
        do {
            try await api.setArchived(server: server, sessionID: session.id, archived: archived)
            if archived {
                sessions.removeAll { $0.id == session.id }
                if showsArchived { archivedSessions.insert(session, at: 0) }
                if selectedSessionID == session.id {
                    selectedSessionID = nil
                    cancelDetailLoading()
                    messages = []
                    inbox = []
                }
            } else {
                archivedSessions.removeAll { $0.id == session.id }
                if !sessions.contains(where: { $0.id == session.id }) {
                    sessions.insert(session, at: 0)
                }
            }
            sessionActionError = nil
        } catch {
            if let message = Self.visibleMessage(error) { sessionActionError = message }
        }
    }

    func forkSession(_ session: RemoteSession) async -> RemoteSession? {
        do {
            let forked = try await api.forkSession(server: server, sessionID: session.id)
            sessions.insert(forked, at: 0)
            sessionActionError = nil
            return forked
        } catch {
            if let message = Self.visibleMessage(error) { sessionActionError = message }
            return nil
        }
    }

    func exportSession(_ session: RemoteSession) async -> Data? {
        do {
            sessionActionError = nil
            return try await api.exportSession(server: server, sessionID: session.id)
        } catch {
            if let message = Self.visibleMessage(error) { sessionActionError = message }
            return nil
        }
    }

    /// Kimi 诊断包导出（`.zip`，含日志）；OpenCode 不支持返回 nil。
    func exportDiagnosticZip(_ session: RemoteSession) async -> Data? {
        guard let kimi = api.kimiFeature else { return nil }
        do {
            sessionActionError = nil
            return try await kimi.exportDiagnosticZip(
                server: server, sessionID: session.id
            )
        } catch {
            if let message = Self.visibleMessage(error) { sessionActionError = message }
            return nil
        }
    }

    func shareMarkdown(for session: RemoteSession) async -> String {
        var lines = ["# \(session.displayTitle)", "", session.directory, ""]
        let fetched = await fetchShareMessages(sessionID: session.id)
        var source = fetched.messages
        if fetched.failed && source.isEmpty {
            if selectedSessionID == session.id {
                source = messages
            } else {
                source = cache.loadMessages(sessionID: session.id)?.map(\.message) ?? []
            }
        }
        let truncated = fetched.truncated || (fetched.failed && !source.isEmpty)
        if truncated {
            lines += ["> 仅导出最近 \(max(1, fetched.pages)) 页，仍有更早历史未包含", ""]
        }
        for message in source {
            switch message.role {
            case .user:
                lines += ["## 你", "", message.text, ""]
            case .assistant:
                lines += ["## 助手", "", message.text, ""]
            case .shell:
                lines += ["## Shell", "", "```", message.text, "```", ""]
            case .system:
                lines += [message.text, ""]
            }
        }
        return lines.joined(separator: "\n")
    }

    private func fetchShareMessages(
        sessionID: String, maxPages: Int = 10
    ) async -> (messages: [RemoteMessage], pages: Int, truncated: Bool, failed: Bool) {
        var pageMessages: [[RemoteMessage]] = []
        var cursor: String?
        var seenCursors: Set<String> = []
        var pages = 0
        var truncated = false
        var failed = false
        while pages < maxPages {
            let page: RemoteMessagesPage
            do {
                page = try await api.messagesPage(
                    server: server, sessionID: sessionID, cursor: cursor
                )
            } catch {
                if Self.isCancellation(error) { return ([], pages, false, true) }
                failed = true
                break
            }
            pages += 1
            pageMessages.append(page.messages)
            guard let next = page.nextCursor, !next.isEmpty else { break }
            if pages >= maxPages {
                truncated = true
                break
            }
            if next == cursor || !seenCursors.insert(next).inserted {
                truncated = true
                break
            }
            cursor = next
        }
        // 最新页内容优先；按旧页→新页顺序输出，保持时间/turn 顺序且按 id 去重。
        var newestByID: [String: RemoteMessage] = [:]
        for messages in pageMessages {
            for message in messages where newestByID[message.id] == nil {
                newestByID[message.id] = message
            }
        }
        var emitted = Set<String>()
        var ordered: [RemoteMessage] = []
        for messages in pageMessages.reversed() {
            for message in messages where emitted.insert(message.id).inserted {
                ordered.append(newestByID[message.id] ?? message)
            }
        }
        return (ordered, pages, truncated, failed)
    }

    /// 事件触发的刷新可能已经把刚创建的会话带回列表，按 id 覆盖而不是重复插入。
    private func upsertSession(_ session: RemoteSession) {
        sessions.removeAll { $0.id == session.id }
        sessions.insert(session, at: 0)
    }

    private func removeLocal(_ id: String) {
        sessions.removeAll { $0.id == id }
        archivedSessions.removeAll { $0.id == id }
        activeSessionIDs.remove(id)
        backgroundSessionIDs.remove(id)
        purgeSessionState(id)
        if selectedSessionID == id {
            selectedSessionID = nil
            cancelDetailLoading()
            messages = []
            inbox = []
            pendingPermissions = []
            pendingForms = []
        }
    }

    private static func message(_ error: any Error) -> String {
        (error as? RemoteError)?.message ?? error.localizedDescription
    }

    /// 页面离开、切换会话或被取消时，URLSession / Swift 并发会抛取消错误。
    /// 取消不是网络故障，不能落成界面上的错误提示。
    private static func isCancellation(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        return Task.isCancelled
    }

    private static func visibleMessage(_ error: any Error) -> String? {
        isCancellation(error) ? nil : message(error)
    }

    // MARK: - Outbox

    func updateOutboxItem(_ item: RemoteOutboxItem) {
        guard let index = outbox.firstIndex(where: { $0.id == item.id }) else { return }
        outbox[index] = item
        cache.saveOutbox(outbox)
    }

    func removeOutboxItem(_ id: String) {
        outboxCoordinator.cancel(id)
        outbox.removeAll { $0.id == id }
        cache.saveOutbox(outbox)
    }

    func saveOutbox() {
        cache.saveOutbox(outbox)
    }

    func reportOutboxError(_ message: String) {
        sendError = message
    }

    func appendOutboxInbox(_ item: RemoteInboxItem) {
        var cached = cache.loadInbox(sessionID: item.sessionID) ?? []
        if !cached.contains(where: { $0.id == item.id }) { cached.append(item) }
        cache.saveInbox(cached, sessionID: item.sessionID)
        guard item.sessionID == selectedSessionID,
              !inbox.contains(where: { $0.id == item.id })
        else { return }
        inbox.append(item)
        if !confirmedInbox.contains(where: { $0.id == item.id }) {
            confirmedInbox.append(item)
        }
    }

    func setOutboxMessageStatus(_ id: String, status: RemoteMessageStatus) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[index].status = status
    }

    static func migratedOutbox(
        _ items: [RemoteOutboxItem], provider: RemoteProvider
    ) -> [RemoteOutboxItem] {
        guard provider == .kimiCode else { return items }
        return items.map { item in
            var migrated = item
            if item.submissionMode == nil {
                migrated.submissionMode = .post
                migrated.attemptedSubmission = true
            }
            if item.contentData == nil {
                migrated.state = .uncertain
                migrated.lastError = "旧版待发消息需要先核对，再编辑重发。"
            }
            return migrated
        }
    }

    // MARK: - Control surface

    func loadControlCatalog() async {
        guard phase == .connected else { return }
        async let modelsTask: Void = refreshControlModels()
        async let catalogTask: Void = refreshCommandCatalog()
        _ = await (modelsTask, catalogTask)
        if server.provider == .kimiCode, let kimi = api.kimiFeature {
            let gates = await kimi.kimiGates(server: server)
            if gates.serverVersion != nil || kimiGates.serverVersion == nil {
                kimiGates = gates
            }
            capabilities = capabilities.applyingKimiGates(kimiGates)
            if kimiGates.canUseMCPEntries {
                if let entries = try? await kimi.mcpEntries(server: server) {
                    kimiMCPEntries = entries
                }
            } else {
                kimiMCPEntries = []
            }
        }
    }

    private func refreshControlModels() async {
        do {
            let loaded = try await api.models(
                server: server, directory: selectedSession?.directory
            )
            // 空结果多半是目录没配上；保留上次成功拉到的目录，别把缓存洗掉。
            if !loaded.isEmpty {
                models = loaded
                cache.saveModels(loaded)
            }
        } catch {
            if let message = Self.visibleMessage(error) { controlError = message }
        }
    }

    private func refreshCommandCatalog() async {
        do {
            async let loadedCommands = api.commands(server: server)
            async let loadedAgents = api.agents(server: server)
            async let loadedMCP = api.mcpServers(server: server)
            let (commands, agents, mcp) = try await (loadedCommands, loadedAgents, loadedMCP)
            self.commands = commands
            self.agents = agents
            mcpServers = mcp
            controlError = nil
            if let kimi = api.kimiFeature {
                kimiGates = await kimi.kimiGates(server: server)
                if server.provider == .kimiCode {
                    capabilities = capabilities.applyingKimiGates(kimiGates)
                }
            }
        } catch {
            if let message = Self.visibleMessage(error) { controlError = message }
        }
    }

    func clearSendError() {
        sendError = nil
    }

    func switchModel(_ model: RemoteModelInfo, variant: String? = nil) async {
        guard let sessionID = selectedSessionID else { return }
        let normalized = variant == "default" ? nil : variant
        var effectiveVariant = normalized
        if server.provider == .kimiCode, effectiveVariant == nil {
            let current = thinkingBySession[sessionID]
                ?? sessions.first { $0.id == sessionID }?.modelVariant
            if let current, !current.isEmpty, !model.variants.isEmpty,
               !model.variants.contains(current),
               let fallback = Self.nonBlank(model.defaultEffort) {
                effectiveVariant = fallback
            }
        }
        do {
            try await api.switchModel(
                server: server, sessionID: sessionID, model: model, variant: effectiveVariant
            )
            let alias = model.explicitID ?? model.id
            if let index = sessions.firstIndex(where: { $0.id == sessionID }) {
                sessions[index].model = alias
                sessions[index].modelVariant = effectiveVariant
            }
            if server.provider == .kimiCode, let effectiveVariant {
                thinkingBySession[sessionID] = effectiveVariant
            }
            defaults.set(alias, forKey: "feral.remote.lastModel.\(server.id)")
            defaults.set(effectiveVariant ?? "", forKey: "feral.remote.lastModelVariant.\(server.id)")
            controlError = nil
        } catch {
            if let message = Self.visibleMessage(error) { controlError = message }
        }
    }

    private static func nonBlank(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func interceptSwarmCommand(
        _ text: String,
        draft: RemoteSendDraft,
        replacingIDs: [String],
        onUserMessageAppended: ((String) -> Void)?
    ) async -> Bool {
        guard server.provider == .kimiCode, draft.sessionID == selectedSessionID,
              replacingIDs.isEmpty, draft.images.isEmpty, draft.files.isEmpty,
              let command = KimiSwarmCommand.parse(text)
        else { return false }
        if case .run(let task) = command {
            await applySwarmAndNotify(true)
            if sendError == nil {
                await sendDraft(
                    RemoteSendDraft(sessionID: draft.sessionID, text: task, delivery: draft.delivery),
                    onUserMessageAppended: onUserMessageAppended
                )
            }
            return true
        }
        let target = command == .toggle ? !swarmModeEnabled : (command == .enable)
        await applySwarmAndNotify(target)
        return true
    }

    private func applySwarmAndNotify(_ enabled: Bool) async {
        await setSwarmMode(enabled)
        if sendError == nil {
            commandNotice = enabled ? "已开启 Swarm 模式" : "已关闭 Swarm 模式"
        }
    }

    func setSwarmMode(_ enabled: Bool) async {
        guard swarmModeSupported, let sessionID = selectedSessionID else { return }
        let token = UUID()
        let previous = (swarmModeEnabled, swarmProfileRevision)
        pendingSwarmToken = token
        swarmModeEnabled = enabled
        sendError = nil
        do {
            let state = try await api.setSwarmMode(server: server, sessionID: sessionID, enabled: enabled)
            guard pendingSwarmToken == token else { return }
            pendingSwarmToken = nil
            if let state { applySwarmMode(state.enabled, revision: state.revision) }
        } catch {
            guard pendingSwarmToken == token else { return }
            pendingSwarmToken = nil
            swarmModeEnabled = previous.0
            swarmProfileRevision = previous.1
            if let message = Self.visibleMessage(error) { sendError = message }
        }
    }

    private func applySwarmMode(_ enabled: Bool, revision: Int?) {
        if let revision, let current = swarmProfileRevision, revision < current { return }
        swarmModeEnabled = enabled
        if let revision { swarmProfileRevision = revision }
    }

    func switchAgent(_ agent: RemoteAgentInfo) async {
        guard let sessionID = selectedSessionID else { return }
        do {
            try await api.switchAgent(server: server, sessionID: sessionID, agent: agent.name)
            if let index = sessions.firstIndex(where: { $0.id == sessionID }) {
                sessions[index].agent = agent.name
            }
            controlError = nil
        } catch {
            if let message = Self.visibleMessage(error) { controlError = message }
        }
    }

    func setMCPConnected(_ serverInfo: RemoteMCPServer, connected: Bool) async {
        do {
            try await api.setMCPConnected(server: server, name: serverInfo.name, connected: connected)
            await loadControlCatalog()
        } catch {
            if let message = Self.visibleMessage(error) { controlError = message }
        }
    }

    /// 加载 @ 提及用的文件列表；Kimi 走递归 `fs:search`（空 query / 失败回退顶层目录），
    /// OpenCode 保持原顶层目录 + `.gitignore` 过滤。
    func loadMentionFiles(directory: String, query: String = "") async {
        if server.provider == .kimiCode {
            let cleanQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
            do {
                var entries = try await api.findFiles(
                    server: server, directory: directory, query: cleanQuery, limit: 50
                )
                if entries.isEmpty, cleanQuery.isEmpty {
                    entries = try await api.listDirectory(
                        server: server, directory: directory, path: directory
                    ).entries
                }
                entries = entries.filter { entry in
                    let path = entry.path.hasPrefix(directory + "/")
                        ? String(entry.path.dropFirst(directory.count + 1))
                        : entry.path
                    return !RemoteFileTree.isHidden(path: path)
                }
                mentionFiles = entries
                controlError = nil
                return
            } catch {
                if let listing = try? await api.listDirectory(
                    server: server, directory: directory, path: directory
                ) {
                    mentionFiles = listing.entries
                    controlError = nil
                    return
                }
                if let message = Self.visibleMessage(error) { controlError = message }
                return
            }
        }
        do {
            var entries = try await api.listDirectory(
                server: server, directory: directory, path: directory
            ).entries
            let rules: [RemoteGitignore.Rule]
            if let text = try? await api.readFile(
                server: server, directory: directory, path: ".gitignore"
            ) {
                rules = RemoteGitignore.parse(text)
            } else {
                rules = []
            }
            entries = entries.filter { entry in
                let path = entry.path.hasPrefix(directory + "/")
                    ? String(entry.path.dropFirst(directory.count + 1))
                    : entry.path
                if RemoteFileTree.isHidden(path: path) { return false }
                guard !rules.isEmpty else { return true }
                return !RemoteGitignore.isIgnored(
                    entry: entry, directory: directory, rules: rules
                )
            }
            mentionFiles = entries
            controlError = nil
        } catch {
            if let message = Self.visibleMessage(error) { controlError = message }
        }
    }

    /// 文件浏览器用：状态由调用方持有，store 只做请求。
    func listFiles(directory: String, path: String? = nil) async throws -> RemoteFileListing {
        try await api.listDirectory(server: server, directory: directory, path: path ?? directory)
    }

    func readFile(directory: String, path: String) async throws -> String {
        try await api.readFile(server: server, directory: directory, path: path)
    }

    /// 文本预览读取：Kimi 保留 `fs:read` 截断信息；OpenCode 沿用 readFile。
    func readTextFile(
        directory: String, path: String, maxBytes: Int = 2 * 1024 * 1024
    ) async throws -> RemoteFileTextRead {
        if let kimi = api.kimiFeature {
            return try await kimi.readTextFile(
                server: server,
                sessionID: selectedSessionID ?? "",
                directory: directory,
                path: path,
                maxBytes: maxBytes
            )
        }
        let text = try await api.readFile(
            server: server, directory: directory, path: path
        )
        return RemoteFileTextRead(text: text, truncated: false, size: nil)
    }

    var supportsFileFind: Bool { api.supportsFileFind }

    /// 当前轮次产出的文档：成功工具的改动路径 + 已加载的本轮 diff 文件。
    func turnDocuments(
        sessionID: String, directory: String, turn: RemoteTurn
    ) -> [RemoteDocumentFile] {
        let diffPaths = turn.userMessageID.map {
            turnDiffFiles[Self.turnDiffKey(sessionID, $0)] ?? []
        } ?? []
        return RemoteTurnDocuments.documents(
            for: turn, directory: directory, diffPaths: diffPaths
        )
    }

    /// 按需加载一轮的 OpenCode diff 文件；失败按轮次负缓存，旧服务 404 后停用。
    func loadTurnDiff(sessionID: String, userMessageID: String) async {
        guard api.supportsTurnDiff, turnDiffSupport != .unsupported else { return }
        let key = Self.turnDiffKey(sessionID, userMessageID)
        guard turnDiffAttempted.insert(key).inserted else { return }

        if let probe = turnDiffProbe {
            guard await probe.value, turnDiffSupport != .unsupported else { return }
            _ = await fetchTurnDiff(sessionID: sessionID, userMessageID: userMessageID, key: key)
            return
        }
        if turnDiffSupport == .supported {
            _ = await fetchTurnDiff(sessionID: sessionID, userMessageID: userMessageID, key: key)
            return
        }

        let probe = Task { @MainActor [weak self] in
            guard let self else { return false }
            return await self.fetchTurnDiff(
                sessionID: sessionID, userMessageID: userMessageID, key: key
            )
        }
        turnDiffProbe = probe
        _ = await probe.value
        turnDiffProbe = nil
    }

    private func fetchTurnDiff(
        sessionID: String, userMessageID: String, key: String
    ) async -> Bool {
        do {
            turnDiffFiles[key] = try await api.sessionDiffFiles(
                server: server, sessionID: sessionID, from: userMessageID
            )
            turnDiffSupport = .supported
            return true
        } catch let error as RemoteError where error.statusCode == 404 {
            turnDiffSupport = .unsupported
            return false
        } catch {
            // 失败时静默回退到工具路径；同一轮不再重复请求。
            return false
        }
    }

    private static func turnDiffKey(_ sessionID: String, _ userMessageID: String) -> String {
        "\(sessionID)|\(userMessageID)"
    }

    var supportsFileUpload: Bool {
        if server.provider == .kimiCode {
            return serverInfo?.capabilities?.fileUpload == true && !promptUploadUnavailable
        }
        guard let tmp = serverInfo?.paths?.tmp else { return false }
        return !tmp.isEmpty
    }

    var supportsRawDownload: Bool { api.supportsRawDownload }

    func findFiles(directory: String, limit: Int = 5000) async throws -> [RemoteFileEntry] {
        try await api.findFiles(server: server, directory: directory, query: "", limit: limit)
    }

    func fileSize(directory: String, path: String) async throws -> Int64? {
        try await api.fileSize(server: server, directory: directory, path: path)
    }

    func readFileData(directory: String, path: String) async throws -> Data {
        try await api.readFileData(server: server, directory: directory, path: path)
    }

    func uploadFile(
        directory: String, sourceURL: URL, name: String,
        progress: @escaping (Int64) -> Void
    ) async throws -> String {
        guard let tmp = serverInfo?.paths?.tmp, !tmp.isEmpty else {
            throw RemoteError("这台电脑的 OpenCode 需要更新后才支持上传。")
        }
        return try await api.uploadFile(
            server: server, directory: directory, sourceURL: sourceURL,
            name: name, tmp: tmp, progress: progress
        )
    }

    func uploadAttachment(
        directory: String, sourceURL: URL, name: String,
        progress: @escaping (Int64) -> Void
    ) async throws -> RemoteFileReference {
        let mime = UTType(filenameExtension: (name as NSString).pathExtension)?
            .preferredMIMEType ?? "application/octet-stream"
        if server.provider == .kimiCode {
            do {
                let uploaded = try await api.uploadPromptAttachment(
                    server: server, sourceURL: sourceURL, name: name, mime: mime
                )
                progress(Int64(uploaded.size))
                return RemoteFileReference(
                    name: uploaded.name.isEmpty ? name : uploaded.name,
                    mime: uploaded.mime.isEmpty ? mime : uploaded.mime,
                    path: name, fileID: uploaded.fileID, byteCount: uploaded.size
                )
            } catch let error as RemoteError where error.endpointUnavailable {
                promptUploadUnavailable = true
                throw error
            }
        }
        let path = try await uploadFile(
            directory: directory, sourceURL: sourceURL, name: name, progress: progress
        )
        return RemoteFileReference(name: name, mime: mime, path: path)
    }

    /// 工具 media 图片带鉴权懒加载（复用同一图片缓存与 LRU）；失败静默返回 nil。
    func loadMediaData(sessionID: String, fileID: String) async -> Data? {
        let key = "\(sessionID)/\(fileID)"
        if let cached = imageCache[key] {
            touchCachedImage(key)
            return cached
        }
        guard loadingImageKeys.insert(key).inserted else { return nil }
        defer { loadingImageKeys.remove(key) }
        do {
            let data = try await api.media(server: server, sessionID: sessionID, fileID: fileID)
            cacheImage(data, key: key)
            return data
        } catch {
            return nil
        }
    }

    /// 历史非图片文件附件下载：Kimi 先试会话 media 再回退 `/files/{id}`；OpenCode 走 media。
    func downloadRemoteFile(fileID: String, sessionID: String? = nil) async throws -> Data {
        let targetID = sessionID ?? selectedSessionID ?? ""
        if let kimi = api.kimiFeature {
            if !targetID.isEmpty {
                do {
                    return try await api.media(
                        server: server, sessionID: targetID, fileID: fileID
                    )
                } catch {
                    if RemoteKimiExport.isExpiredAttachmentError(error) { throw error }
                    if KimiBridgeError.isCancellation(error) { throw CancellationError() }
                }
            }
            let result = try await kimi.downloadFileData(
                server: server, fileID: fileID, range: nil
            )
            return result.data
        }
        return try await api.media(server: server, sessionID: targetID, fileID: fileID)
    }

    /// 历史图片点按时才拉取；同一张图只请求一次。根会话入口。
    func loadRemoteImage(messageID: String, imageID: String) async {
        guard let sessionID = selectedSessionID else { return }
        await loadRemoteImage(sessionID: sessionID, messageID: messageID, imageID: imageID)
    }

    /// 按会话加载历史图片：根会话写 messages，子代理写独立转录。
    func loadRemoteImage(sessionID: String, messageID: String, imageID: String) async {
        guard let ref = remoteImageRef(sessionID: sessionID, messageID: messageID, imageID: imageID) else {
            return
        }
        let key = "\(ref.sessionID)/\(ref.fileID)"
        if let cached = imageCache[key] {
            if setRemoteImageData(cached, sessionID: sessionID, messageID: messageID, imageID: imageID) {
                touchCachedImage(key)
            }
            return
        }
        guard loadingImageKeys.insert(key).inserted else { return }
        defer { loadingImageKeys.remove(key) }

        do {
            let data = try await api.media(
                server: server, sessionID: ref.sessionID, fileID: ref.fileID
            )
            if setRemoteImageData(data, sessionID: sessionID, messageID: messageID, imageID: imageID) {
                cacheImage(data, key: key)
            }
        } catch {
            guard let message = Self.visibleMessage(error) else { return }
            if sessionID == selectedSessionID {
                sendError = message
            } else {
                subagentError = message
            }
        }
    }

    private func remoteImageRef(
        sessionID: String, messageID: String, imageID: String
    ) -> RemoteImageRef? {
        let source: [RemoteMessage]
        if sessionID == selectedSessionID {
            source = messages
        } else if let transcript = subagentTranscripts[sessionID], !transcript.isUnavailable {
            source = transcript.messages
        } else {
            return nil
        }
        guard let message = source.first(where: { $0.id == messageID }),
              let image = message.images.first(where: { $0.id == imageID }),
              image.data == nil
        else { return nil }
        return image.remote
    }

    private func setRemoteImageData(
        _ data: Data, sessionID: String, messageID: String, imageID: String
    ) -> Bool {
        if sessionID == selectedSessionID {
            guard let messageIndex = messages.firstIndex(where: { $0.id == messageID }),
                  let imageIndex = messages[messageIndex].images.firstIndex(where: { $0.id == imageID })
            else { return false }
            messages[messageIndex].images[imageIndex].data = data
            return true
        }
        guard var transcript = subagentTranscripts[sessionID], !transcript.isUnavailable,
              let messageIndex = transcript.messages.firstIndex(where: { $0.id == messageID }),
              let imageIndex = transcript.messages[messageIndex].images.firstIndex(where: { $0.id == imageID })
        else { return false }
        transcript.messages[messageIndex].images[imageIndex].data = data
        subagentTranscripts[sessionID] = transcript
        return true
    }

    private func touchCachedImage(_ key: String) {
        imageCacheOrder.removeAll { $0 == key }
        imageCacheOrder.append(key)
    }

    private func cacheImage(_ data: Data, key: String) {
        imageCache[key] = data
        touchCachedImage(key)
        var total = imageCache.values.reduce(0) { $0 + $1.count }
        while total > imageCacheLimit, let oldest = imageCacheOrder.first {
            imageCacheOrder.removeFirst()
            total -= imageCache.removeValue(forKey: oldest)?.count ?? 0
        }
    }

    func loadShells() async {
        guard let session = selectedSession else { return }
        do {
            shells = try await api.runningShells(server: server, directory: session.directory)
            controlError = nil
        } catch {
            if let message = Self.visibleMessage(error) { controlError = message }
        }
    }

    func loadShellOutput(_ shellID: String) async {
        guard let session = selectedSession else { return }
        do {
            shellOutputs[shellID] = try await api.shellOutput(
                server: server, directory: session.directory, shellID: shellID
            )
            controlError = nil
        } catch {
            if let message = Self.visibleMessage(error) { controlError = message }
        }
    }

    func stopShell(_ shellID: String) async {
        guard let session = selectedSession else { return }
        do {
            try await api.stopShell(server: server, directory: session.directory, shellID: shellID)
            shells.removeAll { $0.id == shellID }
            shellOutputs[shellID] = nil
            controlError = nil
        } catch {
            if let message = Self.visibleMessage(error) { controlError = message }
        }
    }

    func loadJobs() async {
        guard let sessionID = selectedSessionID else { return }
        do {
            jobs = try await api.runningJobs(server: server, sessionID: sessionID)
            controlError = nil
        } catch {
            if let message = Self.visibleMessage(error) { controlError = message }
        }
    }

    func cancelJob(_ jobID: String) async {
        do {
            try await api.cancelJob(server: server, jobID: jobID)
            jobs.removeAll { $0.id == jobID }
            controlError = nil
        } catch {
            if let message = Self.visibleMessage(error) { controlError = message }
        }
    }

    // MARK: - Composer

    func send(
        _ text: String, images: [RemoteImage] = [],
        files: [RemoteFileReference] = [], delivery: RemoteDelivery? = nil,
        onUserMessageAppended: ((String) -> Void)? = nil,
        onDraftText: ((String) -> Void)? = nil,
        onOpenedSession: ((RemoteSession) -> Void)? = nil
    ) async {
        guard let sessionID = selectedSessionID else { return }
        await sendDraft(RemoteSendDraft(
            sessionID: sessionID, text: text, images: images,
            files: files, delivery: delivery
        ), onUserMessageAppended: onUserMessageAppended,
           onDraftText: onDraftText, onOpenedSession: onOpenedSession)
    }

    func send(
        to sessionID: String, text: String,
        onUserMessageAppended: ((String) -> Void)? = nil,
        onDraftText: ((String) -> Void)? = nil,
        onOpenedSession: ((RemoteSession) -> Void)? = nil
    ) async {
        await sendDraft(
            RemoteSendDraft(sessionID: sessionID, text: text),
            onUserMessageAppended: onUserMessageAppended,
            onDraftText: onDraftText, onOpenedSession: onOpenedSession
        )
    }

    func sendDraft(
        _ draft: RemoteSendDraft,
        onUserMessageAppended: ((String) -> Void)? = nil,
        replacingOutboxIDs: [String] = [],
        onDraftText: ((String) -> Void)? = nil,
        onOpenedSession: ((RemoteSession) -> Void)? = nil
    ) async {
        _ = await performSendDraft(
            draft, onUserMessageAppended: onUserMessageAppended,
            replacingOutboxIDs: replacingOutboxIDs,
            onDraftText: onDraftText, onOpenedSession: onOpenedSession,
            allowIntercepts: true
        )
    }

    private struct DraftSendOutcome {
        var messageID: String?
        var receipt: RemotePromptReceipt?
        var error: String?
    }

    @discardableResult
    private func performSendDraft(
        _ draft: RemoteSendDraft,
        onUserMessageAppended: ((String) -> Void)? = nil,
        replacingOutboxIDs: [String] = [],
        onDraftText: ((String) -> Void)? = nil,
        onOpenedSession: ((RemoteSession) -> Void)? = nil,
        allowIntercepts: Bool = true
    ) async -> DraftSendOutcome {
        let sessionID = draft.sessionID
        var trimmed = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasSkills = !draft.skills.isEmpty
        guard !trimmed.isEmpty || !draft.images.isEmpty || !draft.files.isEmpty || hasSkills else {
            return DraftSendOutcome()
        }
        if allowIntercepts && !hasSkills {
            if await interceptSwarmCommand(
                trimmed, draft: draft, replacingIDs: replacingOutboxIDs,
                onUserMessageAppended: onUserMessageAppended
            ) { return DraftSendOutcome() }
            if await interceptSlashCommand(
                trimmed, draft: draft, replacingIDs: replacingOutboxIDs,
                onDraftText: onDraftText, onOpenedSession: onOpenedSession
            ) { return DraftSendOutcome() }
        }
        if server.provider == .kimiCode, !draft.files.isEmpty {
            trimmed = RemoteFileReference.cleanedTextRemovingReferences(
                trimmed, files: draft.files
            ).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let messageID = "msg_" + UUID().uuidString
        lastTurnOutcomeBySession.removeValue(forKey: sessionID)
        messages.append(RemoteMessage(
            id: messageID, role: .user, text: trimmed,
            status: .sending, images: draft.images, files: draft.files,
            skillBadge: draft.skills.first?.name
        ))
        onUserMessageAppended?(messageID)
        sendError = nil
        var item = RemoteOutboxItem(
            id: messageID, sessionID: sessionID, text: trimmed,
            delivery: draft.delivery, images: draft.images, files: draft.files,
            directory: sessions.first { $0.id == sessionID }?.directory ?? "",
            skills: draft.skills,
            metadata: Self.filePathsMetadata(files: draft.files)
        )
        if server.provider == .kimiCode {
            item.submissionMode = kimiPutUnavailable ? .post : .put
            do {
                item.contentData = try KimiPromptContentBuilder.data(
                    text: trimmed, images: draft.images, files: draft.files,
                    skills: draft.skills
                )
            } catch {
                item.state = .attachmentExpired
                item.lastError = error.localizedDescription
            }
        }
        outbox.append(item)
        saveOutbox()
        for replacingID in replacingOutboxIDs { removeOutboxItem(replacingID) }
        guard item.state == .pending else {
            setOutboxMessageStatus(messageID, status: .failed(item.lastError ?? "附件不可用"))
            if hasSkills { restoreSkillDraftText(trimmed, onDraftText: onDraftText) }
            return DraftSendOutcome(messageID: messageID, receipt: nil, error: item.lastError)
        }
        let resultBox = OutboxAttemptResultBox()
        await outboxCoordinator.run { [weak self] in
            resultBox.receipt = await self?.attemptOutbox(messageID, manual: false)
        }
        if let failedItem = outbox.first(where: { $0.id == messageID }) {
            let message = failedItem.lastError ?? "消息尚未送达"
            if hasSkills { restoreSkillDraftText(trimmed, onDraftText: onDraftText) }
            reportOutboxError(message)
            return DraftSendOutcome(messageID: messageID, receipt: nil, error: message)
        }
        return DraftSendOutcome(
            messageID: messageID, receipt: resultBox.receipt, error: nil
        )
    }

    private func restoreSkillDraftText(
        _ text: String, onDraftText: ((String) -> Void)?
    ) {
        guard !text.isEmpty else { return }
        if let onDraftText {
            onDraftText(text)
        } else {
            pendingDraftText = RemoteOutboxEditMerge.textBelow(
                existing: pendingDraftText ?? "", restored: text
            )
        }
    }

    /// path 文件引用写入 prompt `metadata.feral_file_paths`（服务端回传后历史 mapper 据此恢复可点路径）。
    static func filePathsMetadata(files: [RemoteFileReference]) -> [String: JSONValue]? {
        let entries: [JSONValue] = files.compactMap { file in
            guard file.fileID == nil else { return nil }
            let path = file.path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty else { return nil }
            let trimmedName = file.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = trimmedName.isEmpty
                ? URL(fileURLWithPath: path).lastPathComponent
                : trimmedName
            return .object(["name": .string(name), "path": .string(path)])
        }
        guard !entries.isEmpty else { return nil }
        return ["feral_file_paths": .array(entries)]
    }

    // MARK: - Kimi control / skills / slash / queue / completion

    func switchThinkingEffort(_ effort: String) async {
        guard let sessionID = selectedSessionID, let kimi = api.kimiFeature else { return }
        let value = effort.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        let previous = thinkingBySession[sessionID]
        do {
            let result = try await kimi.updateProfile(
                server: server, sessionID: sessionID, model: nil, thinking: value,
                permissionMode: nil, planMode: nil, swarmMode: nil, towerMode: nil
            )
            let applied = Self.nonBlank(result.agent?.thinking) ?? value
            thinkingBySession[sessionID] = applied
            if let index = sessions.firstIndex(where: { $0.id == sessionID }) {
                sessions[index].modelVariant = applied
            }
            sendError = nil
            commandNotice = "已切换思考程度为 \(KimiCommandRouter.thinkingTitle(applied))。"
                + KimiCommandRouter.cacheInvalidationNotice
        } catch {
            if let previous {
                thinkingBySession[sessionID] = previous
            } else {
                thinkingBySession.removeValue(forKey: sessionID)
            }
            if let message = Self.visibleMessage(error) { sendError = message }
        }
    }

    func switchPermissionMode(_ mode: String) async {
        guard let sessionID = selectedSessionID, let kimi = api.kimiFeature else { return }
        let value = mode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard ["manual", "yolo", "auto"].contains(value) else { return }
        let previous = permissionModeBySession[sessionID]
        permissionModeBySession[sessionID] = value
        do {
            let result = try await kimi.updateProfile(
                server: server, sessionID: sessionID, model: nil, thinking: nil,
                permissionMode: value, planMode: nil, swarmMode: nil, towerMode: nil
            )
            let applied = Self.nonBlank(result.agent?.permissionMode) ?? value
            permissionModeBySession[sessionID] = applied
            sendError = nil
            if applied != value {
                commandNotice = KimiCommandRouter.permissionPolicyFallbackNotice
            }
        } catch {
            if let previous {
                permissionModeBySession[sessionID] = previous
            } else {
                permissionModeBySession.removeValue(forKey: sessionID)
            }
            if let message = Self.visibleMessage(error) { sendError = message }
        }
    }

    func setPlanMode(_ enabled: Bool) async {
        guard let sessionID = selectedSessionID, let kimi = api.kimiFeature else { return }
        let previous = planModeBySession[sessionID]
        planModeBySession[sessionID] = enabled
        do {
            let result = try await kimi.updateProfile(
                server: server, sessionID: sessionID, model: nil, thinking: nil,
                permissionMode: nil, planMode: enabled, swarmMode: nil, towerMode: nil
            )
            let applied = result.agent?.planMode ?? enabled
            planModeBySession[sessionID] = applied
            if let tower = result.agent?.towerMode {
                towerModeBySession[sessionID] = tower
            }
            sendError = nil
        } catch {
            if let previous {
                planModeBySession[sessionID] = previous
            } else {
                planModeBySession.removeValue(forKey: sessionID)
            }
            if let message = Self.visibleMessage(error) { sendError = message }
        }
    }

    func setTowerMode(_ enabled: Bool) async {
        guard let sessionID = selectedSessionID, let kimi = api.kimiFeature else { return }
        guard kimiExperimentalTowerEnabled else {
            sendError = "当前电脑未开启 Tower 实验功能。"
            return
        }
        let previousTower = towerModeBySession[sessionID]
        let previousPlan = planModeBySession[sessionID]
        towerModeBySession[sessionID] = enabled
        if enabled { planModeBySession[sessionID] = false }
        do {
            let result = try await kimi.updateProfile(
                server: server, sessionID: sessionID, model: nil, thinking: nil,
                permissionMode: nil, planMode: nil, swarmMode: nil, towerMode: enabled
            )
            towerModeBySession[sessionID] = result.agent?.towerMode ?? enabled
            if let plan = result.agent?.planMode {
                planModeBySession[sessionID] = plan
            } else if enabled {
                planModeBySession[sessionID] = false
            }
            sendError = nil
        } catch {
            if let previousTower {
                towerModeBySession[sessionID] = previousTower
            } else {
                towerModeBySession.removeValue(forKey: sessionID)
            }
            if let previousPlan {
                planModeBySession[sessionID] = previousPlan
            } else {
                planModeBySession.removeValue(forKey: sessionID)
            }
            if let message = Self.visibleMessage(error) { sendError = message }
        }
    }

    func loadSkills(sessionID: String? = nil) async {
        guard let kimi = api.kimiFeature, let sid = sessionID ?? selectedSessionID else { return }
        if skillsBySession[sid] != nil { return }
        let workspaceID = sessions.first { $0.id == sid }?.projectID
        do {
            let loaded = try await kimi.listSkills(
                server: server, sessionID: sid, workspaceID: workspaceID
            )
            skillsBySession[sid] = loaded.filter(\.isUserActivatableForWeb)
        } catch {
            // 技能列表失败不打扰会话主流程。
        }
    }

    func activateSkill(sessionID: String, skill: KimiSkill, args: String) async throws -> String {
        guard let kimi = api.kimiFeature else {
            throw RemoteError("当前连接不支持技能。")
        }
        switch KimiCommandRouter.skillInvocationPlan(skill: skill, args: args) {
        case .activate(let target):
            let outcome = try await kimi.activateSkillResult(
                server: server, sessionID: sessionID, skill: target,
                args: nil, promptID: nil
            )
            if outcome.held {
                commandNotice = KimiCommandRouter.skillHeldNotice
            }
            return outcome.promptID
        case .prompt(let target, let argsText, _):
            let ref = KimiSkillRef(
                name: target.name,
                path: target.path.isEmpty ? nil : target.path,
                args: argsText
            )
            let result = await performSendDraft(
                RemoteSendDraft(
                    sessionID: sessionID, text: argsText, skills: [ref]
                ),
                allowIntercepts: false
            )
            if let error = result.error {
                throw RemoteError(error)
            }
            return result.receipt?.promptID ?? result.messageID ?? ""
        }
    }

    func compactContext(instruction: String? = nil) async {
        guard let sessionID = selectedSessionID, let kimi = api.kimiFeature else { return }
        let cleanInstruction = Self.nonBlank(instruction)
        do {
            let result = try await kimi.compactSession(
                server: server, sessionID: sessionID, instruction: cleanInstruction
            )
            if result.acceptedAs == "queue" {
                pendingCompactionBySession[sessionID] = PendingCompactionState(
                    promptID: Self.nonBlank(result.promptID), instruction: cleanInstruction
                )
            } else {
                compactingBySession[sessionID] = true
            }
            sendError = nil
            commandNotice = KimiCommandRouter.compactionNotice(acceptedAs: result.acceptedAs)
        } catch {
            if let message = Self.visibleMessage(error) { sendError = message }
        }
    }

    func cancelScheduledCompaction(promptID: String? = nil) async {
        guard let sessionID = selectedSessionID, let kimi = api.kimiFeature else { return }
        guard let pid = Self.nonBlank(promptID)
            ?? pendingCompactionBySession[sessionID]?.promptID
        else { return }
        do {
            try await kimi.cancelScheduledCompaction(
                server: server, sessionID: sessionID, promptID: pid
            )
            pendingCompactionBySession.removeValue(forKey: sessionID)
            sendError = nil
        } catch {
            if KimiCommandRouter.errorCode(error) == 40402 {
                pendingCompactionBySession.removeValue(forKey: sessionID)
                sendError = nil
            } else if let message = Self.visibleMessage(error) {
                sendError = message
            }
        }
    }

    func continueCurrentSession() async {
        guard let sessionID = selectedSessionID, let kimi = api.kimiFeature else { return }
        guard kimiGates.canUseContinue else {
            sendError = "当前电脑版本不支持继续对话。"
            return
        }
        do {
            try await kimi.continueSession(server: server, sessionID: sessionID)
            lastTurnOutcomeBySession.removeValue(forKey: sessionID)
            sendError = nil
        } catch {
            let code = KimiCommandRouter.errorCode(error)
            if code == 40940 {
                lastTurnOutcomeBySession.removeValue(forKey: sessionID)
            }
            if code == 40113 {
                missingModelBySession[sessionID] =
                    KimiCommandRouter.continueErrorNotice(forCode: code)
                    ?? "模型未配置或不可用，请先切换模型"
                requestsModelPicker = true
            }
            if let notice = KimiCommandRouter.continueErrorNotice(forCode: code) {
                sendError = notice
            } else if let message = Self.visibleMessage(error) {
                sendError = message
            }
        }
    }

    func takeoverAndRetryOutbox(_ id: String) async {
        guard let item = outbox.first(where: { $0.id == id }),
              let kimi = api.kimiFeature
        else { return }
        do {
            try await kimi.takeoverSession(server: server, sessionID: item.sessionID)
            sendError = nil
            await retryOutbox(id)
        } catch {
            if let message = Self.visibleMessage(error) { sendError = message }
        }
    }

    func steerQueuedPrompts(_ promptIDs: [String]) async {
        guard let sessionID = selectedSessionID, let kimi = api.kimiFeature else { return }
        let ids = promptIDs.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !ids.isEmpty else { return }
        do {
            try await kimi.steerQueuedPrompts(
                server: server, sessionID: sessionID, promptIDs: ids
            )
            await refreshInbox(sessionID, generation: generation)
            sendError = nil
        } catch {
            if KimiCommandRouter.errorCode(error) == 40402 {
                await refreshInbox(sessionID, generation: generation)
                sendError = nil
            } else if let message = Self.visibleMessage(error) {
                sendError = message
            }
        }
    }

    @discardableResult
    func abortQueueItem(_ inputID: String) async -> Bool {
        guard let item = inbox.first(where: { $0.id == inputID }) else { return false }
        let sessionID = item.sessionID.isEmpty ? (selectedSessionID ?? "") : item.sessionID
        guard !sessionID.isEmpty, let kimi = api.kimiFeature else { return false }
        do {
            try await kimi.abortQueueItem(
                server: server, sessionID: sessionID, promptID: inputID
            )
            removeInboxItem(inputID, sessionID: sessionID)
            sendError = nil
            return true
        } catch {
            if KimiCommandRouter.errorCode(error) == 40402 {
                removeInboxItem(inputID, sessionID: sessionID)
                await refreshInbox(sessionID, generation: generation)
                sendError = nil
                return true
            }
            if let message = Self.visibleMessage(error) { sendError = message }
            return false
        }
    }

    /// 队列编辑：先撤回排队项，成功后返回原文供 `typeBelow` 追加到草稿。
    func takeBackQueuedItem(_ inputID: String) async -> String? {
        guard let item = inbox.first(where: { $0.id == inputID }) else { return nil }
        let text = item.text
        return await abortQueueItem(inputID) ? text : nil
    }

    @discardableResult
    func moveInboxItem(_ inputID: String, direction: QueueMoveDirection) async -> Bool {
        guard let kimi = api.kimiFeature, let sessionID = selectedSessionID else { return false }
        guard let plan = QueueOrderPlanner.plan(
            itemIDs: inbox.map(\.id), moving: inputID, direction: direction
        ) else { return false }
        let generationAtStart = generation
        inbox = QueueOrderPlanner.reordered(items: inbox, ids: plan.orderedIDs)
        cache.saveInbox(inbox, sessionID: sessionID)
        let previous = queueMoveChain
        let task = Task { @MainActor [weak self] in
            await previous?.value
            guard let self else { return }
            do {
                try await kimi.moveQueueItem(
                    server: self.server, sessionID: sessionID,
                    promptID: inputID, beforePromptID: plan.beforePromptID
                )
                guard self.selectedSessionID == sessionID,
                      self.generation == generationAtStart
                else { return }
                self.sendError = nil
                self.confirmedInbox = QueueOrderPlanner.reordered(
                    items: self.confirmedInbox, ids: plan.orderedIDs
                )
            } catch {
                guard self.selectedSessionID == sessionID else { return }
                self.inbox = self.confirmedInbox
                self.cache.saveInbox(self.inbox, sessionID: sessionID)
                if KimiCommandRouter.errorCode(error) == 40402 {
                    await self.refreshInbox(sessionID, generation: self.generation)
                    self.sendError = nil
                } else {
                    if let message = Self.visibleMessage(error) { self.sendError = message }
                    await self.refreshInbox(sessionID, generation: self.generation)
                }
            }
        }
        queueMoveChain = task
        await task.value
        return inbox.map(\.id) == plan.orderedIDs && sendError == nil
    }

    private func interceptSlashCommand(
        _ text: String,
        draft: RemoteSendDraft,
        replacingIDs: [String],
        onDraftText: ((String) -> Void)?,
        onOpenedSession: ((RemoteSession) -> Void)?
    ) async -> Bool {
        guard server.provider == .kimiCode,
              draft.sessionID == selectedSessionID,
              replacingIDs.isEmpty,
              draft.images.isEmpty, draft.files.isEmpty,
              let parsed = KimiCommandRouter.parseSlashInput(text, skills: skills)
        else { return false }
        _ = await performSlashAction(
            parsed.action, sessionID: draft.sessionID,
            onDraftText: onDraftText, onOpenedSession: onOpenedSession
        )
        return true
    }

    @discardableResult
    func performSlashAction(
        _ action: KimiSlashAction,
        sessionID: String? = nil,
        onDraftText: ((String) -> Void)? = nil,
        onOpenedSession: ((RemoteSession) -> Void)? = nil,
        onBtw: ((String) -> Void)? = nil
    ) async -> Bool {
        guard let targetID = sessionID ?? selectedSessionID else { return false }
        switch action {
        case .newSession:
            let directory = sessions.first { $0.id == targetID }?.directory
                ?? selectedSession?.directory ?? ""
            if let created = await createSession(directory: directory) {
                if let onOpenedSession {
                    onOpenedSession(created)
                } else {
                    await select(created.id)
                }
            }
        case .togglePlan(let value):
            let target = value ?? !(planModeBySession[targetID] ?? false)
            await setPlanMode(target)
        case .swarm(let value):
            let target = value ?? !swarmModeEnabled
            await applySwarmAndNotify(target)
        case .tower(let value):
            let target = value ?? !(towerModeBySession[targetID] ?? false)
            await setTowerMode(target)
        case .goalControl(let control):
            guard api.kimiFeature != nil else { return true }
            _ = await controlGoal(control, sessionID: targetID)
        case .goalCreate(let objective):
            guard api.kimiFeature != nil else { return true }
            _ = await createGoal(objective: objective, sessionID: targetID)
        case .btw(let question):
            pendingBtwInitialText = question
            if let onBtw {
                onBtw(question)
            } else {
                commandNotice = "旁路速问即将支持"
            }
        case .compact(let instruction):
            await compactContext(instruction: instruction)
        case .undoLatest:
            _ = requestUndoConfirmation(sessionID: targetID)
        case .feedback:
            await performFeedbackCommand(sessionID: targetID)
        case .fork:
            guard let kimi = api.kimiFeature else { return true }
            do {
                let forked = try await kimi.forkSessionAtTurn(
                    server: server, sessionID: targetID, title: nil, turnIndex: nil
                )
                upsertSession(forked)
                sendError = nil
                if let onOpenedSession {
                    onOpenedSession(forked)
                } else {
                    commandNotice = "已分叉新会话"
                    await select(forked.id)
                }
            } catch {
                if let mapped = KimiCommandRouter.forkErrorMessage(
                    forCode: KimiCommandRouter.errorCode(error)
                ) {
                    sendError = mapped
                } else if let message = Self.visibleMessage(error) {
                    sendError = message
                }
            }
        case .reload:
            guard let kimi = api.kimiFeature else { return true }
            do {
                let reloaded = try await kimi.reloadSession(
                    server: server, sessionID: targetID
                )
                upsertSession(reloaded)
                sendError = nil
                if targetID == selectedSessionID {
                    await loadDetail(targetID, generation: generation)
                }
            } catch {
                if KimiCommandRouter.errorCode(error) == 40901 {
                    sendError = "会话忙碌时无法重新加载"
                } else if let message = Self.visibleMessage(error) {
                    sendError = message
                }
            }
        case .shareMarkdown:
            let target = sessions.first { $0.id == targetID } ?? selectedSession
            if let target {
                shareMarkdownPayload = await shareMarkdown(for: target)
                commandNotice = "已生成 Markdown 分享"
            }
        case .activateSkill(let skill, let args):
            do {
                _ = try await activateSkill(
                    sessionID: targetID, skill: skill, args: args
                )
                sendError = nil
            } catch {
                if let message = Self.visibleMessage(error) { sendError = message }
            }
        }
        return true
    }

    /// `/undo` 只准备候选并弹确认（Spec §9.5）：绝不直接发请求，且仅选 `canUndo == true` 的真实用户 opener。
    @discardableResult
    func requestUndoConfirmation(sessionID: String? = nil) -> RemoteMessage? {
        guard let targetID = sessionID ?? selectedSessionID,
              targetID == selectedSessionID
        else {
            sendError = "没有可撤销的消息"
            return nil
        }
        guard let candidate = messages.last(where: { message in
            message.role == .user && message.canUndo
        }) else {
            sendError = "没有可撤销的消息"
            return nil
        }
        sendError = nil
        pendingUndoMessage = candidate
        return candidate
    }

    private func performFeedbackCommand(sessionID: String) async {
        guard canUseKimiFeedback else {
            sendError = "当前电脑暂不支持回答反馈（需电脑托管 Kimi 账号就绪且版本支持）。"
            return
        }
        guard sessionID == selectedSessionID,
              let message = messages.last(where: { $0.role == .assistant })
        else {
            sendError = "没有可反馈的回答。"
            return
        }
        let turnID = Self.nonBlank(message.sourceTurnID) ?? message.id
        let result = await toggleKimiFeedbackDown(
            sessionID: sessionID, turnID: turnID, replyID: message.id
        )
        switch result {
        case .down:
            sendError = nil
            pendingFeedbackDetailTurnID = turnID
        case .up:
            sendError = nil
        case .cancelled:
            sendError = nil
            commandNotice = "已取消反馈"
        case let .failed(text):
            sendError = text
        }
    }

    /// 从某条用户消息所在轮次开始撤销（Spec §9.5）。
    /// 成功：移除 `removed_turn_ids` 对应消息、写回缓存、原文回填草稿（不覆盖已有内容），并防抖对齐最新页。
    /// 错误：40911 按 `data.reason` 给官方中文文案；40932 提示并自动刷新；40901 提示会话忙。
    @discardableResult
    func undoFromMessage(
        _ message: RemoteMessage,
        sessionID: String? = nil,
        onDraftText: ((String) -> Void)? = nil
    ) async -> Bool {
        guard let kimi = api.kimiFeature else {
            sendError = "当前连接不支持撤销。"
            return false
        }
        guard let targetID = sessionID ?? selectedSessionID else { return false }
        let rootID = KimiScope.root(targetID)
        guard let turnID = Self.nonBlank(message.sourceTurnID) ?? Self.nonBlank(message.id) else {
            sendError = "没有可撤销的消息"
            return false
        }
        let originalText = message.text
        let generationSnapshot = generation
        do {
            let removed = try await kimi.undoTurn(
                server: server, sessionID: rootID, turnID: turnID
            )
            let removedSet = Set(removed)
            if rootID == selectedSessionID {
                messages.removeAll { candidate in
                    if let source = candidate.sourceTurnID, removedSet.contains(source) {
                        return true
                    }
                    if candidate.id == message.id { return true }
                    if removedSet.isEmpty, candidate.sourceTurnID == turnID { return true }
                    return false
                }
                cache.saveMessages(messages, sessionID: rootID)
            }
            if let onDraftText {
                onDraftText(originalText)
            } else {
                pendingDraftText = RemoteOutboxEditMerge.textBelow(
                    existing: pendingDraftText ?? "", restored: originalText
                )
            }
            sendError = nil
            commandNotice = "已撤销，原文已放回输入框"
            scheduleTurnsRemovedSync(rootID)
            return true
        } catch {
            let code = KimiCommandRouter.errorCode(error)
            sendError = KimiCommandRouter.undoErrorMessage(for: error)
            if code == 40932, rootID == selectedSessionID,
               generation == generationSnapshot, !Task.isCancelled {
                await loadDetail(rootID, generation: generation)
            }
            return false
        }
    }

    /// 从此轮分叉（`turn_index = message.turnNumber`，nil 退化为整会话 fork）。
    @discardableResult
    func forkSessionFromTurn(
        sessionID: String? = nil, turnNumber: Int?, title: String? = nil
    ) async -> RemoteSession? {
        guard let kimi = api.kimiFeature else {
            sendError = "当前连接不支持分叉。"
            return nil
        }
        guard let rawID = sessionID ?? selectedSessionID else { return nil }
        let rootID = KimiScope.root(rawID)
        do {
            let forked = try await kimi.forkSessionAtTurn(
                server: server, sessionID: rootID, title: title, turnIndex: turnNumber
            )
            upsertSession(forked)
            sendError = nil
            commandNotice = "已分叉新会话"
            await select(forked.id)
            return forked
        } catch {
            let code = KimiCommandRouter.errorCode(error)
            if let mapped = KimiCommandRouter.forkErrorMessage(forCode: code) {
                sendError = mapped
            } else if let message = Self.visibleMessage(error) {
                sendError = message
            }
            return nil
        }
    }

    // MARK: - Goal 控制

    /// 创建 Goal：本地校验 4000 字/非空 → 桥两步（profile `goal_objective` + 初始 prompt）。
    @discardableResult
    func createGoal(
        objective: String,
        sessionID: String? = nil
    ) async -> KimiGoalActionResult {
        guard let kimi = api.kimiFeature else {
            return goalFailure("当前连接不支持目标。")
        }
        guard let targetID = sessionID ?? selectedSessionID else {
            return goalFailure("没有选中的会话。")
        }
        let trimmed = objective.trimmingCharacters(in: .whitespacesAndNewlines)
        if let local = Self.validatedGoalObjective(trimmed) {
            sendError = local.message
            return local
        }
        do {
            try await kimi.createGoal(
                server: server, sessionID: targetID,
                objective: trimmed, initialPromptText: nil
            )
            sendError = nil
            commandNotice = "已创建目标"
            return .success
        } catch {
            return goalFailure(error)
        }
    }

    /// 暂停 / 恢复 / 取消 Goal（取消确认弹窗由 UI 负责）。
    @discardableResult
    func controlGoal(
        _ action: String,
        sessionID: String? = nil
    ) async -> KimiGoalActionResult {
        guard let kimi = api.kimiFeature else {
            return goalFailure("当前连接不支持目标。")
        }
        guard let targetID = sessionID ?? selectedSessionID else {
            return goalFailure("没有选中的会话。")
        }
        let normalized = action.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else {
            return goalFailure("当前目标状态不支持这个操作。", code: 40915)
        }
        do {
            try await kimi.controlGoal(
                server: server, sessionID: targetID, action: normalized
            )
            sendError = nil
            commandNotice = "已更新目标状态"
            return .success
        } catch {
            return goalFailure(error)
        }
    }

    /// 编辑 Goal 目标描述（同样限制 4000 字），成功后乐观更新本地 objective。
    @discardableResult
    func editGoal(
        objective: String,
        sessionID: String? = nil
    ) async -> KimiGoalActionResult {
        guard let kimi = api.kimiFeature else {
            return goalFailure("当前连接不支持目标。")
        }
        guard let targetID = sessionID ?? selectedSessionID else {
            return goalFailure("没有选中的会话。")
        }
        let trimmed = objective.trimmingCharacters(in: .whitespacesAndNewlines)
        if let local = Self.validatedGoalObjective(trimmed) {
            sendError = local.message
            return local
        }
        do {
            try await kimi.editGoal(
                server: server, sessionID: targetID, objective: trimmed
            )
            if var goal = goalBySession[targetID] {
                goal.objective = trimmed
                goalBySession[targetID] = goal
            }
            sendError = nil
            commandNotice = "已更新目标"
            return .success
        } catch {
            return goalFailure(error)
        }
    }

    private static func validatedGoalObjective(_ trimmed: String) -> KimiGoalActionResult? {
        if trimmed.isEmpty {
            let message = KimiGoalLogic.errorMessage(for: 40917) ?? "目标描述不能为空。"
            return .failure(message: message, code: 40917)
        }
        if trimmed.count > KimiGoalLogic.maxObjectiveLength {
            let message = KimiGoalLogic.errorMessage(for: 40918) ?? "目标描述太长了，请精简后重试。"
            return .failure(message: message, code: 40918)
        }
        return nil
    }

    private func goalFailure(_ error: any Error) -> KimiGoalActionResult {
        let code = KimiCommandRouter.errorCode(error)
        let message = code.flatMap { KimiGoalLogic.errorMessage(for: $0) }
            ?? KimiCommandRouter.goalErrorMessage(forCode: code)
            ?? Self.visibleMessage(error)
            ?? "目标操作失败。"
        sendError = message
        return .failure(message: message, code: code)
    }

    private func goalFailure(_ message: String, code: Int? = nil) -> KimiGoalActionResult {
        let resolved = code.flatMap { KimiGoalLogic.errorMessage(for: $0) } ?? message
        sendError = resolved
        return .failure(message: resolved, code: code)
    }

    func stop() async {
        guard let sessionID = selectedSessionID else { return }
        let token = UUID()
        guard stoppingSessionIDs.insert(sessionID).inserted else { return }
        stopTokens[sessionID] = token
        if let kimi = api.kimiFeature,
           let session = sessions.first(where: { $0.id == sessionID }) ?? selectedSession,
           session.worktreeDetail?.setup?.status == "running" {
            do {
                let updated = try await kimi.worktreeAction(
                    server: server, sessionID: sessionID, action: "cancel",
                    useRemote: nil, includeLocalChanges: nil
                )
                guard stopTokens[sessionID] == token else { return }
                applyWorktreeUpdatedSession(updated)
                _ = finishStop(sessionID, token: token)
            } catch is CancellationError {
                _ = finishStop(sessionID, token: token)
            } catch {
                guard finishStop(sessionID, token: token) else { return }
                if let message = Self.visibleMessage(error) { sendError = message }
            }
            return
        }
        if let kimi = api.kimiFeature {
            do {
                let cancelled = try await kimi.stopSessionWithResult(
                    server: server, sessionID: sessionID, includeBackground: false
                )
                guard stopTokens[sessionID] == token else { return }
                if !cancelled {
                    guard finishStop(sessionID, token: token) else { return }
                    Task { @MainActor [weak self] in
                        guard let self, self.selectedSessionID == sessionID else { return }
                        await self.loadDetail(sessionID, generation: self.generation)
                    }
                    return
                }
                scheduleStopTimeout(sessionID, token: token)
            } catch is CancellationError {
                _ = finishStop(sessionID, token: token)
            } catch {
                guard finishStop(sessionID, token: token) else { return }
                if let message = Self.visibleMessage(error) { sendError = message }
            }
            return
        }
        do {
            try await api.interrupt(server: server, sessionID: sessionID)
            scheduleStopTimeout(sessionID, token: token)
        } catch {
            guard finishStop(sessionID, token: token) else { return }
            if let message = Self.visibleMessage(error) { sendError = message }
        }
    }

    private func scheduleStopTimeout(_ sessionID: String, token: UUID) {
        guard stopTokens[sessionID] == token else { return }
        let timeout = stopTimeout
        stopTasks[sessionID] = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(timeout))
            } catch { return }
            self?.stopTimedOut(sessionID, token: token)
        }
    }

    private func stopTimedOut(_ sessionID: String, token: UUID) {
        guard finishStop(sessionID, token: token) else { return }
        guard selectedSessionID == sessionID else { return }
        sendError = "停止结果未知，请确认会话状态后重试。"
    }

    @discardableResult
    private func finishStop(_ sessionID: String, token: UUID? = nil) -> Bool {
        guard let current = stopTokens[sessionID] else { return false }
        guard token == nil || current == token else { return false }
        stopTokens.removeValue(forKey: sessionID)
        stopTasks.removeValue(forKey: sessionID)?.cancel()
        stoppingSessionIDs.remove(sessionID)
        return true
    }

    func cancelInbox(_ inputID: String) async {
        guard let item = inbox.first(where: { $0.id == inputID }) else { return }
        let sessionID = item.sessionID.isEmpty ? (selectedSessionID ?? "") : item.sessionID
        guard !sessionID.isEmpty else { return }
        do {
            try await api.cancelInbox(server: server, sessionID: sessionID, inputID: inputID)
            removeInboxItem(inputID, sessionID: sessionID)
        } catch let error as RemoteError where error.code == 40402 {
            removeInboxItem(inputID, sessionID: sessionID)
            sendError = nil
            await refreshInbox(sessionID, generation: generation)
        } catch {
            if let message = Self.visibleMessage(error) { sendError = message }
        }
    }

    func removeInboxItem(_ inputID: String, sessionID: String) {
        inbox.removeAll { $0.id == inputID }
        confirmedInbox.removeAll { $0.id == inputID }
        if var cached = cache.loadInbox(sessionID: sessionID) {
            cached.removeAll { $0.id == inputID }
            cache.saveInbox(cached, sessionID: sessionID)
        }
    }

    func markViewedIfNeeded() async {
        guard isDetailVisible, phase == .connected, let sessionID = selectedSessionID,
              let index = sessions.firstIndex(where: { $0.id == sessionID }),
              let idle = sessions[index].idleMilliseconds,
              idle > (sessions[index].viewedMilliseconds ?? 0)
        else { return }
        do {
            try await api.markViewed(server: server, sessionID: sessionID, idle: idle)
            if let current = sessions.firstIndex(where: { $0.id == sessionID }) {
                sessions[current].viewedMilliseconds = max(sessions[current].viewedMilliseconds ?? 0, idle)
            }
        } catch {
            // 回执失败不影响阅读；下次打开或重连再试。
        }
    }

    // MARK: - Subagents

    func clearSubagentError() {
        subagentError = nil
    }

    var subagentBarSummary: RemoteSubagentBarSummary {
        guard capabilities.subagentSessions else {
            return RemoteSubagentBarSummary(active: 0, waiting: 0)
        }
        return RemoteSubagentPresenter.barSummary(
            rootSessionID: selectedSessionID,
            parentIDs: parentIDs,
            tools: messages.flatMap(\.tools),
            subagentSessions: subagentSessions,
            activeSessionIDs: activeSessionIDs,
            pendingPermissions: pendingPermissions,
            pendingForms: pendingForms,
            supportsSubagents: true
        )
    }

    func subagentCards(
        parentSessionID: String, tools: [RemoteTool]
    ) -> [RemoteSubagentCardModel] {
        guard capabilities.subagentSessions else { return [] }
        guard parentSessionID == selectedSessionID
                || subagentTranscripts[parentSessionID] != nil
        else { return [] }
        return RemoteSubagentPresenter.cards(
            tools: tools,
            subagentSessions: subagentSessions,
            activeSessionIDs: activeSessionIDs,
            pendingPermissions: pendingPermissions,
            pendingForms: pendingForms,
            supportsSubagents: true,
            subagentActivity: subagentActivity
        )
    }

    func subagentCard(
        parentSessionID: String, toolID: String, childSessionID: String? = nil
    ) -> RemoteSubagentCardModel? {
        guard capabilities.subagentSessions else { return nil }
        let source: [RemoteMessage]
        if parentSessionID == selectedSessionID {
            source = messages
        } else if let transcript = subagentTranscripts[parentSessionID] {
            source = transcript.messages
        } else {
            return nil
        }
        guard let tool = source.flatMap(\.tools).first(where: { $0.id == toolID }) else {
            return nil
        }
        return RemoteSubagentPresenter.card(
            for: tool,
            subagentSessions: subagentSessions,
            activeSessionIDs: activeSessionIDs,
            pendingPermissions: pendingPermissions,
            pendingForms: pendingForms,
            supportsSubagents: true,
            subagentActivity: subagentActivity,
            childSessionID: childSessionID
        )
    }

    func openSubagent(_ sessionID: String) async {
        guard capabilities.subagentSessions else { return }
        if deletedSubagentIDs.contains(sessionID) {
            if subagentTranscripts[sessionID] == nil {
                subagentTranscripts[sessionID] = RemoteSubagentTranscript(isUnavailable: true)
            }
            return
        }
        if subagentTranscripts[sessionID]?.isUnavailable == true { return }
        let root = selectedSessionID
        // 先建转录占位：元数据请求/分页加载期间到来的 SSE 事件才不会丢。
        if subagentTranscripts[sessionID] == nil {
            subagentTranscripts[sessionID] = RemoteSubagentTranscript(isLoading: true)
        }
        if subagentSessions[sessionID] == nil {
            let parent = parentID(of: sessionID) ?? root ?? ""
            await ensureSubagentSession(id: sessionID, parentID: parent)
        }
        guard selectedSessionID == root,
              subagentTranscripts[sessionID] != nil,
              subagentTranscripts[sessionID]?.isUnavailable != true
        else { return }
        await loadSubagentTranscript(sessionID, createIfNeeded: true)
    }

    func reloadSubagentTranscript(_ sessionID: String) async {
        guard capabilities.subagentSessions,
              !deletedSubagentIDs.contains(sessionID),
              let transcript = subagentTranscripts[sessionID],
              !transcript.isUnavailable
        else { return }
        await loadSubagentTranscript(sessionID, createIfNeeded: false)
    }

    func stopSubagent(_ sessionID: String) async {
        guard capabilities.subagentSessions else { return }
        do {
            try await api.interrupt(server: server, sessionID: sessionID)
        } catch {
            if let message = Self.visibleMessage(error) { subagentError = message }
        }
    }

    /// 给 Kimi 子代理作用域（`root::agent`）发送补充指令；成功清输入并触发最新页拉取。
    /// 返回 nil 表示成功；否则返回可直接展示的错误文案（40401 特判为已结束友好文案并停 loading）。
    @discardableResult
    func promptSubagentFollowUp(sessionID: String, text: String) async -> String? {
        guard let kimi = api.kimiFeature else {
            return "当前连接不支持给子代理发指令。"
        }
        guard let parsed = KimiSubagentKey.parse(sessionID) else {
            return "找不到目标子代理。"
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let rootID = KimiScope.root(parsed.sessionID)
        let agentID = KimiScope.pureAgent(parsed.agentID)
        let messageID = "msg_" + UUID().uuidString
        do {
            _ = try await kimi.promptSubagent(
                server: server, sessionID: rootID, agentID: agentID,
                text: trimmed, messageID: messageID
            )
            sendError = nil
            if subagentTranscripts[sessionID] != nil {
                await reloadSubagentTranscript(sessionID)
            }
            return nil
        } catch {
            let code = KimiCommandRouter.errorCode(error)
            if code == 40401 {
                endedAgentIDs.insert(sessionID)
                activeSessionIDs.remove(sessionID)
                subagentActivity.removeValue(forKey: sessionID)
                if var transcript = subagentTranscripts[sessionID] {
                    transcript.isLoading = false
                    subagentTranscripts[sessionID] = transcript
                }
                return "该子代理已结束或不存在，无法继续发送"
            }
            return Self.visibleMessage(error)
        }
    }

    // MARK: - Btw 旁路速问

    func btwHandles(for sessionID: String) -> [KimiBtwHandle] {
        let rootID = KimiScope.root(sessionID)
        if let cached = btwHandlesBySession[rootID] { return cached }
        return btwStore.all(serverID: server.id, sessionID: rootID)
    }

    func activeBtwHandles(for sessionID: String) -> [KimiBtwHandle] {
        btwHandles(for: sessionID).filter { handle in
            let scopeKey = KimiSubagentKey.scopeKey(
                sessionID: KimiScope.root(sessionID), agentID: handle.agentID
            )
            return !endedAgentIDs.contains(scopeKey)
                && subagentTranscripts[scopeKey]?.isUnavailable != true
        }
    }

    func markPresentedBtw(agentID: String?) {
        presentedBtwAgentID = agentID
    }

    func isBtwEnded(agentID: String, sessionID: String? = nil) -> Bool {
        guard let raw = sessionID ?? selectedSessionID else { return false }
        let rootID = KimiScope.root(raw)
        let scopeKey = KimiSubagentKey.scopeKey(
            sessionID: rootID, agentID: KimiScope.pureAgent(agentID)
        )
        return endedAgentIDs.contains(scopeKey)
            || subagentTranscripts[scopeKey]?.isUnavailable == true
    }

    private func removeBtwHandle(rootID: String, agentID: String) {
        btwStore.remove(agentID: agentID, serverID: server.id, sessionID: rootID)
        var handles = btwHandlesBySession[rootID]
            ?? btwStore.all(serverID: server.id, sessionID: rootID)
        handles.removeAll { $0.agentID == agentID }
        btwHandlesBySession[rootID] = handles
    }

    /// 新建 `:btw` 旁路：startBtw → 持久化 handle → addLiveAgents。
    func createBtwSession(
        sessionID: String? = nil, initialQuestion: String? = nil
    ) async -> KimiBtwHandle? {
        guard server.provider == .kimiCode, let kimi = api.kimiFeature else {
            sendError = "当前连接不支持旁路速问。"
            return nil
        }
        guard let raw = sessionID ?? selectedSessionID else { return nil }
        let rootID = KimiScope.root(raw)
        do {
            let rawAgentID = try await kimi.startBtw(server: server, sessionID: rootID)
            let agentID = KimiScope.pureAgent(rawAgentID)
            guard !agentID.isEmpty else {
                sendError = "创建旁路对话失败。"
                return nil
            }
            let title = KimiBtwSessionStore.previewTitle(from: initialQuestion)
            let saved = btwStore.add(
                KimiBtwHandle(agentID: agentID, title: title, createdAt: Date()),
                serverID: server.id, sessionID: rootID
            )
            btwHandlesBySession[rootID] = btwStore.all(
                serverID: server.id, sessionID: rootID
            )
            let scopeKey = KimiSubagentKey.scopeKey(sessionID: rootID, agentID: agentID)
            endedAgentIDs.remove(scopeKey)
            await kimi.addLiveAgents(
                server: server, sessionID: rootID, agentIDs: [agentID]
            )
            sendError = nil
            return saved
        } catch {
            if let message = Self.visibleMessage(error) { sendError = message }
            return nil
        }
    }

    /// 打开/恢复已有旁路：确保订阅存活并拉取历史。
    func activateBtwSession(sessionID: String, agentID: String) async {
        guard server.provider == .kimiCode, let kimi = api.kimiFeature else { return }
        let rootID = KimiScope.root(sessionID)
        let clean = KimiScope.pureAgent(agentID)
        guard !clean.isEmpty else { return }
        await kimi.addLiveAgents(server: server, sessionID: rootID, agentIDs: [clean])
        await loadBtwTranscript(sessionID: rootID, agentID: clean)
    }

    /// 进入会话恢复：对持久化的 btw handle 重新订阅并拉历史；40401 清理本地记录。
    func restoreBtwSessions(for sessionID: String) async {
        guard server.provider == .kimiCode, let kimi = api.kimiFeature else { return }
        let rootID = KimiScope.root(sessionID)
        let handles = btwStore.all(serverID: server.id, sessionID: rootID)
        btwHandlesBySession[rootID] = handles
        guard !handles.isEmpty else { return }
        await kimi.addLiveAgents(
            server: server, sessionID: rootID, agentIDs: handles.map(\.agentID)
        )
        for handle in handles {
            if Task.isCancelled { return }
            let scopeKey = KimiSubagentKey.scopeKey(
                sessionID: rootID, agentID: handle.agentID
            )
            if endedAgentIDs.contains(scopeKey) {
                removeBtwHandle(rootID: rootID, agentID: handle.agentID)
                continue
            }
            do {
                let page = try await kimi.subagentTurnsMessages(
                    server: server, sessionID: rootID, agentID: handle.agentID,
                    beforeOrdinal: nil
                )
                var transcript = subagentTranscripts[scopeKey] ?? RemoteSubagentTranscript()
                transcript.messages = Self.mergeMessages(
                    page.messages, into: transcript.messages, preserveTrailing: false
                )
                transcript.isLoaded = true
                transcript.isLoading = false
                transcript.error = nil
                subagentTranscripts[scopeKey] = transcript
                if handle.title.isEmpty {
                    let seed = page.messages.first { $0.role == .user }?.text
                        ?? page.messages.first?.text ?? ""
                    let title = KimiBtwSessionStore.previewTitle(from: seed)
                    if !title.isEmpty {
                        btwStore.updateTitle(
                            agentID: handle.agentID, title: title,
                            serverID: server.id, sessionID: rootID
                        )
                        btwHandlesBySession[rootID] = btwStore.all(
                            serverID: server.id, sessionID: rootID
                        )
                    }
                }
            } catch {
                if KimiCommandRouter.errorCode(error) == 40401 {
                    removeBtwHandle(rootID: rootID, agentID: handle.agentID)
                    endedAgentIDs.insert(scopeKey)
                    await kimi.removeLiveAgents(
                        server: server, sessionID: rootID, agentIDs: [handle.agentID]
                    )
                    var transcript = subagentTranscripts[scopeKey]
                        ?? RemoteSubagentTranscript()
                    transcript.isLoading = false
                    transcript.isUnavailable = true
                    subagentTranscripts[scopeKey] = transcript
                }
            }
        }
    }

    func loadBtwTranscript(
        sessionID: String, agentID: String, beforeOrdinal: Int? = nil
    ) async {
        guard server.provider == .kimiCode, let kimi = api.kimiFeature else { return }
        let rootID = KimiScope.root(sessionID)
        let clean = KimiScope.pureAgent(agentID)
        let scopeKey = KimiSubagentKey.scopeKey(sessionID: rootID, agentID: clean)
        if subagentTranscripts[scopeKey] == nil {
            subagentTranscripts[scopeKey] = RemoteSubagentTranscript(isLoading: true)
        } else {
            subagentTranscripts[scopeKey]?.isLoading = true
            subagentTranscripts[scopeKey]?.error = nil
        }
        let connectionGen = generation
        do {
            let page = try await kimi.subagentTurnsMessages(
                server: server, sessionID: rootID, agentID: clean,
                beforeOrdinal: beforeOrdinal
            )
            guard generation == connectionGen else { return }
            var transcript = subagentTranscripts[scopeKey] ?? RemoteSubagentTranscript()
            if beforeOrdinal == nil {
                transcript.messages = Self.mergeMessages(
                    page.messages, into: transcript.messages, preserveTrailing: false
                )
            } else {
                let known = Set(transcript.messages.map(\.id))
                let fresh = page.messages.filter { !known.contains($0.id) }
                transcript.messages = fresh + transcript.messages
            }
            transcript.isLoaded = true
            transcript.isLoading = false
            transcript.error = nil
            subagentTranscripts[scopeKey] = transcript
            let seed = transcript.messages.first { $0.role == .user }?.text ?? ""
            let title = KimiBtwSessionStore.previewTitle(from: seed)
            if !title.isEmpty {
                let handles = btwHandlesBySession[rootID]
                    ?? btwStore.all(serverID: server.id, sessionID: rootID)
                if handles.contains(where: { $0.agentID == clean && $0.title.isEmpty }) {
                    btwStore.updateTitle(
                        agentID: clean, title: title,
                        serverID: server.id, sessionID: rootID
                    )
                    btwHandlesBySession[rootID] = btwStore.all(
                        serverID: server.id, sessionID: rootID
                    )
                }
            }
        } catch {
            guard generation == connectionGen else { return }
            let code = KimiCommandRouter.errorCode(error)
            var transcript = subagentTranscripts[scopeKey] ?? RemoteSubagentTranscript()
            transcript.isLoading = false
            if code == 40401 {
                transcript.isUnavailable = true
                transcript.error = nil
                endedAgentIDs.insert(scopeKey)
                removeBtwHandle(rootID: rootID, agentID: clean)
            } else if let message = Self.visibleMessage(error) {
                transcript.error = message
            }
            subagentTranscripts[scopeKey] = transcript
        }
    }

    /// 发送旁路追问；返回 nil 成功，否则错误文案。
    @discardableResult
    func sendBtwMessage(
        agentID: String, text: String, sessionID: String? = nil
    ) async -> String? {
        guard server.provider == .kimiCode, let kimi = api.kimiFeature else {
            return "当前连接不支持旁路速问。"
        }
        guard let raw = sessionID ?? selectedSessionID else { return "没有选中的会话。" }
        let rootID = KimiScope.root(raw)
        let clean = KimiScope.pureAgent(agentID)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let messageID = "msg_" + UUID().uuidString
        do {
            _ = try await kimi.promptSubagent(
                server: server, sessionID: rootID, agentID: clean,
                text: trimmed, messageID: messageID
            )
            sendError = nil
            await loadBtwTranscript(sessionID: rootID, agentID: clean)
            return nil
        } catch {
            let code = KimiCommandRouter.errorCode(error)
            if code == 40401 {
                let scopeKey = KimiSubagentKey.scopeKey(sessionID: rootID, agentID: clean)
                endedAgentIDs.insert(scopeKey)
                removeBtwHandle(rootID: rootID, agentID: clean)
                var transcript = subagentTranscripts[scopeKey] ?? RemoteSubagentTranscript()
                transcript.isLoading = false
                transcript.isUnavailable = true
                subagentTranscripts[scopeKey] = transcript
                return "该旁路对话已结束或不存在，无法继续发送"
            }
            return Self.visibleMessage(error)
        }
    }

    func stopBtw(agentID: String, sessionID: String? = nil) async {
        guard let raw = sessionID ?? selectedSessionID else { return }
        let rootID = KimiScope.root(raw)
        let clean = KimiScope.pureAgent(agentID)
        let scopeKey = KimiSubagentKey.scopeKey(sessionID: rootID, agentID: clean)
        do {
            try await api.interrupt(server: server, sessionID: scopeKey)
        } catch {
            if let message = Self.visibleMessage(error) { sendError = message }
        }
    }

    /// 结束旁路：closeAgent（40939/40401 幂等）→ removeLiveAgents → 移除本地记录。
    @discardableResult
    func closeBtwSession(agentID: String, sessionID: String? = nil) async -> Bool {
        guard server.provider == .kimiCode, let kimi = api.kimiFeature else {
            sendError = "当前连接不支持旁路速问。"
            return false
        }
        guard let raw = sessionID ?? selectedSessionID else { return false }
        let rootID = KimiScope.root(raw)
        let clean = KimiScope.pureAgent(agentID)
        do {
            try await kimi.closeAgent(
                server: server, sessionID: rootID, agentID: clean
            )
        } catch {
            let code = KimiCommandRouter.errorCode(error)
            if code != 40939 && code != 40401 {
                if let message = Self.visibleMessage(error) { sendError = message }
                return false
            }
        }
        await kimi.removeLiveAgents(
            server: server, sessionID: rootID, agentIDs: [clean]
        )
        removeBtwHandle(rootID: rootID, agentID: clean)
        let scopeKey = KimiSubagentKey.scopeKey(sessionID: rootID, agentID: clean)
        subagentTranscripts.removeValue(forKey: scopeKey)
        endedAgentIDs.remove(scopeKey)
        activeSessionIDs.remove(scopeKey)
        subagentActivity.removeValue(forKey: scopeKey)
        if presentedBtwAgentID == clean { presentedBtwAgentID = nil }
        sendError = nil
        return true
    }

    // MARK: - Turn Diff (Kimi file-history + tool fallback)

    private func turnDiffKey(_ sessionID: String, _ turnNumber: Int) -> String {
        "\(sessionID)|\(turnNumber)"
    }

    func cachedTurnDiffSummary(
        sessionID: String, turnNumber: Int
    ) -> KimiTurnDiffSummary? {
        let rootID = KimiScope.root(sessionID)
        if let summary = turnDiffSummaries[turnDiffKey(rootID, turnNumber)] {
            return summary
        }
        return turnDiffStore.cachedSummary(sessionID: rootID, turnNumber: turnNumber)
    }

    func turnFilesViewState(
        sessionID: String, turn: RemoteTurn
    ) -> RemoteTurnFilesViewState {
        guard server.provider == .kimiCode, turn.isFinished else { return .hidden }
        let fallbackChanges = RemoteTurnDocuments.changesFromTools(in: turn)
        guard let turnNumber = turn.turnNumber else {
            guard !fallbackChanges.isEmpty else { return .hidden }
            return .summary(KimiTurnDiffSummary(
                changes: fallbackChanges, recorded: false, usedToolFallback: true
            ))
        }
        let rootID = KimiScope.root(sessionID)
        let key = turnDiffKey(rootID, turnNumber)
        if let summary = cachedTurnDiffSummary(sessionID: rootID, turnNumber: turnNumber) {
            return summary.changes.isEmpty ? .empty : .summary(summary)
        }
        if turnDiffLoadingKeys.contains(key) { return .loading }
        if let error = turnDiffErrors[key] {
            if !fallbackChanges.isEmpty {
                return .summary(KimiTurnDiffSummary(
                    changes: fallbackChanges, recorded: false, usedToolFallback: true
                ))
            }
            return .failed(error)
        }
        if !fallbackChanges.isEmpty {
            return .summary(KimiTurnDiffSummary(
                changes: fallbackChanges, recorded: false, usedToolFallback: true
            ))
        }
        if turnDiffLoadedKeys.contains(key) { return .empty }
        return .needsLoad
    }

    func loadTurnDiffSummary(sessionID: String, turn: RemoteTurn) async {
        guard let turnNumber = turn.turnNumber else { return }
        _ = await fetchTurnDiffSummary(
            sessionID: KimiScope.root(sessionID), turnNumber: turnNumber
        )
    }

    @discardableResult
    private func fetchTurnDiffSummary(
        sessionID: String, turnNumber: Int
    ) async -> KimiTurnDiffSummary? {
        guard server.provider == .kimiCode, let kimi = api.kimiFeature else {
            return nil
        }
        let rootID = KimiScope.root(sessionID)
        if let cached = cachedTurnDiffSummary(sessionID: rootID, turnNumber: turnNumber) {
            return cached
        }
        let key = turnDiffKey(rootID, turnNumber)
        guard !turnDiffLoadingKeys.contains(key) else { return nil }
        turnDiffLoadingKeys.insert(key)
        defer { turnDiffLoadingKeys.remove(key) }
        do {
            let result = try await kimi.turnFileChanges(
                server: server, sessionID: rootID, turnNumber: turnNumber
            )
            turnDiffLoadedKeys.insert(key)
            turnDiffErrors.removeValue(forKey: key)
            if result.recorded {
                let summary = KimiTurnDiffSummary(
                    changes: result.changes, recorded: true, usedToolFallback: false
                )
                turnDiffStore.store(
                    summary, sessionID: rootID, turnNumber: turnNumber
                )
                turnDiffSummaries[key] = summary
                return summary
            }
            return nil
        } catch {
            if !Task.isCancelled, let message = Self.visibleMessage(error) {
                turnDiffErrors[key] = message
            }
            return nil
        }
    }

    /// 后台串行预拉最近 3 个已结束环（未 cache 的才拉；recorded==false 不作为 settled 缓存）。
    func preloadRecentTurnDiffs(sessionID: String) {
        guard server.provider == .kimiCode, api.kimiFeature != nil else { return }
        let rootID = KimiScope.root(sessionID)
        let numbers = Self.recentFinishedTurnNumbers(from: messages, limit: 3)
        guard !numbers.isEmpty else { return }
        turnDiffPreloadTask?.cancel()
        turnDiffPreloadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for number in numbers {
                if Task.isCancelled { return }
                if self.cachedTurnDiffSummary(sessionID: rootID, turnNumber: number) != nil {
                    continue
                }
                _ = await self.fetchTurnDiffSummary(
                    sessionID: rootID, turnNumber: number
                )
            }
        }
    }

    private static func recentFinishedTurnNumbers(
        from messages: [RemoteMessage], limit: Int
    ) -> [Int] {
        guard limit > 0 else { return [] }
        var order: [Int] = []
        var seen: Set<Int> = []
        for message in messages {
            guard message.role == .assistant,
                  message.completedMilliseconds != nil,
                  let turnNumber = message.turnNumber
            else { continue }
            if seen.insert(turnNumber).inserted { order.append(turnNumber) }
        }
        return Array(order.suffix(limit))
    }

    /// 取某轮某文件的 diff 行与 Patch 文本（recorded 走 file-history，否则/失败用工具记录兜底）。
    func turnFileDiffLinesAndPatch(
        sessionID: String, turn: RemoteTurn, change: KimiTurnFileChange
    ) async throws -> (lines: [KimiDiffLine], patch: String) {
        guard server.provider == .kimiCode, let kimi = api.kimiFeature else {
            throw KimiError(message: "当前连接不支持查看本轮文件改动。")
        }
        if change.isBinary {
            throw KimiError(message: "二进制文件已修改，无法显示文本差异。")
        }
        if change.isOversize {
            throw KimiError(message: "文件过大（超过 4 MB），无法内联显示差异。")
        }
        let rootID = KimiScope.root(sessionID)
        var lines: [KimiDiffLine] = []
        if let turnNumber = turn.turnNumber {
            if cachedTurnDiffSummary(sessionID: rootID, turnNumber: turnNumber) == nil {
                _ = await fetchTurnDiffSummary(
                    sessionID: rootID, turnNumber: turnNumber
                )
            }
            if let summary = cachedTurnDiffSummary(
                sessionID: rootID, turnNumber: turnNumber
            ), summary.recorded {
                lines = try await kimi.turnFileDiffLines(
                    server: server, sessionID: rootID,
                    turnNumber: turnNumber, change: change
                )
            } else {
                lines = RemoteTurnDocuments.toolDiffLines(
                    in: turn, path: change.path
                )
            }
        } else {
            lines = RemoteTurnDocuments.toolDiffLines(in: turn, path: change.path)
        }
        return (lines, Self.unifiedPatch(path: change.path, lines: lines))
    }

    private static func unifiedPatch(path: String, lines: [KimiDiffLine]) -> String {
        let header = "--- a/\(path)\n+++ b/\(path)"
        guard !lines.isEmpty else { return header + "\n" }
        return header + "\n" + lines.map(\.displayText).joined(separator: "\n") + "\n"
    }

    private func loadSubagentTranscript(
        _ sessionID: String, createIfNeeded: Bool
    ) async {
        if subagentTranscripts[sessionID]?.isUnavailable == true { return }
        if subagentTranscripts[sessionID] == nil {
            guard createIfNeeded else { return }
            subagentTranscripts[sessionID] = RemoteSubagentTranscript(isLoading: true)
        } else {
            subagentTranscripts[sessionID]?.isLoading = true
            subagentTranscripts[sessionID]?.error = nil
        }
        guard loadingSubagentTranscripts.insert(sessionID).inserted else {
            pendingSubagentReloads.insert(sessionID)
            return
        }
        defer {
            loadingSubagentTranscripts.remove(sessionID)
            if pendingSubagentReloads.remove(sessionID) != nil,
               subagentTranscripts[sessionID] != nil,
               subagentTranscripts[sessionID]?.isUnavailable != true {
                Task { [weak self] in
                    await self?.loadSubagentTranscript(sessionID, createIfNeeded: false)
                }
            }
        }

        let root = selectedSessionID
        let connectionGen = generation
        let familyGen = subagentFamilyGeneration
        do {
            let page = try await api.messagesPage(
                server: server, sessionID: sessionID, cursor: nil
            )
            guard selectedSessionID == root,
                  generation == connectionGen,
                  familyGen == subagentFamilyGeneration,
                  var transcript = subagentTranscripts[sessionID],
                  !transcript.isUnavailable
            else {
                resetStaleSubagentLoading(sessionID)
                return
            }
            transcript.messages = Self.mergeMessages(
                page.messages, into: transcript.messages,
                preserveTrailing: server.provider != .kimiCode
            )
            transcript.isLoaded = true
            transcript.isLoading = false
            transcript.error = nil
            subagentTranscripts[sessionID] = transcript
        } catch {
            guard selectedSessionID == root,
                  generation == connectionGen,
                  familyGen == subagentFamilyGeneration,
                  var transcript = subagentTranscripts[sessionID]
            else {
                resetStaleSubagentLoading(sessionID)
                return
            }
            transcript.isLoading = false
            if !transcript.isUnavailable, let message = Self.visibleMessage(error) {
                transcript.error = message
            }
            subagentTranscripts[sessionID] = transcript
        }
    }

    private func resetStaleSubagentLoading(_ sessionID: String) {
        guard var transcript = subagentTranscripts[sessionID], !transcript.isUnavailable else {
            return
        }
        transcript.isLoading = false
        subagentTranscripts[sessionID] = transcript
    }

    private func clearSubagentFamily() {
        subagentFamilyGeneration += 1
        subagentRefreshToken += 1
        subagentDiscoveryTask?.cancel()
        subagentDiscoveryTask = nil
        subagentSessions = [:]
        subagentTranscripts = [:]
        subagentActivity = [:]
        endedAgentIDs.removeAll()
        deletedSubagentIDs.removeAll()
        loadingSubagentMetadata.removeAll()
        loadingSubagentTranscripts.removeAll()
        pendingSubagentReloads.removeAll()
        subagentError = nil
    }

    private func scheduleSubagentFamilyRefresh(for rootID: String) {
        guard capabilities.subagentSessions, phase == .connected,
              selectedSessionID == rootID
        else { return }
        subagentDiscoveryTask?.cancel()
        subagentDiscoveryTask = Task { [weak self] in
            await self?.refreshSubagentFamily(for: rootID)
        }
    }

    private func refreshSubagentFamily(for rootID: String) async {
        guard capabilities.subagentSessions, phase == .connected,
              selectedSessionID == rootID
        else { return }
        subagentRefreshToken += 1
        let refreshToken = subagentRefreshToken
        let familyGen = subagentFamilyGeneration
        let connectionGen = generation
        let maxChildSessions = 100
        let maxRequests = 100

        var toolChildren: [String: String] = [:]
        for tool in messages.flatMap(\.tools) where tool.isSubagentCall {
            let childIDs = tool.subagentSessionIDs.isEmpty
                ? [tool.subagentSessionID].compactMap { $0 } : tool.subagentSessionIDs
            for childID in childIDs where nonEmptyString(childID) != nil
                && !deletedSubagentIDs.contains(childID) {
                toolChildren[childID] = rootID
            }
        }
        var initialQueue = [rootID]
        for childID in toolChildren.keys.sorted() where childID != rootID {
            initialQueue.append(childID)
        }
        var seenSessions: Set<String> = [rootID]
        var expanded: Set<String> = []
        var collected: [String: RemoteSession] = [:]
        var discoveredParents: [String: String] = [:]
        var cursor = 0
        var requests = 0

        while cursor < initialQueue.count,
              collected.count < maxChildSessions,
              requests < maxRequests {
            if Task.isCancelled { return }
            guard familyGen == subagentFamilyGeneration,
                  refreshToken == subagentRefreshToken,
                  selectedSessionID == rootID,
                  connectionGen == generation
            else { return }
            let parent = initialQueue[cursor]
            cursor += 1
            guard !deletedSubagentIDs.contains(parent),
                  expanded.insert(parent).inserted
            else { continue }
            requests += 1
            let children: [RemoteSession]
            do {
                children = try await api.childSessions(server: server, parentID: parent)
            } catch {
                if Task.isCancelled || Self.isCancellation(error) { return }
                // 单个子列表失败静默跳过，不影响其他节点。
                continue
            }
            if Task.isCancelled { return }
            guard familyGen == subagentFamilyGeneration,
                  refreshToken == subagentRefreshToken,
                  selectedSessionID == rootID,
                  connectionGen == generation,
                  !deletedSubagentIDs.contains(parent)
            else { return }
            for child in children {
                if collected.count >= maxChildSessions { break }
                guard child.id != rootID,
                      child.id != parent,
                      !deletedSubagentIDs.contains(child.id),
                      seenSessions.insert(child.id).inserted
                else { continue }
                collected[child.id] = child
                discoveredParents[child.id] = nonEmptyString(child.parentID) ?? parent
                initialQueue.append(child.id)
            }
        }
        guard familyGen == subagentFamilyGeneration,
              refreshToken == subagentRefreshToken,
              selectedSessionID == rootID,
              connectionGen == generation
        else { return }

        for (id, session) in collected where !deletedSubagentIDs.contains(id) {
            subagentSessions[id] = session
        }
        for (id, parent) in discoveredParents where !deletedSubagentIDs.contains(id) {
            parentIDs[id] = parent
        }
        for (id, parent) in toolChildren
            where !deletedSubagentIDs.contains(id) && parentID(of: id) == nil {
            parentIDs[id] = parent
        }
        var ensured = 0
        for childID in toolChildren.keys.sorted()
            where !deletedSubagentIDs.contains(childID) && subagentSessions[childID] == nil {
            if collected.count + ensured >= maxChildSessions { break }
            ensured += 1
            await ensureSubagentSession(id: childID, parentID: rootID)
        }
    }

    private func ensureSubagentSession(id: String, parentID: String) async {
        guard capabilities.subagentSessions,
              !deletedSubagentIDs.contains(id),
              subagentSessions[id] == nil
        else { return }
        guard loadingSubagentMetadata.insert(id).inserted else { return }
        defer { loadingSubagentMetadata.remove(id) }

        let familyGen = subagentFamilyGeneration
        let root = selectedSessionID
        let connectionGen = generation
        do {
            let session = try await api.session(server: server, id: id)
            guard familyGen == subagentFamilyGeneration,
                  selectedSessionID == root,
                  connectionGen == generation,
                  !deletedSubagentIDs.contains(id),
                  subagentTranscripts[id]?.isUnavailable != true
            else { return }
            subagentSessions[id] = session
            if let actualParent = nonEmptyString(session.parentID) ?? nonEmptyString(parentID) {
                parentIDs[id] = actualParent
            }
        } catch {
            // 404 / 断网只是少一张可点开的卡片，不影响根会话。
        }
    }

    private func registerSubagentChildren(
        messageID: String, toolID: String, parentSessionID: String
    ) {
        let source = parentSessionID == selectedSessionID
            ? messages : (subagentTranscripts[parentSessionID]?.messages ?? [])
        guard let tool = source.first(where: { $0.id == messageID })?.tools
            .first(where: { $0.id == toolID }), tool.isSubagentCall else { return }
        let ids = tool.subagentSessionIDs.isEmpty
            ? [tool.subagentSessionID].compactMap { $0 } : tool.subagentSessionIDs
        for childID in ids where childID != parentSessionID {
            registerSubagentEvent(
                RemoteSubagentToolInfo(sessionID: childID), parentSessionID: parentSessionID
            )
        }
    }

    private func registerSubagentEvent(
        _ info: RemoteSubagentToolInfo, parentSessionID: String
    ) {
        guard capabilities.subagentSessions,
              let childID = nonEmptyString(info.sessionID),
              childID != parentSessionID,
              !deletedSubagentIDs.contains(childID),
              !deletedSubagentIDs.contains(parentSessionID)
        else { return }
        if let parent = nonEmptyString(parentSessionID), parentID(of: childID) == nil {
            parentIDs[childID] = parent
        }
        if subagentSessions[childID] == nil, !loadingSubagentMetadata.contains(childID) {
            Task { [weak self] in
                await self?.ensureSubagentSession(id: childID, parentID: parentSessionID)
            }
        }
    }

    private func parentID(of sessionID: String) -> String? {
        parentIDs[sessionID] ?? nil
    }

    private func isDescendant(_ sessionID: String, of rootID: String) -> Bool {
        var current: String? = sessionID
        var visited: Set<String> = []
        while let id = current, visited.insert(id).inserted {
            if id == rootID { return true }
            current = parentID(of: id)
        }
        return false
    }

    private func isSubagentSession(_ sessionID: String) -> Bool {
        if sessionID == selectedSessionID { return false }
        if subagentSessions[sessionID] != nil || subagentTranscripts[sessionID] != nil {
            return true
        }
        return parentID(of: sessionID) != nil
    }

    private func descendantIDs(of sessionID: String) -> Set<String> {
        var result: Set<String> = [sessionID]
        var changed = true
        while changed {
            changed = false
            for (child, parent) in parentIDs {
                if let parent = nonEmptyString(parent), result.contains(parent),
                   result.insert(child).inserted {
                    changed = true
                }
            }
            for (child, session) in subagentSessions {
                if let parent = nonEmptyString(session.parentID), result.contains(parent),
                   result.insert(child).inserted {
                    changed = true
                }
            }
        }
        return result
    }

    private func updateSubagentMessage(
        sessionID: String, messageID: String, _ update: (inout RemoteMessage) -> Void
    ) {
        guard var transcript = subagentTranscripts[sessionID], !transcript.isUnavailable else {
            return
        }
        if let index = transcript.messages.firstIndex(where: { $0.id == messageID }) {
            update(&transcript.messages[index])
        } else {
            var message = RemoteMessage(id: messageID, role: .assistant)
            update(&message)
            transcript.messages.append(message)
        }
        subagentTranscripts[sessionID] = transcript
    }

    private static func applyToolEvent(
        to message: inout RemoteMessage,
        toolID: String, name: String?, status: RemoteTool.Status,
        output: String?, input: String?, subagent: RemoteSubagentToolInfo?
    ) {
        if let index = message.tools.firstIndex(where: { $0.id == toolID }) {
            message.tools[index].status = status
            if let name { message.tools[index].name = name }
            if let output { message.tools[index].output = output }
            if let input { message.tools[index].input = input }
            if let subagent, message.tools[index].isSubagentCall {
                message.tools[index].mergeSubagent(subagent)
            }
        } else {
            var tool = RemoteTool(
                id: toolID, name: name ?? "工具", status: status,
                input: input, output: output
            )
            if let subagent, tool.isSubagentCall {
                tool.mergeSubagent(subagent)
            }
            message.tools.append(tool)
        }
    }

    private func nonEmptyString(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - Events

    func handle(_ event: RemoteEvent) {
        switch event {
        case .connected:
            // 桥在 WS 重连时重置 reducer 的 profile_revision，store 也清空以免拒收新连接的较低 revision。
            profileRevisionBySession = [:]
            phase = .connected
            retryAttempt = 0
            Task { [weak self] in
                guard let self else { return }
                await self.api.focusSession(self.selectedSessionID)
            }
        case let .executionStarted(sessionID):
            listRevision &+= 1
            activeSessionIDs.insert(sessionID)
            endedAgentIDs.remove(sessionID)
            retryBySession.removeValue(forKey: sessionID)
            lastTurnOutcomeBySession.removeValue(forKey: sessionID)
            touch(sessionID)
        case let .executionEnded(sessionID):
            listRevision &+= 1
            _ = finishStop(sessionID)
            retryBySession.removeValue(forKey: sessionID)
            activeSessionIDs.remove(sessionID)
            touch(sessionID)
            if sessionID == selectedSessionID {
                Task { [weak self] in
                    await self?.refresh()
                    await self?.markViewedIfNeeded()
                }
                if server.provider == .kimiCode {
                    pendingTurnDiffPreloadSessionID = sessionID
                }
            } else if isSubagentSession(sessionID)
                        || KimiSubagentKey.parse(sessionID) != nil {
                if subagentTranscripts[sessionID] != nil {
                    Task { [weak self] in
                        await self?.reloadSubagentTranscript(sessionID)
                    }
                }
            } else {
                scheduleRefreshDebounced()
            }
        case let .textDelta(sessionID, messageID, _, delta):
            retryBySession.removeValue(forKey: sessionID)
            if sessionID == selectedSessionID {
                detailRevision &+= 1
                updateMessage(sessionID: sessionID, messageID: messageID) { message in
                    message.text += delta
                }
            } else {
                noteSubagentPlaceholderActivity(sessionID: sessionID, text: "正在回复…")
                updateSubagentMessage(sessionID: sessionID, messageID: messageID) {
                    $0.text += delta
                }
            }
        case let .reasoningDelta(sessionID, messageID, _, delta):
            retryBySession.removeValue(forKey: sessionID)
            if sessionID == selectedSessionID {
                detailRevision &+= 1
                updateMessage(sessionID: sessionID, messageID: messageID) { message in
                    message.reasoning += delta
                }
            } else {
                noteSubagentPlaceholderActivity(sessionID: sessionID, text: "思考中…")
                updateSubagentMessage(sessionID: sessionID, messageID: messageID) {
                    $0.reasoning += delta
                }
            }
        case let .tool(sessionID, messageID, toolID, name, status, output, input, subagent):
            retryBySession.removeValue(forKey: sessionID)
            if sessionID == selectedSessionID {
                detailRevision &+= 1
                updateMessage(sessionID: sessionID, messageID: messageID) { message in
                    Self.applyToolEvent(
                        to: &message, toolID: toolID, name: name, status: status,
                        output: output, input: input, subagent: subagent
                    )
                }
                registerSubagentChildren(messageID: messageID, toolID: toolID, parentSessionID: sessionID)
            } else {
                guard subagentTranscripts[sessionID]?.isUnavailable != true else { return }
                noteSubagentToolActivity(
                    sessionID: sessionID, name: name ?? "工具", status: status, input: input
                )
                updateSubagentMessage(sessionID: sessionID, messageID: messageID) { message in
                    Self.applyToolEvent(
                        to: &message, toolID: toolID, name: name, status: status,
                        output: output, input: input, subagent: subagent
                    )
                }
                registerSubagentChildren(messageID: messageID, toolID: toolID, parentSessionID: sessionID)
            }
        case let .sessionRenamed(sessionID, title):
            listRevision &+= 1
            if let index = sessions.firstIndex(where: { $0.id == sessionID }) {
                sessions[index].title = title
            }
            if var child = subagentSessions[sessionID] {
                child.title = title
                subagentSessions[sessionID] = child
            }
        case let .sessionMoved(sessionID, directory):
            listRevision &+= 1
            if let index = sessions.firstIndex(where: { $0.id == sessionID }) {
                sessions[index].directory = directory
            }
            if var child = subagentSessions[sessionID] {
                child.directory = directory
                subagentSessions[sessionID] = child
            }
        case let .sessionDeleted(sessionID):
            listRevision &+= 1
            let tree = descendantIDs(of: sessionID)
            if sessionID == selectedSessionID || (selectedSessionID.map { tree.contains($0) } ?? false) {
                detailRevision &+= 1
            }
            let isSubagentDeletion = isSubagentSession(sessionID) || tree.contains(where: {
                subagentSessions[$0] != nil || subagentTranscripts[$0] != nil
            })
            sessions.removeAll { $0.id == sessionID }
            activeSessionIDs.subtract(tree)
            backgroundSessionIDs.subtract(tree)
            for id in tree {
                parentIDs.removeValue(forKey: id)
                _ = finishStop(id)
                purgeSessionState(id)
            }
            Task { [weak self] in
                guard let self else { return }
                for id in tree {
                    await self.clearDraft(scopeKey: RemoteDraftScope.sessionKey(id))
                }
            }
            if selectedSessionID == sessionID {
                selectedSessionID = nil
                cancelDetailLoading()
                messages = []
                inbox = []
                pendingPermissions.removeAll { tree.contains($0.sessionID) }
                pendingForms.removeAll { tree.contains($0.sessionID) }
                clearSubagentFamily()
            } else {
                deletedSubagentIDs.formUnion(tree)
                if isSubagentDeletion {
                    for id in tree {
                        subagentSessions.removeValue(forKey: id)
                        if var transcript = subagentTranscripts[id] {
                            transcript.isUnavailable = true
                            transcript.isLoading = false
                            transcript.error = nil
                            subagentTranscripts[id] = transcript
                        }
                    }
                    pendingPermissions.removeAll { tree.contains($0.sessionID) }
                    pendingForms.removeAll { tree.contains($0.sessionID) }
                }
            }
        case let .sessionArchived(sessionID):
            listRevision &+= 1
            sessions.removeAll { $0.id == sessionID }
            activeSessionIDs.remove(sessionID)
            backgroundSessionIDs.remove(sessionID)
            cache.saveSessions(sessions)
        case let .sessionUnarchived(sessionID):
            listRevision &+= 1
            _ = sessionID
            refreshSoon()
        case let .sessionForked(sessionID):
            listRevision &+= 1
            _ = sessionID
            refreshSoon()
        case let .sessionCreated(sessionID, parentID):
            listRevision &+= 1
            guard let parentID else {
                refreshSoon()
                return
            }
            guard capabilities.subagentSessions,
                  sessionID != parentID,
                  !deletedSubagentIDs.contains(sessionID),
                  !deletedSubagentIDs.contains(parentID),
                  let root = selectedSessionID,
                  isDescendant(parentID, of: root)
            else { return }
            parentIDs[sessionID] = parentID
            Task { [weak self] in
                await self?.ensureSubagentSession(id: sessionID, parentID: parentID)
            }
        case let .sessionViewed(sessionID, idle):
            listRevision &+= 1
            if let index = sessions.firstIndex(where: { $0.id == sessionID }) {
                sessions[index].viewedMilliseconds = max(sessions[index].viewedMilliseconds ?? 0, idle)
            }
        case let .inboxEnqueued(item):
            guard item.sessionID.isEmpty || item.sessionID == selectedSessionID else { return }
            if !inbox.contains(where: { $0.id == item.id }) {
                inbox.append(item)
            }
        case let .inboxDelivered(sessionID, inputID), let .inboxCancelled(sessionID, inputID):
            guard sessionID == selectedSessionID else { return }
            inbox.removeAll { $0.id == inputID }
        case let .inboxDeliveryChanged(sessionID, inputID, delivery):
            guard sessionID == selectedSessionID else { return }
            if let index = inbox.firstIndex(where: { $0.id == inputID }) {
                inbox[index].delivery = delivery
            }
        case let .permissionReplied(sessionID, requestID):
            if let requestID {
                pendingPermissions.removeAll { $0.id == requestID }
                markResolvedRequest(requestID)
            }
            Task { [weak self] in await self?.clearAttention(sessionID) }
            scheduleRefreshPending()
        case let .formReplied(sessionID, formID), let .formCancelled(sessionID, formID):
            if let formID {
                pendingForms.removeAll { $0.id == formID }
                markResolvedRequest(formID)
            }
            Task { [weak self] in await self?.clearAttention(sessionID) }
            scheduleRefreshPending()
        case let .permissionAsked(sessionID), let .formCreated(sessionID):
            Task { [weak self] in await self?.markAttention(sessionID) }
            refreshPendingSoon()
        case let .snapshot(sessionID, snapshot, hasMore):
            if sessionID != selectedSessionID {
                mergeSubagentSnapshot(sessionID: sessionID, messages: snapshot)
                return
            }
            detailRevision &+= 1
            mergeDetail(snapshot)
            if !hasMore {
                earlierMessagesCursor = nil
                historyExhausted = true
            }
            if pendingTurnDiffPreloadSessionID == sessionID {
                pendingTurnDiffPreloadSessionID = nil
                preloadRecentTurnDiffs(sessionID: sessionID)
            }
            cache.saveMessages(messages, sessionID: sessionID)
        case let .contextUsage(usage):
            contextUsage = usage
        case let .tasks(sessionID, shells, jobs):
            guard sessionID == selectedSessionID else { return }
            self.shells = shells
            self.jobs = jobs
        case let .agentState(sessionID, model, thinking, permissionMode):
            listRevision &+= 1
            if let model, let index = sessions.firstIndex(where: { $0.id == sessionID }) {
                sessions[index].model = model
            }
            if let thinking { thinkingBySession[sessionID] = thinking }
            if let permissionMode { permissionModeBySession[sessionID] = permissionMode }
        case let .swarmModeUpdated(sessionID, enabled, revision):
            guard sessionID == selectedSessionID, pendingSwarmToken == nil else { return }
            applySwarmMode(enabled, revision: revision)
        case let .inboxReplaced(sessionID, items):
            guard sessionID == selectedSessionID else { return }
            let visible = server.provider == .kimiCode ? items.filter { $0.delivery == .queue } : items
            inbox = visible
            confirmedInbox = visible
            cache.saveInbox(visible, sessionID: sessionID)
        case let .todoUpdated(sessionID, agentID, items):
            if agentID.isEmpty || KimiSubagentKey.mainAgentID(agentID) {
                todoBySession[sessionID] = items
            } else {
                let scopeKey = KimiSubagentKey.scopeKey(sessionID: sessionID, agentID: agentID)
                subagentTodos[scopeKey] = items
            }
        case let .goalUpdated(sessionID, goal):
            if let goal {
                goalBySession[sessionID] = goal
            } else {
                goalBySession.removeValue(forKey: sessionID)
            }
        case let .kimiProfileUpdated(
            sessionID, model, thinking, permissionMode, planMode, compacting,
            pendingPromptID, pendingInstruction, towerMode, missingModel,
            profileRevision, agentStatus
        ):
            listRevision &+= 1
            let staleRevision: Bool = {
                guard let profileRevision,
                      let current = profileRevisionBySession[sessionID]
                else { return false }
                return profileRevision < current
            }()
            if staleRevision {
                // 旧 revision 不覆盖设置类字段，但 compacting / pending / status 仍更新。
                compactingBySession[sessionID] = compacting
                if pendingPromptID != nil || pendingInstruction != nil {
                    pendingCompactionBySession[sessionID] = PendingCompactionState(
                        promptID: pendingPromptID, instruction: pendingInstruction
                    )
                } else {
                    pendingCompactionBySession.removeValue(forKey: sessionID)
                }
                if let agentStatus, !agentStatus.isEmpty {
                    agentStatusBySession[sessionID] = agentStatus
                } else {
                    agentStatusBySession.removeValue(forKey: sessionID)
                }
                return
            }
            if let profileRevision {
                profileRevisionBySession[sessionID] = profileRevision
            }
            if let model, let index = sessions.firstIndex(where: { $0.id == sessionID }) {
                sessions[index].model = model
            }
            if let thinking { thinkingBySession[sessionID] = thinking }
            else { thinkingBySession.removeValue(forKey: sessionID) }
            if let permissionMode { permissionModeBySession[sessionID] = permissionMode }
            else { permissionModeBySession.removeValue(forKey: sessionID) }
            if let planMode { planModeBySession[sessionID] = planMode }
            else { planModeBySession.removeValue(forKey: sessionID) }
            compactingBySession[sessionID] = compacting
            if pendingPromptID != nil || pendingInstruction != nil {
                pendingCompactionBySession[sessionID] = PendingCompactionState(
                    promptID: pendingPromptID, instruction: pendingInstruction
                )
            } else {
                pendingCompactionBySession.removeValue(forKey: sessionID)
            }
            if let towerMode { towerModeBySession[sessionID] = towerMode }
            else { towerModeBySession.removeValue(forKey: sessionID) }
            if let missingModel, !missingModel.isEmpty {
                missingModelBySession[sessionID] = missingModel
            } else {
                missingModelBySession.removeValue(forKey: sessionID)
            }
            if let agentStatus, !agentStatus.isEmpty {
                agentStatusBySession[sessionID] = agentStatus
            } else {
                agentStatusBySession.removeValue(forKey: sessionID)
            }
        case let .turnRetryUpdated(sessionID, attempt, maxAttempts, _, message):
            if let attempt {
                let base: String
                if let maxAttempts {
                    base = "模型请求失败，第 \(attempt)/\(maxAttempts) 次重试中"
                } else {
                    base = "模型请求失败，第 \(attempt) 次重试中"
                }
                let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                retryBySession[sessionID] = trimmed.isEmpty ? base : "\(base)（\(trimmed)）"
            } else {
                retryBySession.removeValue(forKey: sessionID)
            }
        case let .kimiNotice(sessionID, level, title, detail, code):
            latestNotice = RemoteNoticeBanner(
                sessionID: sessionID, level: level, title: title,
                detail: detail, code: code
            )
            if code == "model_not_configured" || code == "model.not_configured" {
                let hint = detail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !hint.isEmpty {
                    missingModelBySession[sessionID] = hint
                } else if !title.isEmpty {
                    missingModelBySession[sessionID] = title
                } else {
                    missingModelBySession[sessionID] = "未配置模型，请切换模型。"
                }
            }
        case let .turnOutcome(
            sessionID, turnID, outcome, endReason, errorMessage, continuation, kind
        ):
            listRevision &+= 1
            retryBySession.removeValue(forKey: sessionID)
            guard kind != "system", continuation != "turn" else { return }
            if outcome.isEmpty {
                lastTurnOutcomeBySession.removeValue(forKey: sessionID)
                return
            }
            if let index = sessions.firstIndex(where: { $0.id == sessionID }) {
                sessions[index].lastTurnOutcome = outcome
            }
            lastTurnOutcomeBySession[sessionID] = KimiTurnOutcomeState(
                turnID: turnID, outcome: outcome, endReason: endReason,
                errorMessage: errorMessage, continuation: continuation, kind: kind
            )
        case let .turnsRemoved(sessionID, turnIDs):
            listRevision &+= 1
            let removeSet = Set(turnIDs)
            if sessionID == selectedSessionID {
                detailRevision &+= 1
                messages.removeAll { message in
                    message.sourceTurnID.map { removeSet.contains($0) } ?? false
                }
                cache.saveMessages(messages, sessionID: sessionID)
                scheduleTurnsRemovedSync(sessionID)
            } else if var transcript = subagentTranscripts[sessionID] {
                transcript.messages.removeAll { message in
                    message.sourceTurnID.map { removeSet.contains($0) } ?? false
                }
                subagentTranscripts[sessionID] = transcript
                scheduleTurnsRemovedSync(sessionID)
            }
        case let .interactionsChanged(sessionID, removedIDs, hasPendingHint):
            guard matchesSelectedSession(sessionID) else { return }
            if !removedIDs.isEmpty {
                let removeSet = Set(removedIDs)
                pendingPermissions.removeAll { removeSet.contains($0.id) }
                pendingForms.removeAll { removeSet.contains($0.id) }
                for id in removeSet { markResolvedRequest(id) }
            }
            if hasPendingHint {
                Task { [weak self] in await self?.markAttention(sessionID) }
            }
            scheduleRefreshPending()
        case let .kimiAgentEnded(sessionID, agentID):
            let scopeKey = KimiSubagentKey.scopeKey(sessionID: sessionID, agentID: agentID)
            activeSessionIDs.remove(scopeKey)
            endedAgentIDs.insert(scopeKey)
            subagentActivity.removeValue(forKey: scopeKey)
            if var transcript = subagentTranscripts[scopeKey] {
                transcript.isLoading = false
                subagentTranscripts[scopeKey] = transcript
            }
            if var child = subagentSessions[scopeKey] {
                child.activity = "ended"
                subagentSessions[scopeKey] = child
            }
            // 未打开浮层的 btw 已结束：清理本地持久化记录；正在查看的浮层保留到用户点完成关闭。
            if server.provider == .kimiCode,
               let parsed = KimiSubagentKey.parse(scopeKey) {
                let matchesBtw = btwStore.all(
                    serverID: server.id, sessionID: parsed.sessionID
                ).contains { $0.agentID == parsed.agentID }
                if matchesBtw, presentedBtwAgentID != parsed.agentID {
                    removeBtwHandle(rootID: parsed.sessionID, agentID: parsed.agentID)
                }
            }
        case let .sessionUpserted(session):
            listRevision &+= 1
            if session.parentID != nil {
                let merged = subagentSessions[session.id].map {
                    Self.mergedSession(existing: $0, incoming: session)
                } ?? session
                subagentSessions[session.id] = merged
                parentIDs[session.id] = merged.parentID
                return
            }
            let effective: RemoteSession
            if let index = sessions.firstIndex(where: { $0.id == session.id }) {
                effective = Self.mergedSession(existing: sessions[index], incoming: session)
                sessions[index] = effective
            } else {
                effective = session
                sessions.append(session)
            }
            parentIDs[session.id] = effective.parentID
            sessions.sort(by: Self.sessionOrder(pinned: pinnedSessionIDs))
            if effective.activity == "turn" {
                activeSessionIDs.insert(session.id)
                backgroundSessionIDs.remove(session.id)
            } else if effective.activity == "background" {
                activeSessionIDs.remove(session.id)
                backgroundSessionIDs.insert(session.id)
            } else {
                activeSessionIDs.remove(session.id)
                backgroundSessionIDs.remove(session.id)
            }
            cache.saveSessions(sessions)
        case let .uiPreferencesUpdated(revision, pinnedSessionIDs, clientID):
            guard server.provider == .kimiCode else { return }
            guard KimiUIPreferencesSupport.shouldApply(
                revision: revision,
                current: uiPreferencesRevision,
                clientID: clientID,
                ownClientID: uiPreferencesClientID
            ) else { return }
            uiPreferencesRevision = revision
            if let pinnedSessionIDs {
                let pinned = Set(pinnedSessionIDs)
                if pinned != self.pinnedSessionIDs {
                    self.pinnedSessionIDs = pinned
                    persistPinnedSessions()
                    sessions.sort(by: Self.sessionOrder(pinned: self.pinnedSessionIDs))
                    archivedSessions.sort(by: Self.sessionOrder(pinned: self.pinnedSessionIDs))
                    cache.saveSessions(sessions)
                }
            }
        case .modelsInvalidated:
            scheduleModelsRefresh()
        case .ignored:
            break
        }
    }

    // MARK: - Kimi K15: account / preferences / session management / worktree

    private func startKimiPostConnectTasks(generation current: Int) {
        guard server.provider == .kimiCode, let kimi = api.kimiFeature else { return }
        let serverSnapshot = server
        kimiAuthStatusTask?.cancel()
        kimiAuthStatusTask = Task { @MainActor [weak self] in
            let status = try? await kimi.authServerStatus(server: serverSnapshot)
            guard !Task.isCancelled, let self, self.generation == current else { return }
            self.kimiAuthStatus = status
        }
        if kimiGates.canUseUIPreferences {
            uiPreferencesSyncTask?.cancel()
            uiPreferencesSyncTask = Task { @MainActor [weak self] in
                await self?.syncKimiPinnedPreferences()
            }
        }
    }

    func syncKimiPinnedPreferences() async {
        guard server.provider == .kimiCode,
              phase == .connected,
              kimiGates.canUseUIPreferences,
              let kimi = api.kimiFeature
        else { return }
        do {
            let response = try await kimi.uiPreferences(server: server)
            guard phase == .connected else { return }
            uiPreferencesRevision = max(uiPreferencesRevision, response.revision)
            let remotePinned = KimiUIPreferencesSupport.pinnedSessionIDs(from: response.values) ?? []
            let localPinned = pinnedSessionIDs
            let merged = KimiUIPreferencesSupport.mergedPinned(local: localPinned, remote: remotePinned)
            if merged != localPinned {
                pinnedSessionIDs = merged
                persistPinnedSessions()
                sessions.sort(by: Self.sessionOrder(pinned: pinnedSessionIDs))
                archivedSessions.sort(by: Self.sessionOrder(pinned: pinnedSessionIDs))
                cache.saveSessions(sessions)
            }
            let ops = KimiUIPreferencesSupport.patchOps(local: localPinned, remote: remotePinned)
            guard !ops.isEmpty, !uiPreferencesPatchDisabled else { return }
            do {
                let revision = try await kimi.patchUIPreferences(
                    server: server, ops: ops, clientID: uiPreferencesClientID
                )
                uiPreferencesRevision = max(uiPreferencesRevision, revision)
            } catch {
                if !Self.isCancellation(error) {
                    uiPreferencesPatchDisabled = true
                }
            }
        } catch {
            // GET 失败保持静默，不打扰用户。
        }
    }

    func consumePendingDeepLinkIfNeeded() async -> RemoteSession? {
        guard server.provider == .kimiCode, phase == .connected else { return nil }
        guard let sessionID = pendingDeepLinkStore.take(serverID: server.id) else { return nil }
        do {
            let session = try await api.session(server: server, id: sessionID)
            upsertSession(session)
            await select(session.id)
            return session
        } catch {
            let code = KimiCommandRouter.errorCode(error)
            if code == 40401 || (error as? RemoteError)?.statusCode == 404 {
                commandNotice = "目标会话不存在或已删除"
            } else if let message = Self.visibleMessage(error) {
                commandNotice = message
            }
            return nil
        }
    }

    // MARK: Local unread

    func markSessionUnread(_ sessionID: String) async {
        guard let kimi = api.kimiFeature else { return }
        await kimi.markSessionUnread(server: server, sessionID: sessionID)
        if let index = sessions.firstIndex(where: { $0.id == sessionID }) {
            sessions[index].viewedMilliseconds = 0
            cache.saveSessions(sessions)
        }
        if let index = archivedSessions.firstIndex(where: { $0.id == sessionID }) {
            archivedSessions[index].viewedMilliseconds = 0
        }
    }

    func markSessionViewed(_ session: RemoteSession) async {
        guard let sessionID = Self.nonBlank(session.id) else { return }
        let idle = session.idleMilliseconds
            ?? Int64(Date().timeIntervalSince1970 * 1_000)
        do {
            try await api.markViewed(server: server, sessionID: sessionID, idle: idle)
            if let index = sessions.firstIndex(where: { $0.id == sessionID }) {
                sessions[index].viewedMilliseconds = max(
                    sessions[index].viewedMilliseconds ?? 0, idle
                )
                cache.saveSessions(sessions)
            }
            if let index = archivedSessions.firstIndex(where: { $0.id == sessionID }) {
                archivedSessions[index].viewedMilliseconds = max(
                    archivedSessions[index].viewedMilliseconds ?? 0, idle
                )
            }
        } catch {
            if let message = Self.visibleMessage(error) { sendError = message }
        }
    }

    // MARK: Import hidden sessions & batch archive

    private func kimiImportTarget(_ kimi: any KimiFeatureAPI) async -> String {
        let product: String?
        if let existing = serverInfo?.product {
            product = existing
        } else {
            product = await kimi.kimiMeta(server: server)?.product
        }
        return KimiImportTarget.target(product: product)
    }

    func loadImportableSessions() async {
        guard server.provider == .kimiCode, let kimi = api.kimiFeature else { return }
        importableSessionsLoading = true
        importableSessionsError = nil
        defer { importableSessionsLoading = false }
        do {
            let target = await kimiImportTarget(kimi)
            importableSessions = try await kimi.importableSessions(
                server: server, target: target, query: nil
            )
        } catch {
            if let message = Self.visibleMessage(error) {
                importableSessionsError = message
            }
        }
    }

    @discardableResult
    func importSessions(ids: [String]) async -> Int {
        guard !ids.isEmpty, server.provider == .kimiCode, let kimi = api.kimiFeature else {
            return 0
        }
        do {
            let target = await kimiImportTarget(kimi)
            try await kimi.importSessions(server: server, ids: ids, target: target)
            let count = ids.count
            importableSessions.removeAll { ids.contains($0.id) }
            await refresh()
            commandNotice = KimiImportTarget.importSummary(count: count)
            sessionActionError = nil
            return count
        } catch {
            if let message = Self.visibleMessage(error) { sessionActionError = message }
            return 0
        }
    }

    @discardableResult
    func setArchivedBatch(
        ids: [String], archived: Bool
    ) async -> (succeeded: Int, failed: Int)? {
        guard !ids.isEmpty, let kimi = api.kimiFeature else { return nil }
        do {
            let result = try await kimi.setArchivedBatch(
                server: server, ids: ids, archived: archived
            )
            if archived {
                let idSet = Set(ids)
                sessions.removeAll { result.failed == 0 && idSet.contains($0.id) }
                if let selectedSessionID, idSet.contains(selectedSessionID) {
                    self.selectedSessionID = nil
                    cancelDetailLoading()
                    messages = []
                    inbox = []
                }
                await refresh()
                if showsArchived { await setShowsArchived(true) }
            } else {
                archivedSessions.removeAll { result.failed == 0 && ids.contains($0.id) }
                await refresh()
                if showsArchived { await setShowsArchived(true) }
            }
            commandNotice = KimiImportTarget.batchMessage(
                archived: archived, succeeded: result.succeeded, failed: result.failed
            )
            sessionActionError = nil
            return result
        } catch {
            if let message = Self.visibleMessage(error) { sessionActionError = message }
            return nil
        }
    }

    // MARK: More menu actions

    @discardableResult
    func generateSessionTitle(sessionID: String) async -> String? {
        guard let kimi = api.kimiFeature else { return nil }
        do {
            let title = try await kimi.generateSessionTitle(
                server: server, sessionID: sessionID, force: true, source: "digest"
            )
            if let index = sessions.firstIndex(where: { $0.id == sessionID }) {
                sessions[index].title = title
            }
            if let index = archivedSessions.firstIndex(where: { $0.id == sessionID }) {
                archivedSessions[index].title = title
            }
            cache.saveSessions(sessions)
            commandNotice = "已生成标题"
            return title
        } catch {
            if KimiCommandRouter.errorCode(error) == 40923 {
                commandNotice = "当前环境暂不支持自动生成标题（需电脑登录托管 Kimi 账号）"
            } else if let message = Self.visibleMessage(error) {
                sendError = message
            }
            return nil
        }
    }

    @discardableResult
    func reloadSessionConfig(sessionID: String? = nil) async -> Bool {
        guard let kimi = api.kimiFeature else { return false }
        guard let targetID = sessionID ?? selectedSessionID else { return false }
        do {
            let reloaded = try await kimi.reloadSession(server: server, sessionID: targetID)
            upsertSession(reloaded)
            sendError = nil
            if targetID == selectedSessionID {
                await loadDetail(targetID, generation: generation)
            }
            return true
        } catch {
            if KimiCommandRouter.errorCode(error) == 40901 {
                sendError = "会话忙碌时无法重新加载"
            } else if let message = Self.visibleMessage(error) {
                sendError = message
            }
            return false
        }
    }

    // MARK: MCP config toggles

    func toggleKimiMCPEntry(
        _ entry: KimiMCPEntry, enabled: Bool
    ) async -> KimiMCPToggleOutcome {
        guard let kimi = api.kimiFeature else {
            return .failed("当前连接不支持 MCP 配置。")
        }
        do {
            try await kimi.setMCPEntryEnabled(
                server: server, target: KimiMCPSupport.target(for: entry),
                name: entry.name, enabled: enabled
            )
            if let index = kimiMCPEntries.firstIndex(where: {
                $0.name == entry.name && $0.scope == entry.scope && $0.projectId == entry.projectId
            }) {
                kimiMCPEntries[index].enabled = enabled
            }
            commandNotice = KimiMCPSupport.successNotice
            return .updated
        } catch {
            let outcome = KimiMCPSupport.outcome(for: error, entry: entry)
            if case let .failed(message) = outcome { controlError = message }
            return outcome
        }
    }

    func trustKimiProjectAndEnableMCP(
        _ entry: KimiMCPEntry, enabled: Bool
    ) async -> KimiMCPToggleOutcome {
        guard let kimi = api.kimiFeature,
              let workspaceID = Self.nonBlank(entry.projectId)
        else {
            return .failed(KimiMCPSupport.needsTrustMessage)
        }
        do {
            try await kimi.trustWorkspace(server: server, workspaceID: workspaceID)
        } catch {
            if let message = Self.visibleMessage(error) { controlError = message }
            return .failed(Self.message(error))
        }
        return await toggleKimiMCPEntry(entry, enabled: enabled)
    }

    // MARK: Feedback

    private static func feedbackKey(sessionID: String, turnID: String) -> String {
        "\(sessionID)|\(turnID)"
    }

    func kimiFeedbackState(sessionID: String, turnID: String) -> KimiFeedbackState? {
        kimiFeedbackByTurn[Self.feedbackKey(sessionID: sessionID, turnID: turnID)]
    }

    var canUseKimiFeedback: Bool {
        guard server.provider == .kimiCode else { return false }
        return KimiFeedbackSupport.isAvailable(gates: kimiGates, authStatus: kimiAuthStatus)
    }

    @discardableResult
    func toggleKimiFeedbackUp(
        sessionID: String, turnID: String, replyID: String?
    ) async -> KimiFeedbackActionResult {
        await toggleKimiFeedback(
            sessionID: sessionID, turnID: turnID, rating: "up", replyID: replyID
        )
    }

    @discardableResult
    func toggleKimiFeedbackDown(
        sessionID: String, turnID: String, replyID: String?
    ) async -> KimiFeedbackActionResult {
        await toggleKimiFeedback(
            sessionID: sessionID, turnID: turnID, rating: "down", replyID: replyID
        )
    }

    private func toggleKimiFeedback(
        sessionID: String, turnID: String, rating: String, replyID: String?
    ) async -> KimiFeedbackActionResult {
        guard let kimi = api.kimiFeature else {
            return .failed("当前连接不支持反馈。")
        }
        let key = Self.feedbackKey(sessionID: sessionID, turnID: turnID)
        let existing = kimiFeedbackByTurn[key]
        do {
            if let existing, existing.rating == rating {
                try await kimi.feedbackCancel(server: server, feedbackID: existing.feedbackID)
                kimiFeedbackByTurn.removeValue(forKey: key)
                return .cancelled
            }
            if let existing {
                try? await kimi.feedbackCancel(server: server, feedbackID: existing.feedbackID)
                kimiFeedbackByTurn.removeValue(forKey: key)
            }
            let feedbackID = try await kimi.feedbackUpDown(
                server: server, sessionID: sessionID, turnID: turnID,
                rating: rating, replyID: replyID
            )
            if rating == "up" {
                kimiFeedbackByTurn[key] = .up(feedbackID: feedbackID)
                return .up(feedbackID: feedbackID)
            }
            kimiFeedbackByTurn[key] = .down(feedbackID: feedbackID)
            return .down(feedbackID: feedbackID)
        } catch {
            if let message = Self.visibleMessage(error) { sendError = message }
            return .failed(Self.message(error))
        }
    }

    func submitKimiFeedbackDetails(
        sessionID: String, turnID: String, reasons: [String], content: String
    ) async {
        guard let kimi = api.kimiFeature,
              let state = kimiFeedbackState(sessionID: sessionID, turnID: turnID),
              state.rating == "down"
        else { return }
        guard let details = KimiFeedbackSupport.details(reasons: reasons, content: content) else {
            return
        }
        do {
            try await kimi.feedbackDetails(
                server: server, feedbackID: state.feedbackID,
                reasons: details.reasons, content: details.content
            )
            commandNotice = "感谢反馈"
            sendError = nil
        } catch {
            if let message = Self.visibleMessage(error) { sendError = message }
        }
    }

    // MARK: Worktree

    func loadWorktreeBranches(workspaceID: String) async throws -> KimiGitBranches {
        guard let kimi = api.kimiFeature else {
            throw RemoteError("当前连接不支持工作树。")
        }
        return try await kimi.worktreeBranches(server: server, workspaceID: workspaceID)
    }

    func registerWorkspaceForWorktree(root: String, name: String?) async -> String? {
        let normalized = URL(fileURLWithPath: root).standardizedFileURL.path
        guard !normalized.isEmpty, normalized != "/" else { return nil }
        if let existing = projects.first(where: {
            URL(fileURLWithPath: $0.directory).standardizedFileURL.path == normalized
        }) {
            return existing.id
        }
        do {
            let project = try await api.registerProject(server: server, root: normalized, name: name)
            if !projects.contains(where: { $0.id == project.id }) {
                projects.append(project)
            }
            sessionActionError = nil
            return project.id
        } catch {
            if let message = Self.visibleMessage(error) { sessionActionError = message }
            return nil
        }
    }

    func prepareWorktreeDirectory(
        root: String, name: String?
    ) async -> (workspaceID: String, branches: KimiGitBranches)? {
        guard let workspaceID = await registerWorkspaceForWorktree(root: root, name: name) else {
            if sessionActionError == nil {
                sessionActionError = "该目录需先作为项目注册，才能创建工作树。"
            }
            return nil
        }
        do {
            let branches = try await loadWorktreeBranches(workspaceID: workspaceID)
            sessionActionError = nil
            return (workspaceID, branches)
        } catch {
            if let message = Self.visibleMessage(error) { sessionActionError = message }
            return nil
        }
    }

    func createSessionInWorkspace(
        workspaceID: String?,
        directory: String,
        title: String? = nil,
        worktree: KimiWorktreeRequest? = nil
    ) async -> RemoteSession? {
        guard let kimi = api.kimiFeature else {
            return await createSession(directory: directory)
        }
        let previous = previousModelForNewSession()
        do {
            var created = try await kimi.createSessionInWorkspace(
                server: server, workspaceID: workspaceID, directory: directory, title: title,
                model: previous?.model.explicitID ?? previous?.model.id,
                thinking: previous?.variant, planMode: nil, swarmMode: nil,
                worktree: worktree
            )
            if created.model == nil, let previous {
                created.model = previous.model.id
                created.modelVariant = previous.variant
            }
            upsertSession(created)
            sessionActionError = nil
            return created
        } catch {
            if let message = Self.visibleMessage(error) { sessionActionError = message }
            return nil
        }
    }

    @discardableResult
    func worktreeAction(
        sessionID: String,
        action: String,
        useRemote: Bool? = nil,
        includeLocalChanges: Bool? = nil
    ) async -> RemoteSession? {
        guard let kimi = api.kimiFeature else { return nil }
        do {
            let updated = try await kimi.worktreeAction(
                server: server, sessionID: sessionID, action: action,
                useRemote: useRemote, includeLocalChanges: includeLocalChanges
            )
            applyWorktreeUpdatedSession(updated)
            sessionActionError = nil
            return updated
        } catch {
            if let message = Self.visibleMessage(error) { sessionActionError = message }
            return nil
        }
    }

    func refreshSession(_ sessionID: String) async {
        guard phase == .connected else { return }
        do {
            let updated = try await api.session(server: server, id: sessionID)
            applyWorktreeUpdatedSession(updated)
        } catch {
            // 轮询兜底失败静默。
        }
    }

    private func applyWorktreeUpdatedSession(_ updated: RemoteSession) {
        if let index = sessions.firstIndex(where: { $0.id == updated.id }) {
            sessions[index] = Self.mergedSession(existing: sessions[index], incoming: updated)
        } else if updated.parentID == nil {
            sessions.insert(updated, at: 0)
        }
        sessions.sort(by: Self.sessionOrder(pinned: pinnedSessionIDs))
        if let index = archivedSessions.firstIndex(where: { $0.id == updated.id }) {
            archivedSessions[index] = Self.mergedSession(
                existing: archivedSessions[index], incoming: updated
            )
        }
        cache.saveSessions(sessions)
    }

    func retractWorktreeHeldPrompt(sessionID: String) async -> String? {
        guard let kimi = api.kimiFeature,
              let session = sessions.first(where: { $0.id == sessionID }) ?? selectedSession,
              let held = session.worktreeDetail?.heldPrompt
        else { return nil }
        let text = KimiWorktreePresentation.heldPromptText(held)
        do {
            try await kimi.abortPrompt(
                server: server, sessionID: sessionID, promptID: held.promptId
            )
            await refreshSession(sessionID)
            commandNotice = "已撤回挂起的指令并放回输入框"
            return text.isEmpty ? nil : text
        } catch {
            if let message = Self.visibleMessage(error) { sendError = message }
            return nil
        }
    }

    func inspectWorktrees(paths: [String]) async -> [KimiWorktreeInspection]? {
        guard let kimi = api.kimiFeature else { return nil }
        do {
            sessionActionError = nil
            return try await kimi.inspectWorktrees(server: server, paths: paths)
        } catch {
            if let message = Self.visibleMessage(error) { sessionActionError = message }
            return nil
        }
    }

    @discardableResult
    func deleteSessionWithWorktree(
        _ session: RemoteSession, removeWorktree: Bool, deleteBranch: Bool
    ) async -> String? {
        guard let kimi = api.kimiFeature else {
            await deleteSession(session)
            return nil
        }
        do {
            let outcome = try await kimi.deleteSessionWithWorktree(
                server: server, sessionID: session.id,
                removeWorktree: removeWorktree, deleteBranch: deleteBranch
            )
            removeLocal(session.id)
            await clearDraft(scopeKey: RemoteDraftScope.sessionKey(session.id))
            sessionActionError = nil
            return outcome
        } catch {
            if let message = Self.visibleMessage(error) { sessionActionError = message }
            return nil
        }
    }

    // MARK: Drafts & prompt history

    func saveDraft(scopeKey: String, text: String, files: [RemoteFileReference]) async {
        await draftStore.save(
            RemoteDraftRecord.sanitized(text: text, files: files),
            serverID: server.id, scopeKey: scopeKey
        )
    }

    func loadDraft(scopeKey: String) async -> RemoteDraftRecord? {
        await draftStore.load(serverID: server.id, scopeKey: scopeKey)
    }

    func clearDraft(scopeKey: String) async {
        await draftStore.clear(serverID: server.id, scopeKey: scopeKey)
    }

    func recordPromptHistory(text: String, sessionID: String) async {
        guard let clean = PromptHistoryStore.normalizedText(text) else { return }
        let title = sessions.first(where: { $0.id == sessionID })?.displayTitle
        await promptHistoryStore.record(
            serverID: server.id, sessionID: sessionID, sessionTitle: title, text: clean
        )
    }

    // MARK: - Session refresh

    private func chooseAddress() async throws -> (String, RemoteServerInfo) {
        let candidates = server.candidateURLs
        guard !candidates.isEmpty else { throw RemoteError("服务器地址无效。") }
        return try await withThrowingTaskGroup(of: (String, RemoteServerInfo).self) { group in
            for address in candidates {
                group.addTask { [api, server] in
                    let info = try await api.info(server: server, url: address)
                    return (address, info)
                }
            }
            var last: (any Error)?
            while let result = await group.nextResult() {
                switch result {
                case let .success(value):
                    group.cancelAll()
                    return value
                case let .failure(error):
                    last = error
                }
            }
            throw last ?? RemoteError("无法连接这台电脑。")
        }
    }

    private func startEvents(generation: Int) {
        let start = Date()
        eventTask = Task { [weak self] in
            guard let self else { return }
            do {
                var receivedFirst = false
                for try await event in api.events(server: server) {
                    if !receivedFirst {
                        receivedFirst = true
                        recordTiming(stage: "wsFirstEvent", label: "实时流首个事件", start: start)
                    }
                    if Task.isCancelled || generation != self.generation { return }
                    handle(event)
                }
                if generation == self.generation {
                    streamEnded(RemoteError("事件流已断开。"))
                }
            } catch {
                if generation == self.generation, !Task.isCancelled, !Self.isCancellation(error) {
                    streamEnded((error as? RemoteError) ?? RemoteError(error.localizedDescription))
                }
            }
        }
    }

    private func streamEnded(_ error: RemoteError) {
        guard phase == .connected || phase == .connecting else {
            scheduleReconnect()
            return
        }
        if error.statusCode == 401 {
            phase = .unauthorized
        } else {
            phase = .disconnected(error.message)
            scheduleReconnect()
        }
    }

    private func scheduleReconnect() {
        guard isVisible, reconnectTask == nil else { return }
        let delays: [TimeInterval] = [1, 2, 4, 8, 15]
        let delay = delays[min(retryAttempt, delays.count - 1)]
        retryAttempt += 1
        reconnectTask = Task { [weak self] in
            guard let self else { return }
            await sleep(delay)
            guard !Task.isCancelled else { return }
            reconnectTask = nil
            await connect()
        }
    }

    private func beginDetailLoading(sessionID: String) -> Int {
        detailLoadToken += 1
        isLoadingDetail = true
        detailLoadingSessionID = sessionID
        return detailLoadToken
    }

    /// 只有仍是当前会话、当前连接且最新一次加载才收起 loading，
    /// 避免旧会话迟到的响应把新会话的菊花提前清掉。
    private func finishDetailLoading(_ token: Int, sessionID: String, generation: Int) {
        guard token == detailLoadToken,
              selectedSessionID == sessionID,
              generation == self.generation else { return }
        isLoadingDetail = false
        detailLoadingSessionID = nil
    }

    private func cancelDetailLoading() {
        detailLoadToken += 1
        isLoadingDetail = false
        detailLoadingSessionID = nil
    }

    private func loadDetail(_ sessionID: String, generation: Int) async {
        guard !isLoadingDetail || detailLoadingSessionID != sessionID else { return }
        detailLoadError = nil
        let token = beginDetailLoading(sessionID: sessionID)
        await loadDetail(sessionID, generation: generation, loadingToken: token)
    }

    private func loadDetail(_ sessionID: String, generation: Int, loadingToken: Int) async {
        var loaded = false
        let detailStart = Date()
        let detailRevisionAtStart = detailRevision
        do {
            let page = try await api.messagesPage(
                server: server, sessionID: sessionID, cursor: nil
            )
            guard generation == self.generation, selectedSessionID == sessionID else { return }
            if detailRevision == detailRevisionAtStart {
                mergeDetail(page.messages)
                adoptCursorFromLatestPage(page.nextCursor)
                contextUsage = page.contextUsage
                cache.saveMessages(messages, sessionID: sessionID)
            }
            detailLoadError = nil
            loaded = true
        } catch {
            guard generation == self.generation, selectedSessionID == sessionID else { return }
            if let message = Self.visibleMessage(error) {
                sendError = message
                detailLoadError = message
            }
        }
        finishDetailLoading(loadingToken, sessionID: sessionID, generation: generation)
        if loaded {
            recordTiming(stage: "detail", label: "首屏消息页", start: detailStart, detail: sessionID)
        }
        guard loaded, !Task.isCancelled, generation == self.generation,
              selectedSessionID == sessionID
        else { return }
        await refreshInbox(sessionID, generation: generation)
        await refreshPending(generation: generation)
        scheduleSubagentFamilyRefresh(for: sessionID)
        if server.provider == .kimiCode {
            await restoreBtwSessions(for: sessionID)
            preloadRecentTurnDiffs(sessionID: sessionID)
        }
    }

    /// 切换会话只清当前会话的临时横幅，按 session 存的状态字典保留（切回来还在）。
    private func resetKimiTransientState() {
        latestNotice = nil
    }

    /// 真正断开/销毁 store 时清空 Kimi 会话级状态。
    private func clearKimiState() {
        todoBySession = [:]
        subagentTodos = [:]
        goalBySession = [:]
        planModeBySession = [:]
        permissionModeBySession = [:]
        thinkingBySession = [:]
        compactingBySession = [:]
        pendingCompactionBySession = [:]
        missingModelBySession = [:]
        towerModeBySession = [:]
        agentStatusBySession = [:]
        retryBySession = [:]
        lastTurnOutcomeBySession = [:]
        latestNotice = nil
        endedAgentIDs = []
        profileRevisionBySession = [:]
        recentlyResolvedRequestIDs = [:]
        skillsBySession = [:]
        queueMoveChain?.cancel()
        queueMoveChain = nil
        confirmedInbox = []
        pendingBtwInitialText = nil
        btwHandlesBySession = [:]
        presentedBtwAgentID = nil
        turnDiffPreloadTask?.cancel()
        turnDiffPreloadTask = nil
        pendingTurnDiffPreloadSessionID = nil
        turnDiffSummaries = [:]
        turnDiffLoadingKeys = []
        turnDiffLoadedKeys = []
        turnDiffErrors = [:]
        turnDiffStore.clear()
        pendingDraftText = nil
        pendingUndoMessage = nil
        pendingFeedbackDetailTurnID = nil
        shareMarkdownPayload = nil
        requestsModelPicker = false
        kimiFeedbackByTurn = [:]
        kimiMCPEntries = []
        importableSessions = []
        importableSessionsLoading = false
        importableSessionsError = nil
        uiPreferencesRevision = 0
        invalidatePendingRefreshState()
        pendingRefreshInFlight = false
        pendingRefreshRunID = nil
        turnsRemovedSyncTask?.cancel()
        turnsRemovedSyncTask = nil
        modelsRefreshTask?.cancel()
        modelsRefreshTask = nil
        refreshDebounceTask?.cancel()
        refreshDebounceTask = nil
    }

    private func purgeSessionState(_ id: String) {
        todoBySession.removeValue(forKey: id)
        goalBySession.removeValue(forKey: id)
        planModeBySession.removeValue(forKey: id)
        permissionModeBySession.removeValue(forKey: id)
        thinkingBySession.removeValue(forKey: id)
        compactingBySession.removeValue(forKey: id)
        pendingCompactionBySession.removeValue(forKey: id)
        missingModelBySession.removeValue(forKey: id)
        towerModeBySession.removeValue(forKey: id)
        agentStatusBySession.removeValue(forKey: id)
        retryBySession.removeValue(forKey: id)
        lastTurnOutcomeBySession.removeValue(forKey: id)
        profileRevisionBySession.removeValue(forKey: id)
        skillsBySession.removeValue(forKey: id)
        endedAgentIDs.remove(id)
        btwHandlesBySession.removeValue(forKey: id)
        btwStore.clear(serverID: server.id, sessionID: id)
        turnDiffStore.removeSession(id)
        turnDiffSummaries = turnDiffSummaries.filter { !$0.key.hasPrefix("\(id)|") }
        turnDiffLoadedKeys = turnDiffLoadedKeys.filter { !$0.hasPrefix("\(id)|") }
        turnDiffErrors = turnDiffErrors.filter { !$0.key.hasPrefix("\(id)|") }
    }

    private func invalidatePendingRefreshState() {
        pendingRefreshTask?.cancel()
        pendingRefreshTask = nil
        pendingRefreshScheduled = false
        pendingRefreshDirty = false
        pendingRefreshRunID = nil
        pendingRequestSeq += 1
    }

    private func applyKimiSessionActivity(from loaded: [RemoteSession]) {
        guard server.provider == .kimiCode else { return }
        let active = Set(loaded.filter { $0.activity == "turn" }.map(\.id))
        let background = Set(loaded.filter { $0.activity == "background" }.map(\.id))
        applyActiveSessionIDs(active)
        backgroundSessionIDs = background
    }

    private func scheduleModelsRefresh() {
        guard phase == .connected else { return }
        if modelsRefreshTask != nil { return }
        modelsRefreshTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(200))
            } catch { return }
            guard !Task.isCancelled, let self else { return }
            defer { self.modelsRefreshTask = nil }
            guard self.phase == .connected else { return }
            do {
                let loaded = try await self.api.models(
                    server: self.server, directory: self.selectedSession?.directory
                )
                guard !Task.isCancelled else { return }
                if !loaded.isEmpty {
                    self.models = loaded
                    self.cache.saveModels(loaded)
                }
            } catch {
                // 保留现有目录。
            }
        }
    }

    /// 最新一页是权威的；已经手动加载的更早消息保留在前面。
    private func mergeDetail(_ fresh: [RemoteMessage]) {
        messages = Self.mergeMessages(
            fresh, into: messages, preserveTrailing: server.provider != .kimiCode
        )
        applyOutboxToMessages()
    }

    private func applyOutboxToMessages() {
        for item in outbox where item.sessionID == selectedSessionID {
            let status: RemoteMessageStatus = item.state == .pending && item.lastError == nil
                ? .sending : .failed(item.lastError ?? "消息尚未送达")
            if let index = messages.firstIndex(where: { $0.id == item.id }) {
                messages[index].status = status
                if messages[index].images.isEmpty { messages[index].images = item.images }
                if messages[index].files.isEmpty { messages[index].files = item.files }
                if messages[index].skillBadge == nil, let skill = item.skills.first?.name {
                    messages[index].skillBadge = skill
                }
            } else {
                messages.append(RemoteMessage(
                    id: item.id, role: .user, text: item.text, status: status,
                    images: item.images, files: item.files,
                    skillBadge: item.skills.first?.name
                ))
            }
        }
    }

    private func applyActiveSessionIDs(_ incoming: Set<String>) {
        guard server.provider == .kimiCode else {
            activeSessionIDs = incoming
            return
        }
        let subagentIDs = activeSessionIDs.filter {
            isSubagentSession($0) || KimiSubagentKey.parse($0) != nil
        }
        activeSessionIDs = incoming.union(subagentIDs)
    }

    private func mergeSubagentSnapshot(sessionID: String, messages snapshot: [RemoteMessage]) {
        guard capabilities.subagentSessions,
              isSubagentSession(sessionID) || KimiSubagentKey.parse(sessionID) != nil,
              subagentTranscripts[sessionID]?.isUnavailable != true
        else { return }
        var transcript = subagentTranscripts[sessionID] ?? RemoteSubagentTranscript()
        transcript.messages = Self.mergeMessages(
            snapshot, into: transcript.messages, preserveTrailing: server.provider != .kimiCode
        )
        transcript.isLoaded = true
        transcript.isLoading = false
        subagentTranscripts[sessionID] = transcript
    }

    private func noteSubagentPlaceholderActivity(sessionID: String, text: String) {
        guard subagentActivity[sessionID] == nil,
              isSubagentSession(sessionID) || subagentTranscripts[sessionID] != nil
        else { return }
        subagentActivity[sessionID] = text
    }

    private func noteSubagentToolActivity(
        sessionID: String, name: String, status: RemoteTool.Status, input: String?
    ) {
        let next = status == .running
            ? RemoteSubagentActivity.toolText(name: name, input: input, files: [])
            : "\(name) 已完成"
        guard subagentActivity[sessionID] != next else { return }
        subagentActivity[sessionID] = next
    }

    private static func mergeMessages(
        _ fresh: [RemoteMessage], into existing: [RemoteMessage],
        preserveTrailing: Bool = true
    ) -> [RemoteMessage] {
        if !preserveTrailing {
            // Kimi：reducer/REST 最新页即权威尾部；只保留明确比 fresh 最早的 ordinal 更老的已加载轮，
            // 绝不保留尾部幽灵（撤销 / turns.removed / item.removed 后被删消息不复活）。
            guard !fresh.isEmpty else { return [] }
            let freshIDs = Set(fresh.map(\.id))
            let freshTurnIDs = Set(fresh.compactMap(\.sourceTurnID))
            let minFreshOrdinal = fresh.compactMap(\.ordinal).min()
            let older = existing.filter { message in
                guard !freshIDs.contains(message.id) else { return false }
                if let turnID = message.sourceTurnID, freshTurnIDs.contains(turnID) {
                    return false
                }
                guard let ord = message.ordinal, let minOrd = minFreshOrdinal else {
                    return false
                }
                return ord < minOrd
            }
            return older + fresh
        }
        guard !existing.isEmpty else { return fresh }
        let freshIDs = Set(fresh.map(\.id))
        let older = existing.prefix { !freshIDs.contains($0.id) }
        // 完全没有交集（历史整个翻页过去了）时以服务端为准。
        if older.count == existing.count { return fresh }
        // 保留下方新到、但这一页 REST/快照还没覆盖到的消息。
        let trailing = existing.reversed().prefix { !freshIDs.contains($0.id) }.reversed()
        return Array(older) + fresh + Array(trailing)
    }

    /// 最新一页只负责给游标“起步”，不能把已经翻过的位置打回去。
    /// Kimi 的数字游标可以比较，取更旧的那个；OpenCode 是不透明游标，
    /// 已经有游标时保持不动，等用户继续往前翻。
    private func adoptCursorFromLatestPage(_ next: String?) {
        guard !cursorInitialized, !historyExhausted else { return }
        if api.cursorIsNumericOrdinal {
            earlierMessagesCursor = RemoteCursor.min(earlierMessagesCursor, next, numeric: true)
        } else {
            earlierMessagesCursor = earlierMessagesCursor ?? next
        }
        cursorInitialized = true
        if earlierMessagesCursor == nil { historyExhausted = true }
    }

    /// 往前翻一页历史；条目按 id 去重后插到最前面。
    ///
    /// 重开会话时缓存里可能已经存着下一页（`select` 会先把缓存铺满），
    /// 这时第一页全是重复条目。继续往前翻，直到真的带出新消息或到历史尽头，
    /// 避免用户点一下看起来毫无反应。
    func loadEarlierMessages() async {
        guard !isLoadingEarlier,
              let firstCursor = earlierMessagesCursor,
              let sessionID = selectedSessionID
        else { return }
        isLoadingEarlier = true
        defer { isLoadingEarlier = false }

        var cursor = firstCursor
        var visited: Set<String> = [firstCursor]
        while true {
            do {
                let page = try await api.messagesPage(
                    server: server, sessionID: sessionID, cursor: cursor
                )
                guard selectedSessionID == sessionID else { return }

                let known = Set(messages.map(\.id))
                let fresh = page.messages.filter { !known.contains($0.id) }
                // 翻页的游标就是这一页给出的下一页，直接采用。
                earlierMessagesCursor = page.nextCursor
                if page.nextCursor == nil { historyExhausted = true }

                if !fresh.isEmpty {
                    messages.insert(contentsOf: fresh, at: 0)
                    cache.saveMessages(messages, sessionID: sessionID)
                    return
                }

                // 这一页全在缓存里；游标没前进、已经在路上或到头就停。
                // 到不了更早的历史时把按钮收掉，别让它继续空点。
                guard let next = page.nextCursor,
                      next != cursor,
                      visited.insert(next).inserted
                else {
                    earlierMessagesCursor = nil
                    historyExhausted = true
                    return
                }
                cursor = next
            } catch {
                guard selectedSessionID == sessionID,
                      let message = Self.visibleMessage(error) else { return }
                sendError = message
                return
            }
        }
    }

    private func refreshInbox(_ sessionID: String, generation: Int) async {
        guard let loaded = try? await api.inbox(server: server, sessionID: sessionID),
              generation == self.generation, selectedSessionID == sessionID
        else { return }
        let visible = loaded.filter { server.provider != .kimiCode || $0.delivery == .queue }
        inbox = visible
        confirmedInbox = visible
        cache.saveInbox(visible, sessionID: sessionID)
    }

    /// 立即（但仍受 seq/generation/选中会话保护）拉一次权限/表单快照。
    func refreshPending(generation: Int) async {
        await performRefreshPending(expectedGeneration: generation)
    }

    private func performRefreshPending(expectedGeneration: Int? = nil) async {
        let gen = expectedGeneration ?? generation
        guard let targetID = selectedSessionID,
              let session = selectedSession,
              gen == self.generation
        else { return }
        pendingRequestSeq += 1
        let seq = pendingRequestSeq
        let requests: RemotePendingRequests
        do {
            requests = try await api.pendingRequests(
                server: server, sessionID: targetID, directory: session.directory
            )
        } catch {
            guard seq == pendingRequestSeq, gen == self.generation,
                  selectedSessionID == targetID,
                  let message = Self.visibleMessage(error)
            else { return }
            pendingError = message
            return
        }
        guard seq == pendingRequestSeq, gen == self.generation,
              selectedSessionID == targetID
        else { return }

        pruneResolvedRequestTombstones()
        var permissions: [RemotePermissionRequest] = []
        for request in requests.permissions {
            if isRequestTombstoned(request.id) { continue }
            let root: String?
            if let parsed = KimiSubagentKey.parse(request.sessionID) {
                root = parsed.sessionID
            } else {
                root = await rootSessionID(for: request.sessionID)
            }
            guard seq == pendingRequestSeq else { return }
            // lineage 查不到时 fail open：宁可多显示一张卡，也不能把根任务静默卡死。
            if root == nil || root == targetID {
                permissions.append(request)
            }
        }
        var forms: [RemoteFormRequest] = []
        for form in requests.forms {
            if isRequestTombstoned(form.id) { continue }
            let formRoot: String?
            if form.isGlobal {
                formRoot = "global"
            } else if let parsed = KimiSubagentKey.parse(form.sessionID) {
                formRoot = parsed.sessionID
            } else {
                formRoot = await rootSessionID(for: form.sessionID)
            }
            guard seq == pendingRequestSeq else { return }
            if form.isGlobal || formRoot == nil || formRoot == targetID {
                forms.append(form)
            }
        }
        guard seq == pendingRequestSeq, gen == self.generation,
              selectedSessionID == targetID
        else { return }
        pendingPermissions = permissions
        pendingForms = forms
        pendingError = nil
        if permissions.isEmpty && forms.isEmpty {
            attentionSessionIDs.remove(targetID)
        } else {
            attentionSessionIDs.insert(targetID)
        }
    }

    /// 单飞去抖 150ms，合并 WS 连续 interaction 事件；in-flight 时最多再补拉一次。
    func scheduleRefreshPending() {
        guard selectedSessionID != nil else { return }
        if pendingRefreshInFlight {
            pendingRefreshDirty = true
            return
        }
        if pendingRefreshScheduled { return }
        pendingRefreshTask?.cancel()
        pendingRefreshScheduled = true
        pendingRefreshTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(150))
            } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.pendingRefreshScheduled = false
            self.pendingRefreshTask = nil
            await self.runPendingRefresh()
        }
    }

    private func runPendingRefresh() async {
        guard !pendingRefreshInFlight else {
            pendingRefreshDirty = true
            return
        }
        let runID = UUID()
        pendingRefreshRunID = runID
        pendingRefreshInFlight = true
        defer {
            if pendingRefreshRunID == runID {
                pendingRefreshInFlight = false
                pendingRefreshRunID = nil
            }
        }
        pendingRefreshDirty = false
        await performRefreshPending()
        if pendingRefreshDirty {
            pendingRefreshDirty = false
            await performRefreshPending()
        }
    }

    private func pruneResolvedRequestTombstones(now: Date = Date()) {
        recentlyResolvedRequestIDs = recentlyResolvedRequestIDs.filter {
            now.timeIntervalSince($0.value) < resolvedRequestTTL
        }
    }

    private func markResolvedRequest(_ id: String) {
        pruneResolvedRequestTombstones()
        recentlyResolvedRequestIDs[id] = Date()
    }

    private func isRequestTombstoned(_ id: String) -> Bool {
        guard let date = recentlyResolvedRequestIDs[id] else { return false }
        return Date().timeIntervalSince(date) < resolvedRequestTTL
    }

    private func matchesSelectedSession(_ sessionID: String) -> Bool {
        guard let selected = selectedSessionID else { return false }
        if sessionID == selected { return true }
        if let parsed = KimiSubagentKey.parse(sessionID), parsed.sessionID == selected {
            return true
        }
        return parentID(of: sessionID) == selected
    }

    func scheduleTurnsRemovedSync(_ sessionID: String) {
        guard server.provider == .kimiCode else { return }
        turnsRemovedSyncTask?.cancel()
        turnsRemovedSyncTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(150))
            } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.turnsRemovedSyncTask = nil
            if self.selectedSessionID == sessionID {
                let gen = self.generation
                do {
                    let page = try await self.api.messagesPage(
                        server: self.server, sessionID: sessionID, cursor: nil
                    )
                    guard gen == self.generation, self.selectedSessionID == sessionID else {
                        return
                    }
                    self.mergeDetail(page.messages)
                    self.adoptCursorFromLatestPage(page.nextCursor)
                    self.cache.saveMessages(self.messages, sessionID: sessionID)
                } catch {
                    // 最新页对齐失败不打扰界面；WS 快照仍会继续修正本地状态。
                }
            } else if self.subagentTranscripts[sessionID] != nil {
                await self.loadSubagentTranscript(sessionID, createIfNeeded: false)
            }
        }
    }

    private func markAttention(_ sessionID: String) async {
        let root = await rootSessionID(for: sessionID) ?? sessionID
        attentionSessionIDs.insert(root)
    }

    private func clearAttention(_ sessionID: String) async {
        let root = await rootSessionID(for: sessionID) ?? sessionID
        attentionSessionIDs.remove(root)
    }

    func replyPermission(
        _ request: RemotePermissionRequest,
        decision: RemotePermissionDecision,
        message: String? = nil,
        errorScope: RemoteErrorScope = .root
    ) async {
        do {
            try await api.replyPermission(
                server: server, sessionID: request.sessionID, requestID: request.id,
                decision: decision, message: message
            )
            pendingPermissions.removeAll { $0.id == request.id }
            markResolvedRequest(request.id)
            scheduleRefreshPending()
        } catch let error as RemoteError where Self.expiredInteraction(error) {
            pendingPermissions.removeAll { $0.id == request.id }
            markResolvedRequest(request.id)
            report("已在别处处理或已过期。", scope: errorScope)
            await refreshPending(generation: generation)
        } catch {
            if let message = Self.visibleMessage(error) { report(message, scope: errorScope) }
        }
    }

    func replyForm(
        _ form: RemoteFormRequest,
        answer: [String: RemoteFormValue],
        errorScope: RemoteErrorScope = .root
    ) async {
        do {
            try await api.replyForm(
                server: server, sessionID: form.sessionID, formID: form.id, answer: answer
            )
            pendingForms.removeAll { $0.id == form.id }
            markResolvedRequest(form.id)
            scheduleRefreshPending()
        } catch let error as RemoteError where Self.expiredInteraction(error) {
            pendingForms.removeAll { $0.id == form.id }
            markResolvedRequest(form.id)
            report("已在别处处理或已过期。", scope: errorScope)
            await refreshPending(generation: generation)
        } catch {
            if let message = Self.visibleMessage(error) { report(message, scope: errorScope) }
        }
    }

    func cancelForm(
        _ form: RemoteFormRequest,
        errorScope: RemoteErrorScope = .root
    ) async {
        do {
            try await api.cancelForm(server: server, sessionID: form.sessionID, formID: form.id)
            pendingForms.removeAll { $0.id == form.id }
            markResolvedRequest(form.id)
            scheduleRefreshPending()
        } catch let error as RemoteError where Self.expiredInteraction(error) {
            pendingForms.removeAll { $0.id == form.id }
            markResolvedRequest(form.id)
            report("已在别处处理或已过期。", scope: errorScope)
            await refreshPending(generation: generation)
        } catch {
            if let message = Self.visibleMessage(error) { report(message, scope: errorScope) }
        }
    }

    /// Kimi Plan/goal_start 等自定义审批动作：成功后本地删卡 + 记墓碑 + 去抖刷新；
    /// 已处理/过期删卡提示，其余错误保留卡片。
    func replyKimiApprovalBody(
        _ request: RemotePermissionRequest,
        body: [String: Any],
        errorScope: RemoteErrorScope = .root
    ) async {
        guard let kimi = api.kimiFeature else {
            report("当前连接不支持此审批操作。", scope: errorScope)
            return
        }
        do {
            try await kimi.replyApprovalBody(
                server: server, sessionID: request.sessionID,
                interactionID: request.id, body: body
            )
            pendingPermissions.removeAll { $0.id == request.id }
            markResolvedRequest(request.id)
            scheduleRefreshPending()
        } catch {
            if Self.isInteractionGone(error) {
                pendingPermissions.removeAll { $0.id == request.id }
                markResolvedRequest(request.id)
                report("已在别处处理或已过期。", scope: errorScope)
                await refreshPending(generation: generation)
            } else if let message = Self.visibleMessage(error) {
                report(message, scope: errorScope)
            }
        }
    }

    /// Kimi 审批完整包装（支持 `cancelled` 稍后决定与 `replyPermissionFull` 错误类型）。
    func replyKimiPermissionFull(
        _ request: RemotePermissionRequest,
        decision: RemotePermissionDecision = .once,
        message: String? = nil,
        cancelled: Bool = false,
        errorScope: RemoteErrorScope = .root
    ) async {
        guard let kimi = api.kimiFeature else {
            report("当前连接不支持此审批操作。", scope: errorScope)
            return
        }
        do {
            try await kimi.replyPermissionFull(
                server: server, sessionID: request.sessionID, requestID: request.id,
                decision: decision, message: message, cancelled: cancelled
            )
            pendingPermissions.removeAll { $0.id == request.id }
            markResolvedRequest(request.id)
            scheduleRefreshPending()
        } catch {
            if Self.isInteractionGone(error) {
                pendingPermissions.removeAll { $0.id == request.id }
                markResolvedRequest(request.id)
                report("已在别处处理或已过期。", scope: errorScope)
                await refreshPending(generation: generation)
            } else if let message = Self.visibleMessage(error) {
                report(message, scope: errorScope)
            }
        }
    }

    /// 「稍后决定」次级按钮：发 `decision: "cancelled"`，不中断当前 turn。
    func replyPermissionLater(
        _ request: RemotePermissionRequest,
        errorScope: RemoteErrorScope = .root
    ) async {
        await replyKimiPermissionFull(
            request, decision: .once, message: nil, cancelled: true, errorScope: errorScope
        )
    }

    static func isInteractionGone(_ error: any Error) -> Bool {
        if let remote = error as? RemoteError { return expiredInteraction(remote) }
        if let kimi = error as? KimiError {
            if kimi.isInteractionGone { return true }
            return kimi.code == nil && (kimi.httpStatus == 409 || kimi.httpStatus == 410)
        }
        return false
    }

    static func expiredInteraction(_ error: RemoteError) -> Bool {
        if let code = error.code {
            return [40902, 40404, 41001, 41002].contains(code)
        }
        return error.statusCode == 409 || error.statusCode == 410
    }

    private func report(_ message: String, scope: RemoteErrorScope) {
        switch scope {
        case .root:
            sendError = message
        case .subagent:
            subagentError = message
        }
    }

    private func refreshSoon() {
        scheduleRefreshDebounced()
    }

    private func refreshPendingSoon() {
        scheduleRefreshPending()
    }

    private static func sessionOrder(pinned: Set<String>) -> (RemoteSession, RemoteSession) -> Bool {
        { a, b in
            let ap = pinned.contains(a.id), bp = pinned.contains(b.id)
            if ap != bp { return ap }
            return a.updatedAt > b.updatedAt
        }
    }

    /// 全局 session 帧通常不带 agent 当前模型等字段：incoming 为 nil 时保留 existing 的本地状态；
    /// existing 比 incoming 更新（WS 已更新）时保留 WS 字段，避免旧 REST 快照覆盖。
    private static func mergedSession(
        existing: RemoteSession, incoming: RemoteSession
    ) -> RemoteSession {
        var merged = incoming
        if existing.updatedAt > incoming.updatedAt {
            merged.title = existing.title
            merged.directory = existing.directory
            merged.updatedAt = existing.updatedAt
            merged.idleMilliseconds = existing.idleMilliseconds ?? incoming.idleMilliseconds
            merged.activity = existing.activity
            merged.pendingInteraction = existing.pendingInteraction
            merged.lastTurnOutcome = existing.lastTurnOutcome
            merged.lastPrompt = existing.lastPrompt
            merged.worktreeStatus = existing.worktreeStatus
            merged.worktreeBranch = existing.worktreeBranch
            merged.worktreePath = existing.worktreePath
            merged.worktreeFailureSummary = existing.worktreeFailureSummary
            merged.worktreeDetail = existing.worktreeDetail
            if existing.model != nil { merged.model = existing.model }
            if existing.modelVariant != nil { merged.modelVariant = existing.modelVariant }
            if existing.agent != nil { merged.agent = existing.agent }
            if existing.cost != nil { merged.cost = existing.cost }
            if existing.viewedMilliseconds != nil {
                merged.viewedMilliseconds = existing.viewedMilliseconds
            }
            if existing.parentID != nil { merged.parentID = existing.parentID }
            return merged
        }
        if merged.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            merged.title = existing.title
        }
        if merged.directory.isEmpty { merged.directory = existing.directory }
        if merged.model == nil { merged.model = existing.model }
        if merged.modelVariant == nil { merged.modelVariant = existing.modelVariant }
        if merged.agent == nil { merged.agent = existing.agent }
        if merged.cost == nil { merged.cost = existing.cost }
        if merged.viewedMilliseconds == nil { merged.viewedMilliseconds = existing.viewedMilliseconds }
        if merged.parentID == nil { merged.parentID = existing.parentID }
        if merged.activity == nil { merged.activity = existing.activity }
        if merged.pendingInteraction == nil { merged.pendingInteraction = existing.pendingInteraction }
        if merged.lastTurnOutcome == nil { merged.lastTurnOutcome = existing.lastTurnOutcome }
        if merged.lastPrompt == nil { merged.lastPrompt = existing.lastPrompt }
        if merged.worktreeDetail == nil {
            merged.worktreeDetail = existing.worktreeDetail
            if merged.worktreeStatus == nil { merged.worktreeStatus = existing.worktreeStatus }
            if merged.worktreeBranch == nil { merged.worktreeBranch = existing.worktreeBranch }
            if merged.worktreePath == nil { merged.worktreePath = existing.worktreePath }
            if merged.worktreeFailureSummary == nil {
                merged.worktreeFailureSummary = existing.worktreeFailureSummary
            }
        }
        return merged
    }

    private func recordTiming(stage: String, label: String, start: Date, detail: String = "") {
        let ms = max(0, Int(Date().timeIntervalSince(start) * 1000))
        let item = RemoteConnectionTiming(stage: stage, label: label, milliseconds: ms, detail: detail)
        if let index = connectionTimings.firstIndex(where: { $0.stage == stage }) {
            connectionTimings[index] = item
        } else {
            connectionTimings.append(item)
        }
    }

    private func startModelsLoad(generation: Int, directory: String?) {
        modelsLoadTask?.cancel()
        let start = Date()
        modelsLoadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let loadedModels = try? await api.models(server: server, directory: directory)
            guard !Task.isCancelled, generation == self.generation, let loadedModels else { return }
            recordTiming(
                stage: "models", label: "模型目录", start: start, detail: "\(loadedModels.count) 个"
            )
            if !loadedModels.isEmpty {
                models = loadedModels
                cache.saveModels(loadedModels)
            }
        }
    }

    private func startRemainingSessionPages(
        from cursor: String, firstItems: [RemoteSession], generation: Int
    ) {
        sessionPagesTask?.cancel()
        let start = Date()
        sessionPagesTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var next: String? = cursor
            var collected = firstItems
            var fetchedPages = 0
            var failed = false
            while let currentCursor = next, fetchedPages < 49 {
                if Task.isCancelled || generation != self.generation { return }
                do {
                    let page = try await api.sessionsPage(
                        server: server, cursor: currentCursor, pageSize: 100
                    )
                    guard !Task.isCancelled, generation == self.generation else { return }
                    mergeAdditionalSessions(page.items)
                    collected = Self.mergingUnique(collected, page.items)
                    next = page.nextCursor == currentCursor ? nil : page.nextCursor
                    fetchedPages += 1
                } catch {
                    failed = true
                    break
                }
            }
            guard !failed, generation == self.generation else { return }
            applySessions(collected)
            applyKimiSessionActivity(from: collected)
            cache.saveSessions(sessions)
            recordTiming(
                stage: "sessionsRemaining", label: "会话剩余分页",
                start: start, detail: "补拉 \(fetchedPages) 页，共 \(collected.count) 条"
            )
            sessionPagesTask = nil
        }
    }

    private static func mergingUnique(
        _ existing: [RemoteSession], _ incoming: [RemoteSession]
    ) -> [RemoteSession] {
        var byID = Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0) })
        for item in incoming {
            byID[item.id] = byID[item.id].map { Self.mergedSession(existing: $0, incoming: item) } ?? item
        }
        return Array(byID.values)
    }

    private func mergeAdditionalSessions(_ incoming: [RemoteSession]) {
        guard !incoming.isEmpty else { return }
        var current = sessions
        var indexByID = Dictionary(uniqueKeysWithValues: current.enumerated().map { ($1.id, $0) })
        for item in incoming {
            if let index = indexByID[item.id] {
                current[index] = Self.mergedSession(existing: current[index], incoming: item)
            } else {
                indexByID[item.id] = current.count
                current.append(item)
            }
        }
        sessions = current.sorted(by: Self.sessionOrder(pinned: pinnedSessionIDs))
        var merged = parentIDs
        for session in incoming { merged[session.id] = session.parentID }
        parentIDs = merged
    }

    private func applySessions(_ loaded: [RemoteSession]) {
        let existingByID = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
        let mergedSessions = loaded.map { incoming -> RemoteSession in
            guard let existing = existingByID[incoming.id] else { return incoming }
            return Self.mergedSession(existing: existing, incoming: incoming)
        }
        sessions = mergedSessions.sorted(by: Self.sessionOrder(pinned: pinnedSessionIDs))
        var merged = parentIDs
        for session in mergedSessions {
            merged[session.id] = session.parentID
        }
        // 保留已发现的子代理 lineage，刷新/重连后权限卡仍能归到根会话。
        parentIDs = merged
    }

    private func touch(_ sessionID: String) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        sessions[index].updatedAt = Date()
        sessions.sort(by: Self.sessionOrder(pinned: pinnedSessionIDs))
    }

    private func updateMessage(
        sessionID: String,
        messageID: String,
        _ update: (inout RemoteMessage) -> Void
    ) {
        if let index = messages.firstIndex(where: { $0.id == messageID }) {
            update(&messages[index])
        } else {
            var message = RemoteMessage(id: messageID, role: .assistant)
            update(&message)
            messages.append(message)
        }
    }

    /// 沿 parentID 找到根 session；查不到 lineage 时返回 nil，由调用方 fail open。
    func rootSessionID(for sessionID: String) async -> String? {
        if sessionID == "global" { return "global" }
        var current = sessionID
        var visited: Set<String> = []
        while visited.insert(current).inserted {
            if let parent = parentIDs[current] ?? nil {
                current = parent
                continue
            }
            if parentIDs.keys.contains(current) { return current }
            guard let session = try? await api.session(server: server, id: current) else {
                return nil
            }
            parentIDs[current] = session.parentID
            if let parent = session.parentID {
                current = parent
                continue
            }
            return current
        }
        return current
    }
}
