# Chat 详情页新建会话按钮设计

- 日期：2026-12-08
- 状态：已确认方案，待实现
- 范围：本地 Chat 会话详情页顶栏与 `HomeView` 导航

## 意图

在会话详情页里想开新会话，目前必须退回列表，再从底部输入框发送。把入口放到详情页顶栏：点一下直接得到一屏空白的新会话，留在当前页。

## 目标

- 在 `ChatView` 顶栏右侧、`…`（会话操作）左侧增加一个玻璃圆按钮。
- 图标 `square.and.pencil`，无障碍标签「新会话」，UI 标识 `chat.newConversation`。
- 点击后调用 `ChatStore.startNewConversation()`，并把导航栈顶的路由从旧会话 id 替换为新 id。
- 用户停留在详情页，消息流清空；返回键仍然一次回到列表。
- 当前会话为空时按钮照常显示。
- 不做二次确认。
- 按钮复用 `GlassCircleButton` / `ChatTopBar`，与返回、`…` 的尺寸和玻璃样式一致。

## 非目标

- 不改列表页：根页底部输入框仍负责从列表开新会话。
- 不改 `ChatStore`、`KimiConversationStore` 或会话数据模型。
- 不改远程 Computer 的会话新建。
- 不新增“会话实体”：新会话仍然是 `UserDefaults` 里换一个新 UUID。

## 约束

- `ChatRoute.conversation(id)` 里的 id 被 `HomeView.swift:174-181` 用于重命名/删除；切换会话后路由必须同步替换，否则 `…` 菜单会操作旧会话。
- `ChatView.swift:60` 的 `.task { store.switchTo(id) }` 会在路由值变化、视图重建后再跑一次；`ChatStore.switchTo` 已有同 id 短路（`ChatStore.swift:132`），不需要改 store。
- `ChatView` 不持有导航路径。导航仍由 `HomeView` 负责，因此新增一个回调 `onStartNewConversation`。

## 方案

| 方案 | 取舍 |
|---|---|
| A. 回调 + 替换导航栈顶（选定） | 留在当前页；栈深度不变；返回键语义不变；路由 id 与新会话同步 |
| B. 在 `ChatView` 里再 push 一层 | 返回会回到上一个会话；导航栈里堆着已切换的旧 `ChatView`，与共享的 `store` 容易不一致 |

选定 A。`ChatView` 只负责发出“开新会话”的意图；`HomeView` 先切 store，再把 `chatPath` 最后一项替换成新 id。替换不是压栈，所以没有转场，也没有多一层返回。

## 结构

修改：

- `Feral/Features/Chat/ChatView.swift`
  - 新增 `let onStartNewConversation: () -> Void`。
  - 顶栏在 `Spacer` 之后、`conversationMenuButton` 之前插入：
    `GlassCircleButton(systemImage: "square.and.pencil", label: "新会话", action: onStartNewConversation)`，并加 `.accessibilityIdentifier("chat.newConversation")`。
- `Feral/App/HomeView.swift`
  - 给 `ChatView` 传 `onStartNewConversation: startNewConversationInPlace`。
  - 新增：

    ```swift
    private func startNewConversationInPlace() {
        guard let store else { return }
        store.startNewConversation()
        guard case .conversation = chatPath.last else { return }
        chatPath[chatPath.count - 1] = .conversation(store.conversationID)
    }
    ```

测试：

- `FeralUITests/ConversationListUITests.swift`
  - 新增用例：从列表发送一句进入详情页 → 点「新会话」→ 旧消息不再显示、仍停在详情页 → 返回列表能看到旧会话行。

## 界面

```
┌──────────────────────────────────┐
│ ‹   选择模型          ✎     …    │
└──────────────────────────────────┘
```

- `✎` 即新会话按钮，位于 `…` 左侧；两者都是 44pt 点击区的玻璃圆按钮。
- 新会话为空时 `…` 按现有规则隐藏，`✎` 仍然显示。
- 点击 `✎` 后页面原地清空，没有 push 动画；返回键一次回到会话列表。

## 验证

单元测试：

- 现有 `ConversationTests` 已覆盖 `ChatStore.startNewConversation()`：旧消息留在历史、新会话为空、上下文只取当前会话；本次不改 store，无需新增单元测试。

UI / 编译：

- `make build` 通过。
- 新增 UI 用例覆盖：详情页点「新会话」→ 当前页清空 → 返回列表旧会话仍在。
- 原有 `ConversationListUITests`、`ConversationActionMenuUITests`、`ModelPickerUITests` 不回归。

## 已知限制

- 新会话按钮只出现在会话详情页；列表页开新会话仍走底部输入框。
- 不做“当前会话还没保存就切换”的确认；消息本来就即时落库，旧会话不会丢。
