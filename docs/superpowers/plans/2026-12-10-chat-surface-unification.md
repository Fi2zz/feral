# 聊天外壳统一（A+B）实现计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 把本地聊天与远程会话共用的页面外壳（滚动跟随、顶部栏、底部栏、语音悬浮层、toast）抽成一份，并让远程获得本地已有的滚动/键盘交互。

**Architecture:** 先建六个小型共享件（`ChatScrollModel`、`ChatScrollSignal`、`ChatScrollSurface`、`ChatSurface`/`ChatToastModel`、`ChatHeader`、`ChatBottomBar`），再分两步迁移：先 `ChatView` + `ChatTranscript`，再 `RemoteSessionView`。两套消息渲染、两个 store、两套模型面板保持独立。

**Tech Stack:** SwiftUI、iOS 26、Swift Testing、XcodeGen（`make generate`）、Makefile（`make build` / `make test`）。

**Spec:** `docs/superpowers/specs/2026-12-10-chat-surface-unification-design.md`

## Global Constraints

- 部署目标 iOS 26，Swift 5 语言模式；不要改 `project.yml` 的版本设置。
- 新文件由 `make generate`（XcodeGen）自动纳入工程；**不要手改 `project.pbxproj`**。
- 保留 UI 测试依赖的标识：`chat.back`、`chat.newConversation`、`remote.model`、`remote.connecting`、`remote.refreshConnection`；远程返回按钮新增 `remote.back`。
- 远程不加自动朗读、不加免责声明条；点播朗读接线来自提交 `c670e62`，不得丢失。
- 两套消息渲染、`ChatStore` / `RemoteMonitorStore`、两套模型面板都不合并。
- 提交信息用 conventional commits，正文用中文短横线列表（跟仓库现有风格一致）。
- 本机 `xcodebuild` 曾出现“只有 invocation、没有任何结果”的空输出。若 `make build` 没有出现 `BUILD SUCCEEDED`，视为**未验证**：先修环境或明确报告，不要假设通过。

## Review Focus

- **流式首帧之后的增量**：本地只改 `streamingText` / `streamingReasoning`，不改 `messages`；指纹漏掉任一 buffer，跟随会在首帧后停止。
- **上滑后自己发消息**：必须强制回到底部；这条规则现在藏在 `ChatTranscript` 的消息观察里。
- **上滑后加载更早消息**：顶部插入内容不能把用户拽回底部。
- **流式中键盘弹出/收起**：不能因为布局变化关闭跟随，也不能把已脱离的用户重新吸回底部。
- **页面级错误**：`sendError`、文件导入、语音 alert 发生在 `ChatSurface` 子树之外，toast 仍必须出现。

---

### Task 1: `ChatScrollModel`

**Files:**
- Create: `Feral/Features/Chat/ChatScrollModel.swift`
- Test: `FeralTests/ChatScrollModelTests.swift`

**Interfaces:**
- Consumes: `ScrollFollowController`（已存在，判定逻辑和单测都保留）。
- Produces: `struct ChatScrollModel`，成员：
  - `var isFollowing: Bool { get }`
  - `var showsJumpToBottom: Bool { get }`
  - `mutating func update(distanceToBottom: CGFloat, fromUser: Bool)`
  - `mutating func contentGrew() -> Bool`
  - `mutating func userDidSend()`
  - `mutating func reset()`

- [ ] **Step 1: 写失败的测试**

```swift
import CoreGraphics
import Testing

@testable import Feral

@Suite("聊天滚动模型")
struct ChatScrollModelTests {
    @Test("默认跟随")
    func startsFollowing() {
        let model = ChatScrollModel()

        #expect(model.isFollowing)
        #expect(!model.showsJumpToBottom)
    }

    @Test("用户滚动离底后脱离，内容增长不再要求滚动")
    func detachesOnUserScroll() {
        var model = ChatScrollModel()
        model.update(distanceToBottom: 200, fromUser: true)

        let scrolls = model.contentGrew()
        #expect(!model.isFollowing)
        #expect(!scrolls)
        #expect(model.showsJumpToBottom)
    }

    @Test("布局变化不改变跟随状态")
    func layoutChangeKeepsFollowing() {
        var model = ChatScrollModel()
        model.update(distanceToBottom: 400, fromUser: false)

        let scrolls = model.contentGrew()
        #expect(model.isFollowing)
        #expect(scrolls)
    }

    @Test("发送消息强制回到跟随")
    func userDidSendRefollows() {
        var model = ChatScrollModel()
        model.update(distanceToBottom: 400, fromUser: true)
        model.userDidSend()

        let scrolls = model.contentGrew()
        #expect(scrolls)
        #expect(!model.showsJumpToBottom)
    }

    @Test("切会话重置跟随")
    func resetRefollows() {
        var model = ChatScrollModel()
        model.update(distanceToBottom: 400, fromUser: true)
        model.reset()

        #expect(model.isFollowing)
    }
}
```

