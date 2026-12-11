# Chat / Computer 双模式主页 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 把根页面改成 Chat / Computer 双模式主页：顶部分段切换，中间直接显示当前模式的会话列表，点会话进详情；Chat 列表底部复用完整输入框，发送后立刻进入新会话。

**Architecture:** `HomeView` 持有唯一的 `ChatStore`、当前电脑与两套 `NavigationStack`。Chat 栈根是 `ConversationListView`，详情是改造后的 `ChatView`；Computer 栈根是 `RemoteComputerRootView`，详情是现有 `RemoteSessionView`。抽屉与 `SlideMenu` 使用全部移除，会话管理、搜索、设置迁到根页和列表。

**Tech Stack:** Swift 5 / SwiftUI / SwiftData / Observation；Swift Testing（`import Testing`、`#expect`）；XCUITest；iOS 26、Liquid Glass。

**Spec:** `docs/superpowers/specs/2026-12-07-chat-computer-modes-design.md`

## Global Constraints

- 只支持 iOS 26+，沿用 `ChatTopBar`、`glassSurface`、`GlassCircleButton`；不引入新依赖。
- 不改 `ChatStore`、`RemoteMonitorStore`、SwiftData schema；只给 `ConversationSummary` 增加 `preview: String`。
- 不合并本地会话和远程会话；两种模式各自一套 `NavigationStack`。
- 不保留未发送草稿：离开 Chat 详情即丢弃输入框内容；列表输入框只用于开新会话。
- 远程连接只在 `Computer` 模式可见且 App 在前台时建立；Chat 模式、后台、未选中时绝不连接或轮询。进后台走 `setVisible(false)` 挂起。
- 删除所有 Chat / Computer 页面里的 `SlideMenu` 使用；`project.yml` 里的 `SlideMenu` 依赖保留。
- Chat 模型切换与现在 `ChatView` 完全一致：`ChatModelStore` + `ModelPickerPanel`，不改成菜单项。
- 新增 Swift 文件后先跑 `make generate`，再编译或测试。
- 提交信息用仓库现有 conventional + 中文格式，例如 `feat(chat): ...`。

## Review Focus

1. **删除详情页里正在看的会话**：确认删除后必须回到列表，不能把详情留在已不存在的会话路由上。由 Task 5 的 `testDeletingOpenConversationReturnsHome` 钉住。
2. **列表输入框发送**：点击发送必须立刻 push 新会话详情，并且用户刚输入的那句立刻可见；不能停在列表等流式返回。由 Task 3 的 `testSendingFromHomeOpensConversation` 钉住。
3. **零台已配对电脑**：Computer 模式不能崩溃或建出空 store；必须显示「还没有电脑」和添加入口。由 Task 3 的 `ComputerSelection` 测试与 Task 4 的 `server == nil` 分支钉住。
4. **搜索结果跳转**：在列表根页选一条搜索结果，搜索页要关闭并 push 对应会话详情，而不是停在列表。由 Task 5 的 `testSearchResultOpensConversation` 钉住。
5. **切模式不预连接电脑**：停在 Chat、进后台、未选中 Computer 时都不能连接或轮询。由 Task 4 的 `RemoteConnectionPolicyTests` 钉住。

---

### Task 1: ConversationSummary 摘要字段

**Files:**
- Modify: `Feral/Core/Chat/ConversationLog.swift`
- Test: `FeralTests/ConversationTests.swift`

**Interfaces:**
- Produces: `ConversationSummary.preview: String`（默认 `""`），由 `ConversationLog.summaries(from:limit:pinned:titles:)` 填充。

- [ ] **Step 1: 写失败测试**

在 `ConversationLogTests` 里加：

