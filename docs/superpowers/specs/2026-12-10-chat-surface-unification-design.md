# 聊天外壳统一（A+B）设计

日期：2026-12-10
涉及：`Feral/Features/Chat/ChatView.swift`、`Feral/Features/Chat/ChatTranscript.swift`、
`Feral/Features/Remote/RemoteSessionView.swift`、`Feral/Features/Remote/RemoteTranscriptView.swift`

## 意图与为什么

本地聊天（`ChatView`）和远程会话（`RemoteSessionView`）现在各写了一套页面外壳：
滚动与贴底跟随、顶部栏、底部提示/横幅/输入条、语音悬浮层、toast。两边的
消息渲染确实不同，但外壳是同一套交互，重复维护导致行为漂移——远程没有
“回到底部”，键盘处理也不一致。

目标不是合并消息类型，而是把外壳抽成一份，同时（B）让远程获得本地已有的
交互细节。

## 目标

- 外壳只有一份实现：滚动跟随、顶部栏骨架、底部栏骨架、语音悬浮层、toast。
- 本地与远程的滚动/键盘/回到底部行为一致。
- `ChatView` 与 `RemoteSessionView` 的行数明显下降，各自只保留“自己的内容”。
- 不改变现有 UI 测试依赖的可访问性标识。

## 非目标

- 不合并 `KimiChatMessage` 与 `RemoteMessage` / `RemoteTurn`。
- 不合并 `ChatStore` 与 `RemoteMonitorStore`，不引入 `ChatBackend` 协议（方案 C）。
- 不合并两套模型选择面板（本地 `ModelPickerPanel`、远程档位面板）。
- 不重做权限卡、表单卡、inbox/outbox、远程文件树/上传、更早消息分页。
- 不给远程加自动朗读，不给远程加免责声明条。

## 反目标

- 出现一个带 `isRemote` / `isCoach` 分支的巨型 `UniversalChatView`。
- 为了复用外壳，让两个 store 暴露对方不需要的能力。
- 滚动跟随、键盘避让出现任何可见回归。

## 现状与约束

- 已有共享件：`ChatTopBar`、`GlassCircleButton`、`ModelPillButton`、`ChatComposer`、
  `TtsNoticeBar`、`MessageSpeechButton` / `MessageCopyButton`、`ScrollFollowController`、
  `FeralMarkdownTheme`、`UserScrollPhaseObserver`、`ScrollDistanceObserver`。
- 重复最重的部分：
  - `ChatTranscript` 自带 `GeometryReader + ScrollViewReader + ScrollView`、贴底、
    键键盘通知、回到底部按钮、Markdown 环境、免责声明、空态。
  - `RemoteSessionView` 在 body 里再写一遍 `ScrollViewReader + ScrollView`、贴底、
    观察器、更早消息按钮、150pt 底部占位、`onChange(session.id)`。
  - 两边各写一遍 `TtsNoticeBar + 横幅 + composer + toast` 的底栏。
  - 两边各写一遍 `VoiceModeOverlay`（本地在 `ChatComposerHost`，远程在 View body）。
- 工作区有未提交的 TTS 点播改动（`RemoteSessionView`、`RemoteTranscriptView`、
  `TtsSpeaker` 等）。实现必须基于当前工作区，不得回退这些改动。
- 部署目标 iOS 26，Swift 5 语言模式，Xcode 工程 scheme 为 `Feral`。

## 方案（A/B/C 取舍）

| 方案 | 内容 | 取舍 |
|------|------|------|
| A. 抽外壳 | 只抽滚动/顶部/底部/语音/toast | 改动可控，直接消重 |
| B. 统一交互 | 远程获得本地已有的滚动、键盘、回到底部 | 产品差异要逐条确认 |
| C. `ChatBackend` 协议 | 两 store 收敛为统一接口，单一聊天面 | 工作量最大，收益要等第三个后端 |

选择 **A+B**。C 被排除：目前没有第三个聊天后端；强行抽象会把远程独有的
权限、表单、分页、文件能力泄漏进协议，反而增加耦合。消息渲染保持两套是
有意为之，因为两者的数据形状（turn 聚合、工具、懒加载图片）本就不同。

## 设计

### 1. `ChatSurface`：页面外壳

新增 `Feral/Features/Chat/ChatSurface.swift`。

```swift
struct ChatSurface<Header: View, Content: View, Bottom: View>: View {
    @Bindable var toast: ChatToastModel        // 页面持有，body 级别的回调也能用
    var background: Color = FeralTheme.chatBackground
    @ViewBuilder let header: () -> Header
    @ViewBuilder let content: () -> Content
    @ViewBuilder let bottom: () -> Bottom

    var body: some View {
        content()
            .background(background)
            .safeAreaInset(edge: .top, spacing: 0) { header() }
            .safeAreaInset(edge: .bottom, spacing: 0) { bottom() }
            .toolbar(.hidden, for: .navigationBar)
            .enablesInteractivePopGesture()
            .toast(isPresenting: $toast.isPresenting, duration: 2) { ... }
    }
}
```

