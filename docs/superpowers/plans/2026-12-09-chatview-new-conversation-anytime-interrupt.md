# ChatView 新会话按钮随时可点并打断当前任务 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 新会话按钮任何时候都能点；点击时立即作废并取消正在跑的发送（流式、联网搜索、意图判断），切到一段全新的空会话。

**Architecture:** 把整轮发送（记录用户消息、意图判断、搜索、收流）放进 `ChatStore` 持有的一个可取消任务；用 `runGeneration` 世代号让旧任务迟到的收尾静默作废。每轮发送开始时捕获目标会话 id，所有落库只写回那一段，界面状态只在世代仍有效时修改。

**Tech Stack:** Swift 6、SwiftUI、SwiftData、Swift Testing、XCUITest

**Spec:** `docs/superpowers/specs/2026-12-09-chatview-new-conversation-anytime-interrupt-design.md`

## Global Constraints

- 「新会话」是新的 `conversationID`：空屏、`recentTurns()` 为空、模型上下文从零开始；不是同一会话的下一个 turn。
- 输入框的停止按钮语义不变：保留已收到的半截回答并标「已停止」。
- 用户主动离开当前轮（新会话 / 切会话 / 删当前会话）时不补写半截回答，也不落「已停止」。
- 搜索被用户中断不落「联网搜索失败」；真实搜索失败仍落这条提示。
- 不改列表页底部输入框的发送行为。
- 仓库里有未提交的 Kimi relay 改动（`Feral/Core/Remote/Kimi/*` 等），不要动、不要 `git add -A`；每步只暂存本任务列出的文件。
- 测试文案与现有用例一致，使用中文。

## Review Focus

- 生成或搜索中连点两次新会话：不能崩溃，第二次仍是另一个干净的新会话。
- 旧回合在新一轮发送已经开始后才收尾：不能把新一轮的 `isSending` / `isSearching` 改回 false。
- 打断后切回旧会话：不补写半截回答、不重复落库。
- 后台中断之后用户点新会话：回到前台不能把旧问题自动重发进新会话。
- 搜索真失败与用户中断的区分：真失败仍落「联网搜索失败」，中断不落。

---

### Task 1: ChatStore 整轮发送可取消

**Files:**
- Modify: `Feral/Features/Chat/ChatStore.swift:124-161`（`startNewConversation` / `switchTo` / `deleteConversation`）
- Modify: `Feral/Features/Chat/ChatStore.swift:243-358`（`send` / `needsSearch` / `stop`）
- Modify: `Feral/Features/Chat/ChatStore.swift:394-522`（`receive` / `receiveAgent` / `commitAgentAnswer` / `finishPartialAgent`）
- Modify: `Feral/Features/Chat/ChatStore.swift:602-690`（`clearStreamingState` / `commitAnswer` / `finishPartial` / `record` / `recordFailure`）
- Test: `FeralTests/ConversationTests.swift`

**Interfaces:**
- Consumes: 现有 `ChatStore.send(_:attachments:searchEnabled:recordUserMessage:)` 公开签名不变；`startNewConversation()` / `switchTo(_:)` / `deleteConversation(_:)` 签名不变。
- Produces（Task 2、Task 3 依赖这些名字）：
  - `private var runGeneration: Int`
  - `private func abortTurn()`
  - `private func performSend(text: String, attachments: [PendingAttachment], searchEnabled: Bool, recordUserMessage: Bool, run: Int, turnConversationID: UUID) async`
  - `private func receive(history: [LlmMessage], question: String, images: [LlmImage], includesSearchResults: Bool, run: Int, turnConversationID: UUID) async`
  - `private func receiveAgent(history: [LlmMessage], question: String, images: [LlmImage], includesSearchResults: Bool, run: Int, turnConversationID: UUID) async`
  - `private func clearStreamingState(run: Int)`
  - `private func record(role: ChatRole, content: String, reasoning: String = "", reasoningSeconds: Int = 0, attachments: [PendingAttachment] = [], searchHits: [SearchHit] = [], subagentSnapshot: String = "", in turnConversationID: UUID? = nil) -> KimiChatMessage`
  - `private func recordFailure(_ reason: String, in turnConversationID: UUID? = nil)`
  - `private func commitAnswer(in turnConversationID: UUID)`
  - `private func commitAgentAnswer(_ result: AgentRunResult, in turnConversationID: UUID)`
  - `private func finishPartial(in turnConversationID: UUID)`
  - `private func finishPartialAgent(in turnConversationID: UUID)`
  - `private func needsSearch(_ text: String, turnConversationID: UUID) async -> Bool`