```swift
@Test("摘要取最后一条消息的第一行")
func previewFromLastMessage() throws {
    let id = UUID()
    let messages = [
        message(.user, "第一句", id, at: 100),
        message(.assistant, "最后一句\n还有下一行", id, at: 200),
    ]

    #expect(ConversationLog.summaries(from: messages).first?.preview == "最后一句")
}

@Test("摘要超长截到 40 字")
func previewIsTruncated() {
    let long = String(repeating: "长", count: 60)
    let summaries = ConversationLog.summaries(from: [message(.user, long, UUID(), at: 100)])
    let preview = summaries.first?.preview ?? ""

    #expect(preview.count == 41, "40 个字加一个省略号")
    #expect(preview.hasSuffix("…"))
}

@Test("只有图片附件时摘要显示占位")
func previewShowsImagePlaceholder() {
    let id = UUID()
    let message = message(.user, "", id, at: 100)
    message.attachments = [ChatAttachment(kind: .image, fileName: "a.png")]

    #expect(ConversationLog.summaries(from: [message]).first?.preview == "[图片]")
}

@Test("失败消息不参与摘要")
func previewSkipsFailure() {
    let id = UUID()
    let messages = [
        message(.assistant, "正常回答", id, at: 100),
        message(.failure, "网络错误", id, at: 200),
    ]

    #expect(ConversationLog.summaries(from: messages).first?.preview == "正常回答")
}
```

- [ ] **Step 2: 跑测试确认失败**

```bash
make generate
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/ConversationLogTests
```
Expected: 编译失败，`ConversationSummary` 没有 `preview`。

- [ ] **Step 3: 实现字段和取值**

`ConversationSummary` 增加 `var preview: String = ""`。`ConversationLog.summaries` 构造摘要时传 `preview: preview(of: items)`。取值规则：

- 按 `createdAt` 取最后一条非 `failure` 消息；
- 正文取第一个非空行并 trim；
- 正文为空时，含图片返回 `[图片]`，否则有附件返回 `[文件]`，都没有返回 `""`；
- 超过 40 字截断并补 `…`。

- [ ] **Step 4: 跑测试确认通过**

Run 与 Step 2 相同命令。Expected: PASS。

- [ ] **Step 5: 提交**

```bash
git add Feral/Core/Chat/ConversationLog.swift FeralTests/ConversationTests.swift
git commit -m "feat(chat): 会话摘要取最后一条消息"
```

---

### Task 2: 抽出 ChatComposerHost 与 ChatModelButton

**Files:**
- Create: `Feral/Features/Chat/ChatComposerHost.swift`
- Create: `Feral/Features/Chat/ChatModelButton.swift`
- Modify: `Feral/Features/Chat/ChatView.swift`
- Modify: `Feral/Features/Chat/ChatView+Toolbar.swift`

**Interfaces:**
- Produces:
  ```swift
  struct ChatComposerHost: View {
      let store: ChatStore?
      let modelTitle: String
      let keyboardVisible: Bool
      var resetToken: Int = 0
      var willStartConversation: (() -> Void)? = nil
      var onOpenSettings: () -> Void = {}
  }

  struct ChatModelButton: View {
      let model: ChatModel
      let isEnabled: Bool
      let agentEnabled: Binding<Bool>
      @Binding var isPresented: Bool
      let onSelect: (ChatModel) -> Void
  }
  ```
- Consumes: `ChatComposer`、`VoiceModeOverlay`、`VoiceInputController`、`ImageLoader`、`TextFileLoader`、`ModelPickerPanel`。

- [ ] **Step 1: 搬输入框状态和动作**

把 `ChatView` 里的 `draft`、`attachments`、`photoSelection`、`isPickingPhotos`、`isPickingFiles`、`attachmentError`、`voice`，以及 `send`、`addImages`、`addPastedImages`、`addTextFile`、`imageCount`、`textCharCount` 原样搬进 `ChatComposerHost`，连同 `.photosPicker`、`.fileImporter`、附件/语音 alert、`VoiceModeOverlay`。

`send(text:)` 在清空输入后、调用 `store?.send` 前执行 `willStartConversation?()`。`voice.onTranscript` 的转写投递与「去设置」也搬进来。`resetToken` 用 `.onChange` 清空 `draft` / `attachments`。

- [ ] **Step 2: ChatView 改用宿主**

删除搬走的成员与 modifier，在 `ChatComposer` 原位置放 `ChatComposerHost`，传入 `store`、`modelTitle: selectedModel.title`、`keyboardVisible`、`resetToken`、`onOpenSettings`。保留 `AgentQuestionCard` 分支、`AgentActivityCapsule`、`ChatTranscript`。加 `@State private var composerResetToken = 0`，`startNewConversation()` 里递增。

