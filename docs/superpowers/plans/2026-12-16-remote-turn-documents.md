# Computer 会话轮次文档卡片 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Computer 会话每个已结束轮次产出文档时显示文件卡片，支持直接预览和打开项目文件树 sheet。

**Architecture:** 用纯函数 `RemoteTurnDocuments` 从本轮成功工具的 `changedFiles` 与 OpenCode turn diff 路径中提取、分类、去重文档；`RemoteAPI` / `RemoteMonitorStore` 按需加载并缓存 OpenCode turn diff，失败时静默回退工具路径；`RemoteTurnDocumentsView` 渲染参考图样式的卡片，`RemoteSessionView` 复用现有预览（MarkdownUI / QuickLook / Kimi 原始文件读取）与文件树 sheet。

**Tech Stack:** iOS 26、SwiftUI、QuickLook、MarkdownUI 2.4.1、Swift Testing、XcodeGen / xcodebuild。

**Spec:** `docs/superpowers/specs/2026-12-16-remote-turn-documents-design.md`

## Global Constraints

- 不新增第三方依赖；复用 `RemoteFilePreviewSheet`、QuickLook、`RemoteFileTreeView`。
- 仅成功工具计入产出；只支持 spec 中列出的文档扩展名；隐藏路径、项目外路径、源码/配置、删除文件、仅读取文件不计入。
- 每轮都展示卡片（含历史轮次），未产出文档的轮次不显示占位。
- 旧 OpenCode 的 turn diff 返回 404 后禁用后续请求；其他失败静默降级到工具路径，不弹错误。
- 工作区已有无关未提交修改（`LinkDetector`、`RemoteFilePreviewSheet`、`RemoteSubagentSheet` 等），不得回退、覆盖或暂存；本次不执行 git commit。
- 所有路径用项目相对路径作为卡片预览参数；Kimi 读取文件前转换为项目内绝对路径。

## Review Focus

- 绝对路径在项目目录内应转成相对路径并去重；项目外、含 `..` 越界、隐藏路径必须丢弃。
- 失败工具、Kimi 只读工具、删除的 diff 文件不能出现在卡片里。
- 旧 OpenCode 无 diff 接口或网络失败时不弹错、不重复请求，仍显示工具路径得到的文档。
- 流式轮次结束的瞬间要触发 diff 加载；同一轮多次渲染不能重复拉取。
- Kimi 的 Markdown/文本与二进制文档都能预览，路径必须落在项目目录内。

---

### Task 1: 文档模型、轮次提取与变更文件字段

**Files:**
- Create: `Feral/Core/Remote/RemoteTurnDocuments.swift`
- Modify: `Feral/Core/Remote/RemoteModels.swift`（`RemoteTool.changedFiles`、`RemoteTurn.userMessageID`、`RemoteTranscriptEntry.rows`）
- Modify: `Feral/Core/Remote/RemoteClient.swift`（工具解析填 `changedFiles`）
- Modify: `Feral/Core/Remote/Kimi/KimiMapping.swift`（只给写/改类工具填 `changedFiles`）
- Modify: `Feral/Core/Remote/RemoteCache.swift`（`RemoteCachedTool.changedFiles` 往返，旧缓存默认空）
- Modify: `FeralTests/RemoteTurnGroupingTests.swift`
- Modify: `FeralTests/KimiTranscriptTests.swift`
- Modify: `FeralTests/RemoteSubagentCacheTests.swift`
- Create: `FeralTests/RemoteTurnDocumentsTests.swift`

**Interfaces:**
- Consumes: `RemoteFileTree.isHidden(path:)`
- Produces:
  - `nonisolated enum RemoteDocumentKind: Equatable, Sendable { case image, document, presentation, spreadsheet, other }`
  - `nonisolated struct RemoteDocumentFile: Identifiable, Equatable, Hashable, Sendable { let path: String; let name: String; let title: String; let typeLabel: String; let kind: RemoteDocumentKind; var id: String { path } }`
  - `nonisolated enum RemoteTurnDocuments { static func documents(paths: [String], directory: String) -> [RemoteDocumentFile]; static func documents(for turn: RemoteTurn, directory: String, diffPaths: [String] = []) -> [RemoteDocumentFile] }`
  - `RemoteTool.changedFiles: [String] = []`
  - `RemoteTurn.userMessageID: String?`