- [ ] **Step 2: 跑测试确认失败**

Run:
```bash
make generate
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/ChatScrollModelTests | tail -20
```
Expected: 编译失败，`cannot find 'ChatScrollModel' in scope`。

- [ ] **Step 3: 实现 `ChatScrollModel`**

`Feral/Features/Chat/ChatScrollModel.swift`。`fromUser` 映射到 `.userScroll`，否则 `.layoutChange`；其余方法只转发给内部 `ScrollFollowController`，不复制判定。

```swift
import CoreGraphics

/// 聊天滚动面的状态。判定仍由 `ScrollFollowController` 负责。
struct ChatScrollModel: Equatable {
    private var controller = ScrollFollowController()

    var isFollowing: Bool { controller.isFollowing }
    var showsJumpToBottom: Bool { controller.showsJumpToBottom }

    mutating func update(distanceToBottom: CGFloat, fromUser: Bool) {
        controller.update(
            distanceToBottom: distanceToBottom,
            trigger: fromUser ? .userScroll : .layoutChange
        )
    }

    mutating func contentGrew() -> Bool { controller.contentGrew() }
    mutating func userDidSend() { controller.userDidSend() }
    mutating func reset() { controller.reset() }
}
```

- [ ] **Step 4: 跑测试确认通过**

Run: 同 Step 2 的命令。
Expected: `Test run with 5 tests passed`（或同等通过输出）。

- [ ] **Step 5: 提交**

```bash
git add Feral/Features/Chat/ChatScrollModel.swift FeralTests/ChatScrollModelTests.swift
git commit -m "feat(chat): add scroll model for chat surfaces"
```

---

### Task 2: `ChatScrollSignal`

**Files:**
- Create: `Feral/Features/Chat/ChatScrollSignal.swift`
- Test: `FeralTests/ChatScrollSignalTests.swift`

**Interfaces:**
- Produces: `struct ChatScrollSignal: Equatable`，成员：
  - `var messageCount: Int`
  - `var lastMessageID: UUID?`
  - `var streamingText: String`
  - `var streamingReasoning: String`
  - `var isSending: Bool`
  - 成员逐一初始化（memberwise init）。

- [ ] **Step 1: 写失败的测试**

```swift
import Foundation
import Testing

@testable import Feral

@Suite("聊天滚动指纹")
struct ChatScrollSignalTests {
    /// 固定 id：`base()` 每次返回不同 UUID 时，相等性测试会失去意义。
    private let messageID = UUID()

    private func base() -> ChatScrollSignal {
        ChatScrollSignal(
            messageCount: 3,
            lastMessageID: messageID,
            streamingText: "第一段",
            streamingReasoning: "想法",
            isSending: true
        )
    }

    @Test("流式正文变化会改变指纹")
    func streamingTextChanges() {
        var next = base()
        next.streamingText += "，第二段"

        #expect(next != base())
    }

    @Test("流式思考变化会改变指纹")
    func streamingReasoningChanges() {
        var next = base()
        next.streamingReasoning += "更多"

        #expect(next != base())
    }

    @Test("发送状态变化会改变指纹")
    func sendingChanges() {
        var next = base()
        next.isSending.toggle()

        #expect(next != base())
    }

    @Test("相同内容指纹相等")
    func identicalSignalsMatch() {
        #expect(base() == base())
    }
}
```

- [ ] **Step 2: 跑测试确认失败**

Run:
```bash
make generate
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/ChatScrollSignalTests | tail -20
```
Expected: 编译失败，找不到 `ChatScrollSignal`。

- [ ] **Step 3: 实现 `ChatScrollSignal`**

`Feral/Features/Chat/ChatScrollSignal.swift`：