- [ ] **Step 3: 抽出模型按钮**

`ChatModelButton` 渲染现有模型药丸（`Text(model.title)`、`headline`、44 高、玻璃胶囊），`.popover` 里放 `ModelPickerPanel(provider: .openCodeGo, agentEnabled:onSelect:)`。`ChatView` 头部改用它，传入 `store.isAgentEnabled` 的 Binding 和现有 `pick`。

- [ ] **Step 4: 编译并跑现有输入框测试**

```bash
make build
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralUITests/ComposerUITests \
  -only-testing:FeralTests/ComposerTrailingControlsTests
```
Expected: PASS，界面行为不变。

- [ ] **Step 5: 提交**

```bash
git add Feral/Features/Chat/ChatComposerHost.swift Feral/Features/Chat/ChatModelButton.swift \
  Feral/Features/Chat/ChatView.swift Feral/Features/Chat/ChatView+Toolbar.swift
git commit -m "refactor(chat): 抽出输入框宿主与模型按钮"
```

---

### Task 3: HomeView、Chat 会话列表与详情导航

**Files:**
- Create: `Feral/Features/Home/ModeSegmentedControl.swift`（含 `HomeMode`）
- Create: `Feral/Features/Home/ComputerSelection.swift`
- Create: `Feral/App/HomeView.swift`
- Create: `Feral/Features/Chat/ConversationListView.swift`
- Modify: `Feral/App/RootView.swift`
- Modify: `Feral/Features/Chat/ChatView.swift`
- Modify: `Feral/Features/Chat/ChatView+Toolbar.swift`
- Modify: `Feral/Features/Chat/ConversationSearchView.swift`
- Modify: `Feral/Features/Chat/ChatComposerHost.swift`（接上 `willStartConversation`）
- Modify: `Feral/Features/Remote/RemoteComputerView.swift`（暂时把抽屉按钮换成模式分段，Task 4 再整体替换）
- Delete: `Feral/Features/Chat/ConversationListDrawer.swift`、`FeralUITests/ConversationListDrawerUITests.swift`
- Test: `FeralTests/HomeModeTests.swift`、`FeralTests/ComputerSelectionTests.swift`、`FeralUITests/ConversationListUITests.swift`（新建）

**Interfaces:**
- Produces:
  ```swift
  enum HomeMode: String, CaseIterable, Identifiable, Sendable {
      case chat, computer
      static let defaultsKey = "feral.home.mode"
      static func load(from defaults: UserDefaults = .standard) -> HomeMode
      func save(to defaults: UserDefaults = .standard)
  }

  struct ModeSegmentedControl: View { @Binding var mode: HomeMode }

  enum ComputerSelection {
      static func current(computers: [RemoteServer], id: String?) -> RemoteServer?
  }

  enum ChatRoute: Hashable { case conversation(UUID) }

  struct ConversationListView: View {
      let store: ChatStore?
      @Binding var mode: HomeMode
      @Binding var selectedModel: ChatModel
      @Binding var speechEnabled: Bool
      let showsComposer: Bool
      let onOpenConversation: (UUID) -> Void
      let onStartConversation: () -> Void
      let onPickModel: (ChatModel) -> Void
      let onRename: (ConversationSummary) -> Void
      let onDelete: (UUID) -> Void
      let onOpenSettings: () -> Void
  }

  struct ChatView: View {
      let store: ChatStore
      let selectedModel: ChatModel
      @Binding var speechEnabled: Bool
      let onBack: () -> Void
      let onOpenSettings: () -> Void
      let onPickModel: (ChatModel) -> Void
      let onRenameCurrent: () -> Void
      let onDeleteCurrent: () -> Void
  }
  ```
- Consumes: `ChatStore`、`ChatComposerHost`、`ChatModelButton`、`ConversationLog.sections`、`ConversationSearchView`、`SettingSheet`。

- [ ] **Step 1: 写 HomeMode / ComputerSelection 失败测试**

`FeralTests/HomeModeTests.swift`：