职责：背景、顶部/底部 safe area、隐藏导航栏、右滑返回、toast 宿主。

toast 用页面注入的 `@Observable ChatToastModel`，**不用 environment action**：
`RemoteSessionView` 的 `sendError`、语音 alert、`fileImporter` 回调都挂在 body
层级，位于 `ChatSurface` 子树之外，读不到子树里注入的 environment。注入模型后，
这些回调直接调 `toast.show("…")`，不再各自持有 `isShowingToast` / `toastText`。

`ConversationListView` 目前也有一份自己的 toast；本次不动它（它不在两个聊天面内），
后续可迁移。

### 2. `ChatScrollSurface` + `ChatScrollModel`：滚动行为

新增 `Feral/Features/Chat/ChatScrollSurface.swift`。

```swift
@Observable
final class ChatScrollModel {
    private var controller = ScrollFollowController()
    var isFollowing: Bool { controller.isFollowing }
    var showsJumpToBottom: Bool { controller.showsJumpToBottom }
    func update(distanceToBottom: CGFloat, fromUser: Bool)
    func userDidSend()
    func reset()
}

struct ChatScrollSurface<Content: View, Signal: Equatable>: View {
    let signal: Signal          // 调用方各自构造的内容指纹，见下
    let resetID: AnyHashable    // 会话身份变化时回到底部
    var scroll: ChatScrollModel
    var dismissesKeyboardOnScroll = true
    var bottomAnchorInset: CGFloat = 1
    @ViewBuilder let content: (CGFloat) -> Content   // 参数为滚动区宽度
}
```

`signal` 是**每个调用方自己构造的指纹**，不是“消息数组长度”。流式增量只改
buffer、不改数组，必须进指纹：

- 本地：`messages.count` + `streamingText` + `streamingReasoning` + `isSending`
  + 末条消息 id。少任何一项，首帧之后就会停止跟随。
- 远程：直接复用现有 `scrollSignal`（末条 `RemoteMessage` 的文本 / 思考 / 工具
  长度 + working 状态）。

任何变化都触发一次跟随检查；是否真的滚动由 `ChatScrollModel.isFollowing` 决定。
因此“思考提交后被清空”这类变短的变化不会造成异常跳动，和现状一致。

`ChatScrollSurface` 不解析消息角色。本地“发出新消息后强制回到底部”的规则留在
`ChatView`：观察 `store.messages.last?.id`，若最后一条是用户消息则调用
`scroll.userDidSend()`。composer、Coach 建议 chips、`AgentQuestionCard` 三个
发送入口都不用改，行为与现有 `ChatTranscript` 内的观察保持一致。

`ChatScrollModel` 内部只包一层 `ScrollFollowController`，不复制判定逻辑；
现有 `ScrollFollowControllerTests` 继续覆盖。Surface 负责：

- `GeometryReader → ScrollViewReader → ScrollView`，把宽度传给内容。
- 两个已有观察器 + `follow.update`。
- `onAppear` / `resetID` 变化时 `reset + settleToBottom`。
- `signal` 变化时 `scrollIfFollowing`。
- 底部锚点、回到底部按钮、键盘弹起贴底、`scrollDismissesKeyboard(.interactively)`。
- 两个 Markdown 环境修饰（image provider / soft break / openURL）——两个消息流都需要。

`ChatTranscript` 因此退化成纯列表（`LazyVStack` + 消息行），不再持有
`ScrollView` / 跟随状态 / 回到底部 / 免责声明 / 空态；这些交给 Surface 与
`ChatView` 的 overlay 槽。

### 3. `ChatHeader` + `ChatBackButton`

新增到 `ChatTopBar.swift`（或同目录新文件）：

```swift
struct ChatHeader<Center: View, Trailing: View>: View {
    let onBack: () -> Void
    var backAccessibilityID = "chat.back"
    @ViewBuilder let center: () -> Center
    @ViewBuilder let trailing: () -> Trailing
}

struct ChatBackButton: View { let action: () -> Void }
```

- 本地：中间 `ChatModelButton` 或 Coach 胶囊，尾部“新会话 + 会话操作”。
- 远程：中间 `ModelPillButton`，尾部“连接状态 + 会话信息”。

标识：本地继续用 `chat.back`（`ConversationListUITests` 依赖）；远程用
`remote.back`（目前没有测试依赖它）。一个元素只能有一个标识，所以远程不共用
`chat.back`。

### 4. `ChatBottomBar`

新增 `Feral/Features/Chat/ChatBottomBar.swift`。

