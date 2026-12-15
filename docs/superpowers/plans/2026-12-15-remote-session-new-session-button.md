# Computer 会话详情页新建会话按钮 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在 Computer 会话详情页 `RemoteSessionView` 顶栏加「新会话」按钮，点击弹出项目列表，选项目后原地切到新创建的远程会话。

**Architecture:** `RemoteSessionView` 只负责按钮、项目选择 sheet 和创建完成回调；`ComputerRootView` 用纯函数 `RemoteSessionPath.replacingCurrent` 原地替换 `path` 栈顶。项目排序与选择弹窗内容状态抽成可测纯逻辑，弹窗 `RemoteProjectPickerSheet` 负责刷新、创建与错误提示。

**Tech Stack:** iOS 26、SwiftUI、Observation、Swift Testing、Xcode 27 / iOS 模拟器。

**Spec:** `docs/superpowers/specs/2026-12-15-remote-session-new-session-button-design.md`

## Global Constraints

- 按钮图标固定 `square.and.pencil`，无障碍标签「新会话」，UI 标识 `remote.newSession`；放在顶栏右侧 `…` 左侧，未连接时禁用。
- 项目选择使用 sheet，标题「新建会话」；每行显示项目名和目录，置顶项目在前，UI 标识 `remote.newSession.project.<project.id>`。
- 创建复用 `RemoteMonitorStore.createSession(directory:)`；创建中该行显示进度并禁用所有行；失败弹窗留在 sheet 内，标题「新建会话失败」，按钮「好」。
- 成功后关闭 sheet 并原地替换 `ComputerRootView.path` 中当前会话；返回一次回到 Computer 列表。
- 不改 Remote API、`RemoteMonitorStore` 连接生命周期和 Computer 列表页。
- 沿用现有中文注释与 UI 文案，不新增第三方依赖。

## Review Focus

- 项目刷新失败且没有缓存项目：应显示失败和「重试」，不能误显示「这台电脑还没有项目」。由 Task 2 的 `RemoteProjectPickerContent` 失败态测试钉住。
- 选中项目后创建失败：不能插入假会话或切换当前会话，sheet 保持并显示服务器错误；由 Task 2 的 Store 创建失败测试钉住。
- 原地替换时路径里找不到当前会话 id：应追加新会话，不能丢掉创建结果；由 Task 1 的 `RemoteSessionPath` 回退测试钉住。
- 存在已置顶或已失效的置顶项目 id：项目排序要稳定、不丢项目；由 Task 1 的 `RemoteProjectOrdering` 测试钉住。
- 窄屏顶栏多一个新按钮：模型药丸仍需保底可读、不能挤出右侧按钮；由 Task 1 的布局测试钉住。

---

### Task 1: 纯逻辑与工具栏宽度

**Files:**
- Create: `Feral/Core/Remote/RemoteProjectOrdering.swift`
- Create: `Feral/Core/Remote/RemoteSessionPath.swift`
- Modify: `Feral/Features/Remote/RemoteSessionView.swift:736-753`（只改 `RemoteToolbarLayout`）
- Test: `FeralTests/RemoteProjectOrderingTests.swift`
- Test: `FeralTests/RemoteSessionPathTests.swift`
- Test: `FeralTests/RemoteToolbarLayoutTests.swift`

**Interfaces:**
- Consumes: `RemoteProject`、`RemoteSession`。
- Produces:
  - `enum RemoteProjectOrdering { static func ordered(projects: [RemoteProject], pinned: Set<String>) -> [RemoteProject] }`
  - `enum RemoteSessionPath { static func replacingCurrent(in path: [RemoteSession], currentID: String, with session: RemoteSession) -> [RemoteSession] }`
  - `RemoteToolbarLayout.chromeWidth == 279`；`modelButtonMaxWidth(containerWidth:)` 按新常量返回。

- [ ] **Step 1: 写失败的纯逻辑和布局测试**

创建 `FeralTests/RemoteProjectOrderingTests.swift`：