- [ ] **Step 1: 写失败的测试**

在 `FeralTests/RemoteTurnDocumentsTests.swift` 覆盖：
- `documents(paths:directory:)`：输入 `["docs/guide.md", "slides/deck.pptx", "/repo/assets/chart.png", "/repo/src/main.swift", "/repo/.hidden/a.png", "/repo/../secret.pdf", "/other/doc.pdf", "docs/guide.md", "/repo/README.MD", "/repo/data/sheet.xlsx", "/repo/notes.unknown"]`，directory `/repo`；期望路径 `["docs/guide.md", "slides/deck.pptx", "assets/chart.png", "README.MD", "data/sheet.xlsx"]`，并断言首项 `title == "guide"`、`typeLabel == "MD"`、`kind == .document`，以及 chart→`.image`、deck→`.presentation`、sheet→`.spreadsheet`、README 的 `typeLabel == "MD"`。
- `documents(for:directory:diffPaths:)`：turn 含成功工具 `changedFiles: ["out/a.pdf", "src/x.swift"]`、失败工具 `changedFiles: ["out/failed.pptx"]`、另一个成功工具重复 `out/a.pdf`，diffPaths 为 `["out/b.png", "out/a.pdf"]`；期望 `["out/a.pdf", "out/b.png"]`。
- `RemoteTurnGroupingTests` 增加断言：`user("u1"), step("a1"), step("a2"), user("u2"), step("a3")` 两个 turn 的 `userMessageID` 分别为 `"u1"`、`"u2"`。
- `KimiTranscriptTests` 增加 `read` 工具用例：`display: {"kind":"file_io","operation":"read","path":"docs/a.md"}` 时 `changedFiles` 为空、`files` 仍为 `["docs/a.md"]`；既有 edit 用例断言 `changedFiles == ["src/A.swift"]`。
- `RemoteSubagentCacheTests` 增加 `changedFiles` 缓存往返断言，并在旧缓存测试断言解码后为空数组。

- [ ] **Step 2: 运行测试确认失败**

Run:
```bash
make generate && xcodebuild test \
  -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/RemoteTurnDocumentsTests \
  -only-testing:FeralTests/RemoteTurnGroupingTests \
  -only-testing:FeralTests/KimiTranscriptTests \
  -only-testing:FeralTests/RemoteSubagentCacheTests
```
Expected: 编译失败（缺少 `RemoteTurnDocuments`、`changedFiles`、`userMessageID`）。

- [ ] **Step 3: 实现模型与提取**

实现 `RemoteTurnDocuments`：
- 用 `URL(fileURLWithPath:isDirectory:).standardizedFileURL` 将绝对路径或相对路径解析到项目目录下；只有位于项目目录内才转相对路径，否则丢弃。
- 用 `RemoteFileTree.isHidden(path:)` 丢弃隐藏路径。
- 扩展名分类使用 spec 的四组集合，大小写不敏感；`name` 为末段文件名，`title` 为去扩展名后的文件名（空则用 `name`），`typeLabel` 为扩展名大写。
- 按首次出现顺序去重。
- `documents(for:)` 收集 `turn.tools.filter { $0.status == .succeeded }` 的 `changedFiles`，再接 `diffPaths`，调用 `documents(paths:directory:)`。

修改模型/映射/缓存：
- `RemoteTool` 末尾加 `var changedFiles: [String] = []`；现有 initializer 调用保持可用。
- `RemoteTurn` 加 `var userMessageID: String?`；`RemoteTranscriptEntry.rows(from:)` 记录最近一条 user 消息 id 并赋给新 turn。
- `RemoteClient` 解析工具时 `let changedFiles = Array(Set(fileNames)).sorted()`，同时填 `files` 与 `changedFiles`。
- `KimiMapping.tool`：`display.kind == "diff"` 或 `display.kind == "file_io"` 且 `operation.lowercased()` 属于 `write/edit/create/update/append/patch/delete/remove/move/rename` 时，把 `display.path` 填入 `changedFiles`；其余为空，保留原 `files`。
- `RemoteCachedTool` 增加 `changedFiles: [String]`，编码保存、解码缺省 `[]`，转回 `RemoteTool` 时传递。

- [ ] **Step 4: 运行测试确认通过**

Run: 同 Step 2 命令。
Expected: 四组测试全部通过，无编译错误。

---

