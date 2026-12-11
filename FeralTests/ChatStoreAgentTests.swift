import Foundation
import SwiftusLLM
import Testing

@testable import Feral

@Suite("子代理开关")
@MainActor
struct ChatStoreAgentTests {
    @Test("开关会写进 UserDefaults 并在新 store 里恢复")
    func flagPersists() throws {
        let defaults = try #require(UserDefaults(suiteName: "agent-\(UUID().uuidString)"))
        KimiConversationStore.startNew(in: defaults)

        let first = ChatStore(
            modelContext: TestStore.context,
            runtime: RuntimeStore(),
            defaults: defaults
        )
        #expect(first.isAgentEnabled == false)

        first.setAgentEnabled(true)

        let second = ChatStore(
            modelContext: TestStore.context,
            runtime: RuntimeStore(),
            defaults: defaults
        )
        #expect(second.isAgentEnabled == true)
    }

    @Test("DSML 工具标记能被识别")
    func detectsToolMarkup() {
        #expect(ChatStore.looksLikeToolMarkup("</ | DSML | parameter>"))
        #expect(ChatStore.looksLikeToolMarkup("<｜DSML｜calls>"))
        #expect(!ChatStore.looksLikeToolMarkup("你好，有什么可以帮你？"))
    }

    @Test("只把明确的 tools/function 不支持当成能力问题")
    func detectsUnsupportedTools() {
        #expect(ChatStore.isToolUnsupported(
            LlmException("opencode", "tools are not supported", statusCode: 400)
        ))
        #expect(ChatStore.isToolUnsupported(
            LlmException("opencode", "unknown function: spawn_agent", statusCode: 422)
        ))
        #expect(!ChatStore.isToolUnsupported(
            LlmException("opencode", "context too long", statusCode: 400)
        ))
        #expect(!ChatStore.isToolUnsupported(
            LlmException("opencode", "tools are not supported", statusCode: 500)
        ))
    }
}