- [ ] **Step 1: 写失败测试**

在 `FeralTests/ConversationTests.swift` 的 `ConversationTests` 结构里、`// MARK: - 夹具` 之前新增两条用例：

```swift
    @Test("搜索中开新会话：立即空屏，旧回合不再写回")
    func newConversationDuringSearchAbortsIt() async throws {
        let defaults = try isolated()
        KimiConversationStore.startNew(in: defaults)
        let store = ChatStore(
            modelContext: try TestStore.freshContext(),
            runtime: RuntimeStore(),
            search: { _, _ in
                try await _Concurrency.Task.sleep(for: .seconds(5))
                return .empty
            },
            shouldSearch: { _, _ in true },
            defaults: defaults
        )
        store.reload()
        let oldID = store.conversationID

        let send = _Concurrency.Task { await store.send("最近有什么新闻", searchEnabled: true) }
        try await waitUntil { store.isSearching }

        store.startNewConversation()
        store.startNewConversation()

        #expect(store.conversationID != oldID)
        #expect(store.messages.isEmpty, "新会话是空屏")
        #expect(!store.isSending)
        #expect(!store.isSearching)

        await send.value

        #expect(store.messages.isEmpty, "被打断的旧回合不能写进新会话")
        store.switchTo(oldID)
        #expect(store.messages.map(\.content) == ["最近有什么新闻"], "旧会话只留已落库的用户消息")
        #expect(store.messages.allSatisfy { $0.role != .failure }, "搜索中断不落失败提示")

        store.setAppActive(false)
        store.setAppActive(true)
        try await _Concurrency.Task.sleep(for: .milliseconds(50))
        #expect(store.messages.count == 1, "回到前台不能把旧问题重发成下一轮")
    }

    @Test("旧回合收尾不能改掉新一轮的发送状态")
    func abortedRunDoesNotClobberNewTurn() async throws {
        let defaults = try isolated()
        KimiConversationStore.startNew(in: defaults)
        let store = ChatStore(
            modelContext: try TestStore.freshContext(),
            runtime: RuntimeStore(),
            search: { _, _ in
                try await _Concurrency.Task.sleep(for: .seconds(5))
                return .empty
            },
            shouldSearch: { _, _ in true },
            defaults: defaults
        )
        store.reload()

        let first = _Concurrency.Task { await store.send("旧问题", searchEnabled: true) }
        try await waitUntil { store.isSearching }

        store.startNewConversation()
        let second = _Concurrency.Task { await store.send("新问题", searchEnabled: true) }
        try await waitUntil { store.isSearching }

        await first.value
        #expect(store.isSending, "旧回合收尾不能把新一轮的发送状态关掉")
        #expect(store.isSearching, "旧回合收尾不能关掉新一轮的搜索状态")

        store.stop()
        await second.value
        #expect(!store.isSending)
        #expect(!store.isSearching)
        #expect(store.messages.map(\.content) == ["新问题"], "新会话只留着新一轮的用户消息")
    }
```

在同一个结构里、`// MARK: - 夹具` 之前新增等待辅助：

```swift
    private func waitUntil(
        timeout: TimeInterval = 2,
        _ condition: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try await _Concurrency.Task.sleep(for: .milliseconds(20))
        }
        #expect(condition(), "等待条件超时")
    }
```

- [ ] **Step 2: 跑测试确认失败**

Run:

```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/ConversationTests
```

Expected: FAIL。`newConversationDuringSearchAbortsIt` 在 `#expect(!store.isSearching)` 处失败（当前 `startNewConversation` 的 `stop()` 取消不到搜索）；`abortedRunDoesNotClobberNewTurn` 也会因旧回合仍然收尾而失败。

- [ ] **Step 3: 实现整轮任务的世代校验**

在 `ChatStore` 里按下面的规则改，保持现有公开签名不变。

新增状态与方法：