```swift
import Foundation
import Testing

@testable import Feral

@Suite("项目选择列表排序")
struct RemoteProjectOrderingTests {
    @Test("置顶项目排最前，并保持各自原有顺序")
    func pinnedProjectsComeFirst() {
        let projects = [
            project("p1"), project("p2"), project("p3"), project("p4"),
        ]

        let ordered = RemoteProjectOrdering.ordered(
            projects: projects, pinned: ["p3", "p1", "stale"]
        )

        #expect(ordered.map(\.id) == ["p1", "p3", "p2", "p4"])
    }

    @Test("没有置顶时保持服务器返回顺序")
    func preservesServerOrder() {
        let projects = [project("p2"), project("p1")]

        let ordered = RemoteProjectOrdering.ordered(projects: projects, pinned: [])

        #expect(ordered.map(\.id) == ["p2", "p1"])
    }

    private func project(_ id: String) -> RemoteProject {
        RemoteProject(id: id, name: id, directory: "/work/\(id)")
    }
}
```

创建 `FeralTests/RemoteSessionPathTests.swift`：

```swift
import Foundation
import Testing

@testable import Feral

@Suite("远程会话路径替换")
struct RemoteSessionPathTests {
    @Test("把路径里的当前会话原地替换成新会话")
    func replacesCurrent() {
        let path = [session("old"), session("current")]

        let updated = RemoteSessionPath.replacingCurrent(
            in: path, currentID: "current", with: session("new")
        )

        #expect(updated.map(\.id) == ["old", "new"])
    }

    @Test("路径里找不到当前会话时追加新会话")
    func appendsWhenMissing() {
        let path = [session("old")]

        let updated = RemoteSessionPath.replacingCurrent(
            in: path, currentID: "missing", with: session("new")
        )

        #expect(updated.map(\.id) == ["old", "new"])
    }

    private func session(_ id: String) -> RemoteSession {
        RemoteSession(
            id: id,
            projectID: "p1",
            title: id,
            directory: "/work/p1",
            updatedAt: .init(),
            idleMilliseconds: nil,
            viewedMilliseconds: nil,
            model: nil,
            parentID: nil
        )
    }
}
```

更新 `FeralTests/RemoteToolbarLayoutTests.swift` 的宽度预期：

```swift
@Test("模型药丸宽度随容器宽度增长")
func growsWithContainer() {
    #expect(RemoteToolbarLayout.modelButtonMaxWidth(containerWidth: 375) == 120)
    #expect(RemoteToolbarLayout.modelButtonMaxWidth(containerWidth: 393) == 120)
    #expect(RemoteToolbarLayout.modelButtonMaxWidth(containerWidth: 402) == 123)
}

@Test("宽屏封顶，不再挤占右侧按钮的空间")
func capsAtMaximum() {
    #expect(RemoteToolbarLayout.modelButtonMaxWidth(containerWidth: 1024) == 200)
}

@Test("极窄或还没量到宽度时保底可读")
func keepsMinimumWidth() {
    #expect(RemoteToolbarLayout.modelButtonMaxWidth(containerWidth: 320) == 120)
    #expect(RemoteToolbarLayout.modelButtonMaxWidth(containerWidth: 0) == 120)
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
  -only-testing:FeralTests/RemoteProjectOrderingTests \
  -only-testing:FeralTests/RemoteSessionPathTests \
  -only-testing:FeralTests/RemoteToolbarLayoutTests
```

Expected: 编译失败（`RemoteProjectOrdering` / `RemoteSessionPath` 未定义），或布局断言失败。

- [ ] **Step 3: 实现两个纯函数并收紧布局常量**

创建 `Feral/Core/Remote/RemoteProjectOrdering.swift`：

```swift
import Foundation

/// 项目选择弹窗的排序：置顶项目保持原有相对顺序排前，其余保持服务器顺序。
nonisolated enum RemoteProjectOrdering {
    static func ordered(
        projects: [RemoteProject],
        pinned: Set<String>
    ) -> [RemoteProject] {
        projects.enumerated()
            .sorted { lhs, rhs in
                let leftPinned = pinned.contains(lhs.element.id)
                let rightPinned = pinned.contains(rhs.element.id)
                if leftPinned != rightPinned { return leftPinned }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }
}
```

创建 `Feral/Core/Remote/RemoteSessionPath.swift`：

```swift
import Foundation

nonisolated enum RemoteSessionPath {
    /// 原地替换当前会话；找不到时追加，保证新建的会话不丢。
    static func replacingCurrent(
        in path: [RemoteSession],
        currentID: String,
        with session: RemoteSession
    ) -> [RemoteSession] {
        guard let index = path.lastIndex(where: { $0.id == currentID }) else {
            return path + [session]
        }
        var updated = path
        updated[index] = session
        return updated
    }
}
```

在 `Feral/Features/Remote/RemoteSessionView.swift` 把 `RemoteToolbarLayout.chromeWidth` 改为 `279`，注释列出新增的「新会话按钮」。

