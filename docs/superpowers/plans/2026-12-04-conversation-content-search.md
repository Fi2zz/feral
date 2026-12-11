# 对话内容搜索实现计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 把抽屉底部的搜索框改成入口，push 到独立页面，在所有会话的消息正文里搜索，点结果切会话并关闭抽屉。

**Architecture:** `ConversationSearch` 是纯函数，负责匹配正文、生成片段和排序；`ChatStore.searchMessages` 把 `allMessages` 与自定义标题接进去；`ConversationSearchView` 只依赖 `ChatStore` 展示结果，抽屉通过 `NavigationLink` push 它。

**Tech Stack:** SwiftUI、SwiftData、Swift Testing、XCTest UI 测试、XcodeGen、Liquid Glass（`glassSurface`）。

**Spec:** `docs/superpowers/specs/2026-12-04-conversation-content-search-design.md`

## Global Constraints

- 最低 iOS 26.0；Swift 5；注释与 UI 文案用中文，跟随现有代码风格。
- 搜索只匹配 `KimiChatMessage.content`，不搜 `reasoning`、附件和搜索快照。
- 结果按消息时间倒序，默认最多 50 条；空查询返回空数组。
- 玻璃效果统一用 `GlassSurface.glassSurface(in:tint:interactive:)`，不新写材质。
- **不要提交**：当前工作区已有大量未提交的 Coach→Chat 重命名改动，提交会把无关变更混进来；本次改动留在工作区由用户决定。
- 新增 Swift 文件后先 `make generate`，否则 Xcode 工程里没有它们。

## Review Focus

1. 空查询 / 只有空白：不闪「没有匹配」，显示引导文案。
2. `store` 为 nil（首次装配前）：不崩溃，页面仍可返回。
3. 查询词包含正则特殊字符（如 `[`、`*`）：按普通文字处理，不崩、不误匹配。
4. 超长单行正文：片段围绕命中位置截取，查询词本身不被截掉。
5. 大量会话消息：输入时同步过滤不卡死；结果上限 50 条。

---

### Task 1: 纯搜索逻辑

**Files:**
- Create: `Feral/Core/Chat/ConversationSearch.swift`
- Test: `FeralTests/ConversationSearchTests.swift`

**Interfaces:**
- Produces:

```swift
struct ConversationSearchResult: Identifiable, Equatable {
    let messageID: UUID
    let conversationID: UUID
    let conversationTitle: String
    let role: ChatRole
    let snippet: String
    let createdAt: Date
    var id: UUID { messageID }
}

enum ConversationSearch {
    static func results(
        for query: String,
        in messages: [KimiChatMessage],
        titles: [UUID: String] = [:],
        limit: Int = 50
    ) -> [ConversationSearchResult]
}
```

语义：
- 查询词先 trim；空查询返回 `[]`。
- `content.localizedStandardContains(query)` 命中；用户和助手消息都算。
- 标题优先级：`titles[conversationID]` → `ConversationLog.summaries(from: messages, limit: .max)` 的自动标题 → `"（只有回答）"`。
- 按 `createdAt` 倒序后取前 `limit` 条。
- 片段：取第一条包含查询词的行（没有则第一条非空行）；trim 后命中位置前最多 24 个字符、后最多 56 个字符，被截断的一侧补 `…`；没有命中时截前 80 个字符。

- [ ] **Step 1: 写失败测试**

`FeralTests/ConversationSearchTests.swift`：