```swift
import Foundation

/// 本地聊天内容的滚动指纹。流式增量只改 buffer、不改 `messages`，
/// 所以两个 buffer 必须参与相等性，否则首帧之后不再跟随。
struct ChatScrollSignal: Equatable {
    var messageCount: Int
    var lastMessageID: UUID?
    var streamingText: String
    var streamingReasoning: String
    var isSending: Bool
}
```

- [ ] **Step 4: 跑测试确认通过**

Run: 同 Step 2。
Expected: `Test run with 4 tests passed`。

- [ ] **Step 5: 提交**

```bash
git add Feral/Features/Chat/ChatScrollSignal.swift FeralTests/ChatScrollSignalTests.swift
git commit -m "feat(chat): add scroll signal that covers streaming buffers"
```

---

### Task 3: `ChatScrollSurface`

**Files:**
- Create: `Feral/Features/Chat/ChatScrollSurface.swift`
- Modify: `Feral/Features/Chat/ChatTranscript.swift`（只把 `UserScrollPhaseObserver`、`ScrollDistanceObserver` 两个 struct 移走）

**Interfaces:**
- Consumes: `ChatScrollModel`（Task 1）。
- Produces:
```swift
struct ChatScrollSurface<Content: View, Signal: Equatable>: View {
    let signal: Signal
    let resetID: AnyHashable
    @Binding var scroll: ChatScrollModel
    var dismissesKeyboardOnScroll = true
    var bottomAnchorInset: CGFloat = 1
    @ViewBuilder let content: (CGFloat) -> Content
}
```

职责：
- `GeometryReader → ScrollViewReader → ScrollView`；`content(proxyWidth)`，随后
  `Color.clear.frame(height: bottomAnchorInset).id("chat-scroll-bottom")`。
- `.scrollDismissesKeyboard(dismissesKeyboardOnScroll ? .interactively : .never)`。
- `UserScrollPhaseObserver` 记录 `@State userIsScrolling`；
  `ScrollDistanceObserver` 调 `scroll.update(distanceToBottom: distance, fromUser: userIsScrolling)`。
- 监听 `keyboardWillShow`：若 `scroll.isFollowing`，延迟 0.25s 贴底。
- Markdown 环境：`TapToLoadImageProvider`、`PlaceholderInlineImageProvider`、
  `.markdownSoftBreakMode(.lineBreak)`、`.textSelection(.enabled)`、http(s) `openURL`。
- `onAppear`：`scroll.reset()` + `settleToBottom`；`onChange(of: resetID)` 同上。
- `onChange(of: signal)`：`guard scroll.contentGrew()` 后无动画贴底。
- `onChange(of: scroll.followGeneration)`：立即无动画贴底。发送后的强制跟随
  用独立代际触发，不依赖父 / 子视图 `onChange` 的先后顺序。
- 右下角回到底部按钮：`scroll.showsJumpToBottom` 时显示，点击 `scroll.reset()` 并动画贴底。
- `settleToBottom` 沿用现有的立即 + 0.12s + 0.35s 三次滚动。

两个 observer 的代码原样从 `ChatTranscript.swift` 移入新文件，禁止复制成两份。

- [ ] **Step 1: 新建 `ChatScrollSurface.swift`，移入两个 observer 并实现 Surface**

- [ ] **Step 2: 从 `ChatTranscript.swift` 删除两个 observer 定义**

- [ ] **Step 3: 编译**

Run: `make build`
Expected: `** BUILD SUCCEEDED **`。Surface 尚未被使用，行为不变。

- [ ] **Step 4: 提交**

```bash
git add Feral/Features/Chat/ChatScrollSurface.swift Feral/Features/Chat/ChatTranscript.swift
git commit -m "refactor(chat): extract scroll surface and move scroll observers"
```

---

### Task 4: `ChatToastModel` + `ChatSurface`

**Files:**
- Create: `Feral/Features/Chat/ChatToastModel.swift`
- Create: `Feral/Features/Chat/ChatSurface.swift`
- Test: `FeralTests/ChatToastModelTests.swift`

**Interfaces:**
- Produces:
```swift
@Observable
final class ChatToastModel {
    var message: String?
    var isPresenting: Bool
    func show(_ message: String)
    func dismiss()
}

struct ChatSurface<Header: View, Content: View, Bottom: View>: View {
    let toast: ChatToastModel
    var background: Color = FeralTheme.chatBackground
    @ViewBuilder let header: () -> Header
    @ViewBuilder let content: () -> Content
    @ViewBuilder let bottom: () -> Bottom
}
```
- `ChatSurface` 用 `Binding(get: { toast.isPresenting }, set: { toast.isPresenting = $0 })`
  接 AlertToast，不要用 `@Bindable`。
