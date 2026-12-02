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
    /// 正在联网搜索（发送前的预搜索阶段）。
    private(set) var isSearching = false
    /// 正在流式接收的正文，界面拿它当「正在说的那句」渲染。
    private(set) var streamingText = ""
    /// 正在流式接收的思考过程（K3 会先想再答）。
    private(set) var streamingReasoning = ""
    /// 最近一次发问失败的原因。不静默失败：发不出去就要在界面上说清楚。
    private(set) var failure: String?

    /// 当前会话 id。历史只在这一段里取。
    private(set) var conversationID: UUID
    /// 当前会话里还没说过话。
    var conversationIsEmpty: Bool { messages.isEmpty }

    private let modelContext: ModelContext
    private let runtime: RuntimeStore
    /// 预搜索入口；测试可注入固定结果。
    private let search: @MainActor (String, UUID) async throws -> SearchBundle
    /// 搜之前的意图判断；测试可注入。返回 false 表示这条不用搜。
    private let shouldSearch: @MainActor (String, UUID) async throws -> Bool
    private let defaults: UserDefaults
    /// 全量消息。列表要跨会话，界面只要当前那段，所以两份都留着，
    /// 免得每来一条消息都要重新查一遍库。
    private var allMessages: [KimiChatMessage] = []
    private var inFlight: _Concurrency.Task<Void, Never>?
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
    private static let maxTurns = 6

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
        defaults: UserDefaults = .standard
    ) {
        self.modelContext = modelContext
        self.runtime = runtime
        self.search = search ?? { query, sessionID in
            try await runtime.search(query, sessionID: sessionID)
        }
        self.shouldSearch = shouldSearch ?? { text, sessionID in
            try await runtime.classifySearchIntent(text, sessionID: sessionID)
        }
        self.defaults = defaults
        self.conversationID = KimiConversationStore.current(in: defaults)
    }

    /// 每次回到页面重新拉一遍：消息落库了，聊天历史要能跨启动看得到。
    /// 拉全量再挑出当前会话——列表要的是全部，界面要的是当前那段。
    func reload() {
        let descriptor = FetchDescriptor<KimiChatMessage>(sortBy: [SortDescriptor(\.createdAt)])
        apply(all: (try? modelContext.fetch(descriptor)) ?? [])
    }

    /// 开新会话：干净的一屏，模型的上下文从零开始。旧会话进历史列表，一条不丢。
    func startNewConversation() {
        stop()
        conversationID = KimiConversationStore.startNew(in: defaults)
        reload()
    }

    /// 切到某个历史会话继续聊。
    func switchTo(_ id: UUID) {
        guard id != conversationID else { return }
        stop()
        conversationID = id
        KimiConversationStore.select(id, in: defaults)
        reload()
    }

    /// 删掉整段会话。删的是当前那段就顺手开一段新的，不留空白状态。
    func deleteConversation(_ id: UUID) {
        let doomed = allMessages.filter { $0.conversationID == id }
        guard !doomed.isEmpty else { return }
        if id == conversationID { stop() }
        for message in doomed {
            modelContext.delete(message)
        }
        try? modelContext.save()
        if id == conversationID {
            conversationID = KimiConversationStore.startNew(in: defaults)
        }
        reload()
    }

    private func apply(all: [KimiChatMessage]) {
        allMessages = all
        messages = ConversationLog.messages(all, in: conversationID)
        conversations = ConversationLog.summaries(from: all)
    }

    /// 失败提示看过就收起来。
    func dismissFailure() {
        failure = nil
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
        failure = nil
        interruptedForBackground = false

        // 先把用户这句落在界面上：联网搜索可能要等一两秒，不能让它先显示「正在生成…」。
        let history = recentTurns(droppingTrailingUser: !recordUserMessage)
        let userMessage: KimiChatMessage
        if recordUserMessage {
            userMessage = record(role: .user, content: text, attachments: attachments)
        } else if let existing = messages.last(where: { $0.role == .user }) {
            // 自动重发不重复落用户消息，接着原来那条继续。
            userMessage = existing
        } else {
            isSending = false
            return
        }
        pendingTurn = PendingTurn(
            text: text,
            attachments: attachments,
            searchEnabled: searchEnabled
        )

        var searchBundle = SearchBundle.empty
        if searchEnabled, !text.isEmpty, await needsSearch(text) {
            isSearching = true
            do {
                searchBundle = try await search(text, conversationID)
            } catch {
                if interruptedForBackground {
                    isSearching = false
                    clearStreamingState()
                    return
                }
                failure = "联网搜索失败：\(ErrorText.reason(error))（已不带搜索结果继续）"
            }
            isSearching = false
            if !searchBundle.hits.isEmpty {
                userMessage.searchSnapshot = SearchSnapshotCodec.encode(searchBundle.hits)
                try? modelContext.save()
            }
        }

        // 搜索期间退到后台：搜完也别再起请求，回来接着聊。
        if interruptedForBackground {
            clearStreamingState()
            return
        }

        let prompt = Self.prompt(
            for: text,
            attachments: attachments,
            searchResults: searchBundle.hits,
            pages: searchBundle.pages
        )
        let images = attachments.compactMap(\.llmImage)
        beginStreaming()

        let task = _Concurrency.Task {
            await receive(
                history: history,
                question: prompt,
                images: images,
                includesSearchResults: !searchBundle.isEmpty
            )
        }
        inFlight = task
        await task.value
        inFlight = nil
    }

    /// 这条消息要不要真的联网。明显寒暄本地就挡掉；拿不准问模型；
    /// 判断本身失败就当要搜——宁可多搜，不可漏搜。
    private func needsSearch(_ text: String) async -> Bool {
        if SearchIntent.isObviouslySmallTalk(text) { return false }
        do {
            return try await shouldSearch(text, conversationID)
        } catch {
            return true
        }
    }

    /// 停止生成。已经收到的部分照实留下，标一下是被停的。
    func stop() {
        inFlight?.cancel()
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
    private func receive(
        history: [LlmMessage],
        question: String,
        images: [LlmImage],
        includesSearchResults: Bool
    ) async {
        defer { clearStreamingState() }
        guard !interruptedForBackground else { return }
        do {
            let stream = try await runtime.askStream(
                question: question,
                conversation: history,
                sessionID: conversationID,
                images: images,
                includesSearchResults: includesSearchResults
            )
            try await consume(stream)
            commitAnswer()
        } catch {
            let interrupted = ChatInterruption.shouldKeepPartial(
                error: error,
                taskCancelled: _Concurrency.Task.isCancelled,
                interruptedForBackground: interruptedForBackground
            )
            if interrupted {
                // 后台中断不留半截，回前台自动重发；用户主动停止才留。
                if !interruptedForBackground { finishPartial() }
            } else {
                pendingTurn = nil
                failure = ErrorText.reason(error)
            }
        }
    }

    /// 边收边填。被取消时抛出去，交给上面按「已停止」收尾。
    private func consume(_ stream: AsyncThrowingStream<LlmStreamEvent, Error>) async throws {
        for try await event in stream {
            if _Concurrency.Task.isCancelled { throw CancellationError() }
            ingest(event)
        }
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

    private func clearStreamingState() {
        isSending = false
        beginStreaming()
        // 后台中断时请求刚结束、前台可能已经恢复；让出一次 runloop 再决定是否重发。
        if pendingTurn != nil {
            _Concurrency.Task { [weak self] in
                await _Concurrency.Task.yield()
                self?.resumeIfNeeded()
            }
        }
    }

    /// 流正常收完：落一条助手消息。空回复也如实说，不留一条看不出所以然的气泡。
    private func commitAnswer() {
        pendingTurn = nil
        flushStreaming()
        let answer = streamingText.trimmingCharacters(in: .whitespacesAndNewlines)
        record(
            role: .assistant,
            content: answer.isEmpty ? "（模型没返回内容）" : answer,
            reasoning: streamingReasoning,
            reasoningSeconds: measuredReasoningSeconds()
        )
    }

    /// 被中止（用户主动停止）：收到多少留多少。
    private func finishPartial() {
        pendingTurn = nil
        flushStreaming()
        let partial = streamingText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !partial.isEmpty else { return }
        record(
            role: .assistant,
            content: partial + "\n\n（已停止）",
            reasoning: streamingReasoning,
            reasoningSeconds: measuredReasoningSeconds()
        )
    }

    /// 只把**当前会话**的最近几轮交给模型：避免越聊越贵，也避免上一段会话的
    /// 话题把新会话带偏。
    func recentTurns(droppingTrailingUser: Bool = false) -> [LlmMessage] {
        var turns = messages.filter { $0.conversationID == conversationID }
        if droppingTrailingUser, turns.last?.role == .user { turns.removeLast() }
        return turns
            .suffix(ChatStore.maxTurns)
            .map { LlmMessage($0.role == .user ? "user" : "assistant", $0.content) }
    }

    @discardableResult
    private func record(
        role: ChatRole,
        content: String,
        reasoning: String = "",
        reasoningSeconds: Int = 0,
        attachments: [PendingAttachment] = [],
        searchHits: [SearchHit] = []
    ) -> KimiChatMessage {
        let message = KimiChatMessage(
            role: role,
            content: content,
            reasoning: reasoning,
            reasoningSeconds: reasoningSeconds,
            searchSnapshot: SearchSnapshotCodec.encode(searchHits),
            conversationID: conversationID
        )
        modelContext.insert(message)
        if !attachments.isEmpty {
            AttachmentStore.persist(attachments, on: message, in: modelContext)
        }
        try? modelContext.save()
        messages.append(message)
        allMessages.append(message)
        conversations = ConversationLog.summaries(from: allMessages)
        return message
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
            blocks.append("【附件内容】\n" + files.joined(separator: "\n\n"))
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
