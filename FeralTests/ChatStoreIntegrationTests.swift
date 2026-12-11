import Foundation
import Testing

@testable import Feral

/// ChatStore 层真打到假服务上的联调用例（落消息、流式草稿、会话历史）。
/// 运行时层的联调在 ChatIntegrationTests；假服务探针在 MockKimiServer.swift。
///
/// 只在假服务起着的时候跑（`make test-llm` 会先把它拉起来），平时 `make test`
/// 自动跳过，不因为「本机没起服务」而红。
@Suite("ChatStore 联调", .enabled(if: MockKimiServer.reachable), .serialized)
@MainActor
struct ChatStoreIntegrationTests {
    @Test("ChatStore 发一轮：落两条消息、不发失败")
    func chatStoreRoundTrip() async throws {
        setenv("OPENCODE_GO_BASE_URL", MockKimiServer.baseUrl, 1)
        let restoreProvider = MockKimiServer.pinOpenCodeGoProvider()
        defer { restoreProvider() }
        try ChatKeyStore.save("sk-mock", provider: .openCodeGo)

        let runtimeStore = RuntimeStore()
        runtimeStore.start()
        defer { unsetenv("OPENCODE_GO_BASE_URL") }
        let restoreKey = MockKimiServer.stashKey()
        defer { restoreKey() }
        try await waitUntilBooted(runtimeStore)

        let store = ChatStore(modelContext: TestStore.context, runtime: runtimeStore)
        await store.send("在吗")

        #expect(store.failureMessages.isEmpty)
        #expect(store.messages.count == 2)
        #expect(store.messages.first?.role == .user)
        #expect(store.messages.last?.role == .assistant)
        #expect(store.messages.last?.content.contains("（mock）收到了") == true)
    }

    @Test("ChatStore 流式：收完落一条助手消息，草稿清空")
    func chatStoreStreamsThenPersists() async throws {
        setenv("OPENCODE_GO_BASE_URL", MockKimiServer.baseUrl, 1)
        defer { unsetenv("OPENCODE_GO_BASE_URL") }
        let restoreProvider = MockKimiServer.pinOpenCodeGoProvider()
        defer { restoreProvider() }
        let restoreKey = MockKimiServer.stashKey()
        defer { restoreKey() }
        try ChatKeyStore.save("sk-mock", provider: .openCodeGo)

        let runtimeStore = RuntimeStore()
        runtimeStore.start()
        try await waitUntilBooted(runtimeStore)

        let store = try freshStore(runtimeStore: runtimeStore)
        await store.send("在吗")

        #expect(store.failureMessages.isEmpty)
        #expect(store.messages.count == 2)
        #expect(store.messages.last?.content.contains("（mock）收到了") == true)
        #expect(store.streamingText.isEmpty, "收完草稿要清掉，否则界面上会重影")
        #expect(store.isSending == false)
    }

    @Test("思考过程随助手消息落库，收完草稿清掉")
    func reasoningPersisted() async throws {
        setenv("OPENCODE_GO_BASE_URL", MockKimiServer.baseUrl, 1)
        defer { unsetenv("OPENCODE_GO_BASE_URL") }
        let restoreProvider = MockKimiServer.pinOpenCodeGoProvider()
        defer { restoreProvider() }
        let restoreKey = MockKimiServer.stashKey()
        defer { restoreKey() }
        try ChatKeyStore.save("sk-mock", provider: .openCodeGo)

        let runtimeStore = RuntimeStore()
        runtimeStore.start()
        try await waitUntilBooted(runtimeStore)
        let store = try freshStore(runtimeStore: runtimeStore)

        await store.send("在吗")

        #expect(store.failureMessages.isEmpty)
        let reply = try #require(store.messages.last)
        #expect(reply.role == .assistant)
        #expect(reply.reasoning.contains("先理一下思路"), "思考增量要留在这条助手消息上，翻历史看得到")
        #expect(reply.reasoningSeconds >= 1, "思考用时至少记 1 秒")
        #expect(store.streamingReasoning.isEmpty, "落库后草稿要清掉")
    }

