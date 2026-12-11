# 模型选择与思考强度统一设计

- 日期：2026-12-11
- 状态：待确认（Draft for approval）
- 范围：`Feral/Core/Composer`、`Feral/Features/Chat`、`Feral/Features/Remote`、`Feral/Core/Remote/RemoteModels.swift`、`FeralUITests/ModelPickerUITests.swift`

## 意图

本地聊天和远程会话各有一套模型选择 popover。模型列表、模型行、思考强度行和空状态重复实现，文案也不一致（「思考等级」/「思考强度」，快速/标准/深度 vs 低/中/高/最高）。把展示部分收敛到一个共享面板，模型列表由调用方传入；切换行为仍由各自回调决定。

## 目标

- 一个共享 `ModelPickerPanel`，同时服务 `ChatView` 和 `RemoteSessionView`。
- 面板只接收展示数据和回调，不读 `ChatProvider`、`ChatModelStore`、`RemoteMonitorStore`。
- 模型行、思考强度行、空状态、宽度和内边距只有一份实现。
- 文案统一为「思考强度」；档位用一张共享表：默认 / 关闭 / 最低 / 低 / 中 / 高 / 极高 / 最高 / 极限。本地 `low/high/max` 显示为 低/高/最高。
- 本地切换模型仍然写入 `ChatModelStore` 并重启 runtime；远程仍然调用 `store.switchModel`，运行中拦截提示不变。

## 非目标

- 不改模型目录来源、请求参数、`ReasoningEffort` 持久化 key。
- 不改远程模型切换协议或 `RemoteMonitorStore`。
- 不改顶部药丸的外观；`ModelPillButton` 继续复用。
- 不改变「本地没有默认档位、远程有默认档位」的语义。

## 方案对比

| 方案 | 取舍 |
|---|---|
| A. 展示型共享面板 + `ModelPickerOption`（选定） | 列表由外部传入；两端只做一次映射；面板不依赖任何领域 store |
| B. 泛型面板，直接接收 `ChatModel` / `RemoteModelInfo` | 类型不丢，但 title/subtitle/efforts 闭包让 API 明显变重 |
| C. 只抽模型行和思考行 | 改动小，但两个 popover 仍各自维护布局和状态 |

选定 A。

## 接口

`Feral/Core/Composer/ModelPickerPanel.swift`：

```swift
struct ModelPickerOption: Identifiable, Hashable {
    let id: String
    let title: String
    let subtitle: String
    let efforts: [ModelPickerEffort]
}

struct ModelPickerEffort: Hashable {
    let id: String?      // nil = 模型默认
    let title: String
}

struct ModelPickerPanel: View {
    let models: [ModelPickerOption]
    let selectedModelID: String?
    let selectedEffortID: String?
    var emptyMessage: String = "没有可选模型。"
    var notice: String? = nil
    var agentEnabled: Binding<Bool>? = nil
    var allowsModelChange = true
    var allowsEffortChange = true
    let onSelectModel: (ModelPickerOption) -> Void
    /// 返回 false 表示调用方拒绝这次切换（例如远程会话正在运行），面板会收起。
    let onSelectEffort: (String?) -> Bool
}
```

- 模型行：标题 + 副标题 + 勾选，点击后回调再 `dismiss()`。
- 思考行：标题「思考强度」，`Picker` 菜单；没有档位时显示「不适用」；`allowsEffortChange == false` 时只显示当前文案。回调返回 false 时面板收起并保留原值。
- `notice` 显示在顶部橙色提示条；`agentEnabled` 非空时在底部追加子代理开关。
- 面板固定宽度 340，列表最高 360。

## 调用方

- `ChatModelButton` 新增 `models: [ChatModel]` 参数；把 `ChatModel` 映射为 `ModelPickerOption`，副标题用 `note`；选中回调继续走 `onSelect`（`ChatRootView` 保存 + 重启）；思考档位存 `ReasoningEffortStore`。
- `ChatView` / `ChatRootView` 把当前 provider 的模型列表传进 `ChatModelButton`，面板本身不再读全局模型目录。
- `RemoteSessionView` 把 `store.models` 映射为 `ModelPickerOption`，副标题用 `model.id`；远程非空 `variants` 前插入 `nil` 的「默认」档；回调继续调用 `selectModel` / `selectVariant`，保留运行中拦截提示。
- `RemoteModelVariant` 的排序和文案表移入共享的 `ModelPickerEffort`，删除重复枚举。

## 验证

- `make build` 通过。
- 更新 `FeralUITests/ModelPickerUITests.swift`：面板标题从「思考等级」改为「思考强度」；模型选择后按钮值仍更新。
- 手动回归：本地模型面板的覆盖提示、子代理开关仍在；远程面板的空状态、默认档位、运行中切换拦截不变。