- [ ] **Step 4: 跑测试确认通过**

Run：重复 Step 2 的命令。
Expected: 三个测试套件全部通过。

- [ ] **Step 5: Commit**

```bash
git add Feral/Core/Remote/RemoteProjectOrdering.swift \
  Feral/Core/Remote/RemoteSessionPath.swift \
  Feral/Features/Remote/RemoteSessionView.swift \
  FeralTests/RemoteProjectOrderingTests.swift \
  FeralTests/RemoteSessionPathTests.swift \
  FeralTests/RemoteToolbarLayoutTests.swift
git commit -m "feat(remote): add project ordering and session path helpers"
```

---

### Task 2: 项目选择弹窗与 Store 错误清理

**Files:**
- Create: `Feral/Features/Remote/RemoteProjectPickerSheet.swift`
- Modify: `Feral/Core/Remote/RemoteMonitorStore.swift:320-324`
- Test: `FeralTests/RemoteSessionManagementTests.swift`
- Test: `FeralTests/RemoteProjectPickerContentTests.swift`

**Interfaces:**
- Consumes: `RemoteMonitorStore.projects`、`pinnedProjectIDs`、`isProjectPinned(_:)`、`phase`、`loadProjects()`、`createSession(directory:)`、`sessionActionError`、`RemoteProjectOrdering.ordered(projects:pinned:)`、`CloseButton`。
- Produces:
  - `enum RemoteProjectPickerContent: Equatable { case loading; case list([RemoteProject]); case empty; case failed(String); static func state(projects: [RemoteProject], isRefreshing: Bool, error: String?) -> RemoteProjectPickerContent }`
  - `struct RemoteProjectPickerSheet: View { let store: RemoteMonitorStore; let onCreated: (RemoteSession) -> Void }`
  - `RemoteMonitorStore.loadProjects()` 成功时清空 `sessionActionError`。

- [ ] **Step 1: 写失败的状态与 Store 测试**

创建 `FeralTests/RemoteProjectPickerContentTests.swift`：

```swift
import Foundation
import Testing

@testable import Feral

@Suite("项目选择弹窗内容状态")
struct RemoteProjectPickerContentTests {
    private let project = RemoteProject(id: "p1", name: "Feral", directory: "/work/feral")

    @Test("有项目时优先展示列表，即使正在刷新")
    func listWinsWhileRefreshing() {
        let state = RemoteProjectPickerContent.state(
            projects: [project], isRefreshing: true, error: nil
        )
        #expect(state == .list([project]))
    }

    @Test("空列表刷新中显示加载")
    func loadingWhenEmptyAndRefreshing() {
        let state = RemoteProjectPickerContent.state(
            projects: [], isRefreshing: true, error: nil
        )
        #expect(state == .loading)
    }

    @Test("空列表刷新失败显示错误与重试")
    func failedWhenEmptyAndError() {
        let state = RemoteProjectPickerContent.state(
            projects: [], isRefreshing: false, error: "读不到项目"
        )
        #expect(state == .failed("读不到项目"))
    }

    @Test("空列表刷新成功且没有错误显示空态")
    func emptyWhenLoadedNothing() {
        let state = RemoteProjectPickerContent.state(
            projects: [], isRefreshing: false, error: nil
        )
        #expect(state == .empty)
    }
}
```

在 `FeralTests/RemoteSessionManagementTests.swift` 的 `RemoteSessionManagementStoreTests` 里新增：

```swift
@Test("项目加载成功会清掉之前的操作错误")
func loadProjectsClearsStaleError() async {
    let api = FakeRemoteAPI()
    api.createSessionHandler = { _, _ in throw RemoteError("新建失败") }
    api.projectsHandler = { _ in [RemoteProject(id: "p1", name: "Feral", directory: "/a")] }
    let store = await store(api)
    _ = await store.createSession(directory: "/a")
    #expect(store.sessionActionError == "新建失败")

    await store.loadProjects()

    #expect(store.projects.map(\.id) == ["p1"])
    #expect(store.sessionActionError == nil)
}

@Test("项目加载失败保留错误提示")
func loadProjectsFailureSetsError() async {
    let api = FakeRemoteAPI()
    api.projectsHandler = { _ in throw RemoteError("读不到项目") }
    let store = await store(api)

    await store.loadProjects()

    #expect(store.sessionActionError == "读不到项目")
}

@Test("新建失败不插入会话并保留错误")
func createFailureKeepsSessionList() async {
    let api = FakeRemoteAPI()
    api.createSessionHandler = { _, _ in throw RemoteError("目录不存在") }
    let store = await store(api)

    let created = await store.createSession(directory: "/bad")

    #expect(created == nil)
    #expect(store.sessions.map(\.id) == ["s1"])
    #expect(store.sessionActionError == "目录不存在")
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
  -only-testing:FeralTests/RemoteProjectPickerContentTests \
  -only-testing:FeralTests/RemoteSessionManagementStoreTests
```