```swift
import Foundation
import Testing
@testable import Feral

@Suite("首页模式")
struct HomeModeTests {
    @Test("默认 Chat，存了能读回来")
    func roundTrip() throws {
        let defaults = try #require(UserDefaults(suiteName: "home-mode-\(UUID().uuidString)"))
        #expect(HomeMode.load(from: defaults) == .chat)
        HomeMode.computer.save(to: defaults)
        #expect(HomeMode.load(from: defaults) == .computer)
    }

    @Test("坏值退回 Chat")
    func corruptFallsBack() throws {
        let defaults = try #require(UserDefaults(suiteName: "home-mode-\(UUID().uuidString)"))
        defaults.set("nope", forKey: HomeMode.defaultsKey)
        #expect(HomeMode.load(from: defaults) == .chat)
    }
}
```

`FeralTests/ComputerSelectionTests.swift`：

```swift
import Foundation
import Testing
@testable import Feral

@Suite("当前电脑")
struct ComputerSelectionTests {
    private func server(_ id: String) -> RemoteServer {
        RemoteServer(id: id, name: id, url: "http://127.0.0.1:4096", token: "t")
    }

    @Test("记住的电脑还在就用它")
    func usesRemembered() {
        let a = server("a"), b = server("b")
        #expect(ComputerSelection.current(computers: [a, b], id: "b") == b)
    }

    @Test("记住的电脑没了退回第一台")
    func fallsBackToFirst() {
        let a = server("a"), b = server("b")
        #expect(ComputerSelection.current(computers: [a, b], id: "gone") == a)
    }

    @Test("一台都没有就是 nil")
    func emptyIsNil() {
        #expect(ComputerSelection.current(computers: [], id: "a") == nil)
    }
}
```

- [ ] **Step 2: 跑测试确认失败**

```bash
make generate
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/HomeModeTests \
  -only-testing:FeralTests/ComputerSelectionTests
```
Expected: 编译失败，`HomeMode` / `ComputerSelection` 不存在。

- [ ] **Step 3: 实现 HomeMode、ComputerSelection 与分段控件**

- `HomeMode.load`：读 `feral.home.mode`，坏值或空值退回 `.chat`；`save` 写回 rawValue。
- `ComputerSelection.current`：id 命中的电脑优先，否则第一台，列表为空返回 `nil`。
- `ModeSegmentedControl`：玻璃胶囊、两段按钮、`matchedGeometryEffect` 选中底色；文案 `Chat` / `Computer`，`.footnote.weight(.semibold)`，单段水平 10、高 44；identifier `home.mode.chat` / `home.mode.computer`，选中项加 `.isSelected`。

- [ ] **Step 4: 实现 HomeView**

`HomeView` 用 `ZStack` 叠两个根，`.opacity` + `.allowsHitTesting` + `.accessibilityHidden` 切换。状态：

- `@State mode = HomeMode.load()`、`store: ChatStore?`、`chatPath: [ChatRoute]`；
- 从 ChatView 搬来：`computers`、`currentComputerID`、`computerStatuses`、`isShowingSettings`、`isRepairing`、`selectedModel`、`speechEnabled`、`dialog`、`renameText`、`keyFailure`；
- `.task` 里 `runtime.start()`、`loadComputers()`、创建 `ChatStore` 并 `reload()`；
- `.onChange(of: mode)` 落盘；`.onChange(of: speechEnabled)` 写 `SpeechSettings`；`.onChange(of: scenePhase)` 调 `store?.setAppActive`。

Chat 栈用 `NavigationStack(path: $chatPath)`，根是 `ConversationListView`，`showsComposer: chatPath.isEmpty`；`.navigationDestination(for: ChatRoute.self)` 里 `if let store` 构造 `ChatView` 并 `.task { store.switchTo(id) }`。关键动作：

- `openConversation(id)`：`store.switchTo(id)` 后 append。
- `startNewConversation()`：`store.startNewConversation()` 后 append 新 `store.conversationID`。
- `pickModel(model)`：`ChatModelStore.save` → 更新 `selectedModel` → `runtime.restart()`。
- `confirmDelete(id)`：若 `chatPath` 顶部是同一会话先 `removeLast()`，再 `store.deleteConversation(id)`。
- `saveKey` / `clearKey` / 电脑列表增删切换 / `ComputerSelection` 从 ChatView 搬来；`SettingSheet` 与 `keyFailure` alert 挂在这里。