### Task 2: OpenCode 轮次 diff 接口与 Store 缓存

**Files:**
- Modify: `Feral/Core/Remote/RemoteClient.swift`（协议扩展 + `RemoteClient` 实现 + 私有 payload）
- Modify: `Feral/Core/Remote/RemoteMonitorStore.swift`
- Modify: `FeralTests/FakeRemoteAPI.swift`
- Modify: `FeralTests/RemoteClientTests.swift`
- Create: `FeralTests/RemoteTurnDocumentsStoreTests.swift`

**Interfaces:**
- Consumes: Task 1 的 `RemoteTurnDocuments.documents(for:directory:diffPaths:)`
- Produces:
  - `RemoteAPI` 默认扩展：`var supportsTurnDiff: Bool { false }`；`func sessionDiffFiles(server: RemoteServer, sessionID: String, from userMessageID: String) async throws -> [String] { [] }`
  - `RemoteClient.supportsTurnDiff == true`
  - `RemoteClient.sessionDiffFiles(server:sessionID:from:) async throws -> [String]`
  - `RemoteMonitorStore.loadTurnDiff(sessionID: String, userMessageID: String) async`
  - `RemoteMonitorStore.turnDocuments(sessionID: String, directory: String, turn: RemoteTurn) -> [RemoteDocumentFile]`

- [ ] **Step 1: 写失败的测试**

`RemoteClientTests` 增加：
- Mock 响应 `{"data":[{"file":"out/report.pdf","patch":"","additions":1,"deletions":0,"status":"added"},{"file":"out/old.png","status":"deleted"},{"file":"out/deck.pptx","status":"modified"}]}`，调用 `sessionDiffFiles(server:sessionID:"s1",from:"u1")`，期望返回 `["out/report.pdf","out/deck.pptx"]`；断言请求 path 为 `/api/session/s1/diff`，query 包含 `from=u1` 与 `context=0`。

`RemoteTurnDocumentsStoreTests` 增加：
- 建立 Fake store（`info`/`sessions`/`events` 就绪并 `connect()`）；`api.supportsTurnDiff = true`，`sessionDiffHandler` 返回 `["out/chart.png", "src/main.swift", "out/summary.md"]`；turn 的工具 `changedFiles == ["out/summary.md"]`、`userMessageID == "u1"`；`await store.loadTurnDiff(sessionID: "s1", userMessageID: "u1")` 后 `store.turnDocuments(sessionID: "s1", directory: "/repo", turn: turn).map(\.path) == ["out/summary.md", "out/chart.png"]`。
- 再次调用 `loadTurnDiff("s1","u1")`，`api.sessionDiffCalls.count == 1`。
- `sessionDiffHandler` 抛 `RemoteError("not found", statusCode: 404)` 时，对 `"u1"` 和 `"u2"` 依次调用后 `sessionDiffCalls.count == 1`，且工具路径仍能返回文档。

- [ ] **Step 2: 运行测试确认失败**

Run:
```bash
make generate && xcodebuild test \
  -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/RemoteClientTests \
  -only-testing:FeralTests/RemoteTurnDocumentsStoreTests
```
Expected: 编译失败（缺少 `sessionDiffFiles`、`loadTurnDiff`、`turnDocuments`）。

- [ ] **Step 3: 实现接口与缓存**

- `RemoteClient.sessionDiffFiles` 请求 `GET /api/session/\(sessionID)/diff`，query 为 `from=<userMessageID>` 与 `context=0`；解码 `DataPayload<[SessionDiffFilePayload]>`（字段 `file`、`status?`），过滤 `status?.lowercased() == "deleted"`，返回文件路径数组。
- `RemoteMonitorStore` 增加私有 `turnDiffFiles: [String: [String]]`、`turnDiffLoading: Set<String>`、`turnDiffDisabled = false`，key 用 `"\(sessionID)|\(userMessageID)"`。
- `loadTurnDiff`：`guard api.supportsTurnDiff, !turnDiffDisabled`；已缓存或加载中直接返回；成功后写缓存；`RemoteError.statusCode == 404` 时置 `turnDiffDisabled = true`；其他错误静默忽略。
- `turnDocuments`：读取 `turn.userMessageID` 对应缓存路径，与 turn 工具路径一起交给 `RemoteTurnDocuments.documents(for:directory:diffPaths:)`。
- `FakeRemoteAPI` 增加 `supportsTurnDiff`、`sessionDiffHandler`、`sessionDiffCalls` 与对应方法。