Expected: `RemoteProjectPickerContent` 未定义；`loadProjectsClearsStaleError` 因旧错误未清空失败。

- [ ] **Step 3: 实现内容状态、弹窗与 Store 清错**

在 `Feral/Features/Remote/RemoteProjectPickerSheet.swift` 顶部定义：

```swift
enum RemoteProjectPickerContent: Equatable {
    case loading
    case list([RemoteProject])
    case empty
    case failed(String)

    static func state(
        projects: [RemoteProject],
        isRefreshing: Bool,
        error: String?
    ) -> RemoteProjectPickerContent {
        if !projects.isEmpty { return .list(projects) }
        if isRefreshing { return .loading }
        if let error { return .failed(error) }
        return .empty
    }
}
```

同文件实现 `struct RemoteProjectPickerSheet: View`，持有：
- `let store: RemoteMonitorStore`
- `let onCreated: (RemoteSession) -> Void`
- `@Environment(\.dismiss) private var dismiss`
- `@State private var isRefreshing = true`
- `@State private var creatingProjectID: String?`
- `@State private var errorMessage: String?`

行为要求：
- `orderedProjects` 用 `RemoteProjectOrdering.ordered(projects: store.projects, pinned: store.pinnedProjectIDs)`。
- `body` 是 `NavigationStack`，标题「新建会话」，`.inline`，左上取消按钮 `CloseButton { dismiss() }`；`.task { await refresh() }`。
- `refresh()`：仅当 `store.phase == .connected` 才 `await store.loadProjects()`；结束（含未连接）后 `isRefreshing = false`。
- 内容用 `RemoteProjectPickerContent.state(projects: orderedProjects, isRefreshing: isRefreshing, error: store.sessionActionError)` 分支：
  - `.loading`：`ProgressView("加载项目…")`；
  - `.failed(let message)`：`ContentUnavailableView`，标题「没有读到项目」，描述 message，「重试」按钮重新 `refresh()`；
  - `.empty`：`ContentUnavailableView`，标题「这台电脑还没有项目」，描述「先在电脑上打开一个项目，再回来新建会话。」；
  - `.list(let projects)`：`List(projects)`，每行是 Button，`buttonStyle(.plain)`，`.disabled(creatingProjectID != nil || store.phase != .connected)`，`.accessibilityIdentifier("remote.newSession.project.\(project.id)")`。行内左边文件夹图标；文字为 `project.displayName`（置顶时旁边 `pin.fill` 小图标）和 `project.directory`（caption、secondary、单行）；末尾在 `creatingProjectID == project.id` 时显示小号 `ProgressView`。
- `create(in project:)`：`guard creatingProjectID == nil, store.phase == .connected`；设 `creatingProjectID = project.id`、`errorMessage = nil`，`_Concurrency.Task` 调 `await store.createSession(directory: project.directory)`，回主线程清 `creatingProjectID`；成功调 `onCreated(created)`，失败设 `errorMessage = store.sessionActionError ?? "操作失败。"`。
- `.alert("新建会话失败", isPresented: errorPresented)`：按钮「好」取消，`message: { Text(errorMessage ?? "") }`。

在 `RemoteMonitorStore.loadProjects()` 的 `do` 分支里，`projects = ...` 后补 `sessionActionError = nil`。

- [ ] **Step 4: 跑测试确认通过**

Run：重复 Step 2 的命令。
Expected: 两个套件全部通过；编译通过。

- [ ] **Step 5: Commit**

```bash
git add Feral/Features/Remote/RemoteProjectPickerSheet.swift \
  Feral/Core/Remote/RemoteMonitorStore.swift \
  FeralTests/RemoteProjectPickerContentTests.swift \
  FeralTests/RemoteSessionManagementTests.swift
git commit -m "feat(remote): add project picker sheet for new sessions"
```

---

### Task 3: 详情页按钮、sheet 挂载与原地替换导航

