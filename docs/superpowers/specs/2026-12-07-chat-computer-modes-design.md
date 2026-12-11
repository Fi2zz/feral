# Chat / Computer 双模式主页设计

- 日期：2026-12-07
- 状态：待确认
- 范围：根页面结构、顶部模式切换、本地会话列表、远程会话列表入口

## 意图

现在本地 Chat 是唯一主页，历史会话在左侧抽屉；Computer 是抽屉第一项，点进去整页换成远程会话列表。两个入口、两套结构：看历史会话要开抽屉，切到电脑要再点一层。

改成参考 Kimi 的主页形态：

- 顶部分段控制 `Chat / Computer`；
- 中间直接是当前模式的会话列表；
- 点会话进入会话页；
- Chat 列表底部保留输入框，有内容点发送就直接进入新会话的 ChatView，和 Computer 列表点会话进详情是同一个深度。

抽屉整体去掉，本地会话不再藏在第二层。

## 目标

- 根页面 `HomeView` 负责：模式切换、两套导航栈、唯一的 `ChatStore`、当前电脑、设置入口。
- 两种模式各用一套独立 `NavigationStack`，切换模式保留各自的列表位置。
- Chat 根页是本地会话列表：标题、最后一句摘要、时间；按置顶 / 今天 / 昨天 / 7 天内 / 更早分组。
- Chat 根页顶部不显示模型药丸；模型切换只在会话详情页里，和重构前一致。
- Chat 列表底部输入框复用现有完整 `ChatComposer`（附件、语音、搜索开关）。
- 列表发送后立刻 `startNewConversation()` 并 push ChatView；用户消息随输入即时出现在详情页。
- Computer 根页复用现有远程会话列表（按项目分组、新建、归档、pin、独立搜索页），点会话进入 `RemoteSessionView`。
- 会话详情页隐藏分段控制，顶部回到「返回 + 模型/连接 + 操作」；要换模式先返回根页。
- 打开 App 先到当前模式的列表，不自动进上次的会话。当前模式记在 `UserDefaults`（`feral.home.mode`），默认 Chat。

## 非目标

- 不把本地会话和远程会话混排。
- 不改 `ChatStore`、`RemoteMonitorStore`、SwiftData schema 的数据模型；只给 `ConversationSummary` 增加只读摘要字段。
- 不保留未发送草稿：离开会话详情，输入框里的内容丢弃；列表输入框永远用于开一个新会话。
- 不给本地会话做未读状态。
- 不改远程会话详情页的布局与操作。
- 不删 `third_party/SlideMenu` 依赖本身，只移除 Chat / Computer 页面对它的使用。

## 约束

- iOS 26+，沿用现有 Liquid Glass 组件（`ChatTopBar`、`glassSurface`、`GlassCircleButton`）。
- Chat 列表数据只能来自 `ChatStore.conversations`，不新建存储。
- 远程连接只在 Computer 模式处于前台且可见时建立；Chat 模式、后台、未选中时完全不发起连接或轮询。进入 Computer 根页（选中该模式）才 `retry()` + `loadProjects()`；切走或进后台立即 `setVisible(false)` 挂起。
- 现在 `ChatView` 自己创建 `ChatStore`。重构后 store 上移到 `HomeView`，作为唯一实例注入列表和详情。

## 方案：两套独立导航栈

```
HomeView
├─ mode: .chat | .computer
├─ chatPath: [ChatRoute]
├─ computerPath: [RemoteSession]
├─ chatStore: ChatStore              // 唯一实例，列表和详情共用
├─ computers / currentComputerID     // 沿用现有 UserDefaults 键
└─ ZStack
   ├─ NavigationStack(chatPath)
   │   ├─ ConversationListView        // 根：顶栏 + 本地会话列表 + 输入框
   │   └─ ChatView(.conversation(id)) // 详情：返回 + 模型 + 操作
   └─ NavigationStack(computerPath)
       ├─ RemoteComputerRootView      // 根：顶栏 + 远程会话列表
       └─ RemoteSessionView           // 详情：现有布局
```

- 两个栈常驻，用 opacity / `allowsHitTesting` / `accessibilityHidden` 切换；各自 path 与列表滚动位置保留。
- 分段控制只在两个根页。切换模式必须先在详情页返回根页，所以切换发生时两边栈都在根页；两栈常驻是为了保留列表滚动位置和选中的电脑，不保留远程连接。
- `ChatRoute` 只带 `conversationID`（`case conversation(UUID)`）：
  - 点已有会话：`store.switchTo(id)` 后 push；
  - 列表发送：`store.startNewConversation()` 后 push 新 id，再 `store.send`；
  - 详情页只读 `store.messages`，不再自己决定当前会话。
- 分段控制只出现在两个根页；进入详情后顶栏没有分段。

### 顶部栏

沿用 `ChatTopBar` + 玻璃圆按钮的浮动样式：

