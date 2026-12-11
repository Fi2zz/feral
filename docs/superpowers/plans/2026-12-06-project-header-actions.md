# 项目分组头操作 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在远程电脑页的每个项目分组标题上直接新建会话、浏览项目文件，并去掉顶部的「新建会话」入口。

**Architecture:** 分组模型带上项目目录；会话列表头拆成「折叠 / 文件夹 / +」三颗独立按钮；文件浏览从「当前选中会话」解耦，改为显式传目录。远程数据仍只在内存里，server 是唯一真相。

**Tech Stack:** SwiftUI、Observation、XCTest/swift-testing、XcodeGen。

**Spec:** `docs/superpowers/specs/2026-12-06-project-header-actions-design.md`

## Global Constraints

- 部署目标 iOS 26，Swift 语言模式 5（`SWIFT_STRICT_CONCURRENCY: minimal`）。
- 不改本地会话、SwiftData schema、`ChatStore`。
- 不改 `RemoteMonitorStore.createSession` 与 `/api/session` 调用。
- 界面文案中文；错误走现有 `sessionActionError` / `controlError`。
- `.xcodeproj` 是生成物：删除源码文件后由 `make build` / `make test` 自动重新生成。
- 测试不新建 `ModelContainer`；本计划不涉及 SwiftData。

## Review Focus

- 项目在 `/api/project` 里找不到（未加载或被删）时，分组目录回退到会话目录，`+` 与文件夹仍指向正确位置。
- 同一项目下会话目录不一致时，以项目目录为准，而不是某条会话的目录。
- 没有选中会话时也能列目录、预览文件（文件浏览不再依赖 selectedSession）。
- 目录读取失败时保留上一份 listing，只把错误写进 `controlError`。

---

### Task 1: 分组带上项目目录

**Files:**
- Modify: `Feral/Core/Remote/RemoteSessionGrouping.swift`
- Test: `FeralTests/RemoteSessionGroupingTests.swift`

**Interfaces:**
- Consumes: 无
- Produces: `RemoteSessionProjectGroup.directory: String`；`RemoteSessionGrouping.groups(sessions:projects:)` 返回值带目录。

- [ ] **Step 1: 写失败测试**

在 `RemoteSessionGroupingTests.groupsByProjectID` 的断言里加：

```swift
#expect(groups.map(\.directory) == ["/work/feral", "/work/notes"])
```

在 `fallsBackToDirectoryName` 的断言里加：

```swift
#expect(groups.map(\.directory) == ["/work/feral"])
```

再加一个用例：

```swift
@Test("分组目录优先取项目目录")
func prefersProjectDirectory() {
    let groups = RemoteSessionGrouping.groups(
        sessions: [session(id: "a", projectID: "p1", directory: "/work/feral/sub")],
        projects: [project(id: "p1", name: "Feral", directory: "/work/feral")]
    )

    #expect(groups[0].directory == "/work/feral")
}
```

- [ ] **Step 2: 跑测试确认失败**

Run:
```bash
make generate
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/RemoteSessionGroupingTests
```
Expected: 编译失败，`RemoteSessionProjectGroup` 没有 `directory` 成员。

- [ ] **Step 3: 实现**

`RemoteSessionProjectGroup` 增加字段：

```swift
let directory: String
```

`groups(...)` 里改为：

```swift
return order.map { key in
    let project = projects.first { $0.id == key }
    let sessions = buckets[key] ?? []
    return RemoteSessionProjectGroup(
        id: key,
        name: project?.displayName ?? fallbackName(for: sessions),
        directory: project?.directory ?? sessions.first?.directory ?? "",
        sessions: sessions
    )
}
```

- [ ] **Step 4: 跑测试确认通过**

Run: 同 Step 2 的命令。
Expected: PASS，`RemoteSessionGroupingTests` 全部通过。

- [ ] **Step 5: 提交**

```bash
git add Feral/Core/Remote/RemoteSessionGrouping.swift FeralTests/RemoteSessionGroupingTests.swift
git commit -m "feat: carry project directory in remote session groups"
```

---

### Task 2: 项目分组头新建会话，移除顶部入口

**Files:**
- Modify: `Feral/Features/Remote/RemoteSessionListView.swift`
- Delete: `Feral/Features/Remote/RemoteNewSessionView.swift`

