import Foundation
import Testing

@testable import Feral

@Suite("提供商与模型选择", .serialized)
struct CoachProviderTests {
    @Test("提供商两家：DeepSeek 与 OpenCode Go")
    func offersTwoProviders() {
        #expect(CoachProvider.allCases == [.deepseek, .openCodeGo])
    }

    @Test("没选过的时候用 DeepSeek")
    func defaultsToDeepSeek() throws {
        #expect(CoachProviderStore.selected(in: try isolated()) == .deepseek)
    }

    @Test("选过提供商记得住，不认识的值退回 DeepSeek")
    func remembersProvider() throws {
        let defaults = try isolated()
        CoachProviderStore.save(.openCodeGo, to: defaults)

        #expect(CoachProviderStore.selected(in: defaults) == .openCodeGo)
        #expect(CoachProviderStore.selected(in: try isolated()) == .deepseek, "另一个域不受影响")

        defaults.set("openai", forKey: CoachProviderStore.defaultsKey)
        #expect(CoachProviderStore.selected(in: defaults) == .deepseek)

        defaults.set("kimi", forKey: CoachProviderStore.defaultsKey)
        #expect(CoachProviderStore.selected(in: defaults) == .deepseek, "旧安装里存的 kimi 选择回退")
    }

    @Test("两家预设模型清单：防手滑改错 ID")
    func modelCatalog() {
        #expect(CoachProvider.deepseek.models.map(\.id) == ["deepseek-flash"])
        #expect(CoachProvider.openCodeGo.models.map(\.id) == [
            "deepseek-v4.1-flash",
            "kimi-k3.1-pro",
            "glm-5.3",
            "qwen3.8-max",
            "minimax-m3",
            "mimo-v2.6-flash",
        ])
    }

    @Test("OpenCode Go 的端点、凭据与模型默认值")
    func openCodeGoProfile() {
        #expect(CoachProvider.openCodeGo.title == "OpenCode Go")
        #expect(CoachProvider.openCodeGo.defaultBaseUrl == "https://opencode.ai/zen/go/v1")
        #expect(CoachProvider.openCodeGo.credentialKey == "OPENCODE_API_KEY")
        #expect(CoachProvider.openCodeGo.modelDefaultsKey == "feral.opencode-go.model")
        #expect(CoachProvider.openCodeGo.fallbackModel.id == "deepseek-v4.1-flash")
    }

    @Test("按 models.dev 的视觉能力标记模型")
    func imageCapability() throws {
        #expect(CoachProvider.deepseek.models[0].acceptsImages)
        let glm = try #require(CoachProvider.openCodeGo.models.first { $0.id == "glm-5.3" })
        #expect(glm.acceptsImages == false)
        #expect(CoachProvider.openCodeGo.models.filter { $0.id != "glm-5.3" }.allSatisfy { $0.acceptsImages })
    }

    @Test("OpenCode Go 每个请求带会话头，DeepSeek 不带")
    func sessionHeaders() {
        let id = UUID()
        #expect(CoachProvider.openCodeGo.sessionHeaders(sessionID: id) == [
            "x-opencode-session": id.uuidString,
        ])
        #expect(CoachProvider.deepseek.sessionHeaders(sessionID: id).isEmpty)
    }

    @Test("每个提供商各记模型，互不干扰")
    func modelSelectionPerProvider() throws {
        let defaults = try isolated()
        #expect(CoachModelStore.selected(provider: .deepseek, in: defaults).id == "deepseek-flash")
        #expect(CoachModelStore.selected(provider: .openCodeGo, in: defaults).id == "deepseek-v4.1-flash")

        CoachModelStore.save(CoachProvider.openCodeGo.models[1], provider: .openCodeGo, to: defaults)

        #expect(CoachModelStore.selected(provider: .openCodeGo, in: defaults).id == "kimi-k3.1-pro")
        #expect(CoachModelStore.selected(provider: .deepseek, in: defaults).id == "deepseek-flash", "别家的选择不受影响")
    }

    @Test("存了个不认识的模型名就退回这家默认，不崩")
    func fallsBackOnUnknownModel() throws {
        let defaults = try isolated()
        defaults.set("moonshot-v1-8k", forKey: CoachProvider.deepseek.modelDefaultsKey)

        #expect(CoachModelStore.selected(provider: .deepseek, in: defaults).id == "deepseek-flash")
    }

    @Test("环境变量优先于点选（DeepSeek 联调通道），联调时能临时顶掉")
    func environmentWinsOverPick() throws {
        let restore = pinProvider(.deepseek)
        defer { restore() }
        setenv("DEEPSEEK_MODEL", "deepseek-mock", 1)
        defer { unsetenv("DEEPSEEK_MODEL") }

        #expect(CoachLlmConfig.model == "deepseek-mock")
        #expect(CoachLlmConfig.isModelOverridden)
    }

    @Test("选了 OpenCode Go 之后 DEEPSEEK_MODEL 不生效，免得 mock 通道串到真服务")
    func environmentIgnoredForOtherProviders() throws {
        let restore = pinProvider(.openCodeGo)
        defer { restore() }
        let previousModel = UserDefaults.standard.string(forKey: CoachProvider.openCodeGo.modelDefaultsKey)
        CoachModelStore.save(CoachProvider.openCodeGo.models[1], provider: .openCodeGo)
        defer {
            if let previousModel {
                UserDefaults.standard.set(previousModel, forKey: CoachProvider.openCodeGo.modelDefaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: CoachProvider.openCodeGo.modelDefaultsKey)
            }
        }
        setenv("DEEPSEEK_MODEL", "deepseek-mock", 1)
        defer { unsetenv("DEEPSEEK_MODEL") }

        #expect(CoachLlmConfig.model == "kimi-k3.1-pro")
        #expect(CoachLlmConfig.isModelOverridden == false)
    }

    @Test("DEEPSEEK_BASE_URL 不会顶掉 OpenCode Go")
    func deepSeekBaseUrlIgnoredForOpenCodeGo() throws {
        let restore = pinProvider(.openCodeGo)
        defer { restore() }
        unsetenv("OPENCODE_GO_BASE_URL")
        setenv("DEEPSEEK_BASE_URL", "http://127.0.0.1:9/v1", 1)
        defer { unsetenv("DEEPSEEK_BASE_URL") }

        #expect(CoachLlmConfig.baseUrl == CoachProvider.openCodeGo.defaultBaseUrl)
        #expect(CoachLlmConfig.isBaseUrlOverridden == false)
    }

    @Test("OPENCODE_GO_BASE_URL 不会顶掉 DeepSeek")
    func openCodeGoBaseUrlIgnoredForDeepSeek() throws {
        let restore = pinProvider(.deepseek)
        defer { restore() }
        unsetenv("DEEPSEEK_BASE_URL")
        setenv("OPENCODE_GO_BASE_URL", "http://127.0.0.1:9/v1", 1)
        defer { unsetenv("OPENCODE_GO_BASE_URL") }

        #expect(CoachLlmConfig.baseUrl == CoachProvider.deepseek.defaultBaseUrl)
        #expect(CoachLlmConfig.isBaseUrlOverridden == false)
    }

    @Test("空串不算设过，别把默认模型顶掉")
    func emptyOverrideIgnored() throws {
        let restore = pinProvider(.deepseek)
        defer { restore() }
        setenv("DEEPSEEK_MODEL", "", 1)
        defer { unsetenv("DEEPSEEK_MODEL") }

        #expect(CoachLlmConfig.model == CoachModelStore.selected(provider: .deepseek).id)
        #expect(CoachLlmConfig.isModelOverridden == false)
    }

    @Test("DeepSeek 带思考开关与档位；不认参数的模型一个多余字段都不发")
    func requestOptionsPerModel() throws {
        let restoreDeepSeek = pinProvider(.deepseek)
        defer { restoreDeepSeek() }
        #expect(CoachLlmConfig.requestOptions?["thinking"]?["type"]?.stringValue == "enabled")
        #expect(CoachLlmConfig.requestOptions?["reasoning_effort"]?.stringValue == "high")

        let restoreOpenCode = pinProvider(.openCodeGo)
        defer { restoreOpenCode() }
        setenv("OPENCODE_GO_MODEL", "qwen3.8-max", 1)
        defer { unsetenv("OPENCODE_GO_MODEL") }

        #expect(CoachLlmConfig.requestOptions == nil)
    }

    @Test("档位可以临时顶掉，认不出的值退回默认")
    func effortOverride() throws {
        let restore = pinProvider(.deepseek)
        defer { restore() }
        setenv("DEEPSEEK_REASONING_EFFORT", "low", 1)
        defer { unsetenv("DEEPSEEK_REASONING_EFFORT") }
        #expect(CoachLlmConfig.requestOptions?["reasoning_effort"]?.stringValue == "low")

        setenv("DEEPSEEK_REASONING_EFFORT", "medium", 1)
        #expect(CoachLlmConfig.reasoningEffort == .high, "认不出就退回默认 high")
    }

    @Test("设置页选过的档位直接进请求，DeepSeek 也认")
    func storedEffortApplies() throws {
        let restore = pinProvider(.deepseek)
        defer { restore() }
        ReasoningEffortStore.save(.max)
        defer { UserDefaults.standard.removeObject(forKey: ReasoningEffortStore.defaultsKey) }

        #expect(CoachLlmConfig.reasoningEffort == .max)
        #expect(CoachLlmConfig.requestOptions?["reasoning_effort"]?.stringValue == "max")
    }

    @Test("环境变量顶掉设置页选过的档位（DeepSeek 联调通道）")
    func environmentEffortWinsOverStored() throws {
        let restore = pinProvider(.deepseek)
        defer { restore() }
        ReasoningEffortStore.save(.max)
        defer { UserDefaults.standard.removeObject(forKey: ReasoningEffortStore.defaultsKey) }
        setenv("DEEPSEEK_REASONING_EFFORT", "low", 1)
        defer { unsetenv("DEEPSEEK_REASONING_EFFORT") }

        #expect(CoachLlmConfig.reasoningEffort == .low)
        #expect(CoachLlmConfig.isEffortOverridden)
    }

    @Test("存了个认不出的档位就退回默认 high，不崩")
    func invalidStoredEffortFallsBack() throws {
        let restore = pinProvider(.deepseek)
        defer { restore() }
        UserDefaults.standard.set("ultra", forKey: ReasoningEffortStore.defaultsKey)
        defer { UserDefaults.standard.removeObject(forKey: ReasoningEffortStore.defaultsKey) }

        #expect(CoachLlmConfig.reasoningEffort == .high)
    }

    @Test("默认档位是 high")
    func defaultEffortIsHigh() {
        unsetenv("DEEPSEEK_REASONING_EFFORT")
        #expect(CoachLlmConfig.reasoningEffort == .high)
        #expect(ReasoningEffort.fallback == .high)
    }

    private func isolated() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: "coach-provider-tests-\(UUID().uuidString)"))
    }

    /// `CoachLlmConfig` 读的是 `.standard` 里的提供商选择：用例先把提供商钉住，
    /// 跑完还原，免得模拟器里点过的选择串进断言。
    private func pinProvider(_ provider: CoachProvider) -> () -> Void {
        let previous = UserDefaults.standard.string(forKey: CoachProviderStore.defaultsKey)
        CoachProviderStore.save(provider)
        return {
            if let previous {
                UserDefaults.standard.set(previous, forKey: CoachProviderStore.defaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: CoachProviderStore.defaultsKey)
            }
        }
    }
}