- [ ] **Step 4: 运行测试确认通过**

Run: 同 Step 2 命令。
Expected: 两组测试全部通过。

---

### Task 3: Kimi 二进制读取与预览路径补齐

**Files:**
- Modify: `Feral/Core/Remote/RemoteClient.swift`（`RemoteAPI` 增加 `supportsRawDownload` 默认值）
- Modify: `Feral/Core/Remote/Kimi/KimiClient.swift`（`supportsRawDownload == true`）
- Modify: `Feral/Core/Remote/Kimi/KimiClient+Files.swift`（`readFileData` 与路径校验）
- Modify: `Feral/Core/Remote/RemoteMonitorStore.swift`（`supportsRawDownload` 改为读 API 属性）
- Modify: `FeralTests/FakeRemoteAPI.swift`（`supportsRawDownload` 可设）
- Modify: `FeralTests/KimiFilesTasksTests.swift`

**Interfaces:**
- Consumes: Kimi 现有 `raw("/api/v1/fs:content", query: path)` 与 `readFile`。
- Produces:
  - `RemoteAPI.supportsRawDownload: Bool { supportsFileFind }`
  - `KimiClient.readFileData(server:directory:path:) async throws -> Data`
  - `RemoteMonitorStore.supportsRawDownload` 转发 `api.supportsRawDownload`

- [ ] **Step 1: 写失败的测试**

在 `KimiFilesTasksTests` 增加：
- `readFileData` 返回原始字节（Mock 响应 `Data([0x89, 0x50, 0x4E, 0x47])`），并断言发起 `/api/v1/fs:content` 且 `path` query 为 `/repo/assets/a.png`。
- 越界路径 `/etc/hosts` 调用 `readFileData` 抛出包含「超出」的错误。
- 断言 `client().supportsRawDownload` 为真。

- [ ] **Step 2: 运行测试确认失败**

Run:
```bash
make generate && xcodebuild test \
  -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/KimiFilesTasksTests \
  -only-testing:FeralTests/RemoteFileTreeModelTests
```
Expected: 编译失败（缺少 `readFileData` / `supportsRawDownload`）。

- [ ] **Step 3: 实现**

- `RemoteAPI` 扩展默认 `var supportsRawDownload: Bool { supportsFileFind }`；`FakeRemoteAPI` 增加可写 `var supportsRawDownload = false`。
- `KimiClient` 覆盖 `var supportsRawDownload: Bool { true }`。
- `KimiClient.readFileData` 校验 `path` 标准化后在 `directory` 内（否则抛「这个文件超出项目目录。」），再返回 `raw("/api/v1/fs:content", query: [URLQueryItem(name: "path", value: file)])`；`readFile` 改为解码 `readFileData` 的 UTF-8，失败仍抛「这个文件不是文本。」。
- `RemoteMonitorStore.supportsRawDownload` 改为 `api.supportsRawDownload`。

- [ ] **Step 4: 运行测试确认通过**

Run: 同 Step 2 命令。
Expected: 两组测试全部通过。

---

### Task 4: 轮次文档卡片 UI 与会话接入

**Files:**
- Create: `Feral/Features/Remote/RemoteTurnDocumentsView.swift`
- Modify: `Feral/Features/Remote/RemoteTranscriptView.swift`
- Modify: `Feral/Features/Remote/RemoteSessionView.swift`

**Interfaces:**
- Consumes: Task 1 `RemoteDocumentFile` / `RemoteDocumentKind`；Task 2 `RemoteMonitorStore.turnDocuments` / `loadTurnDiff`；现有 `RemoteSessionView.openFile`、`isBrowsingProjectFiles`、`RemoteFilePreviewSheet`、QuickLook。
- Produces:
  - `struct RemoteTurnDocumentsView: View { let documents: [RemoteDocumentFile]; let onPreview: (RemoteDocumentFile) -> Void; let onOpenAllFiles: () -> Void }`
  - `RemoteTranscriptView` 新参数（均有默认值，保持子代理调用兼容）：
    - `turnDocuments: (RemoteTurn) -> [RemoteDocumentFile] = { _ in [] }`
    - `onLoadTurnDocuments: (RemoteTurn) -> Void = { _ in }`
    - `onOpenDocument: (RemoteDocumentFile) -> Void = { _ in }`
    - `onOpenAllFiles: () -> Void = {}`