**Interfaces:**
- Consumes: `RemoteSessionProjectGroup.directory`（Task 1）、`RemoteMonitorStore.createSession(directory:) -> RemoteSession?`、`onOpenSession: (RemoteSession) -> Void`
- Produces: 无（纯界面）

- [ ] **Step 1: 删除已无入口的新建弹窗**

```bash
rm Feral/Features/Remote/RemoteNewSessionView.swift
```

（`RemoteDirectoryPicker` 也在这个文件里，一并删除。）

- [ ] **Step 2: 改 `RemoteSessionListView`**

删除 `@State private var isNewSession = false`、工具栏里的「新建会话」按钮，以及 `.sheet(isPresented: $isNewSession)` 整段。

新增状态：

```swift
@State private var creatingProjectID: String?
```

分组标题改为「折叠按钮 + `+`」两颗独立按钮（避免嵌套），`+` 只在正常列表显示：

```swift
} header: {
    HStack(spacing: 10) {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                toggle(group.id)
            }
        } label: {
            HStack(spacing: 6) {
                Text(group.name)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: collapsedProjects.contains(group.id)
                      ? "chevron.right"
                      : "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            collapsedProjects.contains(group.id)
                ? "展开 \(group.name)"
                : "折叠 \(group.name)"
        )

        if !store.showsArchived && searchText.isEmpty {
            Button {
                create(in: group)
            } label: {
                if creatingProjectID == group.id {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "plus")
                }
            }
            .buttonStyle(.plain)
            .disabled(store.phase != .connected || creatingProjectID != nil)
            .accessibilityLabel("在 \(group.name) 新建会话")
        }
    }
    .textCase(nil)
}
```

新增方法：

```swift
private func create(in group: RemoteSessionProjectGroup) {
    guard creatingProjectID == nil,
          store.phase == .connected,
          !group.directory.isEmpty
    else { return }
    creatingProjectID = group.id
    _Concurrency.Task {
        let created = await store.createSession(directory: group.directory)
        await MainActor.run {
            creatingProjectID = nil
            if let created { onOpenSession(created) }
        }
    }
}
```

空态文案改为（去掉「或点右上角新建」）：

```swift
return store.phase == .connected
    ? "在电脑上开一个会话。"
    : "检查电脑上的 OpenCode 是否还在运行。"
```

- [ ] **Step 3: 编译确认**

Run:
```bash
make build
```
Expected: BUILD SUCCEEDED（工程自动重新生成，不再包含 `RemoteNewSessionView.swift`）。

- [ ] **Step 4: 提交**

```bash
git add Feral/Features/Remote/RemoteSessionListView.swift Feral/Features/Remote/RemoteNewSessionView.swift
git commit -m "feat: create remote sessions from project headers"
```

---

### Task 3: 文件浏览按目录解耦，项目头加入文件夹入口

**Files:**
- Modify: `Feral/Core/Remote/RemoteMonitorStore.swift`
- Modify: `Feral/Features/Remote/RemoteFilesView.swift`
- Modify: `Feral/Features/Remote/RemoteControlView.swift`
- Modify: `Feral/Features/Remote/RemoteSessionListView.swift`
- Test: `FeralTests/RemoteMonitorStoreTests.swift`

**Interfaces:**
- Consumes: `RemoteSessionProjectGroup.directory`（Task 1）
- Produces:
  - `RemoteMonitorStore.browseFiles(directory: String, path: String? = nil) async`
  - `RemoteMonitorStore.openFile(directory: String, path: String) async`
  - `RemoteFilesView(store: RemoteMonitorStore, directory: String, path: String? = nil)`

- [ ] **Step 1: 写失败测试**

在 `RemoteMonitorStoreTests` 里加：

```swift
@Test("没有选中会话时也能按目录浏览和读文件")
func browsesFilesWithoutSelectedSession() async {
    let api = FakeRemoteAPI()
    api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
    api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
    var listedPath: String?
    var readDirectory: String?
    api.listDirectoryHandler = { _, path in
        listedPath = path
        return RemoteFileListing(directory: path ?? "/", entries: [])
    }
    api.readFileHandler = { _, directory, path in
        readDirectory = directory
        return "content of \(path)"
    }
    let store = makeStore(api)
    await store.connect()
    #expect(store.selectedSessionID == nil)

    await store.browseFiles(directory: "/work/feral")
    #expect(listedPath == "/work/feral")
    #expect(store.fileListing?.directory == "/work/feral")

    await store.openFile(directory: "/work/feral", path: "/work/feral/a.swift")
    #expect(readDirectory == "/work/feral")
    #expect(store.filePreview == "content of /work/feral/a.swift")
}

@Test("目录读取失败时保留上一份 listing 并报错")
func browseFailureKeepsLastListing() async {
    let api = FakeRemoteAPI()
    api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
    api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
    var fail = false
    api.listDirectoryHandler = { _, path in
        if fail { throw RemoteError("读目录失败") }
        return RemoteFileListing(directory: path ?? "/", entries: [])
    }
    let store = makeStore(api)
    await store.connect()

    await store.browseFiles(directory: "/work")
    fail = true
    await store.browseFiles(directory: "/work")

    #expect(store.fileListing?.directory == "/work")
    #expect(store.controlError == "读目录失败")
}
```

