# Computer 面板重组 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 把远程会话列表放回抽屉的 Computer 段，把已配对电脑的管理移进设置页。

**Architecture:** 沿用 `RemoteComputerStatusStore` 的打开抽屉时快照模型，把快照补全为全部会话；Computer 段只读这份快照并按当前电脑展示，点会话直接进入 `RemoteSessionView`，连接在会话页内发起。电脑的增删与当前选择归 `ChatView` 管理，设置页通过回调和值展示。

**Tech Stack:** iOS 26、SwiftUI、Observation、Swift Testing、XCTest UI。

**Spec:** `docs/superpowers/specs/2026-12-06-computer-panel-reorg-design.md`

## Global Constraints

- iOS 26.0，SwiftUI，中文文案沿用现有风格。
- 不修改 `FeralSchema` / SwiftData；远程数据只存在内存与现有文件缓存。
- 不在抽屉里建立常驻 SSE；只在打开抽屉或切到 Computer 段时刷新快照。
- 远程会话不进入本地搜索、置顶、删除。
- 抽屉宽度与现有 SlideMenu 行为不变。
- 保留工作区里已有的抽屉 toolbar 改动（顶部 Chat/Computer 分段、去掉新会话按钮）。

## Review Focus

- 没有任何已配对电脑时，Computer 段必须给出能到设置的入口，而不是空白。
- 当前电脑离线时，列表显示离线与重试，不能显示成「还没有会话」。
- 移除当前电脑后，选择必须回退到剩余第一台；全部移除后切换器消失。
- 多台电脑切换时必须刷新为所选电脑的会话，不能残留上一台的列表。
- 设置页添加电脑成功后，抽屉 Computer 段应立即可切换到新电脑。

---

### Task 1: 状态快照包含全部会话

**Files:**
- Modify: `Feral/Core/Remote/RemoteComputerStatusStore.swift`
- Test: `FeralTests/RemoteComputerStatusStoreTests.swift`

**Interfaces:**
- Produces: `RemoteComputerStatusStore.Status.sessions: [RemoteSession]`，与 `runningSessions` 并存。

- [ ] **Step 1: 写失败断言**

在 `refreshesEachComputerIndependently` 里加：
```swift
#expect(store.statuses[online.id]?.sessions.map(\.id) == ["a"])
#expect(store.statuses[offline.id]?.sessions.isEmpty == true)
```

- [ ] **Step 2: 跑测试确认失败**

Run: `make generate && xcodebuild test -project Feral.xcodeproj -scheme Feral -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath .build/DerivedData -only-testing:FeralTests/RemoteComputerStatusStoreTests`
Expected: 编译失败，`Status` 没有 `sessions`。

- [ ] **Step 3: 给 Status 加 sessions 并在 refresh 里填入**

`Status` 增加 `var sessions: [RemoteSession]`；在线分支传 `sessions: sessions`，离线分支传 `sessions: []`。

- [ ] **Step 4: 跑测试确认通过**

Run: 同 Step 2。
Expected: PASS。

- [ ] **Step 5: 提交**

```bash
git add Feral/Core/Remote/RemoteComputerStatusStore.swift FeralTests/RemoteComputerStatusStoreTests.swift
git commit -m "feat: include all remote sessions in sidebar status snapshot"
```

---

### Task 2: Computer 面板（切换器 + 会话分组）

**Files:**
- Create: `Feral/Features/Remote/RemoteComputerPanel.swift`
- Modify: `Feral/Features/Remote/RemoteSessionListView.swift`（`RemoteSessionRow` 去掉 `private`）

**Interfaces:**
- Consumes: `RemoteComputerStatusStore.Status.sessions`
- Produces:
```swift
struct RemoteComputerPanel: View {
    let computers: [RemoteServer]
    let statuses: [String: RemoteComputerStatusStore.Status]
    let currentComputerID: String?
    let onSelectComputer: (RemoteServer) -> Void
    let onOpenSession: (RemoteServer, String) -> Void
    let onManageComputers: () -> Void
    let onRefresh: () -> Void
}
```

- [ ] **Step 1: 让会话行可复用**

把 `RemoteSessionListView.swift` 里的 `private struct RemoteSessionRow` 改成 `struct RemoteSessionRow`。

- [ ] **Step 2: 新建面板**

