# 模型选择与思考强度统一实现计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 把本地聊天和远程会话的模型选择 / 思考强度选择收敛到一个共享面板，模型列表由调用方传入。

**Architecture:** `ModelPickerPanel` 只接收展示型 `ModelPickerOption` 和选择回调；`ChatModelButton` 把 `[ChatModel]` 映射进去，`RemoteSessionView` 把 `[RemoteModelInfo]` 映射进去。切换模型、保存档位、远程拦截等行为仍留在各自调用方。

**Tech Stack:** SwiftUI、Swift Testing、XCTest/XCUITest。

**Spec:** `docs/superpowers/specs/2026-12-11-model-picker-unification-design.md`

## Global Constraints

- 面板不读 `ChatProvider`、`ChatModelStore`、`RemoteMonitorStore`；模型列表和选中项全部由参数传入。
- 文案统一为「思考强度」；档位文案只有一份：默认 / 关闭 / 最低 / 低 / 中 / 高 / 极高 / 最高 / 极限。
- 本地模型切换仍写入 `ChatModelStore` 并 `runtime.restart()`；远程仍调用 `store.switchModel`。
- 远程会话运行中切换模型或思考强度仍然拦截并提示「请先停止当前会话，再切换模型或思考强度。」
- 保持无障碍标识：本地药丸 `选择模型`，远程药丸 `remote.model`。
- 本地环境变量覆盖时：模型行不可点，思考强度只显示当前值；远程模型目录为空时显示「没有读到可选模型。」

## Review Focus

- 本地 `MODEL` 被环境变量覆盖：面板应显示橙色提示、模型行点不动，思考强度只显示值。
- 本地存下的档位不被当前模型支持：应显示该模型的默认档，而不是空选择。
- 远程会话的 variant 不被模型支持：应退回「默认」，而不是 Picker 空白。
- 远程模型目录为空：面板只显示空状态，不出现思考强度行。
- 远程会话正在运行：点模型或档位后 popover 关闭，并出现停止提示。
- 本地切换模型后：药丸标题和无障碍 value 都更新为新模型。

---

### Task 1: 共享面板与本地聊天接入

**Files:**
- Modify: `Feral/Core/Composer/ModelPickerPanel.swift`
- Modify: `Feral/Core/Composer/ChatModelButton.swift`
- Modify: `Feral/Features/Chat/ChatView.swift:5-12,140-151`
- Modify: `Feral/Features/Chat/ChatRootView.swift:16-40`
- Create: `FeralTests/ModelPickerTests.swift`
- Modify: `FeralUITests/ModelPickerUITests.swift:14`
- Add: `docs/superpowers/specs/2026-12-11-model-picker-unification-design.md`

**Interfaces:**
- Produces:
  - `struct ModelPickerOption: Identifiable, Hashable { let id: String; let title: String; let subtitle: String; let efforts: [ModelPickerEffort] }`
  - `struct ModelPickerEffort: Hashable { let id: String?; let title: String }`
  - `static func ModelPickerEffort.sorted(_ ids: [String]) -> [String]`
  - `static func ModelPickerEffort.label(_ id: String) -> String`
  - `static func ModelPickerEffort.resolvedID(_ id: String?, in efforts: [ModelPickerEffort]) -> String?`
  - `ModelPickerPanel.init(models:selectedModelID:selectedEffortID:emptyMessage:notice:agentEnabled:allowsModelChange:allowsEffortChange:onSelectModel:onSelectEffort:)`
  - `onSelectEffort: (String?) -> Bool`；返回 false 表示调用方拒绝切换，面板收起并保留原值。
- Consumes: 现有 `ModelPillButton`、`ChatModel`、`ReasoningEffortStore`、`ChatLlmConfig`。

- [ ] **Step 1: 写失败的共享文案 / 排序测试**

创建 `FeralTests/ModelPickerTests.swift`：

```swift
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
```

- [ ] **Step 2: 跑测试确认失败**

Run:

```bash
make generate
xcodebuild test \
  -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/ModelPickerTests
```

Expected: FAIL，编译报 `ModelPickerEffort` 未定义。

- [ ] **Step 3: 实现共享面板**

重写 `Feral/Core/Composer/ModelPickerPanel.swift`，包含：

- `ModelPickerOption` / `ModelPickerEffort` 两个展示类型。
- `ModelPickerEffort` 的静态度量表：

```swift
private static let order = [
    "none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra",
]
```

