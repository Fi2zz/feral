import Foundation
import SwiftUI
import SwiftusAgent
import SwiftusCore
import SwiftusCredentials
import SwiftusLLM

/// 视图侧唯一能碰运行时的入口：装配在 `ContextTreeActor` 上做，
/// 状态回写留在 MainActor。`Task` 写全名是防将来引入伞产品时被 `SwiftusTasks.Task` 遮蔽。
@MainActor
@Observable
final class RuntimeStore {
    enum State: Equatable {
        case idle
        case ready
        case failed(String)

        var label: String {
            switch self {
            case .idle: "未装配"
            case .ready: "已就绪"
            case .failed(let reason): "装配失败：\(reason)"
            }
        }
    }

    private(set) var state: State = .idle
    /// 钥匙串里有没有 Key。界面据此显示「已保存」还是「未配置」。
    private(set) var hasKey = false
    /// 已保存 Key 的尾部几位，方便确认换没换成功。
    private(set) var keyFingerprint: String?
    /// 持有上下文树本身：装配完不能丢，释放即凭据 close、LLM 退订。
    private var runtime: FeralRuntime?

    func start() {
        refreshKeyState()
        guard case .idle = state else { return }
        boot()
    }

    /// 改完 Key 后重来一遍装配，不用重启 App。
    func restart() {
        runtime = nil
        state = .idle
        refreshKeyState()
        boot()
    }

    func refreshKeyState() {
        let provider = ChatProviderStore.selected()
        hasKey = ChatKeyStore.isSaved(provider: provider)
        keyFingerprint = ChatKeyStore.fingerprint(provider: provider)
    }

    /// 保存手动 Key：先清掉旧的 OAuth 记录，免得下次刷新又把 Key 顶回去。
    func saveKey(_ value: String) throws {
        if !value.isEmpty {
            OpenCodeAuth.shared.forgetCredential()
            try ChatKeyStore.save(value, provider: .openCodeGo)
        }
        restart()
    }

    func clearKey() throws {
        OpenCodeAuth.shared.signOut()
        try ChatKeyStore.clear(provider: .openCodeGo)
        restart()
    }