Computer 侧在 Task 4 接管；这里直接用现有 `RemoteComputerView(server:mode:)`，并把其工具栏左侧 `SlideMenuButton` 换成 `ModeSegmentedControl(mode:)`，保证能切回 Chat。没有电脑时显示「还没有电脑」+「添加电脑」占位，按钮打开设置。

- [ ] **Step 5: 实现 ConversationListView**

- 根顶栏 `ChatTopBar`：搜索圆按钮（`home.search`）、`ModeSegmentedControl`、`ChatModelButton`、`Spacer`、更多菜单（`home.more`，只有「设置」）。
- 列表：`ConversationLog.sections(from: store?.conversations ?? [])`，分组样式与抽屉一致。
- 行：标题 1 行、`preview` 2 行、时间、置顶图标、该会话正在生成时的 `ProgressView`；背景高亮取消。Button identifier `conversationList.row.<id>`。
- 行的上下文菜单：置顶（直接 `store.togglePinned`）、重命名（`onRename`）、删除（`onDelete`）。
- 空状态：`还没有会话。在下面问一句就有了。`
- `showsComposer` 为 true 时底部 `.safeAreaInset` 放 `ChatComposerHost`，传 `willStartConversation: onStartConversation`；键盘通知沿用 ChatView 的两条 publisher。
- 搜索：`.sheet` 打开 `ConversationSearchView(store:)`，回调里 `isSearching = false` 后 `onOpenConversation(id)`。
- `.listStyle(.plain)`、隐藏导航栏、`FeralTheme.chatBackground`。

- [ ] **Step 6: ChatView 改成详情页**

删掉 drawer、`activeComputer`、`computers`、设置/Key、`startNewConversation`、输入框状态。头部：

```swift
ChatTopBar {
    GlassCircleButton(systemImage: "chevron.left", label: "返回", action: onBack)
        .accessibilityIdentifier("chat.back")
    ChatModelButton(...)
    Spacer(minLength: 8)
    if !store.conversationIsEmpty {
        conversationMenuButton
    }
}
```

`ChatView+Toolbar.swift` 删掉 `historyButton`、`newConversationButton`、`modelButton`；`conversationMenuButton` 改用 `onRenameCurrent` / `onDeleteCurrent` / `speechEnabled.toggle()`。

- [ ] **Step 7: 搜索页回调改成打开会话**

`ConversationSearchView` 的 `onClose` 改为 `onOpenConversation: (UUID) -> Void`；结果行先 `dismiss()` 再 `onOpenConversation(result.conversationID)`。

- [ ] **Step 8: 接上 RootView，删除抽屉**

`RootView` 返回 `HomeView()`。删除 `ConversationListDrawer.swift` 与 `ConversationListDrawerUITests.swift`，移除 ChatView 里的 `import SlideMenu`。

- [ ] **Step 9: 写列表 UI 测试**

`FeralUITests/ConversationListUITests.swift`：

```swift
import XCTest

final class ConversationListUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-feral.home.mode", "chat"]
        app.launch()
    }

    func testSendingFromHomeOpensConversation() {
        let input = app.buttons["composer.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()

        let field = app.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        let text = "home-send-\(UUID().uuidString.prefix(4))"
        field.typeText(text)

        let send = app.buttons["composer.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 3))
        send.tap()

        XCTAssertTrue(app.buttons["chat.back"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts[text].waitForExistence(timeout: 3))
    }

    func testBackReturnsToListWithRow() {
        let input = app.buttons["composer.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        let field = app.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.typeText("home-back-\(UUID().uuidString.prefix(4))")
        app.buttons["composer.send"].tap()

        XCTAssertTrue(app.buttons["chat.back"].waitForExistence(timeout: 3))
        app.buttons["chat.back"].tap()

        let row = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "conversationList.row.")
        ).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 3))
    }
}
```

- [ ] **Step 10: 跑测试**

