import Foundation
import SwiftData
import SwiftusCore
import SwiftusCredentials
import SwiftusLLM
import Observation

/// 子代理一轮运行回传给 ChatStore 的回调集合。
struct AgentRunCallbacks {
    let onEvent: @MainActor (AgentProgressEvent) -> Void
    let onLive: @MainActor (SubAgentLiveEvent) -> Void
    let onMainTextDelta: @MainActor (String) -> Void
    let onMainStreamReset: @MainActor () -> Void
}

/// 对话状态：消息、流式草稿、发送中、错误。对话只读，模型不写任何数据。
@MainActor
@Observable
final class ChatStore {
    /// 当前会话的消息。界面只显示这一段的，开新会话就是干净的一屏。
    private(set) var messages: [KimiChatMessage] = []
    /// 历史会话列表（含当前这条），按最近活动倒序。
    private(set) var conversations: [ConversationSummary] = []
    private(set) var isSending = false
    /// 子代理模式开关。
    private(set) var isAgentEnabled = false
    /// 当前子代理进度事件；UI 用来画实时工作过程。
    private(set) var agentProgress: [AgentProgressEvent] = []
    /// 每个子代理自己的实时过程（思考 / 搜索 / 工具）。
    let liveSubagents = SubAgentLiveStore()
    /// 主代理正在等待用户回答的问题。
    private(set) var pendingAgentQuestion: AgentQuestion?
    /// 正在联网搜索（发送前的预搜索阶段）。
    private(set) var isSearching = false
    /// 正在流式接收的正文，界面拿它当「正在说的那句」渲染。
    private(set) var streamingText = ""
    /// 正在流式接收的思考过程（K3 会先想再答）。
    private(set) var streamingReasoning = ""
    /// 当前会话 id。历史只在这一段里取。
    private(set) var conversationID: UUID
    /// 当前会话的前情摘要（若有），供界面显示「前情摘要」折叠卡。
    private(set) var contextSummary: ChatContextSummary?
    /// 上下文整理状态文案：「整理上下文…」或「已预约整理上下文」，空闲且无预约时为 nil。
    private(set) var compactionStatusText: String?
    /// 链接正文自动预读状态胶囊文案（读取中/已附带/失败轻提示），发送完成或下一轮开始自动清理。
    private(set) var linkFetchSummary: String?
    /// 当前选中的技能胶囊（UI 点选设置；单次发送用一次后清空）。
    var activeSkill: ChatSkill?
    /// 输入框上方的追问建议 chips；开始发送、停止、切会话或手动清空时立即清空。
    private(set) var followUpSuggestions: [String] = []
    /// 当前会话里还没说过话。
    var conversationIsEmpty: Bool { messages.isEmpty }

    private let modelContext: ModelContext
    private let runtime: RuntimeStore
    private let conversationStore: ConversationIDStore
    private let questionBroker = AgentQuestionBroker()
    /// 预搜索入口；测试可注入固定结果。
    private let search: @MainActor (String, UUID) async throws -> SearchBundle
    /// 搜之前的意图判断；测试可注入。返回 false 表示这条不用搜。
    private let shouldSearch: @MainActor (String, UUID) async throws -> Bool
    /// 收流入口；测试可注入固定流。
    private let stream: @MainActor (
        String, [LlmMessage], UUID, [LlmImage], Bool
    ) async throws -> AsyncThrowingStream<LlmStreamEvent, Error>
    private let defaults: UserDefaults
    /// 全量消息。列表要跨会话，界面只要当前那段，所以两份都留着，
    /// 免得每来一条消息都要重新查一遍库。
    private var allMessages: [KimiChatMessage] = []
    /// 用户改过的会话元数据；和消息分开存，列表排序与标题要用。
    private var pinnedIDs: Set<UUID> = []
    private var customTitles: [UUID: String] = [:]
    /// 模型生成的自动标题缓存（独立存储，与 customTitles 分开）。
    private var generatedTitles: [UUID: String] = [:]
    private var inFlight: _Concurrency.Task<Void, Never>?
    /// 每次用户离开当前轮（新会话 / 切会话 / 删当前会话）就 +1。
    /// 旧任务迟到的收尾对不上号就直接作废，不落库、不改界面。
    private var runGeneration = 0
    /// 流式增量先攒在这里，按 80ms 发布一次；模型每个 token 不直接改界面状态。
    private var streamBuffer = StreamTextBuffer()
    private var flushTask: _Concurrency.Task<Void, Never>?
    /// 锁屏 / 退到后台导致的中断：保留已收内容，不报网络错误。
    private var interruptedForBackground = false
    /// 被后台打断、回到前台要自动重发的那一轮。
    private var pendingTurn: PendingTurn?
    private var isAppActive = true
    private var streamStartedAt: Date?
    private var firstTextAt: Date?
    private static let agentDefaultsKey = "feral.chat.subagent"
    /// 非流式摘要生成入口（system, prompt, sessionID）-> 摘要正文；测试可注入假实现。
    private let compactionRunner: @MainActor (String, String, UUID) async throws -> String
    /// 上下文窗口上限注入闭包（测试覆盖小窗口而无需改全局 ChatModelSnapshot）。
    private let contextLimitProvider: (() -> Int?)?
    private let selectedModelProvider: (@MainActor () -> ChatModel)?
    private let nowProvider: () -> Date
    /// 子代理模式一轮执行入口；生产默认 nil 走 `runtime.runAgent`，测试可注入受控实现。
    private let agentRunner: (@MainActor (
        String, [LlmMessage], UUID, [LlmImage], Bool, AgentRunCallbacks
    ) async throws -> AgentRunResult)?
    /// 自动/重新生成标题的非流式轻量请求（system, prompt, sessionID）-> 原始标题；测试可注入假闭包。
    private let titleGenerationRunner: @MainActor (String, String, UUID) async throws -> String
    /// 追问建议的非流式轻量请求（system, prompt, sessionID）-> 原始 JSON 数组字符串；测试可注入假闭包。
    private let followUpRunner: @MainActor (String, String, UUID) async throws -> String
    private var autoTitleTasks: [UUID: _Concurrency.Task<Void, Never>] = [:]
    private var autoTitleTokens: [UUID: UUID] = [:]
    private var followUpTask: _Concurrency.Task<Void, Never>?
    private var activeFollowUpToken: UUID?
    private(set) var isCompacting = false
    private(set) var pendingCompactionInstruction: String?
    private(set) var hasPendingCompaction = false
    private var pendingCompactionConversationID: UUID?
    /// 当前持有压缩状态位与文案归属的 token；abortTurn 作废后迟到的收尾不能碰新状态。
    private var activeCompactionToken: UUID?
    private var queuedCompactionTask: _Concurrency.Task<Void, Never>?
    private var isQueuedCompactionScheduled = false
    private var manualCompactionTask: _Concurrency.Task<Bool, Never>?
    private var autoCompactionFailureCount = 0
    private var nextAutoCompactionRetryAt: Date?
    private static let maxOverflowRetries = 2

    private enum CompactionTrigger {
        case automaticPreSend
        case overflow
        case manual
    }

    /// 链接正文读取器；生产默认 WebPageReader，测试注入 fake reader 避免真实网络。
    private let webPageReader: any WebPageFetching

    private struct PendingTurn {
        let text: String
        let attachments: [PendingAttachment]
        let searchEnabled: Bool
        /// 本轮已展开好的 `<skill-loaded>` 正文快照；后台恢复重发时原样复用，不依赖已清空的 activeSkill。
        let skillBlock: String?
        let skillBadge: String?
    }

    init(
        modelContext: ModelContext,
        runtime: RuntimeStore,
        search: (@MainActor (String, UUID) async throws -> SearchBundle)? = nil,
        shouldSearch: (@MainActor (String, UUID) async throws -> Bool)? = nil,
        stream: (@MainActor (
            String, [LlmMessage], UUID, [LlmImage], Bool
        ) async throws -> AsyncThrowingStream<LlmStreamEvent, Error>)? = nil,
        defaults: UserDefaults = .standard,
        conversationStore: ConversationIDStore = .chat,
        compactionRunner: (@MainActor (String, String, UUID) async throws -> String)? = nil,
        webPageReader: (any WebPageFetching)? = nil,
        contextLimitProvider: (() -> Int?)? = nil,
        selectedModelProvider: (@MainActor () -> ChatModel)? = nil,
        nowProvider: (() -> Date)? = nil,
        compactionStream: (@MainActor (
            String, String, UUID, [String: JSONValue]
        ) async throws -> AsyncThrowingStream<LlmStreamEvent, Error>)? = nil,
        agentRunner: (@MainActor (
            String, [LlmMessage], UUID, [LlmImage], Bool, AgentRunCallbacks
        ) async throws -> AgentRunResult)? = nil,
        titleGenerationRunner: (@MainActor (String, String, UUID) async throws -> String)? = nil,
        followUpRunner: (@MainActor (String, String, UUID) async throws -> String)? = nil
    ) {
        self.agentRunner = agentRunner
        self.titleGenerationRunner = titleGenerationRunner ?? ChatLightRequest.defaultRunner(runtime: runtime)
        self.followUpRunner = followUpRunner ?? ChatLightRequest.defaultRunner(runtime: runtime)
        self.modelContext = modelContext
        self.runtime = runtime
        self.conversationStore = conversationStore
        self.contextLimitProvider = contextLimitProvider
        self.selectedModelProvider = selectedModelProvider
        self.nowProvider = nowProvider ?? Date.init
        self.webPageReader = webPageReader ?? WebPageReader()
        self.search = search ?? { query, sessionID in
            try await runtime.search(query, sessionID: sessionID)
        }
        self.shouldSearch = shouldSearch ?? { text, sessionID in
            try await runtime.classifySearchIntent(text, sessionID: sessionID)
        }
        self.stream = stream ?? { question, history, sessionID, images, includesSearchResults in
            try await runtime.askStream(
                question: question,
                conversation: history,
                sessionID: sessionID,
                images: images,
                includesSearchResults: includesSearchResults
            )
        }
        if let compactionRunner {
            self.compactionRunner = compactionRunner
        } else {
            self.compactionRunner = { system, prompt, sessionID in
                // 摘要轻量非流式请求：显式非 nil options（不支持 .low 时给 [:] 阻断回落用户 max 档），不带 tools；
                // 聚合时检查 finishReason，截断摘要抛错由上层保留旧摘要与旧水位。
                let model = selectedModelProvider?() ?? ChatLlmConfig.selectedModel
                let options = ContextCompactor.compactionOptions(for: model)
                let stream: AsyncThrowingStream<LlmStreamEvent, Error>
                if let compactionStream {
                    stream = try await compactionStream(system, prompt, sessionID, options)
                } else {
                    stream = try await runtime.askStream(
                        question: prompt,
                        conversation: [],
                        sessionID: sessionID,
                        images: [],
                        includesSearchResults: false,
                        system: system,
                        options: options
                    )
                }
                return try await ContextCompactor.collectSummaryText(from: stream)
            }
        }
        self.defaults = defaults
        self.isAgentEnabled = defaults.bool(forKey: Self.agentDefaultsKey)
        self.conversationID = conversationStore.current(in: defaults)
        self.questionBroker.onChange = { [weak self] question in
            self?.pendingAgentQuestion = question
        }
        // 首次启动补齐内置技能种子（只插缺失 name，绝不覆盖用户编辑或停用状态）。
        try? BuiltInSkills.seedIfNeeded(in: modelContext)
    }

