import Foundation
import SwiftData
import SwiftusCredentials
import SwiftusLLM
import Observation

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
    private var isCompacting = false
    private var pendingCompactionInstruction: String?
    private var hasPendingCompaction = false
    private static let maxOverflowRetries = 2
    /// 链接正文读取器；生产默认 WebPageReader，测试注入 fake reader 避免真实网络。
    private let webPageReader: any WebPageFetching

    private struct PendingTurn {
        let text: String
        let attachments: [PendingAttachment]
        let searchEnabled: Bool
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
        webPageReader: (any WebPageFetching)? = nil
    ) {
        self.modelContext = modelContext
        self.runtime = runtime
        self.conversationStore = conversationStore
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
        self.compactionRunner = compactionRunner ?? { system, prompt, sessionID in
            // 轻量非流式请求：走 askStream 但只聚合 textDelta 一次性返回，使用 lightRequestOptions 且不带 tools。
            let stream = try await runtime.askStream(
                question: prompt,
                conversation: [],
                sessionID: sessionID,
                images: [],
                includesSearchResults: false,
                system: system,
                options: ChatLlmConfig.lightRequestOptions
            )
            var text = ""
            for try await event in stream {
                if case .textDelta(let delta) = event { text += delta }
            }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        self.defaults = defaults
        self.isAgentEnabled = defaults.bool(forKey: Self.agentDefaultsKey)
        self.conversationID = conversationStore.current(in: defaults)
        self.questionBroker.onChange = { [weak self] question in
            self?.pendingAgentQuestion = question
        }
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
        ConversationSearch.results(for: query, in: allMessages, titles: customTitles)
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
            titles: customTitles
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

    private func apply(all: [KimiChatMessage]) {
        allMessages = all
        pinnedIDs = ConversationMetadataStore.pinnedIDs(in: defaults)
        customTitles = ConversationMetadataStore.titles(in: defaults)
        messages = ConversationLog.messages(all, in: conversationID)
        conversations = ConversationLog.summaries(
            from: all,
            pinned: pinnedIDs,
            titles: customTitles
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

    /// 发一句。流式接收：先建一条空的助手消息占位，增量往里填，收完落库。
    func send(
        _ question: String,
        attachments: [PendingAttachment] = [],
        searchEnabled: Bool = false,
        recordUserMessage: Bool = true
    ) async {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !attachments.isEmpty, !isSending else { return }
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
                run: run,
                turnConversationID: turnConversationID
            )
        }
        inFlight = task
        await task.value
        if run == runGeneration { inFlight = nil }
    }

    /// 一轮发送的完整流程。用户切走后 `run` 过期，每个 await 之后的
    /// 落库和界面改动都要先核对世代再执行。
    private func performSend(
        text: String,
        attachments: [PendingAttachment],
        searchEnabled: Bool,
        recordUserMessage: Bool,
        run: Int,
        turnConversationID: UUID
    ) async {
        // 发送前若达到上下文阈值，先尝试滚动摘要（失败不阻塞发送，降级用预算内历史继续发）。
        let contextLimit = ContextBudget.limit(for: ChatLlmConfig.selectedModel)
        let preTurns = storedMessages(in: turnConversationID).filter { $0.role != .failure }
        let priorSummary = ContextCompactor.latestSummary(for: turnConversationID, in: modelContext)
        if ContextCompactor.shouldCompact(messages: preTurns, summary: priorSummary, contextLimit: contextLimit) {
            await performCompaction(in: turnConversationID, customInstruction: nil)
            guard run == runGeneration else { return }
            if _Concurrency.Task.isCancelled || interruptedForBackground {
                clearStreamingState(run: run)
                return
            }
        }

        // 先把用户这句落在界面上：联网搜索可能要等一两秒，不能让它先显示「正在生成…」。
        // 摘要在上面已更新完，这里再重新组装预算内历史。
        let history = assembleHistoryForCurrentTurn(
            turnConversationID: turnConversationID,
            droppingTrailingUser: !recordUserMessage
        )
        let userMessage: KimiChatMessage
        if recordUserMessage {
            userMessage = record(
                role: .user,
                content: text,
                attachments: attachments,
                in: turnConversationID
            )
        } else if let existing = messages.last(where: { $0.role == .user }) {
            // 自动重发不重复落用户消息，接着原来那条继续。
            userMessage = existing
        } else {
            if run == runGeneration { isSending = false }
            return
        }
        guard run == runGeneration else { return }

        pendingTurn = PendingTurn(
            text: text,
            attachments: attachments,
            searchEnabled: searchEnabled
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

        let prompt = Self.prompt(
            for: text,
            attachments: attachments,
            searchResults: searchBundle.hits,
            pages: mergedPages
        )
        // 日期/时区 reminder 只在内存拼到末尾 user 正文前，不写库，也不动 system 与历史前缀缓存。
        let requestQuestion = ContextCompactor.attachingDateTimeReminder(to: prompt)
        let images = attachments.compactMap(\.llmImage)
        beginStreaming()

        if isAgentEnabled {
            await receiveAgent(
                history: history,
                question: requestQuestion,
                images: images,
                includesSearchResults: includesSearchResults,
                run: run,
                turnConversationID: turnConversationID
            )
        } else {
            await receive(
                history: history,
                question: requestQuestion,
                images: images,
                includesSearchResults: includesSearchResults,
                run: run,
                turnConversationID: turnConversationID
            )
        }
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
        pendingTurn = nil
        hasPendingCompaction = false
        pendingCompactionInstruction = nil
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
        _Concurrency.Task { await self.send(
            turn.text,
            attachments: turn.attachments,
            searchEnabled: turn.searchEnabled,
            recordUserMessage: false
        ) }
    }

    /// 收流：正文增量拼成答案，思考增量单独走，收完写一条助手消息。
    /// 若遇上下文窗口溢出，强制压缩一次并重发本轮，最多重试 2 次，仍失败走原错误展示。
    private func receive(
        history: [LlmMessage],
        question: String,
        images: [LlmImage],
        includesSearchResults: Bool,
        run: Int,
        turnConversationID: UUID
    ) async {
        defer { clearStreamingState(run: run) }
        guard !interruptedForBackground else { return }
        var currentHistory = history
        var overflowRetries = 0

        while true {
            if overflowRetries > 0 {
                // 重试前清掉上一次失败尝试可能留下的半截草稿，避免混进新回答。
                beginStreaming()
            }
            do {
                let events = try await stream(
                    question,
                    currentHistory,
                    turnConversationID,
                    images,
                    includesSearchResults
                )
                try await consume(events)
                guard run == runGeneration else { return }
                commitAnswer(in: turnConversationID)
                return
            } catch {
                guard run == runGeneration else { return }
                let interrupted = ChatInterruption.shouldKeepPartial(
                    error: error,
                    taskCancelled: _Concurrency.Task.isCancelled,
                    interruptedForBackground: interruptedForBackground
                )
                if interrupted {
                    // 后台中断不留半截，回前台自动重发；用户主动停止才留。
                    if !interruptedForBackground { finishPartial(in: turnConversationID) }
                    return
                }
                if ContextCompactor.isContextOverflowError(error), overflowRetries < Self.maxOverflowRetries {
                    overflowRetries += 1
                    await performCompaction(in: turnConversationID, customInstruction: nil)
                    guard run == runGeneration, !_Concurrency.Task.isCancelled else { return }
                    currentHistory = assembleHistoryForCurrentTurn(
                        turnConversationID: turnConversationID,
                        droppingTrailingUser: true
                    )
                    continue
                }
                pendingTurn = nil
                recordFailure(ErrorText.reason(error), in: turnConversationID)
                return
            }
        }
    }

    /// 子代理模式：没有逐字流式，先显示工作过程，最后一次性落最终回答。
    private func receiveAgent(
        history: [LlmMessage],
        question: String,
        images: [LlmImage],
        includesSearchResults: Bool,
        run: Int,
        turnConversationID: UUID
    ) async {
        defer { clearStreamingState(run: run) }
        guard !interruptedForBackground else { return }
        let liveGeneration = liveSubagents.beginTurn()
        do {
            let result = try await runtime.runAgent(
                question: question,
                conversation: history,
                sessionID: turnConversationID,
                images: images,
                includesSearchResults: includesSearchResults,
                questionBroker: questionBroker,
                onEvent: { [weak self] event in
                    self?.ingestAgent(event)
                },
                onLive: { [weak self] event in
                    self?.liveSubagents.ingest(event, generation: liveGeneration)
                }
            )
            guard run == runGeneration else { return }
            if Self.looksLikeToolMarkup(result.reply) {
                setAgentEnabled(false)
                recordFailure(
                    "当前模型返回了无法解析的工具调用格式，已自动关闭子代理并切回普通对话。",
                    in: turnConversationID
                )
                await receive(
                    history: history,
                    question: question,
                    images: images,
                    includesSearchResults: includesSearchResults,
                    run: run,
                    turnConversationID: turnConversationID
                )
                return
            }
            commitAgentAnswer(result, in: turnConversationID)
        } catch let error as LlmException where Self.isToolUnsupported(error) {
            guard run == runGeneration else { return }
            setAgentEnabled(false)
            recordFailure("当前模型不支持子代理，已自动切回普通对话。", in: turnConversationID)
            await receive(
                history: history,
                question: question,
                images: images,
                includesSearchResults: includesSearchResults,
                run: run,
                turnConversationID: turnConversationID
            )
        } catch is CancellationError {
            guard run == runGeneration else { return }
            if !interruptedForBackground {
                finishPartialAgent(in: turnConversationID)
            }
        } catch {
            guard run == runGeneration else { return }
            let interrupted = ChatInterruption.shouldKeepPartial(
                error: error,
                taskCancelled: _Concurrency.Task.isCancelled,
                interruptedForBackground: interruptedForBackground
            )
            if interrupted {
                if !interruptedForBackground {
                    finishPartialAgent(in: turnConversationID)
                }
            } else {
                pendingTurn = nil
                recordFailure(ErrorText.reason(error), in: turnConversationID)
            }
        }
    }

    private func ingestAgent(_ event: AgentProgressEvent) {
        agentProgress.append(event)
    }

    private func commitAgentAnswer(_ result: AgentRunResult, in turnConversationID: UUID) {
        pendingTurn = nil
        let runs = result.subagents.enumerated().map { index, run in
            SubAgentRun(
                id: run.id,
                task: run.task,
                status: run.status,
                output: run.output,
                rounds: run.rounds,
                tools: run.tools,
                name: run.name,
                avatar: run.avatar,
                trace: liveSubagents.states[index]?.snapshot()
            )
        }
        record(
            role: .assistant,
            content: result.reply.isEmpty ? "（模型没返回内容）" : result.reply,
            subagentSnapshot: SubAgentSnapshotCodec.encode(runs),
            in: turnConversationID
        )
    }

    private func finishPartialAgent(in turnConversationID: UUID) {
        pendingTurn = nil
        recordFailure("已停止生成。", in: turnConversationID)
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
        beginStreaming()
        // 后台中断时请求刚结束、前台可能已经恢复；让出一次 runloop 再决定是否重发。
        if pendingTurn != nil {
            _Concurrency.Task { [weak self] in
                await _Concurrency.Task.yield()
                self?.resumeIfNeeded()
            }
        } else {
            runQueuedCompactionIfNeeded()
        }
    }

    /// 流正常收完：落一条助手消息。空回复也如实说，不留一条看不出所以然的气泡。
    private func commitAnswer(in turnConversationID: UUID) {
        pendingTurn = nil
        flushStreaming()
        let answer = streamingText.trimmingCharacters(in: .whitespacesAndNewlines)
        record(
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
        guard !partial.isEmpty else { return }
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
        var turns = messages.filter {
            $0.conversationID == conversationID && $0.role != .failure
        }
        if droppingTrailingUser, turns.last?.role == .user { turns.removeLast() }
        let summary = ContextCompactor.latestSummary(for: conversationID, in: modelContext) ?? contextSummary
        return ContextCompactor.assembleHistory(
            messages: turns,
            summary: summary,
            contextLimit: ContextBudget.limit(for: ChatLlmConfig.selectedModel)
        )
    }

    // MARK: - 滚动上下文整理

    /// 手动触发「整理上下文」；若正在生成或已在整理，则预约到本轮结束/停止后自动执行。
    func compactContext(instruction: String? = nil) async {
        if isSending || isCompacting {
            pendingCompactionInstruction = instruction
            hasPendingCompaction = true
            compactionStatusText = "已预约整理上下文"
            return
        }
        hasPendingCompaction = false
        pendingCompactionInstruction = nil
        await performCompaction(in: conversationID, customInstruction: instruction)
    }

    private func runQueuedCompactionIfNeeded() {
        guard hasPendingCompaction, !isSending, !isCompacting else { return }
        let instruction = pendingCompactionInstruction
        hasPendingCompaction = false
        pendingCompactionInstruction = nil
        _Concurrency.Task { [weak self] in
            guard let self else { return }
            await self.compactContext(instruction: instruction)
        }
    }

    /// 实际生成并落库一份滚动摘要。只更新 `ChatContextSummary`，绝不删除 `KimiChatMessage`；失败静默保留原状。
    private func performCompaction(in targetConversationID: UUID, customInstruction: String?) async {
        isCompacting = true
        compactionStatusText = "整理上下文…"
        defer {
            isCompacting = false
            if !hasPendingCompaction {
                compactionStatusText = nil
            } else if isSending {
                compactionStatusText = "已预约整理上下文"
            } else {
                runQueuedCompactionIfNeeded()
            }
        }

        let nonFailure = storedMessages(in: targetConversationID).filter { $0.role != .failure }
        guard !nonFailure.isEmpty else { return }
        let existingSummary = ContextCompactor.latestSummary(for: targetConversationID, in: modelContext)
        let uncovered = nonFailure.filter { message in
            guard let existingSummary else { return true }
            return message.createdAt > existingSummary.summarizedThroughDate
        }
        // 若自上次摘要以来没有新消息（如溢出后强制重压缩），就对全量非失败消息重新压缩。
        let candidates = uncovered.isEmpty ? nonFailure : uncovered

        let request = ContextCompactor.compactionRequest(
            messages: candidates,
            priorSummary: existingSummary?.summaryText,
            customInstruction: customInstruction
        )
        do {
            let rawSummary = try await compactionRunner(request.system, request.prompt, targetConversationID)
            let summaryText = rawSummary.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !summaryText.isEmpty else { return }
            if _Concurrency.Task.isCancelled { return }

            let contextLimit = ContextBudget.limit(for: ChatLlmConfig.selectedModel)
            let saved = ContextCompactor.upsertSummary(
                for: targetConversationID,
                summaryText: summaryText,
                summarizedThroughDate: request.throughDate,
                tokensBefore: request.tokensBefore,
                tokensAfter: 0,
                in: modelContext
            )
            let assembled = ContextCompactor.assembleHistory(
                messages: nonFailure,
                summary: saved,
                contextLimit: contextLimit
            )
            saved.tokensAfter = assembled.reduce(0) {
                $0 + ContextBudget.estimateTokens($1.content) + ContextBudget.perMessageOverhead
            }
            saved.updatedAt = Date()
            try? modelContext.save()
            if conversationID == targetConversationID {
                contextSummary = saved
            }
        } catch {
            // 自动摘要失败不阻塞发送、不往对话里写失败横幅；手动摘要失败也不破坏旧摘要。
            return
        }
    }

    private func storedMessages(in targetConversationID: UUID) -> [KimiChatMessage] {
        let predicate = #Predicate<KimiChatMessage> { $0.conversationID == targetConversationID }
        let descriptor = FetchDescriptor<KimiChatMessage>(
            predicate: predicate,
            sortBy: [SortDescriptor(\.createdAt)]
        )
        return (try? modelContext.fetch(descriptor)) ?? []
    }

    private func assembleHistoryForCurrentTurn(
        turnConversationID: UUID,
        droppingTrailingUser: Bool
    ) -> [LlmMessage] {
        var turns = storedMessages(in: turnConversationID).filter { $0.role != .failure }
        if droppingTrailingUser, turns.last?.role == .user { turns.removeLast() }
        let summary = ContextCompactor.latestSummary(for: turnConversationID, in: modelContext)
        return ContextCompactor.assembleHistory(
            messages: turns,
            summary: summary,
            contextLimit: ContextBudget.limit(for: ChatLlmConfig.selectedModel)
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
            wasStopped: wasStopped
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
            titles: customTitles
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
        let files = attachments.compactMap(\.promptBlock)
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