- `ModelPickerPanel` 结构和行为：
  - 输入：`models`、`selectedModelID`、`selectedEffortID`、`emptyMessage`、`notice`、`agentEnabled`、`allowsModelChange`、`allowsEffortChange`、两个回调。
  - `@State private var effortID: String?`，在自定义 `init` 里用 `selectedEffortID` 初始化。
  - 顶部有 `notice` 时显示橙色 `Label`，图标 `wrench.and.screwdriver`，背景 `.orange.opacity(0.08)`。
  - `models.isEmpty` 时显示 `emptyMessage`；否则列表最高 360，行间 `Divider().padding(.leading, 18)`。
  - 模型行：标题 `.subheadline.weight(.semibold)`、副标题 `.footnote` 次要色单行截断、选中项 `checkmark`；水平 18 / 垂直 14。点击后先调 `onSelectModel`，再 `dismiss()`；`allowsModelChange == false` 时 `.disabled(true)`。
  - 思考行：标签「思考强度」；有档位且 `allowsEffortChange` 时显示 `.menu` Picker，选项来自当前模型的 `efforts`；否则显示当前档位文案或「不适用」。
  - 当前档位 fallback 调用 `ModelPickerEffort.resolvedID(effortID, in: efforts)`：优先保留仍被支持的档位，其次选 `id == nil` 的默认档，最后选第一项。
  - `ModelPickerEffort.resolvedID` 实现为纯函数，方便单测。
  - 底部 `agentEnabled` 非空时追加 Divider + 现有「子代理（实验）」开关和说明。
  - 固定 `.frame(width: 340)`，外层 `.padding(.vertical, 10)`。

- [ ] **Step 4: 接入本地聊天**

`Feral/Core/Composer/ChatModelButton.swift`：

- 新增 `let models: [ChatModel]`。
- 在 popover 里用 `models.map` 生成 `[ModelPickerOption]`：`subtitle = note`，`efforts = reasoningEfforts.map { ModelPickerEffort(id: $0.rawValue, title: ModelPickerEffort.label($0.rawValue)) }`。
- `selectedModelID = model.id`；`selectedEffortID = effectiveEffort.rawValue`。
- `notice = ChatLlmConfig.isModelOverridden ? "模型被环境变量顶掉，点选不生效" : nil`。
- `agentEnabled` 原样传入。
- `allowsModelChange = !ChatLlmConfig.isModelOverridden`，`allowsEffortChange = !ChatLlmConfig.isEffortOverridden`。
- `onSelectModel` 用 id 找回 `ChatModel` 后调用现有 `onSelect`。
- `onSelectEffort` 把非空 id 转成 `ReasoningEffort`、`ReasoningEffortStore.save`，返回 true；无效 id 返回 false。
- `effectiveEffort` 保持原逻辑：覆盖时用 `ChatLlmConfig.reasoningEffort`；否则存下的档位不在 `model.reasoningEfforts` 里就退回 `model.defaultReasoningEffort`。

`Feral/Features/Chat/ChatView.swift`：

- 新增 `let models: [ChatModel]`。
- `ChatModelButton` 调用处传 `models: models`。

`Feral/Features/Chat/ChatRootView.swift`：

- 给两个 `ChatView` 构造点传 `models: ChatProviderStore.selected().models`。

- [ ] **Step 5: 更新 UI 测试**

`FeralUITests/ModelPickerUITests.swift`：

- 第 14 行的 `app.staticTexts["思考等级"]` 改为 `app.staticTexts["思考强度"]`。
- 新增环境变量覆盖用例：

```swift
func testEnvOverrideShowsNoticeAndDisablesModelRows() {
    let app = XCUIApplication()
    app.launchArguments = ["-feral.home.mode", "chat"]
    app.launchEnvironment["OPENCODE_GO_MODEL"] = "deepseek-v4-pro"
    app.launch()
    openConversation(app)

    app.buttons["选择模型"].tap()
    XCTAssertTrue(
        app.staticTexts["模型被环境变量顶掉，点选不生效"].waitForExistence(timeout: 2)
    )
    let row = app.buttons["DeepSeek V4 Pro"]
    XCTAssertTrue(row.waitForExistence(timeout: 2))
    XCTAssertFalse(row.isEnabled)
}
```

- [ ] **Step 6: 构建并跑测试**

Run:

```bash
make build
xcodebuild test \
  -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/ModelPickerTests \
  -only-testing:FeralUITests/ModelPickerUITests
```

