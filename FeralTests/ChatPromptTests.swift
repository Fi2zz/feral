@testable import FeralSharedCore
import Foundation
import Testing

@testable import Feral

@Suite("对话 prompt", .serialized)
struct ChatPromptTests {
    @Test("system 带角色设定与当天日期")
    func systemCarriesRoleAndDate() {
        let system = ChatPrompt.system()

        #expect(system.contains("你是 GoGo 对话助手"))
        #expect(system.contains("今天是 \(DateFormat.fullText(Date()))。"))
    }

    @Test("正文不要用「结论：」这类机械开头")
    func systemAvoidsMechanicalOpeners() {
        let system = ChatPrompt.system()

        #expect(system.contains("不要用「结论：」「总结：」「首先」这类机械的引导词"))
        #expect(system.contains("像平常聊天一样自然"))
    }

    @Test("system 里不再有任何训练文档")
    func systemHasNoTrainingDocuments() {
        let system = ChatPrompt.system()

        #expect(system.contains("训练计划") == false)
        #expect(system.contains("WOD") == false)
        #expect(system.contains("深蹲") == false)
        #expect(system.contains("三份文档") == false)
    }

    @Test("运行时没装好就直接说清楚，不假装发出去了")
    @MainActor
    func chatStoreWithoutRuntime() async throws {
        let defaults = try #require(UserDefaults(suiteName: "no-runtime-\(UUID().uuidString)"))
        KimiConversationStore.startNew(in: defaults)
        let store = ChatStore(
            modelContext: TestStore.context,
            runtime: RuntimeStore(),
            defaults: defaults
        )
        await store.send("在吗")

        #expect(store.messages.count == 2, "用户那句 + 一条失败消息")
        #expect(store.messages.last?.role == .failure)
        #expect(store.messages.last?.content.contains("API Key") == true)
    }

    @Test("失败消息落库，reload 后还在")
    @MainActor
    func failurePersists() async throws {
        let defaults = try #require(UserDefaults(suiteName: "failure-\(UUID().uuidString)"))
        KimiConversationStore.startNew(in: defaults)
        let store = ChatStore(
            modelContext: TestStore.context,
            runtime: RuntimeStore(),
            defaults: defaults
        )
        store.reload()

        await store.send("在吗")

        let failure = try #require(store.messages.last)
        #expect(failure.role == .failure)

        store.reload()
        #expect(store.messages.last?.role == .failure)
        #expect(store.messages.last?.content == failure.content)
    }
}