```swift
struct ChatBottomBar<Banners: View, Composer: View>: View {
    var notice: TtsNotice?
    var onDismissNotice: () -> Void = {}
    var onNoticeSettings: (() -> Void)? = nil
    var spacing: CGFloat = 6
    @ViewBuilder let banners: () -> Banners
    @ViewBuilder let composer: () -> Composer
}
```

- 统一 `TtsNoticeBar`、间距、出现/消失动画。
- 本地 banners：Coach 建议 chips、子代理活动胶囊；composer：`AgentQuestionCard`
  或 `ChatComposerHost`。
- 远程 banners：权限卡、表单卡、发送错误行、inbox、outbox；composer：`ChatComposer`。
- 横幅顺序由各自 `banners` 决定，共享件只负责容器与提示条。

### 5. 语音悬浮层

把 `ChatComposerHost` 与 `RemoteSessionView` 里各写一遍的 `VoiceModeOverlay`
抽成 `VoiceOverlayModifier`：

```swift
extension View {
    func voiceModeOverlay(_ voice: VoiceInputController, title: String) -> some View
}
```

两边都挂这一个 modifier，`zIndex` 统一。`ChatComposerHost` 与远程 composer
都保留各自的语音回调（远程的转写会直接发送，本地按发送状态决定）。

### 6. 调用方改造

`ChatView.body` 变成：

```swift
ChatSurface {
    ChatHeader(onBack: onBack) { ... } trailing: { ... }
} content: {
    ChatScrollSurface(signal: ..., resetID: store.conversationID, scroll: scroll) { width in
        ChatTranscript(messages: ..., maxBubbleWidth: width * 0.8, ...)
    }
} bottom: {
    ChatBottomBar(notice: speaker.notice, ...) { banners } composer: { ... }
}
```

`RemoteSessionView` 同构，banners 换成远程那组卡片。更早消息按钮放在
`ChatTranscript` / `RemoteTranscriptView` 内容顶部（它属于消息列表，不属于外壳）。

## 行为决策（已与需求方确认）

1. 远程**不加**自动朗读；只保留点播朗读，现有工作区的 TTS 改动保留。
2. 两套模型面板保持独立，只共用顶栏药丸（`ModelPillButton` 已共用）。
3. 远程**不加**免责声明条。
4. 远程获得：回到底部按钮、键盘感知 composer、滚动收起键盘。
5. 两边的空态/占位文案分别保留（“尽管问” vs “等待输出…”）。

## 风险与回归面

- **滚动跟随**（最高风险）：远程有“顶部插入更早消息”，本地有流式文本/思考增量。
  跟随判定必须继续只由用户滚动关闭；加载更早消息时用户本来就在顶部，不应被拉回。
- **键盘避让**：本地用 `keyboardWillShow/Hide` + `scrollDismissesKeyboard`；远程
  现在硬编码 `keyboardVisible: false`。统一后远程行为会变，需要真机确认输入条不被挡。
- **底部占位**：远程现有 150pt 底部 spacer，本地是 1pt 锚点。先通过
  `bottomAnchorInset` 保持远程原值，验证后再收敛。
- **语音悬浮层层级**：本地 `zIndex(1)`、远程 `zIndex(2)`，统一后确认不被底栏裁剪。
- **UI 测试标识**：`chat.back`、`chat.newConversation`、`remote.model`、
  `remote.connecting`、`remote.refreshConnection` 必须保留；远程返回按钮新增
  `remote.back`。
- **已提交的点播朗读**：`c670e62` 把 `RemoteSessionView` / `RemoteTranscriptView`
  接入 `speaker`，重构时不得丢掉这条接线。

## 验证

- 单元：`ScrollFollowControllerTests`、`TtsSpeakerTests`、`ChatIntegrationTests`。
- UI：`ConversationListUITests`、`ComposerUITests`、`ModelPickerUITests`、
  `RemoteMonitorUITests`、`HomeModeUITests`。
- 手测：本地/远程流式输出贴底、用户上滑脱离、回到底部、加载更早消息、
  键盘弹出/收起、语音悬浮层、toast、Coach 模式、权限卡弹出时的底栏顺序。

## 留给实现者的判断

- `ChatSurface` / `ChatScrollSurface` 的具体泛型形状与是否需要 `AnyView`。
- `ChatTranscript` 是否改名（如 `ChatTranscriptList`）以反映它不再滚动。
- 远程底部占位最终取 1pt 还是保留补偿值。
- 何时提交：建议先落地共享件 + 本地改造，再改远程，分成两个可编译的提交。

## 评审后定下的实现细节（「建造者」检查）

- `signal` 按调用方构造；本地必须包含两个流式 buffer，不能只看 `messages.count`。
- 发送后强制跟随由 `ChatView` 观察末条消息驱动，Surface 不认识 role。
- toast 用页面注入的 `ChatToastModel`，保证 body 级别的错误回调也能用。
- 远程返回按钮用 `remote.back`，本地保持 `chat.back`。
