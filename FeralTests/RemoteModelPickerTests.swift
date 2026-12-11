import Testing

@testable import Feral

@Suite("远程模型选择条目")
struct RemoteModelPickerTests {
    @Test("变体按顺序映射，并在最前插入默认档")
    func mapsVariants() {
        let model = RemoteModelInfo(
            providerID: "opencode",
            modelID: "deepseek",
            name: "DeepSeek",
            variants: ["max", "low"]
        )

        let option = model.pickerOption
        #expect(option.id == "opencode/deepseek")
        #expect(option.title == "DeepSeek")
        #expect(option.subtitle == "opencode/deepseek")
        #expect(option.efforts.map(\.id) == [nil, "low", "max"])
        #expect(option.efforts.map(\.title) == ["默认", "低", "最高"])
    }

    @Test("没有变体时不提供思考档位")
    func hidesEffortsWhenEmpty() {
        let model = RemoteModelInfo(providerID: "opencode", modelID: "m", name: "M")
        #expect(model.pickerOption.efforts.isEmpty)
    }
}