    @Test("开新会话之后，下一次请求真的不带旧历史")
    func newConversationDropsHistory() async throws {
        setenv("OPENCODE_GO_BASE_URL", MockKimiServer.baseUrl, 1)
        defer { unsetenv("OPENCODE_GO_BASE_URL") }
        let restoreProvider = MockKimiServer.pinOpenCodeGoProvider()
        defer { restoreProvider() }
        let restoreKey = MockKimiServer.stashKey()
        defer { restoreKey() }
        try ChatKeyStore.save("sk-mock", provider: .openCodeGo)

        let runtimeStore = RuntimeStore()
        runtimeStore.start()
        try await waitUntilBooted(runtimeStore)
        let store = try freshStore(runtimeStore: runtimeStore)

        await store.send("第一句")
        let firstReply = try #require(store.messages.last?.content)
        await store.send("第二句")
        let secondReply = try #require(store.messages.last?.content)
        store.startNewConversation()
        await store.send("第三句")
        let thirdReply = try #require(store.messages.last?.content)

        // 假服务把收到几条历史回述出来，所以这三条断言的是「真发出去的东西」。
        #expect(firstReply.contains("历史消息 0 条"))
        #expect(secondReply.contains("历史消息 2 条"), "同一会话里第二轮带上一问一答")
        #expect(thirdReply.contains("历史消息 0 条"), "新会话不该带旧历史")
    }

    @Test("切回历史会话能接着聊：请求里带上那一段的历史")
    func resumingHistoryCarriesItsOwnHistory() async throws {
        setenv("OPENCODE_GO_BASE_URL", MockKimiServer.baseUrl, 1)
        defer { unsetenv("OPENCODE_GO_BASE_URL") }
        let restoreProvider = MockKimiServer.pinOpenCodeGoProvider()
        defer { restoreProvider() }
        let restoreKey = MockKimiServer.stashKey()
        defer { restoreKey() }
        try ChatKeyStore.save("sk-mock", provider: .openCodeGo)

        let runtimeStore = RuntimeStore()
        runtimeStore.start()
        try await waitUntilBooted(runtimeStore)
        let store = try freshStore(runtimeStore: runtimeStore)

        await store.send("第一句")
        let firstConversation = store.conversationID
        store.startNewConversation()
        await store.send("新会话第一句")

        // 回到第一段，接着问
        store.switchTo(firstConversation)
        #expect(store.messages.count == 2, "切回来看到的是那一段")
        await store.send("接着问")

        #expect(store.messages.count == 4, "第一段现在是一问一答再加一问一答")
        let reply = try #require(store.messages.last?.content)
        #expect(reply.contains("历史消息 2 条"), "接着聊要带上这段的一问一答，而不是新会话那两句")
    }

    @Test("OpenCode Go 请求带上当前会话的 x-opencode-session")
    func openCodeGoSessionHeader() async throws {
        setenv("OPENCODE_GO_BASE_URL", MockKimiServer.baseUrl, 1)
        defer { unsetenv("OPENCODE_GO_BASE_URL") }
        let restoreProvider = MockKimiServer.pinProvider(.openCodeGo)
        defer { restoreProvider() }
        let restoreKey = MockKimiServer.stashKey(provider: .openCodeGo)
        defer { restoreKey() }
        try ChatKeyStore.save("sk-mock", provider: .openCodeGo)

        let runtimeStore = RuntimeStore()
        runtimeStore.start()
        try await waitUntilBooted(runtimeStore)
        let store = try freshStore(runtimeStore: runtimeStore)

        await store.send("在吗")

        #expect(store.failureMessages.isEmpty)
        let reply = try #require(store.messages.last?.content)
        #expect(reply.contains("x-opencode-session：\(store.conversationID.uuidString)"))
    }

