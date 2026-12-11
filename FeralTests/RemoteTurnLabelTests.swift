import Testing

@testable import Feral

@Suite("每轮回答的元信息")
struct RemoteTurnLabelTests {
    @Test("agent、模型名和耗时按 TUI 的格式拼起来")
    func buildsLabel() {
        let label = RemoteTurnLabel.text(
            agent: "build",
            model: "DeepSeek V4.1 Flash 1017",
            durationMilliseconds: 375_000
        )

        #expect(label == "Build · DeepSeek V4.1 Flash 1017 · 6m 15s")
    }

    @Test("缺的字段不占位")
    func skipsMissingParts() {
        #expect(RemoteTurnLabel.text(agent: nil, model: "Kimi", durationMilliseconds: nil) == "Kimi")
        #expect(RemoteTurnLabel.text(agent: "plan", model: nil, durationMilliseconds: 12_000) == "Plan · 12s")
        #expect(RemoteTurnLabel.text(agent: nil, model: nil, durationMilliseconds: nil) == nil)
    }

    @Test("耗时按秒/分/时缩写")
    func formatsDuration() {
        #expect(RemoteTurnLabel.duration(9_000) == "9s")
        #expect(RemoteTurnLabel.duration(60_000) == "1m")
        #expect(RemoteTurnLabel.duration(375_000) == "6m 15s")
        #expect(RemoteTurnLabel.duration(7_200_000) == "2h")
        #expect(RemoteTurnLabel.duration(3_900_000) == "1h 5m")
    }

    @Test("模型名先按目录键、再按 API id 匹配，都没有就用原始 id")
    func resolvesModelName() {
        let models = [
            RemoteModelInfo(
                providerID: "opencode-go", modelID: "deepseek-v4.1-flash",
                name: "DeepSeek V4.1 Flash 1017", catalogID: "deepseek-v4.1-flash"
            ),
            RemoteModelInfo(
                providerID: "opencode-go", modelID: "api-name",
                name: "Kimi K3.1 Pro", catalogID: "kimi-k3.1-pro"
            ),
        ]

        #expect(RemoteTurnLabel.modelName(
            RemoteMessageModel(providerID: "opencode-go", modelID: "deepseek-v4.1-flash"),
            models: models
        ) == "DeepSeek V4.1 Flash 1017")
        #expect(RemoteTurnLabel.modelName(
            RemoteMessageModel(providerID: "opencode-go", modelID: "kimi-k3.1-pro"),
            models: models
        ) == "Kimi K3.1 Pro")
        #expect(RemoteTurnLabel.modelName(
            RemoteMessageModel(providerID: "gone", modelID: "unknown-model"),
            models: models
        ) == "unknown-model")
        #expect(RemoteTurnLabel.modelName(nil, models: models) == nil)
    }
}