- 根视图依次：`content()`、`.background(background)`、顶部 `safeAreaInset(header)`、
  底部 `safeAreaInset(bottom)`、`.toolbar(.hidden, for: .navigationBar)`、
  `.enablesInteractivePopGesture()`、`.toast(... duration: 2)`。

- [ ] **Step 1: 写失败的测试**

```swift
import Testing

@testable import Feral

@Suite("聊天 toast")
struct ChatToastModelTests {
    @Test("show 设置文案并弹出")
    func showPresents() {
        let toast = ChatToastModel()
        toast.show("连接失败")

        #expect(toast.message == "连接失败")
        #expect(toast.isPresenting)
    }

    @Test("dismiss 只收起，保留文案给退出动画")
    func dismissKeepsMessage() {
        let toast = ChatToastModel()
        toast.show("连接失败")
        toast.dismiss()

        #expect(!toast.isPresenting)
        #expect(toast.message == "连接失败")
    }
}
```

- [ ] **Step 2: 跑测试确认失败**

```bash
make generate
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/ChatToastModelTests | tail -20
```
Expected: 找不到 `ChatToastModel`。

- [ ] **Step 3: 实现 `ChatToastModel` 与 `ChatSurface`**

`ChatToastModel`：

```swift
import Observation

@Observable
final class ChatToastModel {
    var message: String?
    var isPresenting = false

    func show(_ message: String) {
        self.message = message
        isPresenting = true
    }

    func dismiss() {
        isPresenting = false
    }
}
```

`ChatSurface`：显式 `init(toast:background:header:content:bottom:)`，三个闭包都加
`@ViewBuilder` 和 `@escaping`；`toast` 用于 `isPresenting` binding，标题取
`toast.message ?? ""`。

- [ ] **Step 4: 跑测试与编译**

Run: `xcodebuild test ... -only-testing:FeralTests/ChatToastModelTests`，然后 `make build`。
Expected: 2 个测试通过，`BUILD SUCCEEDED`。

- [ ] **Step 5: 提交**

```bash
git add Feral/Features/Chat/ChatToastModel.swift Feral/Features/Chat/ChatSurface.swift FeralTests/ChatToastModelTests.swift
git commit -m "refactor(chat): extract chat surface shell and toast model"
```

---

### Task 5: `ChatHeader` + `ChatBackButton`

**Files:**
- Modify: `Feral/Features/Chat/ChatTopBar.swift`

**Interfaces:**
- Produces:
```swift
struct ChatHeader<Center: View, Trailing: View>: View {
    let onBack: () -> Void
    var backAccessibilityID = "chat.back"
    @ViewBuilder let center: () -> Center
    @ViewBuilder let trailing: () -> Trailing
}

struct ChatBackButton: View {
    let action: () -> Void
}
```

- `ChatHeader` = `ChatTopBar { ChatBackButton; center(); Spacer(minLength: 8); trailing() }`；
  返回按钮挂 `backAccessibilityID`。
- `ChatBackButton` 内部用 `GlassCircleButton(systemImage: "chevron.left", label: "返回", action:)`。

- [ ] **Step 1: 在 `ChatTopBar.swift` 末尾加两个类型**

- [ ] **Step 2: 编译**

Run: `make build`。Expected: `BUILD SUCCEEDED`。

- [ ] **Step 3: 提交**

```bash
git add Feral/Features/Chat/ChatTopBar.swift
git commit -m "refactor(chat): add shared chat header and back button"
```

---

### Task 6: `ChatBottomBar`

**Files:**
- Create: `Feral/Features/Chat/ChatBottomBar.swift`

**Interfaces:**
- Produces:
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

- 结构：`VStack(spacing: spacing) { notice? → TtsNoticeBar; banners(); composer() }`。
- 提示条带 `.transition(.move(edge: .bottom).combined(with: .opacity))`；
  容器 `.animation(.easeOut(duration: 0.18), value: notice != nil)`。

- [ ] **Step 1: 实现 `ChatBottomBar.swift`**

- [ ] **Step 2: 编译**

Run: `make build`。Expected: `BUILD SUCCEEDED`。