    /// 问一句。运行时装配失败、Key 缺失都原样抛给界面，不静默吞掉。
    func ask(
        question: String,
        conversation: [LlmMessage],
        sessionID: UUID,
        images: [LlmImage] = [],
        includesSearchResults: Bool = false
    ) async throws -> String {
        let stream = try await askStream(
            question: question,
            conversation: conversation,
            sessionID: sessionID,
            images: images,
            includesSearchResults: includesSearchResults
        )
        var answer = ""
        for try await event in stream {
            if case .textDelta(let delta) = event { answer += delta }
        }
        return answer.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 流式问一句。装配没完成就直接抛，不返回一个只会立刻失败的空流。
    /// `await` 是因为真正建流的那层在 `@ContextTreeActor` 上。
    /// `system` / `options` 只给轻量请求（如搜索意图判断）覆盖用，正常对话传默认值。
    func askStream(
        question: String,
        conversation: [LlmMessage],
        sessionID: UUID,
        images: [LlmImage] = [],
        includesSearchResults: Bool = false,
        system: String? = nil,
        options: [String: JSONValue]? = nil
    ) async throws -> AsyncThrowingStream<LlmStreamEvent, Error> {
        guard let runtime else {
            throw RuntimeError.notBootstrapped
        }
        if ChatProviderStore.selected() == .openCodeGo,
           !ChatLlmConfig.isOverridden,
           let token = try await OpenCodeAuth.shared.validAccessToken() {
            try await runtime.updateApiKey(token)
        }
        return await runtime.askStream(
            system: system ?? ChatPrompt.system(today: Date(), includesSearchResults: includesSearchResults),
            conversation: conversation,
            question: question,
            images: images,
            headers: ChatLlmConfig.provider.sessionHeaders(sessionID: sessionID),
            options: options
        )
    }

    /// 子代理模式：主代理拆任务，子代理只读搜索，最后汇总；主回答最终段支持流式增量。
    func runAgent(
        question: String,
        conversation: [LlmMessage],
        sessionID: UUID,
        images: [LlmImage] = [],
        includesSearchResults: Bool = false,
        questionBroker: AgentQuestionBroker,
        onEvent: @escaping @MainActor (AgentProgressEvent) -> Void,
        onLive: @escaping @MainActor (SubAgentLiveEvent) -> Void,
        onMainTextDelta: (@MainActor (String) -> Void)? = nil,
        onMainStreamReset: (@MainActor () -> Void)? = nil
    ) async throws -> AgentRunResult {
        guard let runtime else {
            throw RuntimeError.notBootstrapped
        }
        if ChatProviderStore.selected() == .openCodeGo,
           !ChatLlmConfig.isOverridden,
           let token = try await OpenCodeAuth.shared.validAccessToken() {
            try await runtime.updateApiKey(token)
        }
        let event: @Sendable (AgentProgressEvent) -> Void = { event in
            _Concurrency.Task { @MainActor in
                onEvent(event)
            }
        }
        let live: @Sendable (SubAgentLiveEvent) -> Void = { event in
            _Concurrency.Task { @MainActor in
                onLive(event)
            }
        }
        // FeralRuntime.runAgent 内部自建 AgentRunner 不透传闭包，这里按 sessionID 注册主回答流式 relay，
        // 本轮结束（含抛错/取消）后精准注销，绝不跨轮串流。
        var relayToken: UUID?
        if onMainTextDelta != nil || onMainStreamReset != nil {
            let token = MainAgentStreamRelay.shared.register(
                sessionID: sessionID,
                onDelta: { delta in
                    _Concurrency.Task { @MainActor in onMainTextDelta?(delta) }
                },
                onReset: {
                    _Concurrency.Task { @MainActor in onMainStreamReset?() }
                }
            )
            relayToken = token
        }
        defer {
            if let relayToken {
                MainAgentStreamRelay.shared.unregister(sessionID: sessionID, token: relayToken)
            }
        }
        do {
            return try await runtime.runAgent(
                system: ChatPrompt.system(today: Date(), includesSearchResults: includesSearchResults),
                conversation: conversation,
                question: question,
                images: images,
                headers: ChatLlmConfig.provider.sessionHeaders(sessionID: sessionID),
                sessionID: sessionID,
                questionBroker: questionBroker,
                onEvent: event,
                onLive: live
            )
        } catch is AgentCancelled {
            throw CancellationError()
        }
    }

    func cancelAgent() {
        guard let runtime else { return }
        _Concurrency.Task {
            await runtime.cancelAgent()
        }
    }

    func cancelSubagent(_ id: Int) {
        guard let runtime else { return }
        _Concurrency.Task {
            await runtime.cancelSubagent(id)
        }
    }

    /// 轻量意图判断：只回 SEARCH / NO_SEARCH。判不出来由调用方当「要搜」兜底。
    func classifySearchIntent(_ text: String, sessionID: UUID) async throws -> Bool {
        let stream = try await askStream(
            question: text,
            conversation: [],
            sessionID: sessionID,
            system: SearchIntent.systemPrompt,
            options: ChatLlmConfig.lightRequestOptions
        )
        var reply = ""
        for try await event in stream {
            if case .textDelta(let delta) = event { reply += delta }
        }
        return SearchIntent.parse(reply) ?? true
    }

    /// 联网搜索。给 ChatStore 在发送前拼上下文用。
    func search(_ query: String, limit: Int = 5, sessionID: UUID) async throws -> SearchBundle {
        guard let runtime else {
            throw RuntimeError.notBootstrapped
        }
        return try await runtime.search(query, limit: limit, sessionID: sessionID)
    }

    enum RuntimeError: LocalizedError {
        case notBootstrapped

        var errorDescription: String? {
            "运行时还没装好。先在下面填 API Key，再点「重新装配」。"
        }
    }

    private func boot() {
        // 本闭包已继承 MainActor，写 state 无需再 hop。
        _Concurrency.Task { [weak self] in
            let booted: FeralRuntime
            do {
                if !ChatLlmConfig.isOverridden {
                    try await OpenCodeAuth.shared.prepareForRequests()
                }
                booted = try await FeralRuntime.bootstrap()
            } catch {
                self?.attachFailure(error)
                return
            }
            self?.attach(booted)
        }
    }

    private func attach(_ runtime: FeralRuntime) {
        self.runtime = runtime
        state = .ready
    }

    private func attachFailure(_ error: any Error) {
        runtime = nil
        state = .failed(Self.reason(error))
    }

    /// Swiftus 的异常自带中文原因，`localizedDescription` 只会给出「error 1」这类无信息文本。
    private static func reason(_ error: any Error) -> String {
        (error as? CredentialsException)?.message ?? String(describing: error)
    }
}