    @Test("智能搜索：结果以 <search_results> 拼进请求")
    func searchResultsInjected() async throws {
        setenv("OPENCODE_GO_BASE_URL", MockKimiServer.baseUrl, 1)
        defer { unsetenv("OPENCODE_GO_BASE_URL") }
        let restoreProvider = MockKimiServer.pinOpenCodeGoProvider()
        defer { restoreProvider() }
        let restoreKey = MockKimiServer.stashKey()
        defer { restoreKey() }
        try ChatKeyStore.save("sk-mock", provider: .openCodeGo)

        let runtimeStore = RuntimeStore()
        runtimeStore.start()
        try await waitUntilBooted(runtimeStore)

        let defaults = try #require(UserDefaults(suiteName: "search-\(UUID().uuidString)"))
        KimiConversationStore.startNew(in: defaults)
        let store = ChatStore(
            modelContext: TestStore.context,
            runtime: runtimeStore,
            search: { query, _ in
                #expect(query == "最近有什么新闻")
                return SearchBundle(
                    hits: [SearchHit(title: "标题", url: "https://example.com", snippet: "摘要")],
                    pages: []
                )
            },
            defaults: defaults
        )
        store.reload()

        await store.send("最近有什么新闻", searchEnabled: true)

        #expect(store.failureMessages.isEmpty)
        let reply = try #require(store.messages.last?.content)
        #expect(reply.contains("搜索 ✓"))
    }

    @Test("搜索开始前用户消息已经上屏，不会先显示正在生成")
    func userMessageVisibleBeforeSearch() async throws {
        let runtimeStore = RuntimeStore()
        let defaults = try #require(UserDefaults(suiteName: "search-\(UUID().uuidString)"))
        KimiConversationStore.startNew(in: defaults)
        let store = ChatStore(
            modelContext: TestStore.context,
            runtime: runtimeStore,
            search: { _, _ in
                try await Task.sleep(for: .seconds(2))
                return SearchBundle.empty
            },
            shouldSearch: { _, _ in true },
            defaults: defaults
        )
        store.reload()

        let task = Task { await store.send("最近有什么新闻", searchEnabled: true) }
        try await Task.sleep(for: .milliseconds(250))

        #expect(store.isSearching)
        #expect(store.messages.last?.role == .user)
        #expect(store.messages.last?.content == "最近有什么新闻")

        task.cancel()
        _ = await task.value
        try TestStore.reset()
    }

    @Test("搜索结果随用户消息落库，历史里还能解开")
    func searchHitsPersisted() async throws {
        setenv("OPENCODE_GO_BASE_URL", MockKimiServer.baseUrl, 1)
        defer { unsetenv("OPENCODE_GO_BASE_URL") }
        let restoreProvider = MockKimiServer.pinOpenCodeGoProvider()
        defer { restoreProvider() }
        let restoreKey = MockKimiServer.stashKey()
        defer { restoreKey() }
        try ChatKeyStore.save("sk-mock", provider: .openCodeGo)

        let runtimeStore = RuntimeStore()
        runtimeStore.start()
        try await waitUntilBooted(runtimeStore)

        let defaults = try #require(UserDefaults(suiteName: "search-\(UUID().uuidString)"))
        KimiConversationStore.startNew(in: defaults)
        let store = ChatStore(
            modelContext: TestStore.context,
            runtime: runtimeStore,
            search: { _, _ in
                SearchBundle(
                    hits: [SearchHit(title: "标题", url: "https://example.com", snippet: "摘要")],
                    pages: []
                )
            },
            defaults: defaults
        )
        store.reload()

        await store.send("最近有什么新闻", searchEnabled: true)

        #expect(store.failureMessages.isEmpty)
        let question = try #require(store.messages.first { $0.role == .user })
        let hits = question.searchHits
        #expect(hits.count == 1)
        #expect(hits.first?.title == "标题")
        #expect(hits.first?.url == "https://example.com")
        #expect(hits.first?.snippet == "摘要")
    }

    @Test("搜索失败不写快照，只留失败提示")
    func failedSearchLeavesNoSnapshot() async throws {
        setenv("OPENCODE_GO_BASE_URL", MockKimiServer.baseUrl, 1)
        defer { unsetenv("OPENCODE_GO_BASE_URL") }
        let restoreProvider = MockKimiServer.pinOpenCodeGoProvider()
        defer { restoreProvider() }
        let restoreKey = MockKimiServer.stashKey()
        defer { restoreKey() }
        try ChatKeyStore.save("sk-mock", provider: .openCodeGo)

        let runtimeStore = RuntimeStore()
        runtimeStore.start()
        try await waitUntilBooted(runtimeStore)

        let defaults = try #require(UserDefaults(suiteName: "search-\(UUID().uuidString)"))
        KimiConversationStore.startNew(in: defaults)
        struct Boom: Error {}
        let store = ChatStore(
            modelContext: TestStore.context,
            runtime: runtimeStore,
            search: { _, _ in throw Boom() },
            defaults: defaults
        )
        store.reload()

        await store.send("最近有什么新闻", searchEnabled: true)

        let failure = try #require(store.failureMessages.last)
        #expect(failure.content.contains("联网搜索失败"))
        let question = try #require(store.messages.first { $0.role == .user })
        #expect(question.searchHits.isEmpty)
    }