`RemoteComputerPanel` 的 body 用 `@ViewBuilder` 产出多个 `Section`：

- `computers.isEmpty`：`ContentUnavailableView("还没有配对电脑", systemImage: "desktopcomputer", description: Text("到设置里添加一台电脑。"))`，下面一个 `Button("去设置添加电脑", action: onManageComputers)`。
- 否则先给一个 `Section` 放切换器行，`Menu` 列出所有电脑（当前项用 `Label(name, systemImage: "checkmark")`），末尾 `Button("管理电脑…", systemImage: "gearshape")`。
- 有当前电脑但还没有状态：`HStack { ProgressView(); Text("正在读取会话…") }`。
- 离线：`Label("这台电脑当前离线", systemImage: "wifi.slash")` + `Button("重试", action: onRefresh)`。
- 在线且无会话：`ContentUnavailableView("这台电脑还没有会话", systemImage: "desktopcomputer", description: Text("在电脑上开一个会话，它会出现在这里。"))`。
- 在线有会话：按 `updatedAt` 倒序分组「今天 / 昨天 / 更早」，每组一个 `Section`，行用 `Button { onOpenSession(server, session.id) } label: { RemoteSessionRow(...) }`。

`RemoteSessionRow` 参数：
```swift
RemoteSessionRow(
    session: session,
    isWorking: status.runningSessions.contains { $0.id == session.id },
    hasAttention: false,
    isPinned: false,
    isMuted: false
)
```

切换器状态文案：在线绿色 `在线 · 正在运行 N 个会话`（N 为 0 时只写在线），离线灰色 `离线`，无状态 `正在连接…`。

- [ ] **Step 3: 编译**

Run: `make build`
Expected: 编译通过（面板尚未接入，可能有未使用告警）。

- [ ] **Step 4: 提交**

```bash
git add Feral/Features/Remote/RemoteComputerPanel.swift Feral/Features/Remote/RemoteSessionListView.swift
git commit -m "feat: add computer session panel for drawer"
```

---

### Task 3: 设置页的电脑分组

**Files:**
- Create: `Feral/Features/Remote/RemoteComputersSettingsSection.swift`
- Modify: `Feral/Features/Chat/SettingSheet.swift`

**Interfaces:**
- Produces:
```swift
struct RemoteComputersSettingsSection: View {
    let computers: [RemoteServer]
    let statuses: [String: RemoteComputerStatusStore.Status]
    let currentComputerID: String?
    let onSelect: (RemoteServer) -> Void
    let onRemove: (RemoteServer) -> Void
    let onAdd: () -> Void
}
```
- `SettingSheet` 新增同名参数 `computers/computerStatuses/currentComputerID/onSelectComputer/onRemoveComputer/onAddComputer/onRefreshComputers`。

- [ ] **Step 1: 新建设置分组**

`Section("电脑")`：

- 每台电脑一行：`desktopcomputer` 图标、名称、host 副标题（`URL(string: server.url)?.host` 兜底原地址）、状态「在线 / 离线」；当前电脑右侧蓝色勾选。
- 行主体是 `Button { onSelect(server) }`；右侧 `Menu` 放 `Button("移除电脑", role: .destructive)`，所有电脑（含当前电脑）都先弹确认再移除。
- 「添加电脑」行：`Label("添加电脑", systemImage: "plus")`，`.accessibilityIdentifier("remote.addComputer")`。
- footer：`Text("切换、移除或添加电脑。会话在 Computer 面板里查看。")`。

- [ ] **Step 2: 接进 SettingSheet**

在 `Form` 最前面放 `RemoteComputersSettingsSection(...)`。新增：
```swift
@State private var isShowingPairing = false
```
`.sheet(isPresented: $isShowingPairing) { RemotePairingView { server in onAddComputer(server); isShowingPairing = false } }`
`.onAppear { onRefreshComputers() }`

Init 增加对应参数并赋值。

- [ ] **Step 3: 编译**

Run: `make build`
Expected: 编译通过。

- [ ] **Step 4: 提交**

```bash
git add Feral/Features/Remote/RemoteComputersSettingsSection.swift Feral/Features/Chat/SettingSheet.swift
git commit -m "feat: manage paired computers from settings"
```

---

### Task 4: 接线 ChatView 与抽屉