`ComposerUITests` 在 `app.launch()` 前加 `app.launchArguments = ["-feral.home.mode", "chat"]`，保证启动停在 Chat。

```bash
make generate
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/HomeModeTests \
  -only-testing:FeralTests/ComputerSelectionTests \
  -only-testing:FeralTests/ConversationLogTests \
  -only-testing:FeralUITests/ConversationListUITests \
  -only-testing:FeralUITests/ComposerUITests
```
Expected: PASS。发送因无网络失败时，详情页仍显示用户消息。

- [ ] **Step 11: 提交**

```bash
git add -A
git commit -m "feat(chat): 首页改为会话列表并加入 Chat/Computer 模式切换"
```

---

### Task 4: Computer 根页、连接时机与远程搜索

**Files:**
- Create: `Feral/Core/Remote/RemoteConnectionPolicy.swift`
- Create: `Feral/Features/Remote/RemoteSessionSearchView.swift`
- Modify: `Feral/Features/Remote/RemoteComputerView.swift`（类型改名 `RemoteComputerRootView`）
- Modify: `Feral/Features/Remote/RemoteSessionListView.swift`
- Modify: `Feral/App/HomeView.swift`
- Test: `FeralTests/RemoteConnectionPolicyTests.swift`

**Interfaces:**
- Produces:
  ```swift
  enum RemoteConnectionPolicy {
      static func isVisible(mode: HomeMode, sceneActive: Bool) -> Bool
  }

  struct RemoteComputerRootView: View {
      let store: RemoteMonitorStore?
      let isActive: Bool
      @Binding var mode: HomeMode
      let computers: [RemoteServer]
      let currentComputerID: String?
      let onSelectComputer: (RemoteServer) -> Void
      let onOpenSession: (RemoteSession) -> Void
      let onRepair: () -> Void
      let onShowSettings: () -> Void
  }

  struct RemoteSessionSearchView: View {
      let store: RemoteMonitorStore
      let onOpenSession: (RemoteSession) -> Void
  }
  ```
- Consumes: `RemoteMonitorStore`、`RemoteSession`、`RemoteSessionRow`、`RemoteControlView`、`RemoteDiagnosticsView`、`RemotePairingView`、`ModeSegmentedControl`。

- [ ] **Step 1: 写连接时机失败测试**

`FeralTests/RemoteConnectionPolicyTests.swift`：

```swift
import Testing
@testable import Feral

@Suite("远程连接时机")
struct RemoteConnectionPolicyTests {
    @Test("Chat 模式不连接")
    func chatNeverConnects() {
        #expect(!RemoteConnectionPolicy.isVisible(mode: .chat, sceneActive: true))
        #expect(!RemoteConnectionPolicy.isVisible(mode: .chat, sceneActive: false))
    }

    @Test("Computer 模式且前台才连接")
    func computerForegroundConnects() {
        #expect(RemoteConnectionPolicy.isVisible(mode: .computer, sceneActive: true))
    }

    @Test("Computer 模式进后台挂起")
    func computerBackgroundSuspends() {
        #expect(!RemoteConnectionPolicy.isVisible(mode: .computer, sceneActive: false))
    }
}
```

- [ ] **Step 2: 跑测试确认失败**

```bash
make generate
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/RemoteConnectionPolicyTests
```
Expected: 编译失败，`RemoteConnectionPolicy` 不存在。

- [ ] **Step 3: 实现连接策略**

`RemoteConnectionPolicy.isVisible` 返回 `mode == .computer && sceneActive`。

- [ ] **Step 4: 把远程 store 和导航栈搬到 HomeView**

HomeView 增加 `computerStore: RemoteMonitorStore?` 与 `computerPath: [RemoteSession]`。`.task` 里 `loadComputers()` 之后调用一次 `prepareComputerStore()`；当前电脑 id 变化时也重建 store。`selectComputer` / `removeComputer` / `addComputer` 清空 `computerPath` 后调用它。

Computer 栈：

