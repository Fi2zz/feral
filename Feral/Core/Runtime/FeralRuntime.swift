import Foundation
import SwiftusCore
import SwiftusCredentials
import SwiftusLLM

/// 上下文树的持有者。`Context` 与它的成员都在 `@ContextTreeActor` 上，
/// 视图层只能经 `RuntimeStore` 跨 actor 调用（docs/ios-接入指南.md 坑 ②）。
@ContextTreeActor
final class FeralRuntime {
    let context: Context
    private let credentials: any Credentials
    private let provider: any LlmProvider

    /// 装配：凭据（钥匙串）→ 校验 Key → LLM wire 层。整条链随 `context` 释放。
    /// 提供商在装配时定死：设置页换了提供商或模型就走 `RuntimeStore.restart()` 重来一遍。
    static func bootstrap() async throws -> FeralRuntime {
        let context = Context.root(name: "feral")
        let source = KeychainCredentials(
            service: ChatLlmConfig.provider.keychainService,
            credentialKey: ChatLlmConfig.provider.credentialKey
        )
        let credentials = try provideCredentials(context, credentials: source)
        try await credentials.refresh()
        _ = try credentials.require(ChatLlmConfig.provider.credentialKey)
        let provider = OpenAiCompatibleProvider(config: ChatLlmConfig.openAi(), credentials: credentials)
        return FeralRuntime(context: context, credentials: credentials, provider: provider)
    }

    init(context: Context, credentials: any Credentials, provider: any LlmProvider) {
        self.context = context
        self.credentials = credentials
        self.provider = provider
    }

    /// 刷新后的 access token 就地写回凭据源；wire 层订阅了变更，不用重建 runtime。
    func updateApiKey(_ value: String) async throws {
        try await credentials.update(ChatLlmConfig.provider.credentialKey, value)
    }

    /// 问一句。不传 tools：对话只读，模型没有写数据的手段。
    func ask(
        system: String,
        conversation: [LlmMessage],
        question: String,
        images: [LlmImage] = [],
        headers: [String: String] = [:]
    ) async throws -> String {
        let result = try await provider.chat(
            chatRequest(
                system: system,
                conversation: conversation,
                question: question,
                images: images,
                headers: headers
            )
        )
        return result.content.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 流式问一句：正文和思考过程都是增量，交给调用方边收边渲染。
    func askStream(
        system: String,
        conversation: [LlmMessage],
        question: String,
        images: [LlmImage] = [],
        headers: [String: String] = [:],
        options: [String: JSONValue]? = nil
    ) -> AsyncThrowingStream<LlmStreamEvent, Error> {
        provider.chatStream(
            chatRequest(
                system: system,
                conversation: conversation,
                question: question,
                images: images,
                headers: headers,
                options: options
            )
        )
    }

    /// 单层子代理：主代理只负责拆任务和汇总，子代理用只读搜索工具。
    /// 每次调用新建独立局部 `AgentRunner`（不共享单属性），避免并发/紧接下一轮之间互相取消串轮。
    func runAgent(
        system: String,
        conversation: [LlmMessage],
        question: String,
        images: [LlmImage] = [],
        headers: [String: String] = [:],
        sessionID: UUID,
        questionBroker: AgentQuestionBroker,
        search: (@Sendable (String, Int, UUID) async throws -> SearchBundle)? = nil,
        webPageReader: (any WebPageFetching)? = nil,
        onEvent: @escaping @Sendable (AgentProgressEvent) -> Void,
        onLive: @escaping @Sendable (SubAgentLiveEvent) -> Void,
        onMainTextDelta: (@Sendable (String) -> Void)? = nil,
        onMainStreamReset: (@Sendable () -> Void)? = nil,
        onRunnerReady: (@Sendable (_ cancelRun: @escaping @Sendable () -> Void, _ cancelSubagent: @escaping @Sendable (Int) -> Void) -> Void)? = nil
    ) async throws -> AgentRunResult {
        let runner = AgentRunner(
            context: context,
            provider: provider,
            sessionID: sessionID,
            questionBroker: questionBroker,
            search: search,
            webPageReader: webPageReader
        )
        onRunnerReady?(
            { [runner] in _Concurrency.Task { @ContextTreeActor in runner.cancelRun() } },
            { [runner] id in _Concurrency.Task { @ContextTreeActor in runner.cancelSubagent(id) } }
        )
        return try await runner.run(
            system: system,
            conversation: conversation,
            question: question,
            images: images,
            headers: headers,
            onEvent: onEvent,
            onLive: onLive,
            onMainTextDelta: onMainTextDelta,
            onMainStreamReset: onMainStreamReset
        )
    }

    /// DeepSeek / Exa / Parallel 依次降级；DeepSeek 一次带回正文，后两家搜索后再抓前两条。
    func search(_ query: String, limit: Int = 5, sessionID: UUID) async throws -> SearchBundle {
        let gateway = SearchGateway.fromSavedKeys()
        return try await gateway.search(query, limit: limit, sessionID: sessionID)
    }

    private func chatRequest(
        system: String,
        conversation: [LlmMessage],
        question: String,
        images: [LlmImage] = [],
        headers: [String: String] = [:],
        options: [String: JSONValue]? = nil
    ) -> LlmRequest {
        var user = LlmMessage("user", question)
        user.images = images
        return LlmRequest(
            messages: [LlmMessage("system", system)] + conversation + [user],
            options: options ?? ChatLlmConfig.requestOptions,
            headers: headers.isEmpty ? nil : headers
        )
    }
}