```swift
    /// 每次用户离开当前轮（新会话 / 切会话 / 删当前会话）就 +1。
    /// 旧任务迟到的收尾对不上号就直接作废，不落库、不改界面。
    private var runGeneration = 0

    private func abortTurn() {
        runGeneration += 1
        pendingTurn = nil
        isSending = false
        isSearching = false
        questionBroker.cancel()
        runtime.cancelAgent()
        inFlight?.cancel()
        beginStreaming()
        liveSubagents.reset()
    }
```

`startNewConversation()`、`switchTo(_:)`、`deleteConversation(_:)` 里原来调 `stop()` 的地方改成 `abortTurn()`（`deleteConversation` 仍只在 `id == conversationID` 时调）。

`send(...)` 保留现有的入参校验、`isSending = true`、`interruptedForBackground = false`，然后把后半段整体交给一个任务：

```swift
        let run = runGeneration
        let turnConversationID = conversationID
        let task = _Concurrency.Task { [weak self] in
            await self?.performSend(
                text: text,
                attachments: attachments,
                searchEnabled: searchEnabled,
                recordUserMessage: recordUserMessage,
                run: run,
                turnConversationID: turnConversationID
            )
        }
        inFlight = task
        await task.value
        if run == runGeneration { inFlight = nil }
```

`performSend(...)` 承接原来 `send` 的记录与发送逻辑：

- `history`、用户消息落库、`pendingTurn` 赋值、搜索、`beginStreaming()`、`receive` / `receiveAgent` 全部搬进来。
- 用户消息用 `record(..., in: turnConversationID)`。
- 每个 `await` 之后、每次改界面或落库之前检查 `run == runGeneration`；不等就直接 `return`（`abortTurn` 已经清好状态）。
- 意图判断改成 `await needsSearch(text, turnConversationID: turnConversationID)`；判断或搜索期间被取消（`_Concurrency.Task.isCancelled` 或 `error is CancellationError` 或 `URLError(.cancelled)`）走 `clearStreamingState(run: run)` 后返回，不落失败提示。
- 真实搜索失败仍 `recordFailure("联网搜索失败：…（已不带搜索结果继续）", in: turnConversationID)`，然后继续不带搜索结果发请求。
- 搜索成功后把 `searchSnapshot` 存到捕获的用户消息上。`interruptedForBackground` 的既有分支保留。

`stop()` 改成：

```swift
    func stop() {
        pendingTurn = nil
        isSearching = false
        questionBroker.cancel()
        runtime.cancelAgent()
        inFlight?.cancel()
    }
```

不要在这里 `runGeneration += 1`：停止按钮要走 `finishPartial`，保留半截回答。

`clearStreamingState(run:)`：开头 `guard run == runGeneration else { return }`；然后 `isSending = false`、`isSearching = false`、`beginStreaming()`，保留现有的 `pendingTurn` 触发 `resumeIfNeeded` 逻辑。

`receive` / `receiveAgent` / `commitAnswer` / `commitAgentAnswer` / `finishPartial` / `finishPartialAgent` / `recordFailure` / `record` 全部加 `run` / `turnConversationID` 参数（签名见 Interfaces）：

- `receive` 与 `receiveAgent` 的 `runtime.askStream` / `runtime.runAgent` 用 `sessionID: turnConversationID`。
- `defer { clearStreamingState(run: run) }`。
- `consume` 返回后、catch 分支里、`receiveAgent` 的 `runAgent` 返回后，都先 `guard run == runGeneration else { return }`。
- 成功提交用 `commitAnswer(in: turnConversationID)` / `commitAgentAnswer(result, in: turnConversationID)`；失败用 `recordFailure(..., in: turnConversationID)`；停止保留半截用 `finishPartial(in: turnConversationID)` / `finishPartialAgent(in: turnConversationID)`。
- `receiveAgent` 里当前模型不支持工具、返回 DSML 后回退 `receive(...)` 时，把 `run` 和 `turnConversationID` 一起传下去。
- `record` 落库目标取 `turnConversationID ?? conversationID`；只有目标等于当前 `conversationID` 时才 `messages.append(message)`，`allMessages.append(message)` 与 `conversations` 重算照旧。
- `needsSearch` 用 `sessionID: turnConversationID`。

