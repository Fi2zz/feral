import Testing

@testable import Feral

@Suite("模型选择面板")
struct ModelPickerTests {
    @Test("思考档位按固定顺序排序，未知档位排在后面")
    func sortsEfforts() {
        #expect(
            ModelPickerEffort.sorted(["max", "low", "medium", "custom", "high"])
                == ["low", "medium", "high", "max", "custom"]
        )
    }

    @Test("已知档位使用统一文案")
    func labelsEfforts() {
        #expect(ModelPickerEffort.label("none") == "关闭")
        #expect(ModelPickerEffort.label("minimal") == "最低")
        #expect(ModelPickerEffort.label("low") == "低")
        #expect(ModelPickerEffort.label("medium") == "中")
        #expect(ModelPickerEffort.label("high") == "高")
        #expect(ModelPickerEffort.label("xhigh") == "极高")
        #expect(ModelPickerEffort.label("max") == "最高")
        #expect(ModelPickerEffort.label("ultra") == "极限")
        #expect(ModelPickerEffort.label("custom") == "custom")
    }

    @Test("当前档位不被支持时退回默认档，再退回第一项")
    func resolvesEfforts() {
        let efforts = [
            ModelPickerEffort(id: nil, title: "默认"),
            ModelPickerEffort(id: "low", title: "低"),
        ]
        #expect(ModelPickerEffort.resolvedID("low", in: efforts) == "low")
        #expect(ModelPickerEffort.resolvedID("max", in: efforts) == nil)
        #expect(
            ModelPickerEffort.resolvedID(
                "max",
                in: [ModelPickerEffort(id: "low", title: "低")]
            ) == "low"
        )
    }
}
