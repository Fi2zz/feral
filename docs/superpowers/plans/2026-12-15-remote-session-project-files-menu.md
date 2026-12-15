# Computer 会话详情页菜单查看项目文件 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在 Computer 会话详情页右上角 `…` 菜单增加「查看项目文件」，以 sheet 打开当前会话目录的远程文件树。

**Architecture:** 复用现有 `RemoteFileTreeView(mode: .browse)`，在 `RemoteSessionView` 新增一个 sheet 状态和菜单按钮；不改 store 与远程 API。

**Tech Stack:** SwiftUI（iOS）、Swift Testing、XcodeGen / xcodebuild。

**Spec:** `docs/superpowers/specs/2026-12-15-remote-session-project-files-menu-design.md`

## Global Constraints

- 只改 `Feral/Features/Remote/RemoteSessionView.swift` 的 UI 与状态；不改远程 API、`RemoteMonitorStore` 数据模型和连接生命周期。
- 文件树目录使用 `session.directory`，模式 `.browse`。
- 保留 `…` 菜单里现有项目目录信息行。
- 未连接电脑（`store.phase != .connected`）时菜单项禁用。
- 关闭按钮、sheet 样式与 `RemoteSessionListView` 的文件浏览入口一致。

## Review Focus

- 会话目录为空时：菜单项仍禁用或打开后显示空态/错误，不崩溃。
- 连接中/断线时：菜单其余项仍可用，仅「查看项目文件」禁用。
- sheet 打开后切换会话：文件树绑定打开时的 `session.directory`，不串目录。

---

### Task 1: 会话详情页菜单新增「查看项目文件」

**Files:**
- Modify: `Feral/Features/Remote/RemoteSessionView.swift`（状态声明附近、`body` 的 sheet 挂载、`moreMenu`）
- Modify: `docs/superpowers/specs/2026-12-15-remote-session-project-files-menu-design.md`（已存在）
- Create: `docs/superpowers/plans/2026-12-15-remote-session-project-files-menu.md`（本文件）

**Interfaces:**
- Consumes: `RemoteFileTreeView.init(store: RemoteMonitorStore, directory: String, mode: RemoteFileTreeMode, onPick: @escaping (String) -> Void = { _ in })`；`RemoteFileTreeMode.browse`；`RemoteMonitorStore.phase`；`CloseButton { ... }`。
- Produces: 无对外接口；菜单项无障碍标识 `remote.browseProjectFiles`。

- [ ] **Step 1: 在 `RemoteSessionView` 增加 sheet 状态**

在 `@State private var isPickingRemoteFiles = false` 附近添加：

```swift
@State private var isBrowsingProjectFiles = false
```

- [ ] **Step 2: 在 `body` 挂载文件树 sheet**

仿照 `RemoteSessionListView.swift:228-242`，在 `RemoteSessionView.body` 的现有 `.sheet(isPresented: $isPickingRemoteFiles)` 之后添加：

```swift
.sheet(isPresented: $isBrowsingProjectFiles) {
    NavigationStack {
        RemoteFileTreeView(
            store: store, directory: session.directory, mode: .browse
        )
        .presentationDragIndicator(.visible)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                CloseButton { isBrowsingProjectFiles = false }
            }
        }
    }
}
```

- [ ] **Step 3: 在 `moreMenu` 的「会话」分组末尾添加菜单按钮**

在 `moreMenu` 的「会话」`Section` 内、`复制会话 ID` 按钮之后添加：

```swift
Button {
    isBrowsingProjectFiles = true
} label: {
    Label("查看项目文件", systemImage: "folder")
}
.disabled(store.phase != .connected)
.accessibilityIdentifier("remote.browseProjectFiles")
```

- [ ] **Step 4: 编译并运行相关测试**

Run:

```bash
make generate && xcodebuild test \
  -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/RemoteFileTreeTests \
  -only-testing:FeralTests/RemoteFileTreeModelTests \
  -only-testing:FeralTests/RemoteFileTreeAPITests \
  -only-testing:FeralTests/RemoteNavigationLifecycleTests
```

Expected: 编译无错误，上述测试全部通过。

- [ ] **Step 5: 模拟器手工验证**

启动模拟器 App，进入 Computer 模式 → 打开会话详情页 → 点右上角 `…`：
1. 菜单出现「查看项目文件」，已连接时可点；点击弹出标题「全部文件 (N)」的 sheet，可展开目录、点文本文件预览、关闭返回详情页。
2. 断线/连接中时该项置灰，其余菜单项仍可点。

- [ ] **Step 6: Commit**

```bash
git add Feral/Features/Remote/RemoteSessionView.swift \
  docs/superpowers/specs/2026-12-15-remote-session-project-files-menu-design.md \
  docs/superpowers/plans/2026-12-15-remote-session-project-files-menu.md
git commit -m "feat(remote): add project files entry to session menu"
```