- [ ] **Step 4: 跑测试确认通过**

Run:

```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/ConversationTests
```

Expected: PASS；两条新用例都通过，原有会话用例不回归。

- [ ] **Step 5: 跑整个单元测试目标**

Run:

```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests
```

Expected: PASS（`ChatStoreIntegrationTests` 在本机假服务没起时会自动跳过）。

- [ ] **Step 6: 提交**

```bash
git add Feral/Features/Chat/ChatStore.swift FeralTests/ConversationTests.swift
git commit -m "feat(chat): abort in-flight run when leaving a conversation"
```

---

### Task 2: 新会话按钮随时可点

**Files:**
- Modify: `Feral/Features/Chat/ChatView.swift:116-123`、`Feral/Features/Chat/ChatView.swift:140-145`
- Test: `FeralUITests/ConversationListUITests.swift:119-124`

**Interfaces:**
- Consumes: `ChatStore.startNewConversation()`（Task 1 已让它打断当前轮）；`ChatView.onStartNewConversation` 保持不变。
- Produces: `chat.newConversation` 按钮任何时候都 `isEnabled == true`。

- [ ] **Step 1: 改 UI 测试契约**

把 `FeralUITests/ConversationListUITests.swift` 里的这段：

```swift
        let newChat = app.buttons["chat.newConversation"]
        XCTAssertTrue(newChat.waitForExistence(timeout: 3))
        let idle = NSPredicate(format: "isEnabled == true")
        expectation(for: idle, evaluatedWith: newChat)
        waitForExpectations(timeout: 15)
        newChat.tap()
```

改成：

```swift
        let newChat = app.buttons["chat.newConversation"]
        XCTAssertTrue(newChat.waitForExistence(timeout: 3))
        XCTAssertTrue(newChat.isEnabled, "新会话按钮任何时候都能点")
        newChat.tap()
```

- [ ] **Step 2: 去掉按钮的禁用状态**

`Feral/Features/Chat/ChatView.swift` 的 `chatHeader` 里，把：

```swift
            GlassCircleButton(
                systemImage: "square.and.pencil",
                label: "新会话",
                action: onStartNewConversation
            )
            .disabled(!canStartNewConversation)
            .opacity(canStartNewConversation ? 1 : 0.45)
            .accessibilityIdentifier("chat.newConversation")
```

改成：

```swift
            GlassCircleButton(
                systemImage: "square.and.pencil",
                label: "新会话",
                action: onStartNewConversation
            )
            .accessibilityIdentifier("chat.newConversation")
```

并删除文件末尾的 `canStartNewConversation` 计算属性。

- [ ] **Step 3: 构建并跑该 UI 用例**

Run:

```bash
make build
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralUITests/ConversationListUITests/testNewConversationFromDetailDeletesTheNewOne
```

Expected: 构建成功；UI 用例 PASS。按钮在发送任务还没结束时就点，仍能得到空屏新会话。

- [ ] **Step 4: 提交**

```bash
git add Feral/Features/Chat/ChatView.swift FeralUITests/ConversationListUITests.swift
git commit -m "feat(chat): keep new conversation button tappable while sending"
```

---

### Task 3: 输入框判断改名 `allowsSending`

**Files:**
- Modify: `Feral/Features/Chat/ChatStore.swift:130-133`
- Modify: `Feral/Features/Chat/ChatComposerHost.swift:146-150`
- Test: `FeralTests/ConversationTests.swift:27-32`

**Interfaces:**
- Consumes: Task 1 已把「新会话」从这条规则里拿出去。
- Produces: `static func ChatStore.allowsSending(isSending: Bool, isSearching: Bool) -> Bool`；`allowsStartingNewConversation` 不再存在。

- [ ] **Step 1: 先改用例**

把 `ConversationTests.swift` 里的：

```swift
    @Test("生成或搜索中不允许开新会话，空闲时才允许")
    func newConversationOnlyWhenIdle() {
        #expect(ChatStore.allowsStartingNewConversation(isSending: false, isSearching: false))
        #expect(!ChatStore.allowsStartingNewConversation(isSending: true, isSearching: false))
        #expect(!ChatStore.allowsStartingNewConversation(isSending: false, isSearching: true))
    }
```

改成：