| 页面 | 左 | 右 |
| --- | --- | --- |
| Chat 根 | 搜索圆按钮 · `Chat / Computer` 分段 | 「…」菜单：设置 |
| Computer 根 | 搜索圆按钮 · `Chat / Computer` 分段 | 「…」菜单：切换电脑、电脑控制、Catch Up、显示归档、连接诊断、刷新、设置 |
| Chat 详情 | 返回 | 模型药丸 · 「…」：置顶、重命名、删除、语音播报 |
| 远程会话详情 | 保持现有 `sessionTopBar` | |

- Chat 根页不显示模型药丸；`ChatView` 详情页保留现有的 `ModelPickerPanel` 与 `ChatModelStore`，列表只负责打开会话。
- 顶栏由 `HomeView` 统一绘制，两个根页共用同一实例；分段控件的选中底色用 `matchedGeometryEffect` 滑动，切模式时不会因控件被销毁而丢失动画。
- Computer 根页不常驻显示电脑名：电脑切换在「…」的「切换电脑」子菜单里。
- 搜索固定在两个根页左上角：一个放大镜玻璃圆按钮，点开弹出搜索页（`sheet`）。
- 设置只放在两个根页右上角「…」菜单的末尾；详情页的「…」是会话操作，不带设置。

- 分段控制用自定义玻璃胶囊，选中段有滑动底色（`matchedGeometryEffect`），标签先用字面量 `Chat` / `Computer`。
- 「切换电脑」列出已配对的电脑（当前电脑有勾选），不探测在线状态；末尾「管理电脑…」打开设置。只有一台电脑时也走这个菜单。
- 设置入口从抽屉齿轮移到两个根页的「…」；`SettingSheet` 的电脑管理保持现状。

### Chat 根页（`ConversationListView`）

- 顶部是上面的根顶栏；下面是 `List`，分组复用 `ConversationLog.sections(from:)`。
- 行内容：
  - 标题 1 行；
  - 最后一句摘要 2 行（新增字段）；
  - 时间；
  - 置顶图标；
  - 该会话正在生成时显示 `ProgressView`（`store.isSending && conversation.id == store.conversationID`）。
- 操作：上下文菜单置顶 / 重命名 / 删除；删除沿用现有确认弹窗。当前会话不再单独高亮，列表就是主页。
- 空状态：`还没有会话。在下面问一句就有了。`，输入框始终在底部。
- 搜索：左上角放大镜打开现有 `ConversationSearchView`（改为 `sheet`）。选中一条结果时关闭搜索、`store.switchTo(id)` 并 push 该会话详情（搜索页回调改为交给根页导航）。
- 底部输入框：抽出一个 `ChatComposerHost`，把现在 `ChatView` 里的草稿、附件、语音、相册、文件、粘贴、错误提示和发送校验搬进去，列表与详情共用。
  - 宿主接受可选的 `willStartConversation` 和 `onOpenSettings`：列表传入「开新会话 + push」，详情不传前者；两处都从 `HomeView` 接同一个设置入口，语音/Key 错误里的「去设置」直接打开 `SettingSheet`。
  - 发送顺序：清空输入 → 闭包（开新会话 + 导航）→ `store.send(...)`。
  - 正在生成时沿用 `ChatComposer` 的 stop 行为：只能停止，不能并发开新会话。
- 语音转写在列表完成且当前不在生成时，同样走「开新会话 + 进入详情」。

### Computer 根页（`RemoteComputerRootView`）

- 由现有 `RemoteComputerView` 改造：不再自己持有 `NavigationStack`，栈上移到 `HomeView`。
- 顶栏换成上面的根顶栏；现有工具栏按钮收进「…」：
  - 电脑控制、Catch Up、显示归档、连接诊断、刷新连接、设置；
  - `showingCatchUp`、`isControl`、`isDiagnosing` 上移到根页，通过 binding 传给 `RemoteSessionListView`；归档状态仍在 store。
- `RemoteSessionListView` 保留项目分组、新建会话、目录浏览、pin、归档、重命名、删除、分享、导出、Fork。
- 搜索：去掉 `.searchable`（导航栏隐藏后搜索框也会消失），改用左上角搜索圆按钮，点开 `RemoteSessionSearchView`（`sheet`）：搜索框 + 结果列表，复用 `store.searchSessions`；点一条结果关闭搜索页并 push 该会话详情。
- 零台电脑时 Computer 段仍可选中：`RemoteComputerRootView` 接受可选的 server，为空时列表位置显示「还没有电脑」+「添加电脑」按钮，点开设置里的配对；「切换电脑」和远程相关「…」项隐藏，不创建 `RemoteMonitorStore`。
- 打开会话：`store.selectSession` 由 `RemoteSessionView` 自己负责，沿用现状。

### 生命周期