```swift
import Foundation
import Testing

@testable import Feral

@Suite("对话内容搜索")
struct ConversationSearchTests {
    @Test("跨会话按正文命中，返回会话标题和片段")
    func matchesAcrossConversations() throws {
        let a = UUID()
        let b = UUID()
        let messages = [
            message(.user, "今天聊聊 SwiftUI 的布局", a, at: 100),
            message(.assistant, "SwiftUI 的布局靠栈", a, at: 200),
            message(.user, "完全无关", b, at: 300),
        ]

        let results = ConversationSearch.results(for: "布局", in: messages)

        #expect(results.count == 2)
        #expect(results.map(\.conversationID) == [a, a])
        #expect(results[0].createdAt > results[1].createdAt)
        #expect(results.allSatisfy { $0.snippet.contains("布局") })
        #expect(results[0].conversationTitle == "今天聊聊 SwiftUI 的布局")
    }

    @Test("匹配忽略大小写，查询词去掉首尾空白")
    func caseInsensitiveAndTrimmed() {
        let id = UUID()
        let messages = [message(.user, "Hello SwiftUI", id, at: 100)]

        #expect(ConversationSearch.results(for: "hello", in: messages).count == 1)
        #expect(ConversationSearch.results(for: "  hello  ", in: messages).count == 1)
    }

    @Test("空查询和纯空白没有结果")
    func emptyQuery() {
        let messages = [message(.user, "有内容", UUID(), at: 100)]

        #expect(ConversationSearch.results(for: "", in: messages).isEmpty)
        #expect(ConversationSearch.results(for: "  \n ", in: messages).isEmpty)
    }

    @Test("没有命中时返回空")
    func noMatch() {
        let messages = [message(.user, "今天天气不错", UUID(), at: 100)]

        #expect(ConversationSearch.results(for: "关键词", in: messages).isEmpty)
    }

    @Test("正则特殊字符按普通文字匹配")
    func specialCharactersAreLiteral() {
        let id = UUID()
        let messages = [message(.user, "数组下标 a[0] 和星号 *", id, at: 100)]

        #expect(ConversationSearch.results(for: "a[0]", in: messages).count == 1)
        #expect(ConversationSearch.results(for: "*", in: messages).count == 1)
        #expect(ConversationSearch.results(for: "a[1]", in: messages).isEmpty)
    }

    @Test("按消息时间倒序并遵守上限")
    func sortedAndLimited() {
        let id = UUID()
        let messages = (0..<4).map { index in
            message(.user, "关键词 \(index)", id, at: TimeInterval(index * 100))
        }

        let results = ConversationSearch.results(for: "关键词", in: messages, limit: 2)

        #expect(results.count == 2)
        #expect(results.map(\.createdAt.timeIntervalSince1970) == [300, 200])
    }

    @Test("自定义标题优先于自动标题")
    func customTitleWins() {
        let id = UUID()
        let messages = [message(.user, "命中关键词的消息", id, at: 100)]

        let results = ConversationSearch.results(
            for: "关键词",
            in: messages,
            titles: [id: "我的会话"]
        )

        #expect(results.first?.conversationTitle == "我的会话")
    }

    @Test("只有助手消息时标题回退")
    func assistantOnlyTitleFallback() {
        let messages = [message(.assistant, "这条回答里有命中词", UUID(), at: 100)]

        let results = ConversationSearch.results(for: "命中词", in: messages)

        #expect(results.first?.conversationTitle == "（只有回答）")
    }

    @Test("长正文片段围绕命中位置截取")
    func snippetCentersMatch() throws {
        let content = String(repeating: "前", count: 60)
            + "关键词"
            + String(repeating: "后", count: 60)
        let messages = [message(.user, content, UUID(), at: 100)]

        let snippet = try #require(
            ConversationSearch.results(for: "关键词", in: messages).first?.snippet
        )

        #expect(snippet.contains("关键词"))
        #expect(snippet.hasPrefix("…"))
        #expect(snippet.hasSuffix("…"))
        #expect(snippet.count < content.count)
    }

    private func message(
        _ role: ChatRole,
        _ content: String,
        _ conversation: UUID,
        at offset: TimeInterval
    ) -> KimiChatMessage {
        KimiChatMessage(
            role: role,
            content: content,
            createdAt: Date(timeIntervalSince1970: offset),
            conversationID: conversation
        )
    }
}
```

- [ ] **Step 2: 运行测试确认失败**

Run:
```bash
make generate
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/ConversationSearchTests
```
Expected: 编译失败，`cannot find 'ConversationSearch' in scope`。

- [ ] **Step 3: 实现 `ConversationSearch`**

创建 `Feral/Core/Chat/ConversationSearch.swift`，实现上面的类型与函数。片段截取用：

```swift
let start = trimmed.index(range.lowerBound, offsetBy: -24, limitedBy: trimmed.startIndex)
    ?? trimmed.startIndex
let end = trimmed.index(range.upperBound, offsetBy: 56, limitedBy: trimmed.endIndex)
    ?? trimmed.endIndex
var snippet = String(trimmed[start..<end])
if start > trimmed.startIndex { snippet = "…" + snippet }
if end < trimmed.endIndex { snippet += "…" }
```