```swift
NavigationStack(path: $computerPath) {
    RemoteComputerRootView(
        store: computerStore,
        isActive: RemoteConnectionPolicy.isVisible(mode: mode, sceneActive: scenePhase == .active),
        mode: $mode,
        computers: computers,
        currentComputerID: currentComputer?.id,
        onSelectComputer: selectComputer,
        onOpenSession: { computerPath.append($0) },
        onRepair: { isRepairing = true },
        onShowSettings: { isShowingSettings = true }
    )
    .navigationDestination(for: RemoteSession.self) { session in
        if let computerStore {
            RemoteSessionView(store: computerStore, session: session)
        }
    }
}
```

`RemotePairingView` 的 sheet 留在 HomeView，成功后 `addComputer(server)`。

- [ ] **Step 5: 改 RemoteComputerRootView**

删掉自带 `NavigationStack`、`SlideMenuButton`、`isRepairing`、`.onDisappear { disconnect() }`。body：

- `store` 有值时渲染 `RemoteSessionListView(store:onOpenSession:onRepair:showsCatchUp:)`；为空时 `ContentUnavailableView("还没有电脑", ...)` + 「添加电脑」按钮。
- 顶栏 `ChatTopBar { 搜索圆按钮（`remote.search`，store 为空时隐藏）; ModeSegmentedControl; Spacer; moreMenu }`。
- `moreMenu`：电脑控制、Catch Up、显示归档 / 进行中、连接诊断、刷新；有电脑时再给「切换电脑」子菜单（当前打勾，末尾「管理电脑…」→ 设置）；最后「设置」。
- `.task(id: isActive)`：true 时 `retry()` + `loadProjects()`，false 时 `setVisible(false)`；`.toolbar(.hidden, for: .navigationBar)`；`.accessibilityElement(children: .contain)` + `identifier("remote.home")`。
- root 自己持有 `showsCatchUp`、`isControl`、`isDiagnosing`、`isSearching` 与对应 sheet；搜索 sheet 用 `RemoteSessionSearchView`，选中后先关 sheet 再 `onOpenSession`。

- [ ] **Step 6: 改 RemoteSessionListView**

API 加 `@Binding var showsCatchUp: Bool`。删掉 `showingCatchUp`、`searchText`、`searchResults`、`isSearching`、`isControl`、`isDiagnosing` 以及整个 `.toolbar` / `.searchable` / `.task(id: searchText)` / 控制与诊断 sheet。`visibleSessions` 改用 `showsCatchUp`。保留新建、目录、pin、归档、重命名、删除、分享、导出、Fork、下拉刷新和连接 banner。

- [ ] **Step 7: 实现 RemoteSessionSearchView**

`NavigationStack` + `List` + `.searchable(prompt: "搜索电脑上的会话")`。空查询显示提示；否则 `Task.sleep(300ms)` 防抖后 `await store.searchSessions(query)`，取消时不写结果。结果行复用 `RemoteSessionRow`，传 `isWorking` / `hasAttention` / `isPinned` / `isMuted`（来自 store）；点击 `dismiss()` 后 `onOpenSession(session)`。标题「搜索会话」，右上角关闭。

- [ ] **Step 8: 跑测试与编译**

```bash
make generate
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/RemoteConnectionPolicyTests \
  -only-testing:FeralTests/RemoteMonitorStoreTests
```
Expected: PASS。手动检查：Chat 启动不连电脑；切到 Computer 才连；切回 Chat 挂起；后台再回前台只有 Computer 重连。

- [ ] **Step 9: 提交**

```bash
git add -A
git commit -m "feat(remote): Computer 根页与按需连接"
```

---

### Task 5: UI 测试收尾

**Files:**
- Create: `FeralUITests/HomeModeUITests.swift`
- Modify: `FeralUITests/ConversationListUITests.swift`
- Modify: `FeralUITests/RemoteMonitorUITests.swift`
- Modify: `FeralUITests/ConversationActionMenuUITests.swift`

**Interfaces:**
- Consumes: `home.mode.chat` / `home.mode.computer`、`home.search`、`home.more`、`remote.home`、`chat.back`、`composer.input` / `composer.send`、`conversationSearch.field`、`conversationSearch.result.`、`conversationList.row.`。

- [ ] **Step 1: 写模式切换测试**

`FeralUITests/HomeModeUITests.swift`：

