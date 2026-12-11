# Chat 错误详情与首次钉顶动画设计

- 日期：2026-12-11
- 状态：待确认
- 范围：`Feral/Core/Support`、`Feral/Features/Chat`、`Feral/Features/Remote`

## 1. 为什么做

现在错误分散在三种呈现里：

- 本地聊天：持久化 `.failure` 消息 + `ChatFailureBanner`，整行点击即删除；
- 远端会话：`sendError` 走 2 秒 toast，长错误看不完、不能复制；
- 远端会话列表：`sessionActionError` 同样走 toast。

ConversationKit 的 `ErrorWrapper` / `onError` / `PresentErrorAction` 提供了一个可借鉴的
结构：页面持有错误模型，叶子视图通过 environment action 上报，页面统一展示详情。
Feral 的模型里没有 `Error` 对象（失败是字符串或持久化消息），所以不原样移植，
只吸收这个结构。

## 2. 目标

- 页面级统一错误详情：标题、摘要、完整文本、复制。
- 远端 `sendError` 不再 2 秒消失：底部错误条常驻，可查看详情/关闭。
- 本地失败消息保留内联 banner，但长文本可进详情页复制。
- 为 Chat 0.2 的工具失败行留出同一套入口。

## 3. 非目标

- 不做 retry。本地/远端重试都需要保存原始 prompt，另做。
- 不把所有 toast 都改成 sheet；附件、语音等短错误继续 toast。
- 不改远端权限卡、表单卡、连接横幅。
- 不改语音 alert（已有“去设置”动作）。
- 不做全局错误中心或日志上报。

## 4. 反目标

- 失败详情不能丢失原文，不能只显示 `localizedDescription`。
- 不能为每个错误弹模态 sheet 打断输入。
- 不能把 `Error` 塞进 SwiftData 模型。

## 5. 约束

- iOS 26，Swift 5 语言模式，无新依赖。
- `ChatSurface` 目前只有两个调用方（`ChatView`、`RemoteSessionView`），可以加必填参数。
- 本地失败消息的正文已经是给人看的一句话（`ErrorText.reason`），详情页只负责完整展示与复制。

## 6. 方案对比

| 方案 | 内容 | 取舍 |
|---|---|---|
| A. 原样移植三件套 | 复制 `ErrorWrapper` / `PresentErrorAction` / `onError` | Feral 没有天然的 `Error` 生产者，容易变成死代码 |
| B. Feral 化（已选） | `PresentedError` + 页面级 `ChatErrorModel` + 统一 sheet + environment action | 改动可控，远端和本地都能用，未来工具错误可复用 |
| C. 只搬 `ErrorWrapper` | 需要时 `.sheet(item:)` | 解决不了“错误消失、不能复制” |

选择 B。

## 7. 设计

### 7.1 数据模型

新增 `Feral/Core/Support/ChatErrorModel.swift`：

```swift
struct PresentedError: Identifiable {
    let id = UUID()
    var title: String
    var summary: String?     // 一行摘要，错误条/banner 用
    var detail: String       // 详情页完整文本
    var copyText: String     // 默认等于 detail
}

@Observable
final class ChatErrorModel {
    var presented: PresentedError?

    func present(_ error: PresentedError)
    func dismiss()
}
```

不放 `retry` 闭包：本轮没有可用的重试语义，避免模型里出现没人用的字段。

### 7.2 上报通道

新增 environment action，形态对齐 ConversationKit 的 `PresentErrorAction`，但 payload 是
Feral 的 `PresentedError`：

```swift
struct PresentChatErrorAction {
    private let handler: @MainActor (PresentedError) -> Void

    init(handler: @escaping @MainActor (PresentedError) -> Void = { _ in })

    @MainActor
    func callAsFunction(_ error: PresentedError)
}

extension EnvironmentValues {
    var presentChatError: PresentChatErrorAction
}

extension View {
    /// 注入错误上报通道；叶子视图通过 @Environment(\.presentChatError) 使用。
    func presentChatErrors(_ model: ChatErrorModel) -> some View
}
```

### 7.3 详情页与宿主

新增 `Feral/Core/Support/ChatErrorSheet.swift`：

- `ChatErrorSheet`：`NavigationStack` + 可滚动正文，等宽字体、`textSelection(.enabled)`；
  工具栏“复制”（复制后短暂显示“已复制”）和关闭按钮；`presentationDetents([.medium, .large])`。