    func setAgentEnabled(_ enabled: Bool) {
        isAgentEnabled = enabled
        defaults.set(enabled, forKey: Self.agentDefaultsKey)
    }

    func answerAgentQuestion(_ text: String) {
        questionBroker.answer(text)
    }

    func cancelAgentQuestion() {
        questionBroker.cancel()
    }

    /// 只停一个子代理；主代理会拿到该子代理的失败简报并继续汇总。
    func stopSubagent(_ id: Int) {
        runtime.cancelSubagent(id)
    }

    /// 每次回到页面重新拉一遍：消息落库了，聊天历史要能跨启动看得到。
    /// 拉全量再挑出当前会话——列表要的是全部，界面要的是当前那段。
    func reload() {
        let descriptor = FetchDescriptor<KimiChatMessage>(sortBy: [SortDescriptor(\.createdAt)])
        let all = (try? modelContext.fetch(descriptor)) ?? []
        apply(all: all.filter { ($0.scope ?? .chat) == .chat })
        contextSummary = ContextCompactor.latestSummary(for: conversationID, in: modelContext)
    }

    /// 跨会话搜消息正文；给搜索页用。
    func searchMessages(_ query: String) -> [ConversationSearchResult] {
        ConversationSearch.results(
            for: query,
            in: allMessages,
            titles: customTitles,
            generatedTitles: generatedTitles
        )
    }

    /// 开新会话：干净的一屏，模型的上下文从零开始。旧会话进历史列表，一条不丢。
    func startNewConversation() {
        abortTurn()
        conversationID = conversationStore.startNew(in: defaults)
        reload()
    }

    /// 生成或搜索期间同一会话不能再发一句；输入框用这条规则拦并发发送。
    static func allowsSending(isSending: Bool, isSearching: Bool) -> Bool {
        !isSending && !isSearching
    }

    /// 切到某个历史会话继续聊。
    func switchTo(_ id: UUID) {
        guard id != conversationID else { return }
        abortTurn()
        conversationID = id
        conversationStore.select(id, in: defaults)
        reload()
    }

    /// 删掉整段会话。删的是当前那段就顺手开一段新的，不留空白状态。
    func deleteConversation(_ id: UUID) {
        autoTitleTasks[id]?.cancel()
        autoTitleTasks[id] = nil
        autoTitleTokens[id] = nil
        if id == conversationID { clearFollowUpSuggestions() }
        ConversationMetadataStore.remove(id, in: defaults)
        ContextCompactor.deleteSummaries(for: id, in: modelContext)
        let doomed = allMessages.filter { $0.conversationID == id }
        guard !doomed.isEmpty else {
            reload()
            return
        }
        if id == conversationID { abortTurn() }
        for message in doomed {
            modelContext.delete(message)
        }
        try? modelContext.save()
        if id == conversationID {
            conversationID = conversationStore.startNew(in: defaults)
        }
        reload()
    }

    /// 全部聊天数据的存储占用（文字 + 附件）。
    func storageUsage() -> StorageUsage {
        StorageSizing.usage(of: allMessages)
    }

    /// 全部会话的存储明细，供清理页使用；不受首页列表 50 条上限影响。
    func conversationStorage() -> [ConversationStorage] {
        let usage = StorageSizing.byConversation(allMessages)
        return ConversationLog.summaries(
            from: allMessages,
            limit: .max,
            pinned: pinnedIDs,
            titles: customTitles,
            generatedTitles: generatedTitles
        ).map { summary in
            ConversationStorage(
                id: summary.id,
                title: summary.title,
                messageCount: summary.messageCount,
                lastActiveAt: summary.lastActiveAt,
                usage: usage[summary.id] ?? .zero
            )
        }
    }

    /// 只删附件、保留消息文字；用于存储清理。
    func clearAttachments(in conversationIDs: Set<UUID>) {
        let doomed = allMessages
            .filter { conversationIDs.contains($0.conversationID) }
            .flatMap(\.attachments)
        guard !doomed.isEmpty else { return }
        for attachment in doomed {
            modelContext.delete(attachment)
        }
        try? modelContext.save()
        reload()
    }

    /// 置顶 / 取消置顶。空会话也能先置顶，等说出第一句就会出现在列表最前面。
    func togglePinned(_ id: UUID) {
        ConversationMetadataStore.setPinned(!isPinned(id), for: id, in: defaults)
        reload()
    }

    func isPinned(_ id: UUID) -> Bool {
        pinnedIDs.contains(id)
    }

    /// 改会话标题；传空白就恢复成自动生成的标题。
    func renameConversation(_ id: UUID, to title: String) {
        ConversationMetadataStore.setTitle(title, for: id, in: defaults)
        reload()
    }

    func customTitle(for id: UUID) -> String? {
        customTitles[id]
    }

    // MARK: - 语义标题、Markdown 导出与追问建议

