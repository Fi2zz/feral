import Foundation
import SwiftusLLM
import Testing

@testable import Feral

@Suite("提供商与模型选择", .serialized)
struct ChatProviderTests {
    @Test("只剩 OpenCode Go 一家")
    func offersOneProvider() {
        #expect(ChatProvider.allCases == [.openCodeGo])
    }

    @Test("没选过或存了旧值时都退回 OpenCode Go")
    func defaultsToOpenCodeGo() throws {
        #expect(ChatProviderStore.selected(in: try isolated()) == .openCodeGo)

        let defaults = try isolated()
        for legacy in ["deepseek", "kimi", "openai"] {
            defaults.set(legacy, forKey: ChatProviderStore.defaultsKey)
            #expect(ChatProviderStore.selected(in: defaults) == .openCodeGo, "旧值 \(legacy) 要回退")
        }
    }

    @Test("内置兜底模型清单：不含废弃模型")
    func modelCatalog() {
        #expect(ChatProvider.openCodeGo.fallbackModels.map(\.id) == [
            "deepseek-v4.1-flash",
            "deepseek-v4-pro",
            "glm-5.3",
            "glm-5.3-flash",
            "glm-5.4",
            "grok-4.7",
            "gpt-5.6-luna",
            "gpt-6-luna",
            "hy4",
            "hy4-flash",
            "kimi-k3",
            "kimi-k3.1-pro",
            "longcat-2.5",
            "mimo-v2.6-flash",
            "mimo-v2.6-pro",
            "minimax-m3.1-flash",
            "minimax-m4",
            "step-5",
        ])
    }

    @Test("Responses 模型走 Responses，其余走 Chat Completions")
    func apiStylePerModel() {
        let responses: Set<String> = ["grok-4.7", "gpt-5.6-luna", "gpt-6-luna"]

        for model in ChatProvider.openCodeGo.fallbackModels {
            #expect(
                model.apiStyle == (responses.contains(model.id) ? .responses : .chat),
                "\(model.id) 的 apiStyle 不对"
            )
        }
    }

    @Test("每个模型只列自己支持的思考档位")
    func reasoningEffortsPerModel() throws {
        let kimi = try #require(ChatProvider.openCodeGo.fallbackModels.first { $0.id == "kimi-k3" })
        #expect(kimi.reasoningEfforts == [.max])
        #expect(kimi.defaultReasoningEffort == .max)

        let grok = try #require(ChatProvider.openCodeGo.fallbackModels.first { $0.id == "grok-4.7" })
        #expect(grok.reasoningEfforts == [.low, .high])
        #expect(grok.defaultReasoningEffort == .high)

        let mimo = try #require(ChatProvider.openCodeGo.fallbackModels.first { $0.id == "mimo-v2.6-flash" })
        #expect(mimo.acceptsReasoningEffort == false)
    }

    @Test("OpenCode Go 的端点、凭据与模型默认值")
    func openCodeGoProfile() {
        let restore = pinFallbackSnapshot()
        defer { restore() }
        #expect(ChatProvider.openCodeGo.title == "OpenCode Go")
        #expect(ChatProvider.openCodeGo.defaultBaseUrl == "https://opencode.ai/zen/go/v1")
        #expect(ChatProvider.openCodeGo.credentialKey == "OPENCODE_API_KEY")
        #expect(ChatProvider.openCodeGo.modelDefaultsKey == "feral.opencode-go.model")
        #expect(ChatProvider.openCodeGo.fallbackModel.id == "deepseek-v4.1-flash")
    }

    @Test("按 models.dev 的视觉能力标记模型")
    func imageCapability() {
        let textOnly: Set<String> = ["deepseek-v4-pro", "glm-5.3"]

        for model in ChatProvider.openCodeGo.fallbackModels {
            #expect(
                model.acceptsImages == !textOnly.contains(model.id),
                "\(model.id) 的图片能力不对"
            )
        }
    }

    @Test("当前目录里没有已存模型时退回默认模型")
    func resolvesMissingModelToDefault() {
        let provider = ChatProvider.openCodeGo
        let models = provider.fallbackModels
        #expect(provider.resolvedModel(id: "glm-5.4", in: models).id == "glm-5.4")
        #expect(provider.resolvedModel(id: "gone", in: models).id == "deepseek-v4.1-flash")
        #expect(provider.resolvedModel(id: nil, in: models).id == "deepseek-v4.1-flash")
    }

    @Test("提供商模型列表读取目录快照")
    func providerModelsReadSnapshot() {
        let restore = pinFallbackSnapshot()
        defer { restore() }
        #expect(ChatProvider.openCodeGo.models == ChatModelSnapshot.shared.models)
    }

    @Test("已存模型 ID 保持原值，由当前目录解析")
    func savedIDStaysRawForResolution() throws {
        let restore = pinFallbackSnapshot()
        defer { restore() }
        let defaults = try isolated()
        defaults.set("future-model", forKey: ChatProvider.openCodeGo.modelDefaultsKey)

        let saved = ChatModelStore.savedID(provider: .openCodeGo, in: defaults)
        #expect(saved == "future-model")
        let models = ChatProvider.openCodeGo.fallbackModels
        #expect(
            ChatProvider.openCodeGo.resolvedModel(id: saved, in: models).id
                == "deepseek-v4.1-flash"
        )
        let future = ChatModel(id: "future-model", title: "Future", note: "")
        #expect(
            ChatProvider.openCodeGo.resolvedModel(id: saved, in: models + [future]).id
                == "future-model"
        )
    }

    @Test("请求装配使用传入的同一份模型目录")
    func requestAssemblyUsesProvidedCatalog() throws {
        let restoreProvider = pinProvider(.openCodeGo)
        defer { restoreProvider() }
        ReasoningEffortStore.save(.high)
        defer { UserDefaults.standard.removeObject(forKey: ReasoningEffortStore.defaultsKey) }
        ChatModelStore.save(
            ChatModel(id: "deepseek-v4.1-flash", title: "T", note: ""),
            provider: .openCodeGo
        )
        defer { UserDefaults.standard.removeObject(forKey: ChatProvider.openCodeGo.modelDefaultsKey) }

        let models = [
            ChatModel(
                id: "deepseek-v4.1-flash",
                title: "T",
                note: "",
                reasoningEfforts: [.low, .max]
            )
        ]
        let options = try #require(ChatLlmConfig.requestOptions(in: models))
        #expect(options["reasoning_effort"]?.stringValue == "max")
        let config = ChatLlmConfig.openAi(in: models)
        #expect(config.model == "deepseek-v4.1-flash")
        #expect(config.apiStyle == .chat)
    }

    @Test("只有 wire 配置变化才重启 runtime")
    func runtimeConfigurationIgnoresMetadata() {
        let base = ChatModel(
            id: "m",
            title: "Old",
            note: "旧备注",
            reasoningEfforts: [.low]
        )
        let renamed = ChatModel(
            id: "m",
            title: "New",
            note: "新备注",
            reasoningEfforts: [.low]
        )
        #expect(base.hasSameRuntimeConfiguration(as: renamed))

        var image = base
        image.acceptsImages = true
        #expect(base.hasSameRuntimeConfiguration(as: image))

        var responses = base
        responses.apiStyle = .responses
        #expect(!base.hasSameRuntimeConfiguration(as: responses))

        var efforts = base
        efforts.reasoningEfforts = [.low, .high]
        #expect(!base.hasSameRuntimeConfiguration(as: efforts))

        var toggle = base
        toggle.acceptsThinkingToggle = true
        #expect(!base.hasSameRuntimeConfiguration(as: toggle))

        let other = ChatModel(id: "other", title: "Old", note: "旧备注", reasoningEfforts: [.low])
        #expect(!base.hasSameRuntimeConfiguration(as: other))
    }

    @Test("每个请求带稳定的会话头")
    func sessionHeaders() {
        let id = UUID()
        #expect(ChatProvider.openCodeGo.sessionHeaders(sessionID: id) == [
            "x-opencode-session": id.uuidString,
        ])
    }

    @Test("存了个不认识的模型名就退回默认，不崩")
    func fallsBackOnUnknownModel() throws {
        let restore = pinFallbackSnapshot()
        defer { restore() }
        let defaults = try isolated()
        defaults.set("moonshot-v1-8k", forKey: ChatProvider.openCodeGo.modelDefaultsKey)

        #expect(ChatModelStore.selected(provider: .openCodeGo, in: defaults).id == "deepseek-v4.1-flash")
    }

    @Test("环境变量优先于点选（联调通道），联调时能临时顶掉")
    func environmentWinsOverPick() throws {
        let restore = pinProvider(.openCodeGo)
        defer { restore() }
        let restoreSnapshot = pinFallbackSnapshot()
        defer { restoreSnapshot() }
        setenv("OPENCODE_GO_MODEL", "glm-5.3-flash", 1)
        defer { unsetenv("OPENCODE_GO_MODEL") }

        #expect(ChatLlmConfig.model == "glm-5.3-flash")
        #expect(ChatLlmConfig.isModelOverridden)
    }

    @Test("空串不算设过，别把默认模型顶掉")
    func emptyOverrideIgnored() throws {
        let restore = pinProvider(.openCodeGo)
        defer { restore() }
        let restoreSnapshot = pinFallbackSnapshot()
        defer { restoreSnapshot() }
        setenv("OPENCODE_GO_MODEL", "", 1)
        defer { unsetenv("OPENCODE_GO_MODEL") }

        #expect(ChatLlmConfig.model == ChatModelStore.selected(provider: .openCodeGo).id)
        #expect(ChatLlmConfig.isModelOverridden == false)
    }

    @Test("端点也可以被环境变量顶掉，空串不算")
    func baseUrlOverride() throws {
        let restore = pinProvider(.openCodeGo)
        defer { restore() }
        setenv("OPENCODE_GO_BASE_URL", "http://127.0.0.1:9/v1", 1)
        defer { unsetenv("OPENCODE_GO_BASE_URL") }
        #expect(ChatLlmConfig.baseUrl == "http://127.0.0.1:9/v1")
        #expect(ChatLlmConfig.isBaseUrlOverridden)

        setenv("OPENCODE_GO_BASE_URL", "", 1)
        #expect(ChatLlmConfig.baseUrl == ChatProvider.openCodeGo.defaultBaseUrl)
        #expect(ChatLlmConfig.isBaseUrlOverridden == false)
    }

    @Test("默认模型带档位；不认参数的模型一个多余字段都不发")
    func requestOptionsPerModel() throws {
        let restore = pinProvider(.openCodeGo)
        defer { restore() }
        let restoreSnapshot = pinFallbackSnapshot()
        defer { restoreSnapshot() }
        let chat = pinModel("deepseek-v4.1-flash")
        defer { chat() }
        #expect(ChatLlmConfig.requestOptions?["reasoning_effort"]?.stringValue == "high")
        #expect(ChatLlmConfig.requestOptions?["thinking"] == nil)

        setenv("OPENCODE_GO_MODEL", "mimo-v2.6-flash", 1)
        defer { unsetenv("OPENCODE_GO_MODEL") }
        #expect(ChatLlmConfig.requestOptions == nil)
    }

    @Test("档位可以临时顶掉，认不出的值退回默认")
    func effortOverride() throws {
        let restore = pinProvider(.openCodeGo)
        defer { restore() }
        let restoreSnapshot = pinFallbackSnapshot()
        defer { restoreSnapshot() }
        let chat = pinModel("deepseek-v4.1-flash")
        defer { chat() }
        setenv("OPENCODE_GO_REASONING_EFFORT", "low", 1)
        defer { unsetenv("OPENCODE_GO_REASONING_EFFORT") }
        #expect(ChatLlmConfig.requestOptions?["reasoning_effort"]?.stringValue == "low")

        setenv("OPENCODE_GO_REASONING_EFFORT", "medium", 1)
        #expect(ChatLlmConfig.reasoningEffort == .high, "认不出就退回默认 high")
    }

    @Test("设置页选过的档位直接进请求")
    func storedEffortApplies() throws {
        let restore = pinProvider(.openCodeGo)
        defer { restore() }
        let restoreSnapshot = pinFallbackSnapshot()
        defer { restoreSnapshot() }
        let chat = pinModel("deepseek-v4.1-flash")
        defer { chat() }
        ReasoningEffortStore.save(.max)
        defer { UserDefaults.standard.removeObject(forKey: ReasoningEffortStore.defaultsKey) }

        #expect(ChatLlmConfig.reasoningEffort == .max)
        #expect(ChatLlmConfig.requestOptions?["reasoning_effort"]?.stringValue == "max")
    }

    @Test("存了个认不出的档位就退回默认 high，不崩")
    func invalidStoredEffortFallsBack() throws {
        let restore = pinProvider(.openCodeGo)
        defer { restore() }
        let restoreSnapshot = pinFallbackSnapshot()
        defer { restoreSnapshot() }
        let chat = pinModel("deepseek-v4.1-flash")
        defer { chat() }
        UserDefaults.standard.set("ultra", forKey: ReasoningEffortStore.defaultsKey)
        defer { UserDefaults.standard.removeObject(forKey: ReasoningEffortStore.defaultsKey) }

        #expect(ChatLlmConfig.reasoningEffort == .high)
    }

    @Test("默认档位是 high")
    func defaultEffortIsHigh() {
        let restoreSnapshot = pinFallbackSnapshot()
        defer { restoreSnapshot() }
        unsetenv("OPENCODE_GO_REASONING_EFFORT")
        let chat = pinModel("deepseek-v4.1-flash")
        defer { chat() }
        #expect(ChatLlmConfig.reasoningEffort == .high)
        #expect(ReasoningEffort.fallback == .high)
    }

    @Test("模型不认存下来的档位时退回自己的默认档")
    func effortFallsBackPerModel() throws {
        let restoreProvider = pinProvider(.openCodeGo)
        defer { restoreProvider() }
        let restoreSnapshot = pinFallbackSnapshot()
        defer { restoreSnapshot() }
        ReasoningEffortStore.save(.max)
        defer { UserDefaults.standard.removeObject(forKey: ReasoningEffortStore.defaultsKey) }

        let kimi = pinModel("kimi-k3")
        defer { kimi() }
        #expect(ChatLlmConfig.reasoningEffort == .max)
        #expect(ChatLlmConfig.requestOptions?["reasoning_effort"]?.stringValue == "max")

        let grok = pinModel("grok-4.7")
        defer { grok() }
        #expect(ChatLlmConfig.reasoningEffort == .high)
        #expect(ChatLlmConfig.requestOptions?["reasoning"]?["effort"]?.stringValue == "high")
    }

    @Test("Responses 模型把档位放进 reasoning.effort")
    func responsesEffortOption() throws {
        let restoreProvider = pinProvider(.openCodeGo)
        defer { restoreProvider() }
        let restoreSnapshot = pinFallbackSnapshot()
        defer { restoreSnapshot() }
        let gpt = pinModel("gpt-6-luna")
        defer { gpt() }
        ReasoningEffortStore.save(.high)
        defer { UserDefaults.standard.removeObject(forKey: ReasoningEffortStore.defaultsKey) }

        let options = try #require(ChatLlmConfig.requestOptions)
        #expect(options["reasoning_effort"] == nil)
        #expect(options["reasoning"]?["effort"]?.stringValue == "high")
    }

    @Test("OpenAi 配置按模型决定 Chat 还是 Responses")
    func openAiApiStyle() throws {
        let restoreProvider = pinProvider(.openCodeGo)
        defer { restoreProvider() }
        let restoreSnapshot = pinFallbackSnapshot()
        defer { restoreSnapshot() }

        let gpt = pinModel("gpt-6-luna")
        defer { gpt() }
        #expect(ChatLlmConfig.openAi().apiStyle == .responses)

        let chat = pinModel("deepseek-v4.1-flash")
        defer { chat() }
        #expect(ChatLlmConfig.openAi().apiStyle == .chat)
    }

    private func isolated() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: "chat-provider-tests-\(UUID().uuidString)"))
    }

    /// 测试不读模拟器里真实的 ChatModels 缓存，固定到内置兜底目录。
    private func pinFallbackSnapshot() -> () -> Void {
        let previous = ChatModelSnapshot.shared.models
        ChatModelSnapshot.shared.replace(ChatProviderProfile.openCodeGo.models)
        return { ChatModelSnapshot.shared.replace(previous) }
    }

    private func pinModel(_ id: String) -> () -> Void {
        let key = ChatProvider.openCodeGo.modelDefaultsKey
        let previous = UserDefaults.standard.string(forKey: key)
        UserDefaults.standard.set(id, forKey: key)
        return {
            if let previous {
                UserDefaults.standard.set(previous, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
    }

    /// `ChatLlmConfig` 读的是 `.standard` 里的提供商选择：用例先把提供商钉住，
    /// 跑完还原，免得模拟器里点过的选择串进断言。
    private func pinProvider(_ provider: ChatProvider) -> () -> Void {
        let previous = UserDefaults.standard.string(forKey: ChatProviderStore.defaultsKey)
        ChatProviderStore.save(provider)
        return {
            if let previous {
                UserDefaults.standard.set(previous, forKey: ChatProviderStore.defaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: ChatProviderStore.defaultsKey)
            }
        }
    }
}
