# Chat 详情页新建会话按钮 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在 `ChatView` 顶栏 `…` 左侧加一个「新会话」按钮，点一下原地切到空白新会话，不退回列表。

**Architecture:** 按钮只向 `HomeView` 发回调；`HomeView` 先调 `ChatStore.startNewConversation()`，再把 `chatPath` 栈顶从旧会话 id 替换成新 id。替换不是压栈，栈深度和返回语义都不变。

**Tech Stack:** SwiftUI、SwiftData、XCTest UI 测试、Xcode 27 / iOS 模拟器。

**Spec:** `docs/superpowers/specs/2026-12-08-chatview-new-conversation-button-design.md`

## Global Constraints

- 平台 iOS 26，沿用现有中文注释与 UI 文案。
- 按钮复用 `GlassCircleButton`，尺寸/玻璃样式与返回、`…` 一致。
- UI 标识固定为 `chat.newConversation`；无障碍标签固定为「新会话」。
- 不新增 SwiftData 模型或查询，不改 `ChatStore` / `KimiConversationStore`。
- 不做二次确认；新会话为空时按钮照常显示。

## Review Focus

- **路由 id 同步**：开新会话后 `…` 里的重命名/删除必须作用在新会话，而不是旧会话。由 Task 1 的 UI 测试用「删除新会话后列表只剩旧会话」验证。
- **旧会话不丢**：切换后旧消息仍能从列表打开。由 Task 1 的 UI 测试断言列表仍有旧会话行，加上现有 `ConversationTests.startNewClearsScreenButKeepsHistory` 覆盖。

---

### Task 1: 详情页新建会话按钮与路由替换

**Files:**
- Modify: `Feral/Features/Chat/ChatView.swift`
- Modify: `Feral/App/HomeView.swift`
- Test: `FeralUITests/ConversationListUITests.swift`

**Interfaces:**
- Consumes: `ChatStore.startNewConversation()`、`ChatStore.conversationID`、`GlassCircleButton(systemImage:label:action:)`、`ChatRoute.conversation(UUID)`。
- Produces: `ChatView.onStartNewConversation: () -> Void`；`HomeView.startNewConversationInPlace()`；按钮标识 `chat.newConversation`。

- [ ] **Step 1: 写失败的 UI 测试**

在 `FeralUITests/ConversationListUITests.swift` 里新增：

```swift
func testNewConversationFromDetailDeletesTheNewOne() {
    let input = app.buttons["composer.input"]
    XCTAssertTrue(input.waitForExistence(timeout: 5))
    input.tap()
    let field = app.textViews.firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 3))
    let oldText = "old-\(UUID().uuidString.prefix(4))"
    field.typeText(oldText)
    let send = app.buttons["composer.send"]
    XCTAssertTrue(send.waitForExistence(timeout: 3))
    send.tap()

    XCTAssertTrue(app.buttons["chat.back"].waitForExistence(timeout: 3))

    let newChat = app.buttons["chat.newConversation"]
    XCTAssertTrue(newChat.waitForExistence(timeout: 3))
    newChat.tap()

    XCTAssertTrue(
        app.staticTexts[oldText].waitForNonExistence(timeout: 3),
        "新会话应该是干净的一屏"
    )

    let newInput = app.buttons["composer.input"]
    XCTAssertTrue(newInput.waitForExistence(timeout: 3))
    newInput.tap()
    let newField = app.textViews.firstMatch
    XCTAssertTrue(newField.waitForExistence(timeout: 3))
    let newText = "new-\(UUID().uuidString.prefix(4))"
    newField.typeText(newText)
    XCTAssertTrue(send.waitForExistence(timeout: 3))
    send.tap()

    XCTAssertTrue(app.staticTexts[newText].waitForExistence(timeout: 3))

    let menu = app.buttons["会话操作"]
    XCTAssertTrue(menu.waitForExistence(timeout: 3))
    menu.tap()
    app.buttons["删除"].tap()
    app.alerts.buttons["删除"].tap()

    XCTAssertTrue(app.staticTexts[oldText].waitForExistence(timeout: 3), "旧会话还在列表里")
    XCTAssertTrue(
        app.staticTexts[newText].waitForNonExistence(timeout: 3),
        "删除的是新会话，说明路由 id 已同步"
    )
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
  -only-testing:FeralUITests/ConversationListUITests/testNewConversationFromDetailDeletesTheNewOne
```

Expected: FAIL，`chat.newConversation` 找不到。

- [ ] **Step 3: 给 `ChatView` 加回调与按钮**

在 `ChatView` 的属性区、`onDeleteCurrent` 后面加：

```swift
let onStartNewConversation: () -> Void
```

在 `chatHeader` 的 `Spacer(minLength: 8)` 之后、`if !store.conversationIsEmpty { conversationMenuButton }` 之前插入：

```swift
GlassCircleButton(
    systemImage: "square.and.pencil",
    label: "新会话",
    action: onStartNewConversation
)
.accessibilityIdentifier("chat.newConversation")
```

- [ ] **Step 4: 在 `HomeView` 接回调并替换栈顶**

`chatRoot` 里创建 `ChatView` 时传入：

```swift
onStartNewConversation: startNewConversationInPlace
```

在 `startNewConversation()` 旁边新增：

```swift
private func startNewConversationInPlace() {
    guard let store else { return }
    store.startNewConversation()
    guard case .conversation = chatPath.last else { return }
    chatPath[chatPath.count - 1] = .conversation(store.conversationID)
}
```

- [ ] **Step 5: 跑测试确认通过**

Run: 与 Step 2 相同的 `xcodebuild test ... -only-testing:FeralUITests/ConversationListUITests/testNewConversationFromDetailDeletesTheNewOne`

Expected: PASS。

- [ ] **Step 6: 跑构建与现有 UI 回归**

Run:

```bash
make build
xcodebuild test \
  -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralUITests/ConversationListUITests \
  -only-testing:FeralUITests/ConversationActionMenuUITests \
  -only-testing:FeralUITests/ModelPickerUITests
```

Expected: BUILD SUCCEEDED，测试全部通过。

- [ ] **Step 7: 提交**

```bash
git add Feral/Features/Chat/ChatView.swift Feral/App/HomeView.swift FeralUITests/ConversationListUITests.swift
git commit -m "feat: add new conversation button to chat detail header"
```
