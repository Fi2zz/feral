import Foundation
import Testing

@testable import Feral

/// 智能搜索开启时，哪些消息真的会去联网。
@Suite("搜索前置判断", .serialized)
@MainActor
struct SearchGateTests {
    @Test("「你好啊」直接跳过：不问模型、不联网")
    func smallTalkSkipsSearchAndClassifier() async throws {
        var searches = 0
        var classifications = 0
        let store = try makeStore(
            onSearch: { _, _ in searches += 1; return .empty },
            onClassify: { _, _ in classifications += 1; return true }
        )

        await store.send("你好啊", searchEnabled: true)

        #expect(searches == 0)
        #expect(classifications == 0)
    }

    @Test("模型说不用搜，就不搜")
    func classifierBlocksSearch() async throws {
        var searches = 0
        let store = try makeStore(
            onSearch: { _, _ in searches += 1; return .empty },
            onClassify: { _, _ in false }
        )

        await store.send("今天天气怎么样", searchEnabled: true)

        #expect(searches == 0)
    }

    @Test("模型说要搜，就照常搜")
    func classifierAllowsSearch() async throws {
        var searches = 0
        let store = try makeStore(
            onSearch: { _, _ in searches += 1; return .empty },
            onClassify: { _, _ in true }
        )

        await store.send("今天天气怎么样", searchEnabled: true)

        #expect(searches == 1)
    }

    @Test("判断失败退回「照搜」，不因为分类出错漏掉搜索")
    func classifierFailureFallsBackToSearch() async throws {
        var searches = 0
        struct Boom: Error {}
        let store = try makeStore(
            onSearch: { _, _ in searches += 1; return .empty },
            onClassify: { _, _ in throw Boom() }
        )

        await store.send("今天天气怎么样", searchEnabled: true)

        #expect(searches == 1)
    }

    @Test("开关关着就完全不判断也不搜")
    func disabledSearchSkipsEverything() async throws {
        var searches = 0
        var classifications = 0
        let store = try makeStore(
            onSearch: { _, _ in searches += 1; return .empty },
            onClassify: { _, _ in classifications += 1; return true }
        )

        await store.send("今天天气怎么样", searchEnabled: false)

        #expect(searches == 0)
        #expect(classifications == 0)
    }

    private func makeStore(
        onSearch: @escaping @MainActor (String, UUID) async throws -> SearchBundle,
        onClassify: @escaping @MainActor (String, UUID) async throws -> Bool
    ) throws -> ChatStore {
        let defaults = try #require(UserDefaults(suiteName: "gate-\(UUID().uuidString)"))
        KimiConversationStore.startNew(in: defaults)
        let store = ChatStore(
            modelContext: TestStore.context,
            runtime: RuntimeStore(),
            search: onSearch,
            shouldSearch: onClassify,
            defaults: defaults
        )
        store.reload()
        return store
    }
}