    @Test("真实装配下：模型判「不用搜」就跳过搜索")
    func classifierSkipsSearchEndToEnd() async throws {
        setenv("OPENCODE_GO_BASE_URL", MockKimiServer.baseUrl, 1)
        defer { unsetenv("OPENCODE_GO_BASE_URL") }
        let restoreProvider = MockKimiServer.pinOpenCodeGoProvider()
        defer { restoreProvider() }
        let restoreKey = MockKimiServer.stashKey()
        defer { restoreKey() }
        try ChatKeyStore.save("sk-mock", provider: .openCodeGo)

        let runtimeStore = RuntimeStore()
        runtimeStore.start()
        try await waitUntilBooted(runtimeStore)

        let defaults = try #require(UserDefaults(suiteName: "search-\(UUID().uuidString)"))
        KimiConversationStore.startNew(in: defaults)
        var searches = 0
        let store = ChatStore(
            modelContext: TestStore.context,
            runtime: runtimeStore,
            search: { _, _ in
                searches += 1
                return .empty
            },
            defaults: defaults
        )
        store.reload()

        await store.send("闲聊一下，你最近怎么样", searchEnabled: true)

        #expect(store.failureMessages.isEmpty)
        #expect(searches == 0, "分类器说不搜，就不该真的联网")
        let reply = try #require(store.messages.last?.content)
        #expect(reply.contains("搜索 ✗"), "请求里不该带 <search_results>")
    }

    @Test("流式结束后落库内容完整，草稿清空")
    func finalFlushKeepsWholeAnswer() async throws {
        setenv("OPENCODE_GO_BASE_URL", MockKimiServer.baseUrl, 1)
        defer { unsetenv("OPENCODE_GO_BASE_URL") }
        let restoreProvider = MockKimiServer.pinOpenCodeGoProvider()
        defer { restoreProvider() }
        let restoreKey = MockKimiServer.stashKey()
        defer { restoreKey() }
        try ChatKeyStore.save("sk-mock", provider: .openCodeGo)

        let runtimeStore = RuntimeStore()
        runtimeStore.start()
        try await waitUntilBooted(runtimeStore)
        let store = try freshStore(runtimeStore: runtimeStore)

        await store.send("在吗")

        let reply = try #require(store.messages.last)
        #expect(reply.role == .assistant)
        // 最后一段只有最终 flush 才会出现；只断言开头的话，漏掉 flush 也能过。
        #expect(reply.content.contains("历史消息 0 条。这句是：在吗"))
        #expect(store.streamingText.isEmpty)
        #expect(store.isSending == false)
    }

    /// 一条用例一段独立会话。测试共用 `TestStore.context` 这一个消息库，如果都用
    /// 默认的「遗留会话」id，别的用例的消息就会混进来（历史条数、消息条数全不准）。
    private func freshStore(runtimeStore: RuntimeStore) throws -> ChatStore {
        let defaults = try #require(UserDefaults(suiteName: "mock-chat-\(UUID().uuidString)"))
        KimiConversationStore.startNew(in: defaults)
        let store = ChatStore(
            modelContext: TestStore.context,
            runtime: runtimeStore,
            defaults: defaults
        )
        store.reload()
        return store
    }

    /// 装配是异步的，轮询到就绪为止；超时当失败，免得后面报出难懂的错。
    private func waitUntilBooted(_ store: RuntimeStore) async throws {
        for _ in 0..<40 {
            if case .ready = store.state { return }
            try await _Concurrency.Task.sleep(for: .milliseconds(50))
        }
        Issue.record("运行时没在 2 秒内装好：\(store.state.label)")
    }
}

private extension ChatStore {
    var failureMessages: [KimiChatMessage] {
        messages.filter { $0.role == .failure }
    }
}
