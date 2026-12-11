# 对话内容搜索设计

- 日期：2026-12-04
- 状态：已确认方案，待实现

## 意图

抽屉底部的搜索框不再直接过滤会话标题，而是作为一个入口：点开后全屏打开一个独立搜索页，
在**所有会话的消息正文**里搜索。结果按消息展示，点一条就切到对应会话并关闭抽屉。
页面顶部保留返回按钮，搜索框使用全 App 统一的 Liquid Glass 效果。

## 目标

- 抽屉底部的玻璃搜索框变成入口，点击后全屏打开 `ConversationSearchView`；抽屉列表恢复显示全部会话。
- 搜索页顶部：自定义返回按钮 + 自动聚焦的液态玻璃搜索框，占位文案「搜索对话内容…」。
- 搜索范围：所有会话的 `KimiChatMessage.content`，用户和助手消息都算。
- 结果一行一条消息：会话标题、命中片段、时间；按消息时间倒序，最多 50 条。
- 点结果：`ChatStore.switchTo` 切到该会话，并关闭抽屉。
- 用户改过的会话标题优先于自动标题。
- 空搜索词显示引导，没有命中显示「没有匹配的对话」，`store` 还没装配好时不崩溃。
- 搜索逻辑抽成纯函数，可脱离 SwiftData 直接单测。

## 非目标

- 不跳转到命中的那条消息、不高亮命中词；只切到会话。
- 不搜 `reasoning`、附件文件名、搜索快照。
- 不做相关度排序、分词、拼音/首字母搜索；只做本地包含匹配。
- 不做防抖、后台索引或服务端搜索；当前数据量下每次输入直接过滤。
- 不改动抽屉的置顶、重命名、删除、新建、设置等现有行为。

## 约束

- iOS 26，SwiftUI + SwiftData + Swift Testing；沿用现有中文注释与 UI 文案风格。
- 数据来自 `ChatStore.allMessages`（当前已全量持有）；不新增 SwiftData 模型或查询。
- 搜索页以 `fullScreenCover` 铺满整个屏幕，不缩在抽屉的 85% 宽度里；返回关闭搜索页，回到抽屉列表。
- 玻璃效果统一走 `GlassSurface`：`glassSurface(in:tint:interactive:)`。
- 抽屉仍不直接持有可变数据；搜索页通过传入的 `ChatStore` 读结果、切会话。

## 方案

| 方案 | 取舍 |
|---|---|
| A. 传 `ChatStore`，搜索逻辑抽纯函数（选定） | 数据访问留在 store；搜索可单测；视图只负责展示 |
| B. 抽屉传 `[KimiChatMessage]` + 标题字典 | 视图更纯，但调用方要拼装数据，跨层参数更多 |
| C. 搜索页自己 `@Query` 全部消息 | 不用传 store，但数据访问散到视图，单测要起 `ModelContainer` |

选定 A。`ConversationSearch` 只依赖消息数组，`ChatStore.searchMessages(_:)` 负责把
`allMessages` 和自定义标题接进去；搜索页只拿 store。

## 结构

新增：

- `Feral/Core/Chat/ConversationSearch.swift`
  - `ConversationSearchResult`：`messageID`、`conversationID`、`conversationTitle`、`role`、`snippet`、`createdAt`。
  - `ConversationSearch.results(for:in:titles:limit:)`：纯函数。
- `Feral/Features/Chat/ConversationSearchView.swift`
  - 顶部返回 + 玻璃搜索框；结果列表；空状态。

修改：

- `Feral/Features/Chat/ChatStore.swift`
  - 新增 `func searchMessages(_ query: String) -> [ConversationSearchResult]`。
- `Feral/Features/Chat/ChatView.swift`
  - 给 `ConversationListDrawer` 传 `store`。
- `Feral/Features/Chat/ConversationListDrawer.swift`
  - 删除本地 `searchText` / `filteredConversations` / 底部可编辑输入框。
  - 底部玻璃胶囊改为按钮入口，标签复用玻璃样式。
  - 用 `fullScreenCover` 全屏展示搜索页；返回关闭搜索页后仍回到抽屉列表。
  - 列表不再按搜索词过滤。
- `FeralTests/ConversationTests.swift`
  - 在现有串行套件里增加 store 搜索用例。
- `FeralTests/ConversationSearchTests.swift`（新增）
  - 纯函数用例。

## 搜索规则

- 查询词先 `trimmingCharacters(in: .whitespacesAndNewlines)`；为空直接返回空数组。
- 用 `localizedStandardContains` 匹配正文，大小写和变音符号不敏感。
- 会话标题：`titles[conversationID]`（自定义）> 自动标题（第一条用户消息首行，截 24 字）>「（只有回答）」。
- 结果按 `createdAt` 倒序；`limit` 默认 50。
- 片段：
  - 优先取第一条包含查询词的行；没有就取第一行非空内容。
  - 去掉首尾空白；命中位置前保留最多 24 个字符，后保留最多 56 个字符。
  - 被截断的一侧补「…」；不命中时直接截前 80 个字符。
- 查询词里的特殊字符按普通文字处理，不做正则。

## 界面

抽屉底部入口（始终显示）：

```
┌────────────────────────────┐
│  🔍  搜索对话内容…          │   ← 玻璃胶囊，点击全屏打开搜索页
└────────────────────────────┘
```

搜索页：

```
‹   ┌──────────────────────┐
    │ 🔍 搜索对话内容…      │      ← 进入后自动聚焦
    └──────────────────────┘
  会话标题                9/29
  命中片段，最多两行……
  会话标题                9/28
  命中片段，最多两行……
```

- 自定义顶栏高度约 44pt，返回按钮 32×32 命中区，玻璃搜索框占满剩余宽度。
- 结果行用 `Button` + `.buttonStyle(.plain)`；标题小号加粗，片段次要色、两行截断。
- 键盘弹出时列表自动避让；拖动列表交互式收起键盘。
- 空搜索词：居中提示「输入关键词，搜索所有会话的正文」。
- 没有命中：居中提示「没有匹配的对话」。
- 搜索页覆盖整个屏幕；返回按钮关闭它并回到抽屉列表，返回后抽屉仍保持打开。

## 加载与失败

- `store == nil`（首次装配前）：结果为空，显示引导文案，不崩溃。
- 没有消息或查询无命中：结果为空，显示「没有匹配的对话」。
- 搜索是同步本地计算，没有加载态和网络错误。

## 验证

单元测试：

- 跨会话匹配正文，返回正确的 `conversationID`、标题和角色。
- 大小写不敏感；首尾空白查询词视为空。
- 空查询、无命中返回空数组。
- 多个命中按时间倒序，并遵守 `limit`。
- 自定义标题覆盖自动标题；只有助手消息的会话回退到「（只有回答）」。
- 片段包含查询词，长内容两侧补「…」。

UI / 编译：

- `make build` 通过。
- 抽屉底部点击搜索入口能全屏打开搜索页（宽度等于屏幕宽度）；返回能回到列表。
- 输入关键词能看到结果；点结果后搜索页关闭、抽屉关闭、会话切换。
- 原有抽屉 UI 测试（开合、长按菜单、省略号菜单）不回归。

## 已知限制

- 不定位到命中的具体消息，进入会话后仍需手动翻找。
- 最多显示 50 条；没有分页。
- 纯包含匹配，不支持分词、模糊拼音或相关度排序。
- 每次按键都全量扫描内存中的消息；会话量特别大时再考虑索引或防抖。