- [ ] **Step 3: 提交**

```bash
git add Feral/Features/Chat/ChatBottomBar.swift
git commit -m "refactor(chat): add shared bottom bar container"
```

---

### Task 7: 语音悬浮层 modifier

**Files:**
- Modify: `Feral/Features/Chat/VoiceRecordingPanel.swift`
- Modify: `Feral/Features/Chat/ChatComposerHost.swift`
- Modify: `Feral/Features/Remote/RemoteSessionView.swift`

**Interfaces:**
- Produces: `extension View { func voiceModeOverlay(_ voice: VoiceInputController, title: String) -> some View }`。
- 内部：`overlay(alignment: .bottom)`，`voice.phase != .idle` 时渲染 `VoiceModeOverlay`，
  参数映射与现有两处完全一致；`.ignoresSafeArea(edges: .bottom)`、`.transition(.opacity)`、
  `.zIndex(2)`。

- [ ] **Step 1: 在 `VoiceRecordingPanel.swift` 的 `VoiceModeOverlay` 后加 modifier**
- [ ] **Step 2: `ChatComposerHost` 用 `.voiceModeOverlay(voice, title: modelTitle)` 替换内联 overlay；保留原有 `.animation(.easeOut(duration: 0.15), value: voice.phase != .idle)`**
- [ ] **Step 3: `RemoteSessionView` 删除 body 里的内联 `overlay(alignment: .bottom)`，改挂 modifier**
- [ ] **Step 4: 编译**

Run: `make build`。Expected: `BUILD SUCCEEDED`。

- [ ] **Step 5: 手测语音悬浮层**：本地聊天和远程会话各按一次按住说话，确认面板从底部出现、取消/发送可点。

- [ ] **Step 6: 提交**

```bash
git add Feral/Features/Chat/VoiceRecordingPanel.swift Feral/Features/Chat/ChatComposerHost.swift Feral/Features/Remote/RemoteSessionView.swift
git commit -m "refactor(chat): share the voice mode overlay"
```

---

### Task 8: 本地聊天迁移

**Files:**
- Modify: `Feral/Features/Chat/ChatView.swift`
- Modify: `Feral/Features/Chat/ChatTranscript.swift`

**Interfaces:**
- `ChatTranscript` 新签名（删 `keyboardVisible`，加 `bubbleMaxWidth`）：
```swift
struct ChatTranscript: View {
    let conversationID: UUID
    let messages: [KimiChatMessage]
    let streamingText: String
    let streamingReasoning: String
    let isSending: Bool
    let isSearching: Bool
    let isAgentWorking: Bool
    let agentActivities: [AgentActivityItem]
    let subagentLive: SubAgentLiveStore?
    let speaker: TtsSpeaker
    let onDismissFailure: (UUID) -> Void
    let onStopSubagent: (Int) -> Void
    var bubbleMaxWidth: CGFloat
    var loadingCaption: String? = nil
}
```
- 消费 `ChatScrollModel`、`ChatScrollSignal`、`ChatScrollSurface`、`ChatSurface`、
  `ChatToastModel`、`ChatHeader`、`ChatBottomBar`。

**`ChatTranscript` 改造：**
- 删除 `follow`、`userIsScrolling`、`bottomAnchor`、`keyboardVisible`、
  `disclaimerVisible`、`contentPresent`、所有 scroll/settle/jump 函数、键盘通知、
  Markdown 环境、`openURL`、空态 overlay、免责声明 overlay。
- body 只剩 `LazyVStack`（保持 `.padding(.horizontal, 16)` / `.padding(.vertical, 14)`）、
  `.onChange(of: conversationID) { cache.retain(ids: Set(messages.map(\.id))) }`、
  `.sheet(item: $subagentSelection)`。
- `messageRow` 改用 `bubbleMaxWidth`。