Expected: build 成功；单元测试和 `ModelPickerUITests` 全部 PASS。

- [ ] **Step 7: 提交**

```bash
git add \
  docs/superpowers/specs/2026-12-11-model-picker-unification-design.md \
  docs/superpowers/plans/2026-12-11-model-picker-unification.md \
  Feral/Core/Composer/ModelPickerPanel.swift \
  Feral/Core/Composer/ChatModelButton.swift \
  Feral/Features/Chat/ChatView.swift \
  Feral/Features/Chat/ChatRootView.swift \
  FeralTests/ModelPickerTests.swift \
  FeralUITests/ModelPickerUITests.swift
git commit -m "refactor(chat): unify model picker panel"
```

---

### Task 2: 远程会话接入并删除重复实现

**Files:**
- Modify: `Feral/Features/Remote/RemoteSessionView.swift:31,296-424`
- Modify: `Feral/Core/Remote/RemoteModels.swift:354-381`（删除 `RemoteModelVariant`）
- Create: `FeralTests/RemoteModelPickerTests.swift`

**Interfaces:**
- Consumes: Task 1 的 `ModelPickerOption`、`ModelPickerEffort`、`ModelPickerPanel`。
- Produces: `extension RemoteModelInfo { var pickerOption: ModelPickerOption { get } }`。

- [ ] **Step 1: 写失败的远程映射测试**

创建 `FeralTests/RemoteModelPickerTests.swift`：

```swift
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
```

- [ ] **Step 2: 跑测试确认失败**

Run:

```bash
make generate
xcodebuild test \
  -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/RemoteModelPickerTests
```

Expected: FAIL，编译报 `RemoteModelInfo` 没有 `pickerOption`。

- [ ] **Step 3: 实现远程映射**

在 `Feral/Features/Remote/RemoteSessionView.swift` 加内部扩展：

```swift
extension RemoteModelInfo {
    /// 远程模型 → 共享选择面板的展示条目。
    var pickerOption: ModelPickerOption {
        let variants = ModelPickerEffort.sorted(variants)
        let efforts: [ModelPickerEffort] = variants.isEmpty ? [] : (
            [ModelPickerEffort(id: nil, title: "默认")]
                + variants.map {
                    ModelPickerEffort(id: $0, title: ModelPickerEffort.label($0))
                }
        )
        return ModelPickerOption(
            id: id,
            title: name,
            subtitle: id,
            efforts: efforts
        )
    }
}
```

- [ ] **Step 4: 替换远程 popover**

`Feral/Features/Remote/RemoteSessionView.swift`：

- `modelPickerPanel` 改为：

```swift
private var modelPickerPanel: some View {
    ModelPickerPanel(
        models: store.models.map(\.pickerOption),
        selectedModelID: currentModelInfo?.id,
        selectedEffortID: currentModelInfo == nil ? nil : currentModelVariant,
        emptyMessage: "没有读到可选模型。",
        onSelectModel: { option in
            guard let model = store.models.first(where: { $0.id == option.id }) else { return }
            selectModel(model)
        },
        onSelectEffort: selectVariant
    )
    .task {
        if store.models.isEmpty, store.phase == .connected {
            await store.loadControlCatalog()
        }
    }
}
```

- 删除 `thinkingRow`、`thinkingBinding`、`modelRow`。
- `selectModel` / `selectVariant` / `blockModelSwitch` 里不再手动设置 `isShowingModelPicker`（面板点击时已 `dismiss()`）；`blockModelSwitch` 只保留 toast。
- 保留 `currentModelRef`、`currentModelVariant`、`currentModelInfo`、`currentModelTitle` 和 `selectModel` 的 variant 继承逻辑。
- 从 `Feral/Core/Remote/RemoteModels.swift` 删除整个 `RemoteModelVariant` 枚举。

- [ ] **Step 5: 构建并跑测试**

Run:

```bash
make build
xcodebuild test \
  -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/RemoteModelPickerTests \
  -only-testing:FeralTests/RemoteMonitorStoreTests
```

Expected: build 成功；远程映射测试和现有 `RemoteMonitorStoreTests` 全部 PASS。

- [ ] **Step 6: 提交**

```bash
git add \
  Feral/Features/Remote/RemoteSessionView.swift \
  Feral/Core/Remote/RemoteModels.swift \
  FeralTests/RemoteModelPickerTests.swift
git commit -m "refactor(remote): reuse shared model picker panel"
```