- `.chatErrorSheet(_ model: ChatErrorModel)`：用 `sheet(item:)` 绑定 `model.presented`。
- `ChatErrorBar`：底部常驻错误条，图标 + 两行摘要 + “详情” + 关闭。

`ChatSurface` 新增 `errors: ChatErrorModel`，在 body 上挂：

```swift
.chatToast(toast)
.chatErrorSheet(errors)
.presentChatErrors(errors)
```

### 7.4 本地聊天

- `ChatView` 持有 `@State private var errors = ChatErrorModel()`，传给 `ChatSurface`。
- `ChatFailureBanner`：
  - 整行不再承担“关闭”语义；
  - 正文最多 3 行，下面一个“查看详情”按钮，通过 `@Environment(\.presentChatError)` 打开
    sheet（详情、复制）；
  - 右侧 xmark 单独负责关闭失败消息；
  - 新增无障碍标识：`chat.failure.detail`、`chat.failure.dismiss`。
- composer / 语音 / 附件错误继续走现有 toast。

### 7.5 远端会话

- `RemoteSessionView` 持有 `errors`，传给 `ChatSurface`。
- `sendError` 不再在 `onChange` 里 toast，改为在 `bottomBanners` 里渲染 `ChatErrorBar`：
  - “详情”打开 `ChatErrorSheet`（标题“操作失败”）；
  - 关闭调用 `store.clearSendError()`；
  - 下一次发送/操作开始时 store 自带的 `sendError = nil` 会清掉旧错误。
- `RemoteSessionListView` 持有自己的 `errors`，挂 `.chatErrorSheet(errors)`；
  `sessionActionError` 的 `onChange` 从 toast 改为 `errors.present(...)`；
  `create(in:)` 失败时的手动提示也走同一个模型。
- `RemoteMonitorStore` 新增 `clearSessionActionError()`：present 之后清空，
  否则同一个错误连续出现时 `onChange` 不会再触发（现有 toast 也有这个问题）。
- `controlError` 保持现在的内联展示，本轮不动。

### 7.6 Scroll：首次钉顶动画

- `ChatScrollSurface.scheduleScroll` 的 pinned 分支尊重 `animated` 参数：
  `transaction.disablesAnimations = !animated`。
- `onChange(of: scroll.pinnedID)` 调用 `scheduleScroll(proxy, force: true, animated: true)`。
- 内容增长触发的 re-pin 继续 `animated: false`，流式期间不抖。
- `.scrollBounceBehavior(.always)` 作为可选项，真机确认后再决定，默认不加。
- 不做 `scrollTargetBehavior(.viewAligned)`：Feral 的 content 是外部注入的 `LazyVStack`，
  接入需要改结构，而且会改变用户自由滚动的手感。

## 8. 风险与回归面

- **滚动顺序**：发送时 `followGeneration` 与 `pinnedID` 同轮变化，最终以 scheduler 最后一次
  请求为准；现有顺序依赖不变。若出现“回底和钉顶打架”，再合并成单一滚动请求。
- **失败 banner 语义变化**：从“点一下关闭”变成“详情 + 显式关闭”，需更新无障碍提示；
  现有测试不依赖整行点击关闭。
- **错误条占空间**：远端底部错误条摘要限制 2 行，可关闭；不会叠加多个（同一时刻只有一个
  `sendError`）。
- **UI 测试**：`ScrollBehaviorUITests` 的最终位置断言不受动画影响；新增标识不破坏现有查询。

## 9. 验证

- 单元：`ChatErrorModelTests`（present/dismiss、copyText 默认值、summary 可空）。
- 现有：`ChatScrollModelTests`、`ScrollBehaviorUITests`、`ChatIntegrationTests`、
  `RemoteMonitorUITests`。
- 手测：远端发送失败、媒体加载失败、会话列表操作失败；本地失败消息详情与复制；
  发送后用户消息平滑钉顶；流式期间不抖；连续发送时错误条清除。

## 10. 留给实现者的决定

- `ChatErrorBar` 的文件位置，是否复用 `ChatFailureBanner` 的部分样式。
- 复制按钮是否需要一个短暂的“已复制”状态（建议做，成本低）。
- `scrollBounceBehavior(.always)` 是否保留。
- 错误 sheet 的标题文案（本地“错误详情”，远端“操作失败”）。