    /// 手动「重新生成标题」：即使已有 generatedTitles 也重生成；只写 `generatedTitles`，绝不覆盖手动 `titles`。
    /// 会取消同一会话正在进行中的自动生成标题任务，并用 token 保证迟到的旧任务不写回。
    func regenerateTitle(for id: UUID? = nil) async {
        let targetID = id ?? conversationID
        autoTitleTasks[targetID]?.cancel()
        let token = UUID()
        autoTitleTokens[targetID] = token
        let runner = titleGenerationRunner
        let taskDefaults = defaults
        let snapshot = storedMessages(in: targetID)
        let task = _Concurrency.Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await ChatTitleGenerator.generateAndStore(
                for: targetID,
                messages: snapshot,
                force: true,
                defaults: taskDefaults,
                runner: runner,
                shouldContinue: { [weak self] in
                    guard let self else { return false }
                    return self.autoTitleTokens[targetID] == token
                        && self.allMessages.contains { $0.conversationID == targetID }
                }
            )
            guard self.autoTitleTokens[targetID] == token else { return }
            self.autoTitleTokens[targetID] = nil
            self.autoTitleTasks[targetID] = nil
            self.reload()
        }
        autoTitleTasks[targetID] = task
        await task.value
    }

    /// 立即清空追问建议并取消进行中的生成任务（迟到的结果因 token 失效被丢弃）。
    func clearFollowUpSuggestions() {
        activeFollowUpToken = nil
        followUpTask?.cancel()
        followUpTask = nil
        followUpSuggestions = []
    }

    /// 导出指定会话的 Markdown（标题与列表一致，过滤 failure 行）。
    func markdownForConversation(_ id: UUID, includeReasoning: Bool = true) -> String {
        let title = conversations.first(where: { $0.id == id })?.title
            ?? ConversationLog.displayTitle(
                for: id,
                in: allMessages,
                titles: customTitles,
                generatedTitles: generatedTitles
            )
        let items = ConversationLog.messages(allMessages, in: id)
        return ChatMarkdownExporter.markdown(title: title, messages: items, includeReasoning: includeReasoning)
    }

    /// 一轮 assistant 正常完成（非手动停止、非 failure）落库且发送状态已收尾（`isSending == false`）后的统一收尾钩子。
    /// 普通对话 `receive` 与 agent 模式 `receiveAgent` 都汇聚到这里；钩子本身立即返回，不阻塞发送与流式收尾。
    private func handleTurnCompleted(_ completed: KimiChatMessage, in targetConversationID: UUID, run: Int) {
        guard run == runGeneration,
              conversationID == targetConversationID,
              !isSending,
              !interruptedForBackground
        else { return }

        // 策略：预约/排队/进行中的压缩未完成时，本轮跳过自动标题与追问轻量请求（不延迟补发旧轮 chips），
        // 避免摘要、标题、追问 3 个轻量请求并发撞限流；后续无压缩的轮次或手动重新生成标题仍可触发。
        guard !isCompacting, !hasPendingCompaction, !isQueuedCompactionScheduled else { return }

        scheduleAutoTitleIfNeeded(in: targetConversationID)
        scheduleFollowUpSuggestions(after: completed, in: targetConversationID, run: run)
    }

    private func scheduleAutoTitleIfNeeded(in targetConversationID: UUID) {
        guard ChatTitleGenerator.isEnabled(in: defaults) else { return }
        guard ConversationMetadataStore.manualTitle(for: targetConversationID, in: defaults) == nil,
              ConversationMetadataStore.generatedTitle(for: targetConversationID, in: defaults) == nil
        else { return }

        autoTitleTasks[targetConversationID]?.cancel()
        let token = UUID()
        autoTitleTokens[targetConversationID] = token
        let runner = titleGenerationRunner
        let taskDefaults = defaults
        let snapshot = storedMessages(in: targetConversationID)
        autoTitleTasks[targetConversationID] = _Concurrency.Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await ChatTitleGenerator.generateAndStore(
                for: targetConversationID,
                messages: snapshot,
                force: false,
                defaults: taskDefaults,
                runner: runner,
                shouldContinue: { [weak self] in
                    guard let self else { return false }
                    return self.autoTitleTokens[targetConversationID] == token
                        && self.allMessages.contains { $0.conversationID == targetConversationID }
                }
            )
            guard self.autoTitleTokens[targetConversationID] == token else { return }
            self.autoTitleTokens[targetConversationID] = nil
            self.autoTitleTasks[targetConversationID] = nil
            self.reload()
        }
    }

    private func scheduleFollowUpSuggestions(after message: KimiChatMessage, in targetConversationID: UUID, run: Int) {
        guard FollowUpSuggester.isEnabled(in: defaults),
              message.role == .assistant,
              !message.wasStopped,
              !isSending
        else { return }

        followUpTask?.cancel()
        followUpSuggestions = []
        let token = UUID()
        activeFollowUpToken = token
        let runner = followUpRunner
        let prompt = FollowUpSuggester.userPrompt(messages: storedMessages(in: targetConversationID))
        guard !prompt.isEmpty else {
            activeFollowUpToken = nil
            return
        }
        let systemPrompt = FollowUpSuggester.systemPrompt
        let expectedRun = run
        let expectedLastMessageID = message.id

        followUpTask = _Concurrency.Task { @MainActor [weak self] in
            guard let self else { return }
            let raw: String
            do {
                raw = try await ChatLightRequest.runWithTimeout(seconds: 9) {
                    try await runner(systemPrompt, prompt, targetConversationID)
                }
            } catch {
                if self.activeFollowUpToken == token {
                    self.activeFollowUpToken = nil
                    self.followUpTask = nil
                }
                return
            }

            let lastNonFailureID = self.messages.last(where: { $0.role != .failure })?.id
            let stillValid = !_Concurrency.Task.isCancelled
                && self.activeFollowUpToken == token
                && self.runGeneration == expectedRun
                && self.conversationID == targetConversationID
                && !self.isSending
                && !self.interruptedForBackground
                && lastNonFailureID == expectedLastMessageID

            guard stillValid else {
                // 只清理仍属于自己的状态：绝不误清新一轮已生成/正在生成的新建议。
                if self.activeFollowUpToken == token {
                    self.followUpSuggestions = []
                    self.activeFollowUpToken = nil
                    self.followUpTask = nil
                }
                return
            }

            self.followUpSuggestions = FollowUpSuggester.parse(raw)
            self.activeFollowUpToken = nil
            self.followUpTask = nil
        }
    }

    private func apply(all: [KimiChatMessage]) {
        allMessages = all
        pinnedIDs = ConversationMetadataStore.pinnedIDs(in: defaults)
        customTitles = ConversationMetadataStore.titles(in: defaults)
        generatedTitles = ConversationMetadataStore.generatedTitles(in: defaults)
        messages = ConversationLog.messages(all, in: conversationID)
        conversations = ConversationLog.summaries(
            from: all,
            pinned: pinnedIDs,
            titles: customTitles,
            generatedTitles: generatedTitles
        )
    }

    /// 删掉一条已经落库的失败消息；只允许删系统侧消息。
    func deleteFailure(_ id: UUID) {
        guard let message = allMessages.first(where: { $0.id == id && $0.role == .failure }) else {
            return
        }
        modelContext.delete(message)
        try? modelContext.save()
        reload()
    }

    /// 选中或取消选中技能胶囊（传 nil 清空）。
    func selectSkill(_ skill: ChatSkill?) {
        activeSkill = skill
    }

    /// 技能展开占位参数在用户空输入时的默认提示语，保证模型能收到非空请求。
    static let emptySkillInputPrompt = "请按此技能开始"

    /// 发一句。流式接收：先建一条空的助手消息占位，增量往里填，收完落库。
    /// 若传入 `skill` 或当前 `activeSkill != nil`，本轮模型 prompt 拼 `<skill-loaded>` 展开正文，
    /// 落库用户 `content` 仍是原始输入、`skillBadge` 记技能标题；`activeSkill` 在 `startSend` 通过 guard 快照后立即清空。
    func send(
        _ question: String,
        attachments: [PendingAttachment] = [],
        searchEnabled: Bool = false,
        recordUserMessage: Bool = true,
        skill: ChatSkill? = nil
    ) async {
        clearFollowUpSuggestions()
        let selectedSkill = skill ?? (recordUserMessage ? activeSkill : nil)
        await startSend(
            rawQuestion: question,
            attachments: attachments,
            searchEnabled: searchEnabled,
            recordUserMessage: recordUserMessage,
            skill: selectedSkill,
            skillBlockOverride: nil,
            skillBadgeOverride: nil
        )
    }

    /// 实际发起一轮发送。普通发送从 `skill` 快照生成 `skillBlock`；后台恢复重发传入原 `PendingTurn` 的
    /// `skillBlockOverride`/`skillBadgeOverride`，保证同一轮内所有重试与恢复都固定使用首次快照、不二次展开。
    private func startSend(
        rawQuestion: String,
        attachments: [PendingAttachment],
        searchEnabled: Bool,
        recordUserMessage: Bool,
        skill: ChatSkill?,
        skillBlockOverride: String?,
        skillBadgeOverride: String?
    ) async {
        let text = rawQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        let skillBlock: String?
        if let skillBlockOverride {
            skillBlock = skillBlockOverride
        } else if let skill {
            let skillArgs = text.isEmpty ? Self.emptySkillInputPrompt : text
            skillBlock = Self.skillLoadedBlock(for: skill, args: skillArgs)
        } else {
            skillBlock = nil
        }
        let skillBadge = skillBadgeOverride ?? skill.map { $0.title.isEmpty ? $0.name : $0.title }

        // 先 guard 后清空：isSending 中被拦截时不误清用户新选技能；通过 guard 后快照已完成，立即释放胶囊。
        guard !text.isEmpty || !attachments.isEmpty || skillBlock != nil, !isSending else { return }
        if skillBlockOverride == nil {
            activeSkill = nil
        }
        clearFollowUpSuggestions()
        isSending = true
        linkFetchSummary = nil
        interruptedForBackground = false

        let run = runGeneration
        let turnConversationID = conversationID
        let task = _Concurrency.Task { [weak self] in
            guard let self else { return }
            await self.performSend(
                text: text,
                attachments: attachments,
                searchEnabled: searchEnabled,
                recordUserMessage: recordUserMessage,
                skillBlock: skillBlock,
                skillBadge: skillBadge,
                run: run,
                turnConversationID: turnConversationID
            )
        }
        inFlight = task
        await task.value
        if run == runGeneration { inFlight = nil }
    }

    /// `<skill-loaded name="...">展开正文</skill-loaded>` 包裹块；属性名转义引号与尖括号，正文内参数已由 SkillExpander 转义。
    static func skillLoadedBlock(for skill: ChatSkill, args: String) -> String {
        let expanded = SkillExpander.expand(
            template: skill.bodyTemplate,
            argumentNames: skill.argumentNames,
            args: args
        )
        let safeName = skill.name
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
        return "<skill-loaded name=\"\(safeName)\">\n\(expanded)\n</skill-loaded>"
    }

    /// 一轮发送的完整流程。用户切走后 `run` 过期，每个 await 之后的
    /// 落库和界面改动都要先核对世代再执行。
    private func performSend(
        text: String,
        attachments: [PendingAttachment],
        searchEnabled: Bool,
        recordUserMessage: Bool,
        skillBlock: String?,
        skillBadge: String?,
        run: Int,
        turnConversationID: UUID
    ) async {
        // 先把用户这句落库并记录 pendingTurn（先上屏）：预压缩可能耗时数十秒，
        // 期间锁屏退后台或手动停止都能按中断/恢复语义找回这句，绝不静默丢消息。
        let userMessage: KimiChatMessage
        if recordUserMessage {
            userMessage = record(
                role: .user,
                content: text,
                attachments: attachments,
                skillBadge: skillBadge,
                in: turnConversationID
            )
        } else if let existing = storedMessages(in: turnConversationID).last(where: { $0.role == .user }) {
            // 后台恢复重发不重复落用户消息，接着原来那条继续。
            userMessage = existing
        } else {
            clearStreamingState(run: run)
            return
        }
        pendingTurn = PendingTurn(
            text: text,
            attachments: attachments,
            searchEnabled: searchEnabled,
            skillBlock: skillBlock,
            skillBadge: skillBadge ?? userMessage.skillBadge
        )
        guard run == runGeneration else { return }
        if _Concurrency.Task.isCancelled || interruptedForBackground {
            clearStreamingState(run: run)
            return
        }

        // 发送前若达到上下文阈值，先尝试滚动摘要（失败不阻塞发送，降级用预算内历史继续发）。
        // 候选排除本轮刚落的 user：本轮问题只走末尾 question，不同时进摘要与 history。
        let contextLimit = currentContextLimit()
        let preTurns = storedMessages(in: turnConversationID).filter { $0.role != .failure && $0.id != userMessage.id }
        let priorSummary = ContextCompactor.latestSummary(for: turnConversationID, in: modelContext)
        let inCooldown = nextAutoCompactionRetryAt.map { nowProvider() < $0 } ?? false
        // 若已有手动压缩在跑，预压缩合并跳过（不并发跑第二个压缩，也不阻塞 stop）。
        if !isCompacting,
           !inCooldown,
           ContextCompactor.shouldCompact(messages: preTurns, summary: priorSummary, contextLimit: contextLimit) {
            let compacted = await performCompaction(
                in: turnConversationID,
                customInstruction: nil,
                trigger: .automaticPreSend,
                expectedRun: run,
                excludingMessageID: userMessage.id
            )
            if run == runGeneration, !_Concurrency.Task.isCancelled, !interruptedForBackground {
                recordAutoCompactionOutcome(success: compacted)
            }
            guard run == runGeneration else { return }
            if _Concurrency.Task.isCancelled || interruptedForBackground {
                clearStreamingState(run: run)
                return
            }
        }

        // 摘要在上面已更新完；本轮 user 已落库且作为末尾 question 发送，history 去掉尾部当前 user 防重复。
        let history = assembleHistoryForCurrentTurn(
            turnConversationID: turnConversationID,
            droppingTrailingUser: true
        )

        // 链接自动预读：最多 2 个去重后的 http(s) 非图片直链 URL，与搜索意图判断并行启动；
        // 无 URL 的普通寒暄零开销跳过，单个链接失败不阻塞发送、不写 failure 气泡。
        let prefetchURLs = Self.extractLinkURLs(from: text, limit: 2)
        if prefetchURLs.isEmpty {
            linkFetchSummary = nil
        } else {
            linkFetchSummary = prefetchURLs.count == 1
                ? "正在读取链接正文…"
                : "正在读取 \(prefetchURLs.count) 个链接正文…"
        }
        async let prefetchedLinkPages: [FetchedPage] = Self.fetchLinkPages(
            urls: prefetchURLs,
            reader: webPageReader
        )

        var searchBundle = SearchBundle.empty
        var shouldSearchNow = false
        if searchEnabled, !isAgentEnabled, !text.isEmpty {
            shouldSearchNow = await needsSearch(text, turnConversationID: turnConversationID)
        }
        guard run == runGeneration else { return }
        if _Concurrency.Task.isCancelled {
            clearStreamingState(run: run)
            return
        }

        if shouldSearchNow {
            isSearching = true
            do {
                searchBundle = try await search(text, turnConversationID)
            } catch {
                if run == runGeneration { isSearching = false }
                guard run == runGeneration else { return }
                let aborted = interruptedForBackground
                    || _Concurrency.Task.isCancelled
                    || error is CancellationError
                    || (error as? URLError)?.code == .cancelled
                if aborted {
                    clearStreamingState(run: run)
                    return
                }
                recordFailure(
                    "联网搜索失败：\(ErrorText.reason(error))（已不带搜索结果继续）",
                    in: turnConversationID
                )
            }
            if run == runGeneration { isSearching = false }
            guard run == runGeneration else { return }
            if !searchBundle.hits.isEmpty {
                userMessage.searchSnapshot = SearchSnapshotCodec.encode(searchBundle.hits)
                try? modelContext.save()
            }
        }

        // 搜索期间退到后台：搜完也别再起请求，回来接着聊。
        if interruptedForBackground {
            clearStreamingState(run: run)
            return
        }
        guard run == runGeneration else { return }
        if _Concurrency.Task.isCancelled {
            clearStreamingState(run: run)
            return
        }

        // 汇总并行预读的链接正文（与搜索返回的 pages 按 URL 去重合并，继续走 C1 共用的 pages: 注入）。
        let linkPages = await prefetchedLinkPages
        guard run == runGeneration else { return }
        if _Concurrency.Task.isCancelled || interruptedForBackground {
            clearStreamingState(run: run)
            return
        }

        if !prefetchURLs.isEmpty {
            if linkPages.isEmpty {
                linkFetchSummary = "链接正文读取失败，将基于问题本身回答"
            } else if linkPages.count < prefetchURLs.count {
                linkFetchSummary = "已附带 \(linkPages.count) 篇链接正文，部分链接读取失败"
            } else {
                linkFetchSummary = "已附带 \(linkPages.count) 篇链接正文"
            }
        } else {
            linkFetchSummary = nil
        }

        var mergedPages: [FetchedPage] = []
        var seenPageURLs = Set<String>()
        for page in linkPages + searchBundle.pages where seenPageURLs.insert(page.url).inserted {
            mergedPages.append(page)
        }
        let includesSearchResults = !searchBundle.isEmpty || !mergedPages.isEmpty

        // 技能正文块只在内存拼到本轮 question 前，绝不写回用户消息 content；
        // 这里只拼一次，receive 内的溢出重试沿用同一 currentQuestion，恢复重发沿用 pendingTurn 快照，绝不二次包裹。
        // 不可信用户原文只在叶子层做一次闭合标签转义，外层 skill-loaded / reminder / page 结构标签保持完好。
        let escapedUserText = ContextCompactor.escapingClosingTags(text)
        let basePromptText: String
        if let skillBlock {
            let trailingInput = text.isEmpty ? Self.emptySkillInputPrompt : escapedUserText
            basePromptText = skillBlock + "\n\n" + trailingInput
        } else {
            basePromptText = escapedUserText
        }
        let prompt = Self.prompt(
            for: basePromptText,
            attachments: attachments,
            searchResults: searchBundle.hits,
            pages: mergedPages
        )
        // 日期/时区 reminder 只在内存拼到末尾 user 正文前，不写库，也不动 system 与历史前缀缓存。
        let requestQuestion = ContextCompactor.attachingDateTimeReminder(to: prompt)
        let images = attachments.compactMap(\.llmImage)
        beginStreaming()

        let completedMessage: KimiChatMessage?
        if isAgentEnabled {
            completedMessage = await receiveAgent(
                history: history,
                question: requestQuestion,
                images: images,
                includesSearchResults: includesSearchResults,
                run: run,
                turnConversationID: turnConversationID,
                currentUserMessageID: userMessage.id
            )
        } else {
            completedMessage = await receive(
                history: history,
                question: requestQuestion,
                images: images,
                includesSearchResults: includesSearchResults,
                run: run,
                turnConversationID: turnConversationID,
                currentUserMessageID: userMessage.id
            )
        }
        guard run == runGeneration, let completedMessage else { return }
        handleTurnCompleted(completedMessage, in: turnConversationID, run: run)
    }

    /// DeepSeek 等模型的原生工具格式；正常回答里不会出现 DSML。
    static func looksLikeToolMarkup(_ text: String) -> Bool {
        text.lowercased().contains("dsml")
    }

    /// 只把明确的「tools/function 不支持」当能力问题；上下文过长之类不误判。
    static func isToolUnsupported(_ error: LlmException) -> Bool {
        guard error.statusCode == 400 || error.statusCode == 422 else { return false }
        let message = error.message.lowercased()
        return message.contains("tool") || message.contains("function")
    }

    /// 这条消息要不要真的联网。明显寒暄本地就挡掉；拿不准问模型；
    /// 判断本身失败就当要搜——宁可多搜，不可漏搜。
    private func needsSearch(_ text: String, turnConversationID: UUID) async -> Bool {
        if SearchIntent.isObviouslySmallTalk(text) { return false }
        do {
            return try await shouldSearch(text, turnConversationID)
        } catch {
            return true
        }
    }

    /// 停止生成。已经收到的部分照实留下，标一下是被停的。
    func stop() {
        clearFollowUpSuggestions()
        pendingTurn = nil
        isSearching = false
        linkFetchSummary = nil
        questionBroker.cancel()
        runtime.cancelAgent()
        inFlight?.cancel()
    }

    /// 离开当前轮：取消整轮发送，旧任务迟到的收尾因世代过期而作废。
    private func abortTurn() {
        runGeneration += 1
        activeSkill = nil
        clearFollowUpSuggestions()
        pendingTurn = nil
        queuedCompactionTask?.cancel()
        queuedCompactionTask = nil
        isQueuedCompactionScheduled = false
        manualCompactionTask?.cancel()
        manualCompactionTask = nil
        activeCompactionToken = nil
        isCompacting = false
        hasPendingCompaction = false
        pendingCompactionInstruction = nil
        pendingCompactionConversationID = nil
        compactionStatusText = nil
        linkFetchSummary = nil
        isSending = false
        isSearching = false
        questionBroker.cancel()
        runtime.cancelAgent()
        inFlight?.cancel()
        beginStreaming()
        liveSubagents.reset()
    }

    /// 锁屏 / 退到后台：停掉在跑的请求，按「被中断」收尾，不弹网络错误；
    /// 回到前台时自动重发被中断的那一轮。
    func setAppActive(_ active: Bool) {
        isAppActive = active
        guard !active else {
            resumeIfNeeded()
            return
        }
        interruptedForBackground = true
        questionBroker.cancel()
        runtime.cancelAgent()
        inFlight?.cancel()
    }

    private func resumeIfNeeded() {
        guard
            ChatInterruption.shouldResume(
                isActive: isAppActive,
                isSending: isSending,
                hasPendingTurn: pendingTurn != nil
            ),
            let turn = pendingTurn
        else { return }

        pendingTurn = nil
        _Concurrency.Task { await self.startSend(
            rawQuestion: turn.text,
            attachments: turn.attachments,
            searchEnabled: turn.searchEnabled,
            recordUserMessage: false,
            skill: nil,
            skillBlockOverride: turn.skillBlock,
            skillBadgeOverride: turn.skillBadge
        ) }
    }

    /// 收流：正文增量拼成答案，思考增量单独走，收完写一条助手消息。
    /// 若遇上下文窗口溢出，强制压缩一次并重发本轮，最多重试 2 次，仍失败走原错误展示。
    /// 返回正常完成（非手动停止、非失败）落库的助手消息；其余路径返回 nil。
    private func receive(
        history: [LlmMessage],
        question: String,
        images: [LlmImage],
        includesSearchResults: Bool,
        run: Int,
        turnConversationID: UUID,
        currentUserMessageID: UUID? = nil,
        clearStreamingStateOnExit: Bool = true
    ) async -> KimiChatMessage? {
        defer {
            if clearStreamingStateOnExit { clearStreamingState(run: run) }
        }
        guard !interruptedForBackground else { return nil }
        var currentHistory = history
        var currentQuestion = question
        var overflowRetries = 0
        var lastSentSignature: String?
        var lastOverflowError: Error?

        while true {
            let signature = Self.payloadSignature(question: currentQuestion, history: currentHistory)
            if overflowRetries > 0, signature == lastSentSignature {
                // 极短 payload 缩减后仍逐字节相同：不原样重发，提前终止走错误展示。
                pendingTurn = nil
                let fallback = LlmException("chat", "context length exceeded", statusCode: 413)
                recordFailure(ErrorText.reason(lastOverflowError ?? fallback), in: turnConversationID)
                return nil
            }
            lastSentSignature = signature
            if overflowRetries > 0 {
                // 重试前清掉上一次失败尝试可能留下的半截草稿，避免混进新回答。
                beginStreaming()
            }
            do {
                let events = try await stream(
                    currentQuestion,
                    currentHistory,
                    turnConversationID,
                    images,
                    includesSearchResults
                )
                try await consume(events)
                guard run == runGeneration else { return nil }
                return commitAnswer(in: turnConversationID)
            } catch {
                guard run == runGeneration else { return nil }
                let interrupted = ChatInterruption.shouldKeepPartial(
                    error: error,
                    taskCancelled: _Concurrency.Task.isCancelled,
                    interruptedForBackground: interruptedForBackground
                )
                if interrupted {
                    // 后台中断不留半截，回前台自动重发；用户主动停止才留。
                    if !interruptedForBackground { finishPartial(in: turnConversationID) }
                    return nil
                }
                if ContextCompactor.isContextOverflowError(error), overflowRetries < Self.maxOverflowRetries {
                    overflowRetries += 1
                    lastOverflowError = error
                    // 仅在还有未覆盖增量（排除本轮 user）或尚无摘要时压缩；压缩失败或跳过都要继续缩减尾部预算。
                    _ = await performCompaction(
                        in: turnConversationID,
                        customInstruction: nil,
                        trigger: .overflow,
                        expectedRun: run,
                        excludingMessageID: currentUserMessageID
                    )
                    guard run == runGeneration, !_Concurrency.Task.isCancelled, !interruptedForBackground else { return nil }
                    let multiplier: Double = overflowRetries == 1 ? 0.5 : 0.25
                    currentHistory = assembleHistoryForCurrentTurn(
                        turnConversationID: turnConversationID,
                        droppingTrailingUser: true,
                        budgetMultiplier: multiplier
                    )
                    // question 超大时也按模型窗口比例截断，保证每轮重试请求体积实际下降。
                    let questionCap = max(256, Int(Double(currentContextLimit()) * (overflowRetries == 1 ? 0.35 : 0.2)))
                    if ContextBudget.estimateTokens(currentQuestion) > questionCap {
                        currentQuestion = ContextCompactor.truncateToTokenBudget(currentQuestion, maxTokens: questionCap)
                    }
                    continue
                }
                pendingTurn = nil
                recordFailure(ErrorText.reason(error), in: turnConversationID)
                return nil
            }
        }
    }

    /// 子代理模式：过程照常走实时卡；主回答最终段经 `StreamTextBuffer` 流式渲染，
    /// 落库始终以 `loop.run` 返回的最终文本为准（只写一次，绝不与流式草稿重复拼接）。
    /// 溢出时复用 C1 滚动压缩并重试（最多 `maxOverflowRetries` 次），手动停止保留已流出部分并标 `wasStopped`。
    /// 返回正常完成落库的助手消息；手动停止、失败、取消或世代过期返回 nil。
    private func receiveAgent(
        history: [LlmMessage],
        question: String,
        images: [LlmImage],
        includesSearchResults: Bool,
        run: Int,
        turnConversationID: UUID,
        currentUserMessageID: UUID? = nil
    ) async -> KimiChatMessage? {
        defer { clearStreamingState(run: run) }
        guard !interruptedForBackground else { return nil }
        var currentHistory = history
        var currentQuestion = question
        var overflowRetries = 0
        var lastSentSignature: String?
        var lastOverflowError: Error?

        while true {
            if _Concurrency.Task.isCancelled || interruptedForBackground {
                return nil
            }
            let signature = Self.payloadSignature(question: currentQuestion, history: currentHistory)
            if overflowRetries > 0, signature == lastSentSignature {
                // 不原样重发逐字节相同的 payload，走错误收尾。
                pendingTurn = nil
                let fallback = LlmException("chat", "context length exceeded", statusCode: 413)
                recordFailure(ErrorText.reason(lastOverflowError ?? fallback), in: turnConversationID)
                return nil
            }
            lastSentSignature = signature
            // 每次尝试开启新的子代理实时世代，重试前清掉上一次失败尝试遗留的半截正文草稿。
            let liveGeneration = liveSubagents.beginTurn()
            if overflowRetries > 0 {
                resetAgentMainStream(run: run)
            }
            let callbacks = AgentRunCallbacks(
                onEvent: { [weak self] event in
                    self?.ingestAgent(event)
                },
                onLive: { [weak self] event in
                    self?.liveSubagents.ingest(event, generation: liveGeneration)
                },
                onMainTextDelta: { [weak self] delta in
                    self?.ingestAgentMainTextDelta(delta, run: run)
                },
                onMainStreamReset: { [weak self] in
                    self?.resetAgentMainStream(run: run)
                }
            )
            do {
                let result: AgentRunResult
                if let agentRunner {
                    result = try await agentRunner(
                        currentQuestion,
                        currentHistory,
                        turnConversationID,
                        images,
                        includesSearchResults,
                        callbacks
                    )
                } else {
                    result = try await runtime.runAgent(
                        question: currentQuestion,
                        conversation: currentHistory,
                        sessionID: turnConversationID,
                        images: images,
                        includesSearchResults: includesSearchResults,
                        questionBroker: questionBroker,
                        onEvent: callbacks.onEvent,
                        onLive: callbacks.onLive,
                        onMainTextDelta: callbacks.onMainTextDelta,
                        onMainStreamReset: callbacks.onMainStreamReset
                    )
                }
                guard run == runGeneration else { return nil }
                if _Concurrency.Task.isCancelled {
                    if !interruptedForBackground { finishPartialAgent(in: turnConversationID) }
                    return nil
                }
                if Self.looksLikeToolMarkup(result.reply) {
                    setAgentEnabled(false)
                    recordFailure(
                        "当前模型返回了无法解析的工具调用格式，已自动关闭子代理并切回普通对话。",
                        in: turnConversationID
                    )
                    beginStreaming()
                    return await receive(
                        history: history,
                        question: question,
                        images: images,
                        includesSearchResults: includesSearchResults,
                        run: run,
                        turnConversationID: turnConversationID,
                        currentUserMessageID: currentUserMessageID,
                        clearStreamingStateOnExit: false
                    )
                }
                return commitAgentAnswer(result, in: turnConversationID)
            } catch let error as LlmException where Self.isToolUnsupported(error) {
                guard run == runGeneration else { return nil }
                setAgentEnabled(false)
                recordFailure("当前模型不支持子代理，已自动切回普通对话。", in: turnConversationID)
                beginStreaming()
                return await receive(
                    history: history,
                    question: question,
                    images: images,
                    includesSearchResults: includesSearchResults,
                    run: run,
                    turnConversationID: turnConversationID,
                    currentUserMessageID: currentUserMessageID,
                    clearStreamingStateOnExit: false
                )
            } catch is CancellationError {
                guard run == runGeneration else { return nil }
                if !interruptedForBackground {
                    finishPartialAgent(in: turnConversationID)
                }
                return nil
            } catch {
                guard run == runGeneration else { return nil }
                let interrupted = ChatInterruption.shouldKeepPartial(
                    error: error,
                    taskCancelled: _Concurrency.Task.isCancelled,
                    interruptedForBackground: interruptedForBackground
                )
                if interrupted {
                    if !interruptedForBackground {
                        finishPartialAgent(in: turnConversationID)
                    }
                    return nil
                }
                if ContextCompactor.isContextOverflowError(error), overflowRetries < Self.maxOverflowRetries {
                    overflowRetries += 1
                    lastOverflowError = error
                    _ = await performCompaction(
                        in: turnConversationID,
                        customInstruction: nil,
                        trigger: .overflow,
                        expectedRun: run,
                        excludingMessageID: currentUserMessageID
                    )
                    guard run == runGeneration, !_Concurrency.Task.isCancelled, !interruptedForBackground else {
                        return nil
                    }
                    let multiplier: Double = overflowRetries == 1 ? 0.5 : 0.25
                    currentHistory = assembleHistoryForCurrentTurn(
                        turnConversationID: turnConversationID,
                        droppingTrailingUser: true,
                        budgetMultiplier: multiplier
                    )
                    let questionCap = max(256, Int(Double(currentContextLimit()) * (overflowRetries == 1 ? 0.35 : 0.2)))
                    if ContextBudget.estimateTokens(currentQuestion) > questionCap {
                        currentQuestion = ContextCompactor.truncateToTokenBudget(currentQuestion, maxTokens: questionCap)
                    }
                    continue
                }
                pendingTurn = nil
                recordFailure(ErrorText.reason(error), in: turnConversationID)
                return nil
            }
        }
    }

    /// 子代理主回答正文增量：只进 `streamBuffer` 更新临时 UI 显示，不直接写库。
    private func ingestAgentMainTextDelta(_ delta: String, run: Int) {
        guard run == runGeneration, isSending, !delta.isEmpty else { return }
        if firstTextAt == nil { firstTextAt = Date() }
        streamBuffer.append(text: delta)
        publishStreamingIfDue()
    }

    /// 清掉当前主回答流式草稿（中间工具步前文本或失败重试草稿），不影响子代理卡片与进度事件。
    private func resetAgentMainStream(run: Int) {
        guard run == runGeneration else { return }
        flushTask?.cancel()
        flushTask = nil
        streamBuffer.reset()
        streamingText = ""
    }

    private func ingestAgent(_ event: AgentProgressEvent) {
        agentProgress.append(event)
    }

    @discardableResult
    private func commitAgentAnswer(_ result: AgentRunResult, in turnConversationID: UUID) -> KimiChatMessage {
        pendingTurn = nil
        let runs = result.subagents.enumerated().map { index, run in
            let agentID = index < result.subagentAgentIDs.count ? result.subagentAgentIDs[index] : nil
            let trace = agentID.flatMap { liveSubagents.snapshotForAgent(id: $0) }
            return SubAgentRun(
                id: run.id,
                task: run.task,
                status: run.status,
                output: run.output,
                rounds: run.rounds,
                tools: run.tools,
                name: run.name,
                avatar: run.avatar,
                trace: trace
            )
        }
        let answer = result.reply.trimmingCharacters(in: .whitespacesAndNewlines)
        return record(
            role: .assistant,
            content: answer.isEmpty ? "（模型没返回内容）" : answer,
            subagentSnapshot: SubAgentSnapshotCodec.encode(runs),
            in: turnConversationID
        )
    }

    /// 用户手动停止子代理模式：已流出的部分正文保留并标 `wasStopped`（不拼「（已停止）」）；
    /// 还没流出任何正文时沿用原「已停止生成。」提示，且绝不设置 pendingTurn 触发自动重发。
    private func finishPartialAgent(in turnConversationID: UUID) {
        pendingTurn = nil
        flushStreaming()
        let partial = streamingText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !partial.isEmpty else {
            record(role: .assistant, content: "已停止生成。", wasStopped: true, in: turnConversationID)
            return
        }
        let states = liveSubagents.states
        let runs: [SubAgentRun] = states.keys.sorted().compactMap { key in
            guard let state = states[key] else { return nil }
            let status: String
            switch state.phase {
            case .success: status = "success"
            case .stopped, .running: status = "stopped"
            case .failed: status = "failed"
            }
            return SubAgentRun(
                task: state.task,
                status: status,
                output: state.output,
                rounds: state.rounds,
                tools: state.tools,
                name: state.name,
                avatar: state.avatar,
                trace: state.snapshot()
            )
        }
        record(
            role: .assistant,
            content: partial,
            reasoning: streamingReasoning,
            reasoningSeconds: measuredReasoningSeconds(),
            subagentSnapshot: SubAgentSnapshotCodec.encode(runs),
            wasStopped: true,
            in: turnConversationID
        )
    }

    /// 边收边填。被取消时抛出去，交给上面按「已停止」收尾。
    private func consume(_ stream: AsyncThrowingStream<LlmStreamEvent, Error>) async throws {
        for try await event in stream {
            if _Concurrency.Task.isCancelled { throw CancellationError() }
            ingest(event)
        }
        // 取消时 AsyncThrowingStream 的迭代器会正常结束；补一次检查，
        // 否则停止会被当成正常收完，半截回答拿不到「已停止」。
        if _Concurrency.Task.isCancelled { throw CancellationError() }
    }

    private func ingest(_ event: LlmStreamEvent) {
        switch event {
        case .textDelta(let delta):
            if firstTextAt == nil { firstTextAt = Date() }
            streamBuffer.append(text: delta)
        case .reasoningDelta(let delta):
            streamBuffer.append(reasoning: delta)
        case .done:
            return
        }
        publishStreamingIfDue()
    }

    /// 到点才把缓冲里的最新全文写给界面；没到点就挂一个一次性的唤醒任务。
    private func publishStreamingIfDue() {
        let now = Date.timeIntervalSinceReferenceDate
        if streamBuffer.publishIfDue(at: now) {
            writePublishedStreaming()
        }
        scheduleFlush(after: streamBuffer.publishDelay(at: now))
    }

    private func scheduleFlush(after delay: TimeInterval?) {
        guard flushTask == nil, let delay else { return }
        flushTask = _Concurrency.Task { [weak self] in
            let milliseconds = Int((delay * 1000).rounded())
            try? await _Concurrency.Task.sleep(for: .milliseconds(milliseconds))
            guard !_Concurrency.Task.isCancelled, let self else { return }
            self.flushTask = nil
            let now = Date.timeIntervalSinceReferenceDate
            if self.streamBuffer.flush(at: now) {
                self.writePublishedStreaming()
            }
        }
    }

    private func writePublishedStreaming() {
        streamingText = streamBuffer.publishedText
        streamingReasoning = streamBuffer.publishedReasoning
    }

    /// 收尾前把缓冲里最后一个还没到发布时间的增量也写出去，落库内容才完整。
    private func flushStreaming() {
        let now = Date.timeIntervalSinceReferenceDate
        if streamBuffer.flush(at: now) {
            writePublishedStreaming()
        }
    }

    /// 开始新一轮：清掉上一轮可能还在排队的发布任务和残留文本。
    private func beginStreaming() {
        flushTask?.cancel()
        flushTask = nil
        streamBuffer.reset()
        streamingText = ""
        streamingReasoning = ""
        agentProgress = []
        streamStartedAt = Date()
        firstTextAt = nil
    }

    private func measuredReasoningSeconds() -> Int {
        guard let streamStartedAt else { return 0 }
        return ReasoningDuration.seconds(
            start: streamStartedAt,
            firstText: firstTextAt,
            end: Date()
        )
    }

    private func clearStreamingState(run: Int) {
        guard run == runGeneration else { return }
        isSending = false
        isSearching = false
        linkFetchSummary = nil
        if !isCompacting, !hasPendingCompaction {
            compactionStatusText = nil
        }
        beginStreaming()
        // 后台中断时请求刚结束、前台可能已经恢复；让出一次 runloop 再决定是否重发。
        if pendingTurn != nil {
            _Concurrency.Task { [weak self] in
                await _Concurrency.Task.yield()
                guard let self, run == self.runGeneration else { return }
                self.resumeIfNeeded()
            }
        } else {
            runQueuedCompactionIfNeeded()
        }
    }

    /// 流正常收完：落一条助手消息。空回复也如实说，不留一条看不出所以然的气泡。
    @discardableResult
    private func commitAnswer(in turnConversationID: UUID) -> KimiChatMessage {
        pendingTurn = nil
        flushStreaming()
        let answer = streamingText.trimmingCharacters(in: .whitespacesAndNewlines)
        return record(
            role: .assistant,
            content: answer.isEmpty ? "（模型没返回内容）" : answer,
            reasoning: streamingReasoning,
            reasoningSeconds: measuredReasoningSeconds(),
            in: turnConversationID
        )
    }

    /// 被中止（用户主动停止）：收到多少留多少；停止状态写在 `wasStopped`，不再拼进正文喂回模型。
    private func finishPartial(in turnConversationID: UUID) {
        pendingTurn = nil
        flushStreaming()
        let partial = streamingText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !partial.isEmpty else {
            record(role: .assistant, content: "已停止生成。", wasStopped: true, in: turnConversationID)
            return
        }
        record(
            role: .assistant,
            content: partial,
            reasoning: streamingReasoning,
            reasoningSeconds: measuredReasoningSeconds(),
            wasStopped: true,
            in: turnConversationID
        )
    }

    /// 当前会话交给模型的历史：按 token 预算组装（有摘要走首条钉住 + 摘要接棒 + 未覆盖尾部），不再硬切 6 条。
    func recentTurns(droppingTrailingUser: Bool = false) -> [LlmMessage] {
        var turns = storedMessages(in: conversationID).filter { $0.role != .failure }
        if droppingTrailingUser, turns.last?.role == .user { turns.removeLast() }
        let summary = ContextCompactor.latestSummary(for: conversationID, in: modelContext) ?? contextSummary
        return ContextCompactor.assembleHistory(
            messages: turns,
            summary: summary,
            contextLimit: currentContextLimit(),
            supportsVision: currentSupportsVision()
        )
    }

    // MARK: - 滚动上下文整理

    /// 手动触发「整理上下文」；若正在生成或已在整理，则预约到本轮结束/停止/当前整理后自动执行。
    func compactContext(instruction: String? = nil) async {
        let targetID = conversationID
        if isSending || isCompacting {
            hasPendingCompaction = true
            pendingCompactionConversationID = targetID
            // 后续空指令不覆盖已记录的侧重（Minor 4）。
            if let instruction { pendingCompactionInstruction = instruction }
            compactionStatusText = "已预约整理上下文"
            return
        }
        hasPendingCompaction = false
        pendingCompactionInstruction = nil
        pendingCompactionConversationID = nil
        let expectedRun = runGeneration
        let task = _Concurrency.Task { [weak self] () -> Bool in
            guard let self else { return false }
            return await self.performCompaction(
                in: targetID,
                customInstruction: instruction,
                trigger: .manual,
                expectedRun: expectedRun
            )
        }
        manualCompactionTask = task
        _ = await task.value
        if runGeneration == expectedRun { manualCompactionTask = nil }
    }

    private func runQueuedCompactionIfNeeded() {
        guard hasPendingCompaction, !isSending, !isCompacting else { return }
        // 仅执行属于当前会话的预约；会话不匹配直接清理，绝不在别的会话上压缩或重新种入预约。
        guard let targetID = pendingCompactionConversationID, targetID == conversationID else {
            hasPendingCompaction = false
            pendingCompactionInstruction = nil
            pendingCompactionConversationID = nil
            compactionStatusText = nil
            return
        }
        let instruction = pendingCompactionInstruction
        let expectedRun = runGeneration
        hasPendingCompaction = false
        pendingCompactionInstruction = nil
        pendingCompactionConversationID = nil

        queuedCompactionTask?.cancel()
        isQueuedCompactionScheduled = true
        queuedCompactionTask = _Concurrency.Task { [weak self] in
            guard let self else { return }
            defer { self.isQueuedCompactionScheduled = false }
            guard targetID == self.conversationID, expectedRun == self.runGeneration else { return }
            _ = await self.performCompaction(
                in: targetID,
                customInstruction: instruction,
                trigger: .manual,
                expectedRun: expectedRun
            )
        }
    }

    private func currentContextLimit() -> Int {
        if let provided = contextLimitProvider?(), provided > 0 { return provided }
        return ContextBudget.limit(for: selectedModelProvider?() ?? ChatLlmConfig.selectedModel)
    }

    private func currentSupportsVision() -> Bool {
        (selectedModelProvider?() ?? ChatLlmConfig.selectedModel).acceptsImages
    }

    private func recordAutoCompactionOutcome(success: Bool) {
        if success {
            autoCompactionFailureCount = 0
            nextAutoCompactionRetryAt = nil
        } else {
            // 连续失败指数退避：2 分钟、4 分钟，封顶 5 分钟；手动压缩与溢出恢复不受冷却限制。
            autoCompactionFailureCount += 1
            let seconds = min(300, 120 * (1 << min(autoCompactionFailureCount - 1, 3)))
            nextAutoCompactionRetryAt = nowProvider().addingTimeInterval(TimeInterval(seconds))
        }
    }

    /// 生成并落库一份滚动摘要（返回是否成功生成并保存了新摘要）。只更新 `ChatContextSummary`，绝不删除 `KimiChatMessage`。
    /// 同一时间只跑一个压缩（MainActor 上原子 check-and-set `isCompacting`）；归属用 token 标识，切会话后迟到结果不写状态。
    private func performCompaction(
        in targetConversationID: UUID,
        customInstruction: String?,
        trigger: CompactionTrigger,
        expectedRun: Int,
        excludingMessageID: UUID? = nil
    ) async -> Bool {
        guard !isCompacting, expectedRun == runGeneration, !_Concurrency.Task.isCancelled else { return false }
        let myToken = UUID()
        activeCompactionToken = myToken
        isCompacting = true
        if conversationID == targetConversationID {
            compactionStatusText = "整理上下文…"
        }
        defer {
            // 只有持有同一 token 的收尾才允许改 isCompacting/状态文案；abortTurn 作废后不能碰新一轮的状态。
            if activeCompactionToken == myToken {
                isCompacting = false
                activeCompactionToken = nil
                let queueIsCurrent = hasPendingCompaction && pendingCompactionConversationID == conversationID
                if !queueIsCurrent {
                    hasPendingCompaction = false
                    pendingCompactionInstruction = nil
                    pendingCompactionConversationID = nil
                    compactionStatusText = nil
                } else if isSending {
                    compactionStatusText = "已预约整理上下文"
                } else {
                    compactionStatusText = nil
                    runQueuedCompactionIfNeeded()
                }
            }
        }

        let allNonFailure = storedMessages(in: targetConversationID).filter { $0.role != .failure }
        let nonFailure = excludingMessageID.map { excluded in
            allNonFailure.filter { $0.id != excluded }
        } ?? allNonFailure
        guard !nonFailure.isEmpty else { return false }

        let existingSummary = ContextCompactor.latestSummary(for: targetConversationID, in: modelContext)
        let uncovered = existingSummary.map { summary in
            nonFailure.filter { !ContextCompactor.isCovered($0, by: summary) }
        } ?? nonFailure

        let candidates: [KimiChatMessage]
        switch trigger {
        case .automaticPreSend:
            // 自动压缩只压增量未覆盖部分，绝不因 uncovered 为空就全量重压。
            guard !uncovered.isEmpty else { return false }
            candidates = uncovered
        case .manual:
            candidates = uncovered.isEmpty ? nonFailure : uncovered
        case .overflow:
            if !uncovered.isEmpty {
                candidates = uncovered
            } else if existingSummary == nil {
                candidates = nonFailure
            } else {
                // 水位后无新增（已有摘要覆盖）：不再对全量 nonFailure 反复重压缩，交给调用方缩减尾部预算。
                return false
            }
        }

        let inputCap = max(512, Int(Double(currentContextLimit()) * 0.6))
        // 连续前缀水位：只把真正装进摘要 prompt 的最早连续前缀标为已覆盖，未装入的中后段保持未覆盖留给后续增量。
        let prefix = ContextCompactor.compactionPrefixCandidates(
            candidates: candidates,
            priorSummary: existingSummary?.summaryText,
            maxInputTokens: inputCap
        )
        guard !prefix.isEmpty else { return false }
        let request = ContextCompactor.compactionRequest(
            messages: prefix,
            priorSummary: existingSummary?.summaryText,
            customInstruction: customInstruction,
            maxInputTokens: inputCap
        )

        let runner = compactionRunner
        let systemPrompt = request.system
        let userPrompt = request.prompt
        do {
            let rawSummary = try await Self.runSummaryCancellable {
                try await runner(systemPrompt, userPrompt, targetConversationID)
            }
            let summaryText = rawSummary.trimmingCharacters(in: .whitespacesAndNewlines)
            let stillValid = activeCompactionToken == myToken
                && runGeneration == expectedRun
                && !_Concurrency.Task.isCancelled
                && !interruptedForBackground
            guard stillValid, !summaryText.isEmpty else {
                if trigger == .manual, activeCompactionToken == myToken, summaryText.isEmpty,
                   !_Concurrency.Task.isCancelled, !interruptedForBackground {
                    recordFailure("整理上下文未完成：模型返回了空摘要，原有摘要与原文已保留。", in: targetConversationID)
                }
                return false
            }

            let contextLimit = currentContextLimit()
            // 覆盖集合 = 本次真正进 prompt 的前缀 ∪ 上一版摘要已覆盖的消息（priorSummary 已滚动接棒进本次摘要）。
            // 合并后水位单调不退、老已覆盖消息不会掉回未覆盖；未被覆盖也不在 prefix 的消息（含同毫秒并列）保持未覆盖。
            let prevCoveredIDs: [String]
            let prevThroughDate: Date?
            if let existingSummary {
                prevCoveredIDs = nonFailure
                    .filter { ContextCompactor.isCovered($0, by: existingSummary) }
                    .map { $0.id.uuidString }
                prevThroughDate = existingSummary.summarizedThroughDate
            } else {
                prevCoveredIDs = []
                prevThroughDate = nil
            }
            let throughDate = max(prefix.map(\.createdAt).max() ?? request.throughDate, prevThroughDate ?? .distantPast)
            let mergedIDs = Array(Set(prefix.map { $0.id.uuidString } + prevCoveredIDs))
            let saved = ContextCompactor.upsertSummary(
                for: targetConversationID,
                summaryText: summaryText,
                summarizedThroughDate: throughDate,
                tokensBefore: request.tokensBefore,
                tokensAfter: 0,
                summarizedIDs: mergedIDs,
                in: modelContext
            )
            // tokensAfter 按摘要+接棒前缀+钉住首条+保留尾部组装后的实际 token 估算（含重发图片当量）。
            let assembled = ContextCompactor.assembleHistory(
                messages: allNonFailure,
                summary: saved,
                contextLimit: contextLimit
            )
            saved.tokensAfter = assembled.reduce(0) {
                $0 + ContextBudget.estimateTokens($1.content) + ContextBudget.perMessageOverhead
                    + $1.images.count * ContextCompactor.imageTokenCost
            }
            saved.updatedAt = Date()
            try? modelContext.save()
            if conversationID == targetConversationID {
                contextSummary = saved
            }
            return true
        } catch {
            let canNotify = activeCompactionToken == myToken
                && !_Concurrency.Task.isCancelled
                && !interruptedForBackground
            // 手动触发失败给 store 现有失败横幅（可关闭、不进模型上下文），自动与溢出失败静默降级。
            if trigger == .manual, canNotify {
                let reason = (error as? LocalizedError)?.errorDescription ?? ErrorText.reason(error)
                recordFailure("整理上下文未完成（\(reason)），原有摘要与对话原文已保留，可稍后重试。", in: targetConversationID)
            }
            return false
        }
    }

    private static func payloadSignature(question: String, history: [LlmMessage]) -> String {
        var parts = [question]
        for item in history {
            parts.append("\(item.role):\(item.content):\(item.images.count)")
        }
        return parts.joined(separator: "\u{1F}")
    }

    /// 用可取消的外层等待包裹摘要 runner：即使测试 gate 或底层任务不响应取消，`stop()`/切后台也能立刻返回，
    /// 迟到的结果因 continuation 已结算而被丢弃，绝不落库。内部同时对子 task 发 cancel 让合作型网络请求尽快释放。
    private nonisolated static func runSummaryCancellable(
        _ body: @escaping @MainActor () async throws -> String
    ) async throws -> String {
        let box = SummaryRaceBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
                let child = _Concurrency.Task { @MainActor in
                    do {
                        let value = try await body()
                        box.resume(with: .success(value))
                    } catch {
                        box.resume(with: .failure(error))
                    }
                }
                box.attach(continuation: continuation, task: child)
                if _Concurrency.Task.isCancelled {
                    box.cancel()
                }
            }
        } onCancel: {
            box.cancel()
        }
    }

    private func storedMessages(in targetConversationID: UUID) -> [KimiChatMessage] {
        let predicate = #Predicate<KimiChatMessage> { $0.conversationID == targetConversationID }
        let descriptor = FetchDescriptor<KimiChatMessage>(
            predicate: predicate,
            sortBy: [SortDescriptor(\.createdAt)]
        )
        // 与 reload() 一致只取 .chat scope（老消息 scope 为 nil 按 .chat 处理），教练 scope 不进模型上下文与摘要。
        return ((try? modelContext.fetch(descriptor)) ?? []).filter { ($0.scope ?? .chat) == .chat }
    }

    private func assembleHistoryForCurrentTurn(
        turnConversationID: UUID,
        droppingTrailingUser: Bool,
        budgetMultiplier: Double = 1.0
    ) -> [LlmMessage] {
        var turns = storedMessages(in: turnConversationID).filter { $0.role != .failure }
        if droppingTrailingUser, turns.last?.role == .user { turns.removeLast() }
        let summary = ContextCompactor.latestSummary(for: turnConversationID, in: modelContext)
        return ContextCompactor.assembleHistory(
            messages: turns,
            summary: summary,
            contextLimit: currentContextLimit(),
            budgetMultiplier: budgetMultiplier,
            supportsVision: currentSupportsVision()
        )
    }

    @discardableResult
    private func record(
        role: ChatRole,
        content: String,
        reasoning: String = "",
        reasoningSeconds: Int = 0,
        attachments: [PendingAttachment] = [],
        searchHits: [SearchHit] = [],
        subagentSnapshot: String = "",
        wasStopped: Bool = false,
        skillBadge: String? = nil,
        in turnConversationID: UUID? = nil
    ) -> KimiChatMessage {
        let target = turnConversationID ?? conversationID
        let message = KimiChatMessage(
            role: role,
            content: content,
            reasoning: reasoning,
            reasoningSeconds: reasoningSeconds,
            searchSnapshot: SearchSnapshotCodec.encode(searchHits),
            subagentSnapshot: subagentSnapshot,
            conversationID: target,
            scope: .chat,
            wasStopped: wasStopped,
            skillBadge: skillBadge
        )
        modelContext.insert(message)
        if !attachments.isEmpty {
            AttachmentStore.persist(attachments, on: message, in: modelContext)
        }
        try? modelContext.save()
        if target == conversationID {
            messages.append(message)
        }
        allMessages.append(message)
        conversations = ConversationLog.summaries(
            from: allMessages,
            pinned: pinnedIDs,
            titles: customTitles,
            generatedTitles: generatedTitles
        )
        return message
    }

    /// 失败也作为一条系统侧消息落库，翻历史能看到；它不会进 `recentTurns`。
    private func recordFailure(_ reason: String, in turnConversationID: UUID? = nil) {
        record(role: .failure, content: reason, in: turnConversationID)
    }

    // MARK: - 链接正文自动预读

    /// 从用户原文提取最多 `limit` 个 http(s):// URL：按出现顺序去重，排除 `.png/.jpg/.jpeg/.gif/.webp` 图片直链。
    /// 普通寒暄不含 `http` 时第一行即返回，零正则开销。
    static func extractLinkURLs(from text: String, limit: Int = 2) -> [String] {
        guard limit > 0, !text.isEmpty else { return [] }
        guard text.range(of: "http", options: .caseInsensitive) != nil else { return [] }

        let pattern = #"https?://[^\s<>"'`，。；！？、【】「」『』]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }
        let nsText = text as NSString
        let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: nsText.length))

        var urls: [String] = []
        var seen = Set<String>()
        for match in matches {
            guard urls.count < limit else { break }
            guard match.range.location != NSNotFound else { continue }
            // 与 LinkDetector 一致：紧贴标识符/字母数字内的匹配（如 abchttps://...）不算独立链接。
            if match.range.location > 0 {
                let prev = nsText.substring(with: NSRange(location: match.range.location - 1, length: 1))
                if prev.rangeOfCharacter(from: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))) != nil {
                    continue
                }
            }
            let raw = nsText.substring(with: match.range)
            let cleaned = cleanExtractedURL(raw)
            guard !cleaned.isEmpty, !seen.contains(cleaned) else { continue }

            guard let components = URLComponents(string: cleaned),
                  let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  let host = components.host, !host.isEmpty else { continue }

            let ext = (components.path as NSString).pathExtension.lowercased()
            if ["png", "jpg", "jpeg", "gif", "webp"].contains(ext) { continue }

            seen.insert(cleaned)
            urls.append(cleaned)
        }
        return urls
    }

    private static func cleanExtractedURL(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let trailing: Set<Character> = Set(".,;:!?，。；：！？、\"'”’》）".map { $0 })
        while let last = s.last {
            if trailing.contains(last) {
                s.removeLast()
            } else if last == ")", s.filter({ $0 == ")" }).count > s.filter({ $0 == "(" }).count {
                s.removeLast()
            } else if last == "]", s.filter({ $0 == "]" }).count > s.filter({ $0 == "[" }).count {
                s.removeLast()
            } else {
                break
            }
        }
        return s
    }

    /// 并发抓取若干链接正文，失败的单个 URL 返回 nil 跳过，结果保持原 URL 顺序。
    nonisolated private static func fetchLinkPages(
        urls: [String],
        reader: any WebPageFetching
    ) async -> [FetchedPage] {
        guard !urls.isEmpty else { return [] }
        return await withTaskGroup(of: (Int, FetchedPage?).self, returning: [FetchedPage].self) { group in
            for (index, url) in urls.enumerated() {
                group.addTask {
                    do {
                        let page = try await reader.fetch(url: url, maxCharacters: 12_000)
                        return (index, page.fetchedPage)
                    } catch {
                        return (index, nil)
                    }
                }
            }
            var collected: [(Int, FetchedPage?)] = []
            collected.reserveCapacity(urls.count)
            for await item in group {
                collected.append(item)
            }
            return collected
                .sorted { $0.0 < $1.0 }
                .compactMap(\.1)
        }
    }

    /// 实际发给模型的 user 文本：用户原话 + 文本附件 + 搜索结果 + 抓回的正文。
    static func prompt(
        for text: String,
        attachments: [PendingAttachment],
        searchResults: [SearchHit] = [],
        pages: [FetchedPage] = []
    ) -> String {
        var blocks: [String] = []
        if !text.isEmpty { blocks.append(text) }
        var files: [String] = []
        for attachment in attachments {
            if case .textFile(_, let name, let body) = attachment {
                let safeName = ContextCompactor.escapingClosingTags(name).replacingOccurrences(of: "\"", with: "'")
                files.append("<file name=\"\(safeName)\">\n\(ContextCompactor.escapingClosingTags(body))\n</file>")
            }
        }
        if !files.isEmpty {
            blocks.append("<attachment_content>\n【附件内容】\n" + files.joined(separator: "\n\n") + "\n</attachment_content>")
        }
        if !searchResults.isEmpty {
            blocks.append(SearchPrompt.resultsBlock(searchResults))
        }
        if !pages.isEmpty {
            blocks.append(SearchPrompt.pagesBlock(pages))
        }
        if blocks.isEmpty {
            return attachments.contains(where: \.isImage) ? "请描述图片内容。" : "请阅读附件内容。"
        }
        return blocks.joined(separator: "\n\n")
    }
}