**Files:**
- Modify: `Feral/Features/Remote/RemoteSessionView.swift`
- Modify: `Feral/Features/Remote/ComputerRootView.swift`

**Interfaces:**
- Consumes: `RemoteProjectPickerSheet(store:onCreated:)`、`RemoteSessionPath.replacingCurrent(in:currentID:with:)`。
- Produces:
  - `RemoteSessionView.onSessionCreated: (RemoteSession) -> Void`（默认空闭包，兼容现有调用方）。
  - `RemoteSessionView` 按钮标识 `remote.newSession`；sheet 选择项目创建成功后调 `onSessionCreated`。
  - `ComputerRootView` 在 `navigationDestination` 里原地替换 `path` 中当前会话为新会话。

- [ ] **Step 1: 给 `RemoteSessionView` 接按钮和弹窗**

属性区新增：

```swift
var onSessionCreated: (RemoteSession) -> Void = { _ in }
@State private var isShowingNewSession = false
```

在 `remoteToolbar` 中，`connectionStatusButton` 的 `ToolbarItem` 之后、`moreMenu` 的 `ToolbarItem` 之前加：

```swift
ToolbarItem(placement: .topBarTrailing) {
    Button {
        isShowingNewSession = true
    } label: {
        Image(systemName: "square.and.pencil")
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(.primary)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(store.phase != .connected)
    .accessibilityLabel("新会话")
    .accessibilityIdentifier("remote.newSession")
}
```

在现有请求 sheet / fileImporter 附近加：

```swift
.sheet(isPresented: $isShowingNewSession) {
    RemoteProjectPickerSheet(store: store) { created in
        isShowingNewSession = false
        onSessionCreated(created)
    }
}
```

- [ ] **Step 2: 处理原地替换后的会话切换与状态清理**

把 `RemoteSessionView` 的 `.task { ... }` 改为 `.task(id: session.id) { ... }`，保留原任务体（`voice.onTranscript`、连接、`select(session.id)`、`loadControlCatalog`、`loadMentionFiles` 等）。

新增：

```swift
private func resetForSessionChange() {
    uploadTasks.values.forEach { $0.cancel() }
    uploadTasks.removeAll()
    draft = ""
    attachments = []
    remoteFiles = []
    previewFile = nil
    previewText = nil
    quickLookURL = nil
    previewTemp.cleanup()
    isShowingModelPicker = false
    isShowingNewSession = false
    isRetrying = false
    voice.cancel()
    speaker.stop()
}
```

把现有 `.onChange(of: session.id) { _, _ in speaker.stop() }` 改为调用 `resetForSessionChange()`。

- [ ] **Step 3: 在 `ComputerRootView` 原地替换当前路由**

把 `navigationDestination` 里的构造改为：

```swift
RemoteSessionView(
    store: store,
    session: session,
    onSessionCreated: { created in
        path = RemoteSessionPath.replacingCurrent(
            in: path, currentID: session.id, with: created
        )
    }
)
```

- [ ] **Step 4: 编译并跑相关测试**

Run:

```bash
make generate
xcodebuild test \
  -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/RemoteToolbarLayoutTests \
  -only-testing:FeralTests/RemoteProjectOrderingTests \
  -only-testing:FeralTests/RemoteSessionPathTests \
  -only-testing:FeralTests/RemoteProjectPickerContentTests \
  -only-testing:FeralTests/RemoteSessionManagementTests \
  -only-testing:FeralTests/RemoteNavigationLifecycleTests
make build
```

Expected: 全部测试通过，`BUILD SUCCEEDED`。

- [ ] **Step 5: 手工验证交互**

在模拟器/真机打开一台已连接电脑的会话详情页：
1. 顶栏出现新会话图标且位于 `…` 左侧；
2. 点击后弹出项目列表，置顶项目在前、每行显示名字和目录；
3. 选一个项目，短暂进度后新会话打开，旧会话仍能从 Computer 列表进入；
4. 返回一次直接回 Computer 列表；
5. 断网/未连接时按钮禁用，项目加载失败显示重试。

- [ ] **Step 6: Commit**

```bash
git add Feral/Features/Remote/RemoteSessionView.swift \
  Feral/Features/Remote/ComputerRootView.swift \
  docs/superpowers/specs/2026-12-15-remote-session-new-session-button-design.md \
  docs/superpowers/plans/2026-12-15-remote-session-new-session-button.md
git commit -m "feat(remote): create session from remote session detail"
```