`prefix(limit)` 的结果要用 `Array(...)` 转回数组。

- [ ] **Step 4: 运行测试确认通过**

Run: 与 Step 2 相同。
Expected: 9 个用例全部通过。

---

### Task 2: ChatStore 搜索入口

**Files:**
- Modify: `Feral/Features/Chat/ChatStore.swift`
- Test: `FeralTests/ConversationTests.swift`

**Interfaces:**
- Consumes: `ConversationSearch.results(for:in:titles:limit:)`、`ConversationSearchResult`。
- Produces: `func searchMessages(_ query: String) -> [ConversationSearchResult]`，从 `allMessages` 搜索并传入 `customTitles`。

- [ ] **Step 1: 写失败测试**

在 `FeralTests/ConversationTests.swift` 的 `@MainActor @Suite("会话分组", .serialized)` 里追加：

```swift
@Test("内容搜索覆盖所有会话，并优先用自定义标题")
func searchMessagesAcrossConversations() throws {
    let store = try makeStore()
    let other = try isolatedConversationID()
    try insert(role: .user, content: "今天讨论关键词", conversation: store.conversationID)
    try insert(role: .assistant, content: "关键词在另一段", conversation: other)
    store.reload()
    store.renameConversation(other, to: "我的旧会话")

    let results = store.searchMessages("关键词")

    #expect(results.count == 2)
    #expect(Set(results.map(\.conversationID)) == [store.conversationID, other])
    #expect(results.contains {
        $0.conversationID == other && $0.conversationTitle == "我的旧会话"
    })
}
```

- [ ] **Step 2: 运行测试确认失败**

Run:
```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/ConversationTests
```
Expected: 编译失败，`value of type 'ChatStore' has no member 'searchMessages'`。

- [ ] **Step 3: 实现 `searchMessages`**

在 `ChatStore` 靠近 `reload` / `apply` 的位置加：

```swift
/// 跨会话搜消息正文；给搜索页用。
func searchMessages(_ query: String) -> [ConversationSearchResult] {
    ConversationSearch.results(for: query, in: allMessages, titles: customTitles)
}
```

- [ ] **Step 4: 运行测试确认通过**

Run: 与 Step 2 相同。
Expected: 该套件全部通过。

---

### Task 3: 搜索页与抽屉入口

**Files:**
- Create: `Feral/Features/Chat/ConversationSearchView.swift`
- Modify: `Feral/Features/Chat/ConversationListDrawer.swift`
- Modify: `Feral/Features/Chat/ChatView.swift`
- Test: `FeralUITests/ConversationListDrawerUITests.swift`

**Interfaces:**
- Produces: `ConversationSearchView(store: ChatStore?, onClose: @escaping () -> Void)`。
- `ConversationListDrawer` 新增 `let store: ChatStore?`；`ChatView` 传 `store: store`。
- UI 标识：入口 `conversationSearch.entry`，输入框 `conversationSearch.field`，返回按钮文案「返回」。

- [ ] **Step 1: 写失败 UI 测试**

在 `FeralUITests/ConversationListDrawerUITests.swift` 追加：

```swift
func testSearchEntryOpensSearchPageAndBackReturns() {
    openDrawerWithButton()

    let entry = app.buttons["conversationSearch.entry"]
    XCTAssertTrue(entry.waitForExistence(timeout: 2))
    entry.tap()

    XCTAssertTrue(app.textFields["conversationSearch.field"].waitForExistence(timeout: 2))

    app.buttons["返回"].tap()
    assertDrawerVisible(true)
}
```

- [ ] **Step 2: 运行测试确认失败**

Run:
```bash
make generate
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath .build/DerivedData \
  -only-testing:FeralUITests/ConversationListDrawerUITests/testSearchEntryOpensSearchPageAndBackReturns
```
Expected: 找不到 `conversationSearch.entry`。

- [ ] **Step 3: 创建 `ConversationSearchView`**

结构：