**`ChatView` 改造：**
- 新增 `@State private var scroll = ChatScrollModel()`、`@State private var toast = ChatToastModel()`。
- body：
```swift
ChatSurface(toast: toast) {
    ChatHeader(onBack: onBack) { headerCenter } trailing: { headerTrailing }
} content: {
    ChatScrollSurface(
        signal: scrollSignal,
        resetID: store.conversationID,
        scroll: $scroll
    ) { width in
        ChatTranscript(..., bubbleMaxWidth: width * 0.8)
    }
    .overlay { if !contentPresent { Text("尽管问")... } }
    .overlay(alignment: .bottom) { if disclaimerVisible { ChatDisclaimerBar() } }
} bottom: {
    ChatBottomBar(
        notice: speaker.notice,
        onDismissNotice: { speaker.clearNotice() },
        onNoticeSettings: { speaker.clearNotice(); onOpenSettings() }
    ) {
        if isCoach, !store.suggestions.isEmpty, !store.isSending { suggestionChips }
        if store.isSending, store.isAgentEnabled, !agentActivityModel.subagents.isEmpty {
            AgentActivityCapsule(model: agentActivityModel) { isShowingAgentActivity = true }
                .padding(.horizontal, 16)
        }
    } composer: {
        if let question = store.pendingAgentQuestion { AgentQuestionCard(...) }
        else { ChatComposerHost(...) }
    }
    .animation(.easeOut(duration: 0.18), value: store.isSending)
}
```
- `headerCenter`：`isCoach` 时是原来的 “Running Agent” 胶囊（含 accessibility label），
  否则 `ChatModelButton(...)`。
- `headerTrailing`：新会话 `GlassCircleButton`（保留 `chat.newConversation`）+
  非空会话时 `conversationMenuButton`。
- 指纹：
```swift
private var scrollSignal: ChatScrollSignal {
    ChatScrollSignal(
        messageCount: store.messages.count,
        lastMessageID: store.messages.last?.id,
        streamingText: store.streamingText,
        streamingReasoning: store.streamingReasoning,
        isSending: store.isSending
    )
}
```
- 发送后强制跟随（只认新增的用户消息；Surface 通过 `followGeneration` 贴底）：
```swift
.onChange(of: store.messages.count) { oldCount, newCount in
    guard newCount > oldCount, store.messages.last?.role == .user else { return }
    scroll.userDidSend()
}
```
- `contentPresent` / `disclaimerVisible` 移入 `ChatView`；免责声明只看
  `contentPresent && !keyboardVisible`。
- `showToast(_:)` 改成 `toast.show(message)`；删除 `isShowingToast`、`toastText` 和
  `.toast` 修饰符。
- 保留 `keyboardVisible` 状态与键盘通知（它仍用于 composer 和免责声明）。
- 保留 `speaker` 的全部自动播报逻辑与 `onChange(of: store.streamingText)`。
- `isShowingAgentActivity`、`.sheet` 子代理活动面板保持在顶层。

- [ ] **Step 1: 改 `ChatTranscript`（去滚动、加 `bubbleMaxWidth`）**
- [ ] **Step 2: 改 `ChatView`（接入五个共享件）**
- [ ] **Step 3: 编译**

Run: `make build`。Expected: `BUILD SUCCEEDED`。

- [ ] **Step 4: 跑相关 UI 测试**

```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralUITests/ConversationListUITests \
  -only-testing:FeralUITests/ComposerUITests \
  -only-testing:FeralUITests/ModelPickerUITests | tail -20
```
Expected: 全部通过。

- [ ] **Step 5: 手测**

本地聊天：发一条消息看流式贴底；上滑后内容继续增长不拽回；点回到底部；键盘弹出/收起；
Coach 模式建议 chips 与问题卡；免责声明在键盘收起时出现。

- [ ] **Step 6: 提交**

```bash
git add Feral/Features/Chat/ChatView.swift Feral/Features/Chat/ChatTranscript.swift
git commit -m "refactor(chat): move local chat onto the shared surface"
```

---

### Task 9: 远程会话迁移

**Files:**
- Modify: `Feral/Features/Remote/RemoteSessionView.swift`
- Modify: `Feral/Features/Remote/RemoteTranscriptView.swift`

**Interfaces:**
- 消费 Task 1–8 的全部共享件。
- `RemoteTranscriptView` 删除自带的五个 Markdown 环境修饰（Surface 已统一提供）。

**`RemoteSessionView` 改造：**
- 新增 `@State private var scroll = ChatScrollModel()`、
  `@State private var toast = ChatToastModel()`、`@State private var keyboardVisible = false`；
  删除 `follow`、`userIsScrolling`、`isShowingToast`、`toastText`。