/// 保证 continuation 恰好结算一次，并持有底层子 task 句柄以便取消时同时通知合作型任务。
/// 子任务先于 attach 完成时暂存结果，attach 时立即交付真实结果而非误判取消。
private final class SummaryRaceBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String, Error>?
    private var task: _Concurrency.Task<Void, Never>?
    private var deliveredResult: Result<String, Error>?
    private var cancelledBeforeAttach = false

    func attach(continuation: CheckedContinuation<String, Error>, task: _Concurrency.Task<Void, Never>) {
        lock.lock()
        if let result = deliveredResult {
            lock.unlock()
            task.cancel()
            continuation.resume(with: result)
            return
        }
        if cancelledBeforeAttach {
            lock.unlock()
            task.cancel()
            continuation.resume(throwing: CancellationError())
            return
        }
        self.continuation = continuation
        self.task = task
        lock.unlock()
    }

    func resume(with result: Result<String, Error>) {
        lock.lock()
        guard deliveredResult == nil, !cancelledBeforeAttach else {
            lock.unlock()
            return
        }
        deliveredResult = result
        let cont = continuation
        continuation = nil
        task = nil
        lock.unlock()
        cont?.resume(with: result)
    }

    func cancel() {
        lock.lock()
        if deliveredResult != nil || cancelledBeforeAttach {
            lock.unlock()
            return
        }
        cancelledBeforeAttach = true
        let cont = continuation
        continuation = nil
        let running = task
        task = nil
        lock.unlock()
        running?.cancel()
        cont?.resume(throwing: CancellationError())
    }
}