**Files:**
- Modify: `Feral/Features/Chat/ChatView.swift`
- Modify: `Feral/Features/Chat/ConversationListDrawer.swift`
- Delete: `Feral/Features/Remote/RemoteComputerSection.swift`

**Interfaces:**
- Consumes: `RemoteComputerPanel`、`RemoteComputersSettingsSection`、`Status.sessions`。

- [ ] **Step 1: ChatView 管当前电脑**

- 加 `private static let currentComputerKey = "feral.remote.currentComputerID"`。
- 加 `@State private var currentComputerID: String? = UserDefaults.standard.string(forKey: ChatView.currentComputerKey)`。
- 计算属性 `currentComputer`：按 id 找，找不到回退 `computers.first`。
- `loadComputers()` 末尾 `reconcileCurrentComputer()`：id 不在列表里就改成 `computers.first?.id` 并写入 `UserDefaults`。
- `selectComputer(_:)`：写 id、写 UserDefaults、刷新状态。
- `addComputer(_:)`：`loadComputers()`、`selectComputer(server)`。
- `refreshComputerStatuses()`：包一层现有 `computerStatuses.refresh(servers: computers)`。
- `openSettings()`：`isShowingSettings = true`，并刷新状态。

- [ ] **Step 2: 抽屉回调收窄**

`ConversationListDrawer` 删除 `onOpenComputer`、`onAddComputer`、`onRemoveComputer`，新增：
```swift
var currentComputerID: String? = nil
var onSelectComputer: (RemoteServer) -> Void = { _ in }
var onManageComputers: () -> Void = {}
```
Computer 分支改为：
```swift
RemoteComputerPanel(
    computers: computers,
    statuses: computerStatuses,
    currentComputerID: currentComputerID,
    onSelectComputer: onSelectComputer,
    onOpenSession: onOpenComputerSession,
    onManageComputers: onManageComputers,
    onRefresh: onComputerSectionAppeared
)
```

- [ ] **Step 3: ChatView 接新回调并移走配对入口**

- 抽屉调用改传新参数；`onShowSettings` 与 `onManageComputers` 都指向 `openSettings`。
- SettingSheet 调用传电脑参数与回调。
- 删除 `isShowingPairing` 状态和对应 `fullScreenCover`；配对只从设置进入。
- 删除 `Feral/Features/Remote/RemoteComputerSection.swift`。

- [ ] **Step 4: 编译**

Run: `make build`
Expected: 编译通过。

- [ ] **Step 5: 提交**

```bash
git add Feral/Features/Chat/ChatView.swift Feral/Features/Chat/ConversationListDrawer.swift
git rm Feral/Features/Remote/RemoteComputerSection.swift
git commit -m "refactor: move computer sessions into drawer and computer list into settings"
```

---

### Task 5: UI 测试与验证

**Files:**
- Modify: `FeralUITests/RemoteMonitorUITests.swift`

- [ ] **Step 1: 更新 UI 测试**

把 `testSidebarShowsComputersSection` 改成：
```swift
func testComputersMoveToSettings() {
    let app = XCUIApplication()
    app.launch()

    app.buttons["历史会话"].tap()
    app.segmentedControls["conversationDrawer.sectionPicker"].buttons["Computer"].tap()
    XCTAssertFalse(app.buttons["remote.addComputer"].exists)

    app.buttons["设置"].tap()
    XCTAssertTrue(app.buttons["remote.addComputer"].waitForExistence(timeout: 3))
}
```

- [ ] **Step 2: 跑相关单元测试**

Run: `make generate && xcodebuild test -project Feral.xcodeproj -scheme Feral -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath .build/DerivedData -only-testing:FeralTests/RemoteComputerStatusStoreTests`
Expected: PASS。

- [ ] **Step 3: 跑构建**

Run: `make build`
Expected: 成功。

- [ ] **Step 4: 跑 UI 测试（可选，确认环境允许时）**

Run: `xcodebuild test -project Feral.xcodeproj -scheme Feral -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath .build/DerivedData -only-testing:FeralUITests/RemoteMonitorUITests`
Expected: PASS。

- [ ] **Step 5: 提交**

```bash
git add FeralUITests/RemoteMonitorUITests.swift
git commit -m "test: verify computers moved from drawer to settings"
```