```swift
import XCTest

final class HomeModeUITests: XCTestCase {
    func testSwitchModesKeepsBothRootsAvailable() {
        let app = XCUIApplication()
        app.launch()

        XCTAssertTrue(app.buttons["home.mode.chat"].waitForExistence(timeout: 5))
        app.buttons["home.mode.computer"].tap()
        XCTAssertTrue(app.otherElements["remote.home"].waitForExistence(timeout: 3))

        app.buttons["home.mode.chat"].tap()
        XCTAssertTrue(app.buttons["composer.input"].waitForExistence(timeout: 3))
    }
}
```

- [ ] **Step 2: 补搜索与删除测试**

在 `ConversationListUITests` 里加：

```swift
func testSearchResultOpensConversation() {
    let input = app.buttons["composer.input"]
    XCTAssertTrue(input.waitForExistence(timeout: 5))
    input.tap()
    let field = app.textViews.firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 3))
    let text = "search-me-\(UUID().uuidString.prefix(4))"
    field.typeText(text)
    app.buttons["composer.send"].tap()
    XCTAssertTrue(app.buttons["chat.back"].waitForExistence(timeout: 3))
    app.buttons["chat.back"].tap()

    app.buttons["home.search"].tap()
    let searchField = app.textFields["conversationSearch.field"]
    XCTAssertTrue(searchField.waitForExistence(timeout: 3))
    searchField.typeText(text)

    let result = app.buttons.matching(
        NSPredicate(format: "identifier BEGINSWITH %@", "conversationSearch.result.")
    ).firstMatch
    XCTAssertTrue(result.waitForExistence(timeout: 5))
    result.tap()
    XCTAssertTrue(app.buttons["chat.back"].waitForExistence(timeout: 3))
}

func testDeletingOpenConversationReturnsHome() {
    let input = app.buttons["composer.input"]
    XCTAssertTrue(input.waitForExistence(timeout: 5))
    input.tap()
    let field = app.textViews.firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 3))
    field.typeText("delete-me-\(UUID().uuidString.prefix(4))")
    app.buttons["composer.send"].tap()

    XCTAssertTrue(app.buttons["会话操作"].waitForExistence(timeout: 3))
    app.buttons["会话操作"].tap()
    app.buttons["删除"].tap()
    app.alerts.buttons["删除"].tap()

    XCTAssertTrue(app.buttons["composer.input"].waitForExistence(timeout: 3))
    XCTAssertFalse(app.buttons["chat.back"].exists)
}
```

- [ ] **Step 3: 更新旧 UI 测试**

`RemoteMonitorUITests` 改为从 Chat 根页「更多」进设置（`launch()` 前加 `-feral.home.mode chat`）：

```swift
func testComputersMoveToSettings() {
    let app = XCUIApplication()
    app.launch()

    let more = app.buttons["home.more"]
    XCTAssertTrue(more.waitForExistence(timeout: 5))
    more.tap()
    app.buttons["设置"].tap()

    XCTAssertTrue(app.buttons["remote.addComputer"].waitForExistence(timeout: 3))
}
```

`ConversationActionMenuUITests` 改成空会话主页没有操作菜单（`launchArguments` 同时加 `-feral.home.mode chat`）：

```swift
func testEmptyHomeHasNoConversationActions() {
    let app = XCUIApplication()
    app.launchArguments = ["-feral.kimi.conversation", UUID().uuidString]
    app.launch()

    XCTAssertTrue(app.buttons["composer.input"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["会话操作"].exists)
}
```

- [ ] **Step 4: 跑全部 UI 测试**

```bash
make generate
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralUITests/HomeModeUITests \
  -only-testing:FeralUITests/ConversationListUITests \
  -only-testing:FeralUITests/RemoteMonitorUITests \
  -only-testing:FeralUITests/ConversationActionMenuUITests \
  -only-testing:FeralUITests/ComposerUITests
```
Expected: PASS。

- [ ] **Step 5: 跑全量测试**

Run: `make test`
Expected: 全部通过；没有 `conversationDrawer` 相关失败。

- [ ] **Step 6: 提交**

```bash
git add FeralUITests
git commit -m "test(chat): 覆盖双模式首页与会话列表"
```