- body：
```swift
ChatSurface(toast: toast) {
    ChatHeader(
        onBack: { if let onBack { onBack() } else { dismiss() } },
        backAccessibilityID: "remote.back"
    ) { modelButton } trailing: { connectionStatusButton; sessionInfoMenu }
} content: {
    ChatScrollSurface(
        signal: scrollSignal,
        resetID: session.id,
        scroll: $scroll,
        bottomAnchorInset: 150
    ) { _ in
        VStack(alignment: .leading, spacing: 0) {
            earlierMessagesButton
            RemoteTranscriptView(...)
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
        }
    }
} bottom: {
    ChatBottomBar(
        notice: speaker.notice,
        onDismissNotice: { speaker.clearNotice() },
        spacing: 8
    ) {
        ForEach(store.pendingPermissions) { ... }
        ForEach(store.pendingForms) { ... }
        pendingErrorRow
        if !store.inbox.isEmpty { RemoteInboxRows(...) }
        if !store.outbox.isEmpty { RemoteOutboxRows(...) }
    } composer: {
        ChatComposer(... keyboardVisible: keyboardVisible ...)
    }
    .padding(.top, 6)
    .padding(.bottom, 8)
}
.voiceModeOverlay(voice, title: session.model ?? "电脑")
```
- `earlierMessagesButton`：原 `store.earlierMessagesCursor != nil` 的按钮抽成私有视图，
  放在消息列表内容顶部，保持全宽与 `.padding(.vertical, 8)`；不属于外壳。
- 删除 body 里的 `ScrollViewReader` / `ScrollView` / observer /
  `settleToBottom` / `scrollIfFollowing` / `scrollToBottom` / 键盘贴底代码。
- `send(_:text:)` 里的 `follow.userDidSend()` 改成 `scroll.userDidSend()`。
- `showToast(_:)` 改成 `toast.show(message)`；`store.sendError`、语音 alert、
  `fileImporter` 的错误回调都保留，只是不再自己持有 toast 状态。
- 键盘通知：新增 `keyboardWillShow/Hide` 两个 `onReceive` 维护 `keyboardVisible`，
  传给 composer（不再硬编码 `false`）。
- 保留：`speaker`（点播）、`scenePhase` 停播、`onDisappear`、
  模型/档位、连接/重连、文件预览、图片加载、`onChange(of: session.id)` 里的
  `speaker.stop()`（`settle` 现在由 Surface 的 `resetID` 负责）。

- [ ] **Step 1: 改 `RemoteSessionView` 的 body 与状态**
- [ ] **Step 2: 删除 `RemoteTranscriptView` 的重复 Markdown 环境修饰**
- [ ] **Step 3: 编译**

Run: `make build`。Expected: `BUILD SUCCEEDED`。

- [ ] **Step 4: 跑相关 UI 测试**

```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralUITests/RemoteMonitorUITests \
  -only-testing:FeralUITests/HomeModeUITests | tail -20
```
Expected: 全部通过。

- [ ] **Step 5: 手测远程会话**

流式贴底；上滑脱离；回到底部按钮；加载更早消息不拽回；键盘弹出/收起；权限卡/表单卡/
inbox/outbox 顺序；点播朗读与停止；语音悬浮层；连接失败重试提示走 toast。

- [ ] **Step 6: 提交**

```bash
git add Feral/Features/Remote/RemoteSessionView.swift Feral/Features/Remote/RemoteTranscriptView.swift
git commit -m "refactor(remote): move remote sessions onto the shared surface"
```

---

### Task 10: 清理与全量验证

**Files:**
- Modify: 仅当发现残留时。

- [ ] **Step 1: 搜残留**

```bash
grep -rn "isShowingToast\|toastText" Feral/Features/Chat Feral/Features/Remote
grep -rn "struct UserScrollPhaseObserver\|struct ScrollDistanceObserver" Feral
grep -rn "settleToBottom\|scrollIfFollowing\|userIsScrolling" Feral/Features/Chat Feral/Features/Remote
```
Expected：`ConversationListView` 之外没有 toast 旧状态；两个 observer 各只有一处定义；
滚动辅助函数只存在于 `ChatScrollSurface.swift`。

- [ ] **Step 2: 全量构建与测试**

```bash
make build
make test
```
Expected: `BUILD SUCCEEDED`，测试全绿。若输出为空，按 Global Constraints 视为未验证并报告。

- [ ] **Step 3: 提交（若有清理改动）**

```bash
git add -A Feral/Features/Chat Feral/Features/Remote
git commit -m "chore(chat): remove leftover scroll and toast state"
```