```swift
struct ConversationSearchView: View {
    let store: ChatStore?
    let onClose: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            resultsList
        }
        .background(Color(uiColor: .systemBackground))
        .toolbar(.hidden, for: .navigationBar)
        .task {
            try? await Task.sleep(for: .milliseconds(350))
            focused = true
        }
    }
}
```

实现要求：
- `header`：`HStack(spacing: 12)`，返回按钮（`chevron.left`，32×32 命中区，`.accessibilityLabel("返回")`，点击 `dismiss()`）+ 玻璃搜索框。
- 搜索框：`magnifyingglass` + `TextField("搜索对话内容…", text: $query)` + 有内容时的清除按钮；内部 `.padding(.horizontal, 12)`、`.padding(.vertical, 9)`；`.glassSurface(in: Capsule(), tint: Color(uiColor: .systemBackground).opacity(0.25), interactive: true)`；`.accessibilityIdentifier("conversationSearch.field")`。
- `resultsList`：`List` + `.listStyle(.plain)` + `.scrollDismissesKeyboard(.interactively)` + `.scrollContentBackground(.hidden)`。
  - 空查询：居中「输入关键词，搜索所有会话的正文」。
  - 有查询无结果：居中「没有匹配的对话」。
  - 有结果：`ForEach(store?.searchMessages(query) ?? [])`；每行 `Button`，标题 `.subheadline.weight(.semibold)`、时间 `DateFormat.monthDayText(createdAt)`、片段 `.body` 次要色 `.lineLimit(2)`。
- 点结果：`store?.switchTo(result.conversationID)`，然后 `onClose()`。
- 返回按钮与系统手势都只 pop 当前页，不关抽屉。

- [ ] **Step 4: 改抽屉入口**

`ConversationListDrawer`：
- 新增 `let store: ChatStore?`。
- 删除 `@State private var searchText` 和 `filteredConversations`。
- 列表空状态只判断 `conversations.isEmpty`；`ForEach(ConversationLog.sections(from: conversations))`。
- 底部 `safeAreaInset` 里换成：

```swift
NavigationLink {
    ConversationSearchView(store: store, onClose: closeDrawer)
} label: {
    searchEntry
}
.buttonStyle(.plain)
.accessibilityIdentifier("conversationSearch.entry")
.accessibilityLabel("搜索对话内容")
```

- `searchEntry`：`HStack`，放大镜 + `Text("搜索对话内容…").foregroundStyle(Color(uiColor: .placeholderText))` + `Spacer()`；内边距与搜索页一致；`.glassSurface(in: Capsule(), tint: Color(uiColor: .systemBackground).opacity(0.25), interactive: true)`；外层 `.padding(.horizontal, 12)`、`.padding(.vertical, 8)`。

- [ ] **Step 5: 在 `ChatView` 传入 store**

`ConversationListDrawer(...)` 参数里加 `store: store`。

- [ ] **Step 6: 运行 UI 测试确认通过**

Run: 与 Step 2 相同。
Expected: 搜索页打开、返回后抽屉仍可见，测试通过。

- [ ] **Step 7: 跑全量测试**

Run: `make test`
Expected: 无 `error:`、无 `✘`，`Test run with ... passed` 或全部 `Executed ... tests` 通过。

---

## 手工验证

- 抽屉底部点击玻璃搜索框 → 页面推入，键盘自动弹出，顶部返回按钮和搜索框在同一行。
- 输入一个只出现在旧会话正文里的词 → 出现会话标题 + 片段；点结果 → 抽屉关闭并切到该会话。
- 输入不存在的词 → 「没有匹配的对话」；清空 → 引导文案。
- 返回 → 回到历史会话列表，原有分组、置顶、长按菜单不变。

## 执行偏差（2026-12-04）

- 搜索页从「抽屉内 `NavigationStack` push」改为「抽屉 `fullScreenCover`」：push 被限制在抽屉 85% 宽度，右侧仍露出聊天页；用户要求是铺满屏幕的全新页面。
- 因此撤回了 SlideMenu 的 `slideMenuIsOpen` 环境值改动，也不再用 `NavigationStack(path:)` 重置搜索页；外部关闭抽屉时搜索页本就覆盖全屏，不存在残留。
- UI 测试新增断言：搜索页列表宽度等于屏幕宽度；删除已不适用的「外部关闭抽屉后重置搜索页」测试。