- [ ] **Step 1: 创建卡片视图**

`RemoteTurnDocumentsView` 按参考图实现：
- 垂直 `VStack(spacing: 12)`；每张卡片为 `Button`（`.buttonStyle(.plain)`）包整行，圆角约 22，1pt 边框；浅色/深色自适应（深色卡片接近 `#141414`、边框接近 `#2E2E2E`、按钮接近 `#262626`）。
- 文档卡片：左侧 48×56 区域用 `Image(systemName: "doc")` 叠加类型小图标（image→`photo`，presentation→`rectangle.on.rectangle`，spreadsheet→`tablecells`，document/other→`doc.text`）；中间 `Text(document.title).font(.headline)` + `Text(document.typeLabel).font(.subheadline).foregroundStyle(.secondary)`；右侧胶囊按钮文字「预览」。标题和副标题各一行截断。
- 「全部文件」卡片：左侧 `Image(systemName: "folder")`，标题「全部文件」，副标题「预览或者下载文件」，右侧按钮「打开」。
- 无障碍：每张文档卡片 `.accessibilityLabel("预览 \(document.name)")`，标识 `remote.turnDocument.\(document.path)`；全部文件卡片 `.accessibilityLabel("打开全部文件")`，标识 `remote.turnDocuments.allFiles`。

- [ ] **Step 2: 接入消息流和会话页**

- `RemoteTranscriptView.turnRow`：
  - 在 `VStack` 上挂 `.task(id: "\(turn.id)|\(turn.isFinished)") { if turn.isFinished { onLoadTurnDocuments(turn) } }`，保证流式结束时触发一次。
  - 在正文/复制按钮之后、模型信息标签之前计算 `let documents = turn.isFinished ? turnDocuments(turn) : []`，非空时插入 `RemoteTurnDocumentsView(documents: documents, onPreview: onOpenDocument, onOpenAllFiles: onOpenAllFiles)`。
- `RemoteSessionView` 调用 `RemoteTranscriptView` 时传入：
  - `turnDocuments: { store.turnDocuments(sessionID: session.id, directory: session.directory, turn: $0) }`
  - `onLoadTurnDocuments`: 取 `turn.userMessageID` 后启动 Task 调用 `store.loadTurnDiff(sessionID: session.id, userMessageID:)`
  - `onOpenDocument: { openFile($0.path) }`
  - `onOpenAllFiles: { isBrowsingProjectFiles = true }`
- `RemoteSessionView.openFile` 增加 `resolvedReadPath(_:)`：Kimi 且相对路径时在项目目录前拼绝对路径；文本读取与二进制 `readFileData` 都使用它。
- `.sheet(isPresented: $isBrowsingProjectFiles)` 可保留现有结构并加 `.presentationDetents([.large])`。
- `RemoteSubagentSheet` 的 `RemoteTranscriptView` 调用不改，默认不显示卡片。

- [ ] **Step 3: 编译并运行相关测试**

Run:
```bash
make generate && xcodebuild test \
  -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/RemoteTurnDocumentsTests \
  -only-testing:FeralTests/RemoteTurnDocumentsStoreTests \
  -only-testing:FeralTests/RemoteTurnGroupingTests \
  -only-testing:FeralTests/KimiTranscriptTests \
  -only-testing:FeralTests/KimiFilesTasksTests \
  -only-testing:FeralTests/RemoteClientTests \
  -only-testing:FeralTests/RemoteFileTreeModelTests \
  -only-testing:FeralTests/RemoteSubagentCacheTests \
  -only-testing:FeralTests/RemoteFilePreviewTests
```
Expected: 编译无错误，上述测试全部通过。

- [ ] **Step 4: 视觉与全量验证**

1. 用临时 SwiftUI 渲染用例（验证后删除临时文件）在模拟器渲染 `RemoteTurnDocumentsView` 深色/浅色，检查文档卡片与「全部文件」卡片布局、截断、图标与按钮，对照参考图。
2. 运行 `make test`（或完整 `xcodebuild test`）确认全量测试通过；记录任何与本次无关的既有失败。
3. 检查 `git diff` 只包含本次目标文件，且没有暂存/覆盖已有的无关未提交修改。