- `HomeView` 在 `.task` 里创建 `ChatStore`、`runtime.start()`、载入电脑列表。
- Computer 根页进入时 `retry()` + `loadProjects()`；`isActive == false` 或 App 进后台时 `setVisible(false)`，回来时恢复。
- 切换当前电脑：重建 `RemoteMonitorStore`，清空 `computerPath`，回到 Computer 列表。
- 从 Chat 详情返回列表不影响正在生成的回复；生成在 store 里继续，列表行显示进度。
- 在列表点另一条会话会 `switchTo` 并 `stop()` 当前回复，沿用现有行为，不额外弹窗；「生成继续」只指从详情返回列表、没有切换会话的情况。
- 在 Chat 详情「…」里删除当前会话：确认后 pop 回列表。`deleteConversation` 会新开一个空会话，空会话不进列表。
- 切到 Computer 时 Chat 生成继续（两个 store 独立）；切回 Chat 能看到结果。
- 当前模式在切换时写入 `UserDefaults`；启动直接进入该模式的根页。

## 数据改动

`ConversationSummary` 增加：

```swift
var preview: String   // 最后一条 user / assistant 消息的第一行，截断到 40 字
```

- `ConversationLog.summaries` 里从 `items` 按 `createdAt` 取最后一条非 failure 消息：
  - 有正文：取第一行非空文本，超长截断加省略号；
  - 只有附件：显示 `[图片]` / `[文件]`；
  - 都没有：空字符串，行里不显示。
- 只影响展示，不落库、不参与排序。

## 文件

**新建**

- `Feral/App/HomeView.swift`：模式、两套栈、ChatStore、电脑列表、设置。
- `Feral/Features/Home/ModeSegmentedControl.swift`：玻璃分段控制。
- `Feral/Features/Chat/ConversationListView.swift`：Chat 根页。
- `Feral/Features/Chat/ChatComposerHost.swift`：列表与详情共用的输入框宿主。
- `Feral/Features/Chat/ChatModelButton.swift`：从 `ChatView+Toolbar.swift` 抽出的模型药丸，只在详情页使用。
- `Feral/Features/Remote/RemoteSessionSearchView.swift`：远程会话搜索页（搜索框 + 结果列表）。

**修改**

- `Feral/App/RootView.swift`：改为返回 `HomeView`。
- `Feral/Features/Chat/ChatView.swift`：改为详情页，store 注入，移除抽屉、设置、电脑状态、新建按钮。
- `Feral/Features/Chat/ChatView+Toolbar.swift`：把 `modelButton` 抽到 `ChatModelButton`，去掉历史 / 新建按钮，加返回。
- `Feral/Features/Remote/RemoteComputerView.swift`：改为 `RemoteComputerRootView`，去掉自己的 NavigationStack 与抽屉按钮，根顶栏 + 激活门控。
- `Feral/Features/Remote/RemoteSessionListView.swift`：工具栏动作上移，移除 `.searchable`，搜索交给 `RemoteSessionSearchView`。
- `Feral/Core/Chat/ConversationLog.swift`：摘要字段。
- `Feral/Features/Chat/SettingSheet.swift`：无需改签名，只换调用方。

**删除**

- `Feral/Features/Chat/ConversationListDrawer.swift`（功能迁到 Chat 列表）。
- `FeralUITests/ConversationListDrawerUITests.swift`，由新的列表测试替代。

## 测试

**单元**

- `ConversationLog.summaries`：摘要取最后一条消息、只有附件时的占位、超长截断；置顶与日期分组不变。
- 现有 `ConversationTests`、`ComposerTrailingControlsTests` 保持通过。

**UI**

- 分段控制切换 Chat / Computer；在根页切换后两边列表位置保留。
- Chat 列表点会话进入详情、返回列表。
- 列表输入框输入 + 发送 → 进入 ChatView，用户消息可见。
- 搜索对话选中结果 → 进入对应会话详情。
- 两个根页左上角搜索按钮打开搜索页；Computer 选中结果 → 进入对应远程会话详情。
- Chat 详情删除当前会话 → 回到列表。
- Computer 列表点会话进入 `RemoteSessionView`，返回。
- 置顶 / 重命名 / 删除入口在新列表里可用。
- `ComposerUITests` 增加列表输入框的发送用例。

## 实施顺序

1. `ConversationSummary.preview` + 单元测试。
2. `HomeView` + 分段控制 + 两套空栈，先接现有 ChatView / RemoteComputerView，确认切换和状态保留。
3. `ChatStore` 上移，`ChatView` 改成详情，去掉抽屉与设置。
4. `ConversationListView` + `ChatComposerHost`，接通发送 → 进入详情。
5. `RemoteComputerRootView` 重排顶栏与动作，左上角搜索页。
6. 删除抽屉与旧 UI 测试，补新测试。

## 风险

- `ChatView` 的 store 所有权和输入框状态一次性搬动风险大，按上面的顺序分步做。
- 两个栈常驻会多占内存；Computer 栈在非激活时只挂起连接，不销毁。
- 隐藏导航栏后 `.searchable` 失效，远程搜索改为独立搜索页，避免功能丢失。
- 根顶栏不显示电脑名，也不显示模型名；模型切换在会话详情页。ModelPicker 与「切换电脑」都要有勾选/高亮。