- [ ] **Step 2: 跑测试确认失败**

Run:
```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/RemoteMonitorStoreTests
```
Expected: 编译失败，没有 `browseFiles(directory:)` / `openFile(directory:path:)`。

- [ ] **Step 3: 改 store**

`browseFiles` / `openFile` 去掉 `selectedSession` 依赖，目录显式传入：

```swift
func browseFiles(directory: String, path: String? = nil) async {
    do {
        fileListing = try await api.listDirectory(
            server: server, path: path ?? directory
        )
        filePreview = nil
        controlError = nil
    } catch {
        controlError = Self.message(error)
    }
}

func openFile(directory: String, path: String) async {
    do {
        filePreview = try await api.readFile(
            server: server, directory: directory, path: path
        )
        controlError = nil
    } catch {
        controlError = Self.message(error)
    }
}
```

- [ ] **Step 4: 跑测试确认通过**

Run: 同 Step 2 的命令。
Expected: PASS。

- [ ] **Step 5: 改文件浏览视图与入口**

`RemoteFilesView` 增加根目录，并在子目录导航时传递：

```swift
struct RemoteFilesView: View {
    let store: RemoteMonitorStore
    let directory: String
    var path: String? = nil
    // ...
}
```

- 子目录：`RemoteFilesView(store: store, directory: directory, path: entry.path)`
- 预览：`await store.openFile(directory: directory, path: entry.path)`
- 加载/刷新：`await store.browseFiles(directory: directory, path: path)`

`RemoteControlView` 的「文件浏览」改为仅在选中会话时可用：

```swift
if let directory = store.selectedSession?.directory {
    NavigationLink {
        RemoteFilesView(store: store, directory: directory)
    } label: {
        Label("文件浏览", systemImage: "folder")
    }
} else {
    Text("先打开一个会话，再浏览文件。")
        .font(.callout)
        .foregroundStyle(.secondary)
}
```

`RemoteSessionListView` 增加文件夹按钮与 sheet：

```swift
@State private var browsingFiles: ProjectFiles?

private struct ProjectFiles: Identifiable {
    let id: String
    let directory: String
}
```

在分组头的 `+` 左边：

```swift
Button {
    browsingFiles = ProjectFiles(id: group.id, directory: group.directory)
} label: {
    Image(systemName: "folder")
}
.buttonStyle(.plain)
.disabled(store.phase != .connected)
.accessibilityLabel("浏览 \(group.name) 的文件")
```

在列表上挂：

```swift
.sheet(item: $browsingFiles) { target in
    NavigationStack {
        RemoteFilesView(store: store, directory: target.directory)
    }
}
```

- [ ] **Step 6: 编译确认**

Run:
```bash
make build
```
Expected: BUILD SUCCEEDED。

- [ ] **Step 7: 提交**

```bash
git add Feral/Core/Remote/RemoteMonitorStore.swift Feral/Features/Remote/RemoteFilesView.swift \
  Feral/Features/Remote/RemoteControlView.swift Feral/Features/Remote/RemoteSessionListView.swift \
  FeralTests/RemoteMonitorStoreTests.swift
git commit -m "feat: browse project files from remote project headers"
```

---

### Task 4: 全量验证与文档

- [ ] **Step 1: 跑全量测试**

Run:
```bash
make test
```
Expected: 没有 `error:` / `✘`，测试进程正常结束。

- [ ] **Step 2: 提交设计与计划文档**

```bash
git add docs/superpowers/specs/2026-12-06-project-header-actions-design.md \
  docs/superpowers/plans/2026-12-06-project-header-actions.md
git commit -m "docs: project header actions design and plan"
```