```swift
    @Test("生成或搜索中不能再发一句，空闲时才允许")
    func sendOnlyWhenIdle() {
        #expect(ChatStore.allowsSending(isSending: false, isSearching: false))
        #expect(!ChatStore.allowsSending(isSending: true, isSearching: false))
        #expect(!ChatStore.allowsSending(isSending: false, isSearching: true))
    }
```

- [ ] **Step 2: 跑测试确认失败**

Run:

```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/ConversationTests
```

Expected: 编译失败，`type 'ChatStore' has no member 'allowsSending'`。

- [ ] **Step 3: 重命名实现与调用点**

`ChatStore.swift`：

```swift
    /// 生成或搜索期间同一会话不能再发一句；输入框用这条规则拦并发发送。
    static func allowsSending(isSending: Bool, isSearching: Bool) -> Bool {
        !isSending && !isSearching
    }
```

`ChatComposerHost.swift` 的 `send()` 里：

```swift
        guard ChatStore.allowsSending(
            isSending: store?.isSending ?? false,
            isSearching: store?.isSearching ?? false
        ) else { return }
```

全仓再搜一遍，确保没有 `allowsStartingNewConversation` 残留。

- [ ] **Step 4: 跑测试确认通过**

Run:

```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/ConversationTests
```

Expected: PASS。

- [ ] **Step 5: 提交**

```bash
git add Feral/Features/Chat/ChatStore.swift Feral/Features/Chat/ChatComposerHost.swift FeralTests/ConversationTests.swift
git commit -m "refactor(chat): rename send gate to allowsSending"
```

---

### Task 4: 全量回归与手工验证

**Files:** 无改动。

**Interfaces:**
- Consumes: Task 1–3 的成品。
- Produces: 回归结论。

- [ ] **Step 1: 构建与全量测试**

Run:

```bash
make build
make test
```

Expected: 全部通过。`ChatStoreIntegrationTests` 在假服务没起时会跳过，属于预期。

- [ ] **Step 2: 跑联调用例（可选，需本机起假服务）**

Run:

```bash
make test-llm
```

Expected: 全部通过；`ChatStoreIntegrationTests` 不再跳过。

- [ ] **Step 3: 手工验证清单**

逐条确认：

- 生成中点新会话：立即空屏，仍停在详情页；旧会话里没有半截回答；新会话第一句的请求历史为 0 条。
- 搜索中点新会话：立即空屏；旧会话没有「联网搜索失败」。
- 生成或搜索中连点两次新会话：两次都成功，第二次仍是空屏。
- 生成中点停止按钮：半截回答留在旧会话，末尾有「（已停止）」；按钮行为与改动前一致。
- 旧会话在列表里还在，切回去能继续聊。
- 详情页返回列表一次到位，不残留旧会话页。

- [ ] **Step 4: 确认工作区只多了本次改动**

Run:

```bash
git status --short
```

Expected: 只包含本次改的 `ChatStore.swift`、`ChatView.swift`、`ChatComposerHost.swift`、`ConversationTests.swift`、`ConversationListUITests.swift`、两份 docs；Kimi relay 的未提交改动原样保留。

---

## Self-Review

- Spec coverage：按钮随时可点（Task 2）；流式 / 搜索 / 意图判断全部可取消（Task 1）；新会话新 id、空屏、零上下文（Task 1 复用 `startNewConversation`）；旧任务不串会话（Task 1 世代 + 捕获 id + 测试）；`pendingTurn` 清理（Task 1 `abortTurn` + 测试）；停止按钮语义（Task 1 不改 `finishPartial`）；`allowsSending` 命名（Task 3）。
- 类型一致性：`runGeneration`、`run`、`turnConversationID`、`clearStreamingState(run:)`、`abortTurn()` 在 Task 1 的 Interfaces 与步骤里同名同型。
- Review Focus 覆盖：连点两次（Task 1 用例里连续两次 `startNewConversation`）；旧回合不改新一轮状态（`abortedRunDoesNotClobberNewTurn`）；切回旧会话不重复落库（`newConversationDuringSearchAbortsIt`）；后台不重发（同一用例末尾 `setAppActive`）；真失败仍落提示（既有 `failedSearchLeavesNoSnapshot`，Task 1 保留失败分支）。
