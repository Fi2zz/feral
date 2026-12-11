# 远程文件树与手机文件上传 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 用可展开的文件树替换远程文件列表，并支持从手机上传文件、在发送时以服务端路径附件交给 agent。

**Architecture:** 远程 `RemoteAPI` 增加 `fs/find`、`fs/read` Range 大小、原始文件读取和 `experimental/fs/write` 上传；纯 Swift 的 `RemoteFileTree` 负责路径建树/排序/展开行；`RemoteFileTreeModel` 负责加载、展开和懒加载大小；SwiftUI 只渲染扁平行。上传后的路径和树选中的路径统一走 prompt 的 `metadata.attachments`，`files` 继续只放图片。

**Tech Stack:** SwiftUI、Foundation/URLSession、Swift Testing、XcodeGen。无新增第三方依赖。

**Spec:** `docs/superpowers/specs/2026-12-09-remote-file-tree-upload-design.md`

## Global Constraints

- iOS deployment target 26.0；只加 SwiftUI + Foundation，不新增 Swift Package。
- OpenCode 端点固定为：`GET /api/fs/find`、`GET /api/fs/read/*`（支持 `Range: bytes=0-0`）、`POST /api/experimental/fs/write`、`GET /api/info` 的 `paths.tmp`。
- 路径文件走 prompt 的 `metadata.attachments`（`{name,mime,path}`）+ 文本 reference line；**不要**把路径文件放进 prompt `files`（20 MB 上限）。`files` 只放图片。
- 上传限制：单文件 100 MB，每次最多 10 个；流式上传，不进内存。
- Kimi 不显示上传、二进制下载、下载全部；树逐层懒加载；选择只插入 `@relativePath`。
- 旧缓存/旧 outbox 没有新字段时仍要能解码。
- 用户可见文案用现有中文风格；错误提示不要用英文。

## Review Focus

1. **超大仓库/`fs/find` 截断**：5000 条上限时不能卡主线程，必须提示截断。测试放在 Task 3。
2. **大小请求的 206/200/416/0 字节**：Range 被忽略、文件为空、路径不存在时不能误报大小或阻塞树。测试放在 Task 1、Task 3。
3. **上传的 security-scoped URL、取消和发送中状态**：不能上传到一半丢失、不能在上传中发送、失败可重试。测试放在 Task 5、Task 6。
4. **历史与 outbox 的引用**：reference line 必须从展示文本剥掉；旧 JSON 没有 files 字段仍可解码；tmp 路径过期要标记。测试放在 Task 7。
5. **Kimi 能力错配**：不能显示点了没反应的按钮，不能把 `metadata.attachments` 发给 Kimi。测试放在 Task 8。

---

### Task 1: 远程文件 API 基础（info paths、find、size、raw read）

**Files:**
- Modify: `Feral/Core/Remote/RemoteModels.swift:188-206`
- Modify: `Feral/Core/Remote/RemoteClient.swift:4-54`（协议）、`:336-352`（文件请求）
- Modify: `Feral/Core/Remote/Kimi/KimiClient+Files.swift`
- Modify: `FeralTests/FakeRemoteAPI.swift:34-38`
- Modify: `FeralTests/MockRemoteServer.swift:24-29,57-63`
- Test: `FeralTests/RemoteFileTreeAPITests.swift`

**Interfaces:**
- Consumes: 现有 `RemoteClient` 的 `getRaw` / `send` / `makeRequest`。
- Produces:
  - `RemoteServerInfo.paths: RemoteServerInfo.Paths?`，`Paths.tmp: String`
  - `RemoteAPI.findFiles(server:directory:query:limit:) async throws -> [RemoteFileEntry]`
  - `RemoteAPI.fileSize(server:directory:path:) async throws -> Int64?`
  - `RemoteAPI.readFileData(server:directory:path:) async throws -> Data`
  - `RemoteAPI.supportsFileFind: Bool`（默认 false，OpenCode 为 true）
  - `RemoteFileReference`（Task 7 使用）

- [ ] **Step 1: 写失败测试**

```swift
import Foundation
import Testing

@testable import Feral

@Suite("远程文件树 API", .serialized)
struct RemoteFileTreeAPITests {
    private let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")

    private func client() -> RemoteClient {
        RemoteClient(session: MockRemoteServer.session())
    }

    @Test("info 解码 paths.tmp")
    func decodesInfoPaths() throws {
        let info = try JSONDecoder().decode(
            RemoteServerInfo.self,
            from: Data(#"{"version":"2.4.3","pid":1,"urls":[],"paths":{"tmp":"/tmp/oc"}}"#.utf8)
        )
        #expect(info.paths?.tmp == "/tmp/oc")
    }

    @Test("fs/find 递归列表")
    func findsFiles() async throws {
        MockRemoteServer.respond { request in
            #expect(request.url?.path == "/api/fs/find")
            let components = try #require(URLComponents(url: request.url!, resolvingAgainstBaseURL: false))
            let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            #expect(query["location[directory]"] == "/repo")
            #expect(query["query"] == "")
            #expect(query["limit"] == "5000")
            return (200, Data(#"{"location":{"directory":"/repo"},"data":[{"path":"src/","type":"directory"},{"path":"src/a.swift","type":"file"}]}"#.utf8))
        }

        let entries = try await client().findFiles(
            server: server, directory: "/repo", query: "", limit: 5000
        )
        #expect(entries.map(\.path) == ["src/", "src/a.swift"])
        #expect(entries[0].isDirectory)
    }

    @Test("Range 0-0 读取文件大小")
    func readsSize() async throws {
        MockRemoteServer.respond(headers: ["Content-Range": "bytes 0-0/19037"]) { request in
            #expect(request.value(forHTTPHeaderField: "Range") == "bytes=0-0")
            #expect(request.url?.path == "/api/fs/read/README.md")
            return (206, Data([0]))
        }

        let size = try await client().fileSize(
            server: server, directory: "/repo", path: "README.md"
        )
        #expect(size == 19037)
    }

    @Test("零字节文件大小")
    func readsZeroSize() async throws {
        MockRemoteServer.respond(headers: ["Content-Range": "bytes 0-0/0"]) { _ in
            (206, Data())
        }
        let size = try await client().fileSize(
            server: server, directory: "/repo", path: "empty.txt"
        )
        #expect(size == 0)
    }

    @Test("读取原始二进制")
    func readsRawData() async throws {
        MockRemoteServer.respond { request in
            #expect(request.url?.path == "/api/fs/read/a.bin")
            return (200, Data([0x00, 0xFF]))
        }

        let data = try await client().readFileData(
            server: server, directory: "/repo", path: "a.bin"
        )
        #expect(data == Data([0x00, 0xFF]))
    }
}
```

- [ ] **Step 2: 跑测试确认失败**

Run: `make generate && xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath .build/DerivedData -only-testing:FeralTests/RemoteFileTreeAPITests`

Expected: 编译失败，`RemoteServerInfo` 没有 `paths`，`RemoteClient` 没有 `findFiles` / `fileSize` / `readFileData`。

- [ ] **Step 3: 实现模型与协议**

`RemoteModels.swift` 的 `RemoteServerInfo` 增加：

```swift
nonisolated struct Paths: Decodable, Equatable, Sendable {
    var tmp: String
}
var paths: Paths? = nil
```

`RemoteAPI` 增加方法；在协议 extension 里给默认实现：

```swift
var supportsFileFind: Bool { false }
func findFiles(
    server: RemoteServer, directory: String, query: String, limit: Int
) async throws -> [RemoteFileEntry] { [] }
func fileSize(
    server: RemoteServer, directory: String, path: String
) async throws -> Int64? { nil }
func readFileData(
    server: RemoteServer, directory: String, path: String
) async throws -> Data { throw RemoteError("这台电脑不支持下载文件。") }
```

新增 `RemoteFileReference`（放 `RemoteModels.swift`，Task 7 使用）：

```swift
nonisolated struct RemoteFileReference: Codable, Equatable, Identifiable, Sendable {
    var name: String
    var mime: String
    var path: String
    var id: String { path }
}
```

- [ ] **Step 4: 实现 RemoteClient 三个方法**

- `findFiles`：`getRaw("/api/fs/find", query: [location[directory], query, limit])`，返回 `payload.data`，复用 `DirectoryListingPayload`。
- `fileSize`：用 `makeRequest` 构造 GET，设置 `Range: bytes=0-0`，`session.data(for:)`；从 `HTTPURLResponse.value(forHTTPHeaderField: "Content-Range")` 解析 `bytes 0-0/<total>`；`200` 时退回 `expectedContentLength`；`404` 抛 `RemoteError`。
- `readFileData`：`send("/api/fs/read/\(encoded)", method: "GET", server:, query: [location[directory]])`，直接返回 Data；`readFile` 改为调用它再 `String(decoding:as:)`。
- `supportsFileFind` 返回 `true`。

- [ ] **Step 5: 测试辅助**

`MockRemoteServer` 增加可带响应头的重载：

```swift
static func respond(
    headers: [String: String],
    _ handler: @escaping (URLRequest) throws -> (Int, Data)
)
```

`startLoading` 把 `headers` 合并进 `HTTPURLResponse`（仍保留 `Content-Type: application/json`）。
`FakeRemoteAPI` 增加：

```swift
var supportsFileFind = false
var findFilesHandler: (RemoteServer, String, String, Int) async throws -> [RemoteFileEntry] = { _, _, _, _ in [] }
var fileSizeHandler: (RemoteServer, String, String) async throws -> Int64? = { _, _, _ in nil }
var readFileDataHandler: (RemoteServer, String, String) async throws -> Data = { _, _, _ in Data() }
```

并实现协议方法转发；`findFiles` 记录调用（用于 Task 3 测试）。

- [ ] **Step 6: 跑测试确认通过**

Run: 同 Step 2。

Expected: `RemoteFileTreeAPITests` 全部通过。

- [ ] **Step 7: 提交**

```bash
git add Feral/Core/Remote/RemoteModels.swift Feral/Core/Remote/RemoteClient.swift Feral/Core/Remote/Kimi/KimiClient+Files.swift FeralTests/FakeRemoteAPI.swift FeralTests/MockRemoteServer.swift FeralTests/RemoteFileTreeAPITests.swift
git commit -m "feat(remote): add file find, size, and raw read APIs"
```

---

### Task 2: 纯文件树构建与格式化

**Files:**
- Create: `Feral/Core/Remote/RemoteFileTree.swift`
- Test: `FeralTests/RemoteFileTreeTests.swift`

**Interfaces:**
- Consumes: `RemoteFileEntry`（`path`、`type`、`isDirectory`）。
- Produces:
  - `RemoteFileNode: Identifiable, Equatable, Sendable`（`id/path/absolutePath/name/isDirectory/children/byteCount`）
  - `RemoteFileRow: Identifiable, Equatable`（`node`、`depth`）
  - `RemoteFileTree.build(entries:directory:) -> [RemoteFileNode]`
  - `RemoteFileTree.fileCount(_:) -> Int`
  - `RemoteFileTree.rows(_:expanded:) -> [RemoteFileRow]`
  - `RemoteFileTree.folderSize(_:sizes:) -> Int64?`
  - `RemoteFileTree.sizeText(_:) -> String?`
  - `RemoteFileTree.isText(path:) -> Bool`

- [ ] **Step 1: 写失败测试**

```swift
import Foundation
import Testing

@testable import Feral

@Suite("远程文件树构建")
struct RemoteFileTreeTests {
    private let entries = [
        RemoteFileEntry(path: "src/", type: "directory"),
        RemoteFileEntry(path: "src/a.swift", type: "file"),
        RemoteFileEntry(path: "README.md", type: "file"),
        RemoteFileEntry(path: ".hidden", type: "file"),
        RemoteFileEntry(path: "assets/", type: "directory"),
        RemoteFileEntry(path: "assets/logo.png", type: "file"),
    ]

    @Test("目录优先、隐藏文件靠后、路径正确")
    func buildsTree() {
        let tree = RemoteFileTree.build(entries: entries, directory: "/repo")

        #expect(tree.map(\.name) == ["assets", "src", "README.md", ".hidden"])
        #expect(tree[0].children?.first?.absolutePath == "/repo/assets/logo.png")
        #expect(tree[1].children?.first?.path == "src/a.swift")
        #expect(tree[1].children?.first?.absolutePath == "/repo/src/a.swift")
        #expect(RemoteFileTree.fileCount(tree) == 4)
    }

    @Test("展开行带深度")
    func flattensRows() {
        let tree = RemoteFileTree.build(entries: entries, directory: "/repo")
        let rows = RemoteFileTree.rows(tree, expanded: ["/repo/src/"])

        #expect(rows.map(\.node.name) == ["assets", "src", "a.swift", "README.md", ".hidden"])
        #expect(rows[2].depth == 1)
    }

    @Test("文件夹大小只在全部子项已知时返回")
    func aggregatesSizes() {
        let tree = RemoteFileTree.build(entries: entries, directory: "/repo")
        let sizes = ["/repo/src/a.swift": 100, "/repo/README.md": 50]

        #expect(RemoteFileTree.folderSize(tree[1], sizes: sizes) == 100)
        #expect(RemoteFileTree.folderSize(tree[0], sizes: sizes) == nil)
        #expect(RemoteFileTree.sizeText(19_037) == ByteCountFormatter.string(fromByteCount: 19_037, countStyle: .file))
        #expect(RemoteFileTree.sizeText(nil) == nil)
    }

    @Test("文本类型判断")
    func classifiesText() {
        #expect(RemoteFileTree.isText(path: "README.md"))
        #expect(RemoteFileTree.isText(path: "a.swift"))
        #expect(!RemoteFileTree.isText(path: "photo.png"))
        #expect(!RemoteFileTree.isText(path: "archive.zip"))
    }
}
```

- [ ] **Step 2: 跑测试确认失败**

Run: `... -only-testing:FeralTests/RemoteFileTreeTests`

Expected: 编译失败，`RemoteFileTree` 不存在。

- [ ] **Step 3: 实现**

- `RemoteFileNode` 用 `var children: [RemoteFileNode]?`，目录节点必须有 children 数组（可为空）。
- `build`：规范化 path（去掉开头 `/`、目录去掉尾部 `/`），按 `/` 分段插入；中间目录缺失时补建；最后递归排序：目录在前、文件在后；非隐藏在前；`localizedStandardCompare`。
- `absolutePath = (directory as NSString).appendingPathComponent(relativePath)`，不要用字符串拼接处理尾斜杠。
- `id` 用绝对路径；目录 id 末尾带 `/`，与 UI 展开集合一致。
- `rows`：前序遍历，目录未展开时不输出 children。
- `folderSize`：递归求和；任何后代文件 size 未知返回 nil。
- `isText`：`UTType(filenameExtension:)?.conforms(to: .text) == true`，并对 `json/yaml/md/sourceCode` 等补充。

- [ ] **Step 4: 跑测试确认通过**

Run: 同 Step 2。

Expected: 4 个测试通过。

- [ ] **Step 5: 提交**

```bash
git add Feral/Core/Remote/RemoteFileTree.swift FeralTests/RemoteFileTreeTests.swift
git commit -m "feat(remote): build and flatten file trees"
```

---

### Task 3: 树模型、懒加载与大小请求

**Files:**
- Create: `Feral/Features/Remote/RemoteFileTreeModel.swift`
- Modify: `Feral/Core/Remote/RemoteMonitorStore.swift:151-206`（connect/chooseAddress）、`:557-574`（文件方法）
- Modify: `FeralTests/FakeRemoteAPI.swift`（Task 1 已加 handler）
- Test: `FeralTests/RemoteFileTreeModelTests.swift`

**Interfaces:**
- Consumes: `RemoteAPI.findFiles` / `listDirectory` / `fileSize`；`RemoteFileTree`。
- Produces:
  - `@MainActor @Observable final class RemoteFileTreeModel`
  - `init(store: RemoteMonitorStore, directory: String)`
  - `func load() async`
  - `func toggle(_ node: RemoteFileNode) async`
  - `func loadSize(_ node: RemoteFileNode) async`
  - `var rows: [RemoteFileRow] { get }`、`var fileCount: Int { get }`、`var isLoading: Bool { get }`、`var error: String? { get }`、`var isTruncated: Bool { get }`、`func row(for id: String) -> RemoteFileRow?`
  - `RemoteMonitorStore.serverInfo: RemoteServerInfo?`、`supportsFileFind: Bool`、`supportsFileUpload: Bool`、`supportsRawDownload: Bool`、`findFiles(directory:limit:)`、`fileSize(directory:path:)`、`readFileData(directory:path:)`

- [ ] **Step 1: 写失败测试**

```swift
import Foundation
import Testing

@testable import Feral

@Suite("远程文件树模型", .serialized)
@MainActor
struct RemoteFileTreeModelTests {
    private let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")

    private func makeStore(_ api: FakeRemoteAPI) async -> RemoteMonitorStore {
        api.infoHandler = { _, _ in RemoteServerInfo(version: "2", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in [] }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        let store = RemoteMonitorStore(server: server, api: api, persistServer: { _ in }, sleep: { _ in })
        await store.connect()
        return store
    }

    @Test("一次拉全树并展开")
    func loadsFullTree() async {
        let api = FakeRemoteAPI()
        api.supportsFileFind = true
        api.findFilesHandler = { _, _, _, _ in
            [
                RemoteFileEntry(path: "src/", type: "directory"),
                RemoteFileEntry(path: "src/a.swift", type: "file"),
            ]
        }
        let store = await makeStore(api)
        let model = RemoteFileTreeModel(store: store, directory: "/repo")

        await model.load()
        #expect(model.fileCount == 1)
        #expect(model.rows.map(\.node.name) == ["src"])
        await model.toggle(model.rows[0].node)
        #expect(model.rows.map(\.node.name) == ["src", "a.swift"])
        #expect(model.rows[1].depth == 1)
    }

    @Test("find 不可用时逐层 list")
    func fallsBackToList() async {
        let api = FakeRemoteAPI()
        api.supportsFileFind = false
        api.listDirectoryHandler = { _, _, path in
            if path == "/repo" {
                return RemoteFileListing(directory: "/repo", entries: [
                    RemoteFileEntry(path: "docs/", type: "directory"),
                ])
            }
            return RemoteFileListing(directory: "/repo", entries: [
                RemoteFileEntry(path: "docs/a.md", type: "file"),
            ])
        }
        let store = await makeStore(api)
        let model = RemoteFileTreeModel(store: store, directory: "/repo")

        await model.load()
        await model.toggle(model.rows[0].node)
        #expect(model.rows.map(\.node.name) == ["docs", "a.md"])
    }

    @Test("find 失败时回退逐层 list")
    func fallsBackWhenFindFails() async {
        let api = FakeRemoteAPI()
        api.supportsFileFind = true
        api.findFilesHandler = { _, _, _, _ in throw RemoteError("500") }
        api.listDirectoryHandler = { _, _, _ in
            RemoteFileListing(directory: "/repo", entries: [
                RemoteFileEntry(path: "a.txt", type: "file"),
            ])
        }
        let store = await makeStore(api)
        let model = RemoteFileTreeModel(store: store, directory: "/repo")

        await model.load()
        #expect(model.error == nil)
        #expect(model.rows.map(\.node.name) == ["a.txt"])
    }

    @Test("5000 条时标记截断")
    func marksTruncated() async {
        let api = FakeRemoteAPI()
        api.supportsFileFind = true
        api.findFilesHandler = { _, _, _, _ in
            (0..<5000).map { RemoteFileEntry(path: "f\($0).txt", type: "file") }
        }
        let store = await makeStore(api)
        let model = RemoteFileTreeModel(store: store, directory: "/repo")

        await model.load()
        #expect(model.isTruncated)
    }

    @Test("文件大小懒加载")
    func loadsSize() async {
        let api = FakeRemoteAPI()
        api.supportsFileFind = true
        api.findFilesHandler = { _, _, _, _ in [
            RemoteFileEntry(path: "a.txt", type: "file"),
        ] }
        api.fileSizeHandler = { _, _, path in 123 }
        let store = await makeStore(api)
        let model = RemoteFileTreeModel(store: store, directory: "/repo")

        await model.load()
        await model.loadSize(model.rows[0].node)
        #expect(model.row(for: "/repo/a.txt")?.node.byteCount == 123)
    }
}
```

- [ ] **Step 2: 跑测试确认失败**

Run: `... -only-testing:FeralTests/RemoteFileTreeModelTests`

Expected: 编译失败，`RemoteFileTreeModel` 不存在，`supportsFileFind` 不存在。

- [ ] **Step 3: 实现 store 能力**

- `chooseAddress` 改为 `async throws -> (String, RemoteServerInfo)`；`connect` 解构后 `serverInfo = info`。
- 增加：

```swift
private(set) var serverInfo: RemoteServerInfo?
var supportsFileFind: Bool { api.supportsFileFind }
var supportsFileUpload: Bool {
    guard let tmp = serverInfo?.paths?.tmp else { return false }
    return !tmp.isEmpty
}
var supportsRawDownload: Bool { api.supportsFileFind }
func findFiles(directory: String, limit: Int = 5000) async throws -> [RemoteFileEntry] {
    try await api.findFiles(server: server, directory: directory, query: "", limit: limit)
}
func fileSize(directory: String, path: String) async throws -> Int64? {
    try await api.fileSize(server: server, directory: directory, path: path)
}
func readFileData(directory: String, path: String) async throws -> Data {
    try await api.readFileData(server: server, directory: directory, path: path)
}
```

- [ ] **Step 4: 实现 RemoteFileTreeModel**

- `load()`：`supportsFileFind` 为 true 时调 `store.findFiles`；`findFiles` 抛错时回退 `store.listFiles(directory:path:directory)`；不支持 find 时直接用 `listFiles`；`entries.count == 5000` 时 `isTruncated = true`。建树放到 `Task.detached` 或 `nonisolated` helper，主线程只接收结果。
- `toggle`：目录展开/收起；若 `children == nil` 且不支持 find，则调 `store.listFiles` 加载该目录，合并进树。
- `loadSize`：仅文件；`store.fileSize` 成功后写入节点 `byteCount`，并重建 rows。失败静默（不阻塞树）。
- 所有树变更在主线程；网络请求在 `Task` 内，避免卡 UI。
- `row(for:)` 从 rows 查；测试用。

- [ ] **Step 5: 跑测试确认通过**

Run: 同 Step 2。

Expected: 3 个测试通过。

- [ ] **Step 6: 提交**

```bash
git add Feral/Features/Remote/RemoteFileTreeModel.swift Feral/Core/Remote/RemoteMonitorStore.swift FeralTests/RemoteFileTreeModelTests.swift
git commit -m "feat(remote): load file trees and sizes"
```

---

### Task 4: 文件树 UI 与入口替换

**Files:**
- Create: `Feral/Features/Remote/RemoteFileTreeView.swift`
- Modify: `Feral/Features/Remote/RemoteFilesView.swift`（保留 `RemoteShellsView`，删 `RemoteFilesView`）
- Modify: `Feral/Features/Remote/RemoteSessionListView.swift:156-168,239-253`
- Modify: `Feral/Features/Remote/RemoteControlView.swift:83-93`
- Test: 编译 + 手动；已有 `RemoteFileTreeModelTests` 覆盖数据。

**Interfaces:**
- Consumes: `RemoteFileTreeModel`、`RemoteMonitorStore.readFile`/`readFileData`。
- Produces:
  - `enum RemoteFileTreeMode { case browse, pick }`
  - `struct RemoteFileTreeView: View`
  - `init(store:directory:mode:onPick:)`，`onPick: (String) -> Void` 默认 `{ _ in }`

- [ ] **Step 1: 写视图**

- `@State private var model: RemoteFileTreeModel`，`init` 用 `State(initialValue:)`。
- `List` + `ForEach(model.rows)`；行内容：
  - 目录：chevron（`chevron.right` 旋转 90° 表示展开）+ `folder` + 名称 + 大小/项数。
  - 文件：按 `UTType` 映射的 `doc.text` / `doc.richtext` / `photo` / `archivebox` / `chevron.left.forwardslash.chevron.right`；名称 + `sizeText`。
  - 缩进 `CGFloat(depth) * 16`；分隔线 `listRowSeparator(.visible)`；行高至少 44。
- `.navigationTitle("全部文件 (\(model.fileCount))")`；browse 模式 toolbar 放 `arrow.down.to.line`；pick 模式放 `取消`。
- 点击目录 `Task { await model.toggle(node) }`；点击文件：
  - browse：`isText` -> `store.readFile` 预览 sheet；否则 `store.readFileData` 写临时文件并 `RemoteShareSheet(items: [url])`。
  - pick：`onPick(node.path)` + `dismiss()`。
- 长按菜单：预览/下载/插入 @。
- 下载全部：先统计文件数和已知总大小，超过 20 个文件或 100 MB 时弹确认；遍历树内文件，`readFileData` 并发上限 4，写到临时目录保留相对路径，最后 `RemoteShareSheet(items: urls)`；失败汇总提示。
- `model.isTruncated` 时列表底部显示「文件过多，仅显示前 5000 项」。
- 空/加载/错误状态；`.task { await model.load() }`；`.refreshable { await model.load() }`。
- 大列表用 `List` 的懒加载，不要在 body 里递归构造整棵树。

- [ ] **Step 2: 替换入口**

- `RemoteSessionListView` 的 `browsingFiles` sheet 改为 `NavigationStack { RemoteFileTreeView(store: store, directory: target.directory, mode: .browse) }`，保留关闭按钮。
- `RemoteControlView` 的 `NavigationLink` 改为 `RemoteFileTreeView(..., mode: .browse)`。
- 删除 `RemoteFilesView` 结构体；`RemoteShellsView` 留在原文件。

- [ ] **Step 3: 编译**

Run: `make build`

Expected: 编译通过。

- [ ] **Step 4: 手动验证**

模拟器连本机 OpenCode：
- 打开项目文件按钮：标题「全部文件 (N)」，目录可展开/收起，文件有图标和大小。
- 点文本文件能预览；点二进制文件能弹 share sheet。
- 深色模式下分隔线和图标正常。
- 展开 500+ 项目的目录不卡顿。

- [ ] **Step 5: 提交**

```bash
git add Feral/Features/Remote/RemoteFileTreeView.swift Feral/Features/Remote/RemoteFilesView.swift Feral/Features/Remote/RemoteSessionListView.swift Feral/Features/Remote/RemoteControlView.swift
git commit -m "feat(remote): replace file list with expandable tree"
```

---

### Task 5: 上传 API 与文件名处理

**Files:**
- Create: `Feral/Core/Remote/RemoteFileUpload.swift`
- Modify: `Feral/Core/Remote/RemoteClient.swift:4-54`（协议）、`Feral/Core/Remote/RemoteClient.swift`（上传实现）
- Modify: `Feral/Core/Remote/Kimi/KimiClient+Files.swift`（默认不支持）
- Modify: `FeralTests/FakeRemoteAPI.swift`
- Test: `FeralTests/RemoteFileUploadTests.swift`

**Interfaces:**
- Consumes: `RemoteServerInfo.Paths.tmp`。
- Produces:
  - `RemoteAPI.uploadFile(server:directory:sourceURL:name:tmp:progress:) async throws -> String`
  - `RemoteFileUpload.sanitizedName(_:) -> String`
  - `RemoteFileUpload.targetPath(tmp:name:id:) -> String`

- [ ] **Step 1: 写失败测试**

```swift
import Foundation
import Testing

@testable import Feral

@Suite("远程文件上传", .serialized)
struct RemoteFileUploadTests {
    private let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")

    @Test("文件名清洗")
    func sanitizesName() {
        #expect(RemoteFileUpload.sanitizedName("a/b:c.txt") == "a_b_c.txt")
        #expect(RemoteFileUpload.sanitizedName("训练 计划.md") == "训练 计划.md")
    }

    @Test("目标路径带 uuid 目录")
    func buildsTargetPath() {
        let id = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        #expect(
            RemoteFileUpload.targetPath(tmp: "/tmp/oc", name: "a.txt", id: id)
                == "/tmp/oc/uploads/00000000-0000-0000-0000-000000000001/a.txt"
        )
    }

    @Test("octet-stream 上传并返回服务端路径")
    func uploads() async throws {
        let source = FileManager.default.temporaryDirectory
            .appendingPathComponent("feral-upload-\(UUID().uuidString).txt")
        try Data("hello".utf8).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }

        MockRemoteServer.respond { request in
            #expect(request.httpMethod == "POST")
            #expect(request.url?.path == "/api/experimental/fs/write")
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/octet-stream")
            let components = try #require(URLComponents(url: request.url!, resolvingAgainstBaseURL: false))
            let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            #expect(query["location[directory]"] == "/repo")
            #expect(query["path"]?.hasPrefix("/tmp/oc/uploads/") == true)
            #expect(query["path"]?.hasSuffix("/a.txt") == true)
            return (200, Data(#"{"data":{"path":"/tmp/oc/uploads/x/a.txt"}}"#.utf8))
        }

        let client = RemoteClient(session: MockRemoteServer.session())
        let path = try await client.uploadFile(
            server: server, directory: "/repo", sourceURL: source,
            name: "a.txt", tmp: "/tmp/oc", progress: { _ in }
        )
        #expect(path == "/tmp/oc/uploads/x/a.txt")
    }
}
```

- [ ] **Step 2: 跑测试确认失败**

Run: `... -only-testing:FeralTests/RemoteFileUploadTests`

Expected: 编译失败，`RemoteFileUpload` / `uploadFile` 不存在。

- [ ] **Step 3: 实现**

- `RemoteFileUpload`：
  - `sanitizedName` 把 `/`、`:`、控制字符替换为 `_`，空名回退 `file`。
  - `targetPath` 去掉 tmp 尾部 `/`，拼 `uploads/<uuid.lowercased()>/<name>`。
- `RemoteClient.uploadFile`：
  - `makeRequest(path: "/api/experimental/fs/write", query: [location[directory], path], method: "POST", body: nil, timeout: 120)`。
  - 设置 `Content-Type: application/octet-stream`、`Accept: application/json`。
  - `session.upload(for: fromFile:)`，progress 通过 `URLSessionTaskDelegate` 的 `didSendBodyData` 转成累计字节。
  - 解析 `DataPayload<WrittenFilePayload>`，返回 `data.path`。
  - 取消时抛 `CancellationError`。
- `RemoteMonitorStore` 增加包装：`func uploadFile(directory:sourceURL:name:progress:)`，从 `serverInfo.paths.tmp` 取 tmp，缺失时抛「这台电脑的 OpenCode 需要更新后才支持上传」。
- `KimiClient` 用默认实现（抛不支持）。

- [ ] **Step 4: 跑测试确认通过**

Run: 同 Step 2。

Expected: 3 个测试通过。

- [ ] **Step 5: 提交**

```bash
git add Feral/Core/Remote/RemoteFileUpload.swift Feral/Core/Remote/RemoteClient.swift Feral/Core/Remote/Kimi/KimiClient+Files.swift FeralTests/FakeRemoteAPI.swift FeralTests/RemoteFileUploadTests.swift
git commit -m "feat(remote): upload phone files to server tmp"
```

---

### Task 6: 输入条文件 chip、选择 sheet、上传入口

**Files:**
- Create: `Feral/Features/Remote/RemoteFileAttachment.swift`
- Modify: `Feral/Features/Chat/ChatComposer.swift:6-29,233-279,400-452`
- Modify: `Feral/Features/Remote/RemoteSessionView.swift:1-20,127-190,559-577,625-648`
- Modify: `Feral/Features/Remote/RemoteSessionListView.swift`（如需要复用 pick sheet）
- Test: `FeralTests/RemoteFileAttachmentTests.swift`

**Interfaces:**
- Consumes: Task 3 `supportsFileUpload`、Task 5 `uploadFile`、Task 4 `RemoteFileTreeView`。
- Produces:
  - `RemoteFileAttachment`（`id/name/mime/absolutePath/relativePath/sourceURL/status`）
  - `status: .uploading(sent: Int64) / .ready / .failed(String)`
  - `var reference: RemoteFileReference?`
  - `var blocksSend: Bool`
  - `ChatComposer` 新参数：`remoteFiles`、`onRemoveRemoteFile`、`onRetryRemoteFile`、`onPickRemoteFiles`、`onUploadRemoteFiles`、`allowsRemoteUpload`

- [ ] **Step 1: 写失败测试**

```swift
import Foundation
import Testing

@testable import Feral

@Suite("远程文件附件状态")
struct RemoteFileAttachmentTests {
    @Test("ready 才生成引用，上传中/失败阻止发送")
    func states() {
        let ready = RemoteFileAttachment(
            id: UUID(), name: "a.txt", mime: "text/plain",
            absolutePath: "/tmp/oc/a.txt", relativePath: nil, status: .ready
        )
        #expect(ready.reference?.path == "/tmp/oc/a.txt")
        #expect(!ready.blocksSend)

        let uploading = RemoteFileAttachment(
            id: UUID(), name: "a.txt", mime: "text/plain",
            absolutePath: nil, relativePath: nil, status: .uploading(sent: 10)
        )
        #expect(uploading.reference == nil)
        #expect(uploading.blocksSend)

        let failed = RemoteFileAttachment(
            id: UUID(), name: "a.txt", mime: "text/plain",
            absolutePath: nil, relativePath: nil, status: .failed("offline")
        )
        #expect(failed.blocksSend)
    }
}
```

- [ ] **Step 2: 跑测试确认失败**

Run: `... -only-testing:FeralTests/RemoteFileAttachmentTests`

Expected: 编译失败，类型不存在。

- [ ] **Step 3: 实现模型**

- `RemoteFileAttachment` 放 `Features/Remote`，`@MainActor` 不需要；`Sendable` 可不加，视图内使用。`sourceURL` 保存本地文件，失败重试用；init 默认 `nil`。
- `reference` 只在 `.ready` 且有 `absolutePath` 时返回 `RemoteFileReference(name:mime:path:)`。
- `blocksSend = status != .ready`。

- [ ] **Step 4: 改 ChatComposer**

- 新参数默认值：`remoteFiles: [RemoteFileAttachment] = []`、`onRemoveRemoteFile: (UUID) -> Void = { _ in }`、`onRetryRemoteFile: (UUID) -> Void = { _ in }`、`onPickRemoteFiles: () -> Void = {}`、`onUploadRemoteFiles: () -> Void = {}`、`allowsRemoteUpload = false`。
- remote plus menu 顺序：照片、选择文件、上传文件（`allowsRemoteUpload` 为 true 才显示）、命令、提及文件。
- `attachmentStrip` 先渲染 `attachments`，再渲染 `remoteFiles`；远程 chip 显示：
  - 上传中：ProgressView + 百分比；
  - 失败：红色感叹号 + 文件名 + 重试按钮 `onRetryRemoteFile(id)`；
  - ready：doc 图标 + 文件名 + 移除。
- `isVoiceFieldEmpty` 和 `canSend` 计入 `remoteFiles`；`remoteFiles.contains(where: \.blocksSend)` 时发送禁用。
- 动画 `value: remoteFiles.count`。

- [ ] **Step 5: 改 RemoteSessionView**

- `@State private var remoteFiles: [RemoteFileAttachment] = []`
- `@State private var uploadTasks: [UUID: Task<Void, Never>] = [:]`
- `@State private var isPickingRemoteFiles = false`
- `@State private var isImportingRemoteFiles = false`
- `.sheet(isPresented: $isPickingRemoteFiles) { NavigationStack { RemoteFileTreeView(store: store, directory: session.directory, mode: .pick) { path in insertMention(path) } } }`
- `.fileImporter(isPresented: $isImportingRemoteFiles, allowedContentTypes: [.item], allowsMultipleSelection: true)`：
  - 最多 10 个；单文件 >100 MB toast；`url.startAccessingSecurityScopedResource()`，上传结束 `defer stop`；创建 chip `.uploading(sent: 0)`（带 `sourceURL`）；`Task` 调 `store.uploadFile`，progress 更新 chip，成功 `.ready`，失败 `.failed`；`uploadTasks[id]` 保存任务。
- `insertMention(path)`：`draft += (draft.isEmpty ? "" : " ") + "@\(path) "`。
- `removeRemoteFile(id)`：`uploadTasks[id]?.cancel()`、移除任务和 chip。
- `retryRemoteFile(id)`：从 chip 取 `sourceURL`，重置 `.uploading(sent: 0)`，重新起 Task。
- `ChatComposer` 调用传入新参数；`onPickRemoteFiles: { isPickingRemoteFiles = true }`、`onUploadRemoteFiles: { isImportingRemoteFiles = true }`、`onRetryRemoteFile: retryRemoteFile`、`allowsRemoteUpload: store.supportsFileUpload`。
- `send` 前 guard `remoteFiles.allSatisfy(!blocksSend)`，否则 toast「等文件上传完成」；发送后清空 `remoteFiles` 和 `uploadTasks`。

- [ ] **Step 6: 跑测试与编译**

Run: `... -only-testing:FeralTests/RemoteFileAttachmentTests` 和 `make build`。

Expected: 测试通过，App 编译通过。

- [ ] **Step 7: 手动验证**

- 加号 → 选择文件：树可展开，点文件插入 `@相对路径`。
- 加号 → 上传文件：选一个文本和一个大文件，chip 显示进度；上传完成后发送按钮恢复。
- 取消上传/删除 chip；上传失败时发送禁用。
- 上传完成后发送，agent 能读到文件。

- [ ] **Step 8: 提交**

```bash
git add Feral/Features/Remote/RemoteFileAttachment.swift Feral/Features/Chat/ChatComposer.swift Feral/Features/Remote/RemoteSessionView.swift FeralTests/RemoteFileAttachmentTests.swift
git commit -m "feat(remote): attach selected and uploaded files in composer"
```

---

### Task 7: 发送格式、历史、缓存与 outbox

**Files:**
- Modify: `Feral/Core/Remote/RemoteModels.swift:455-498`（`RemoteMessage.files`）
- Modify: `Feral/Core/Remote/RemoteClient.swift:449-478`（prompt）、`:756-840`（message 解码）、`:1048-1061`（MessagePayload）
- Modify: `Feral/Core/Remote/Kimi/KimiClient+Prompts.swift:4-11`（签名加 `files`，Kimi 忽略）
- Modify: `Feral/Core/Remote/RemoteCache.swift:5-82`
- Modify: `Feral/Core/Remote/RemoteMonitorStore.swift:455-479`（outbox）、`:680-719`（send）
- Modify: `Feral/Features/Remote/RemoteTranscriptView.swift:52-92`
- Modify: `FeralTests/FakeRemoteAPI.swift:52`（promptHandler）
- Update call sites: `FeralTests/RemoteFilesShellCacheTests.swift:106`、`FeralTests/RemoteMonitorStoreTests.swift:380,393`、`FeralTests/KimiPromptTests.swift:30,57,96`、`FeralTests/RemoteClientTests.swift:200`
- Test: `FeralTests/RemoteFileSendTests.swift`

**Interfaces:**
- Consumes: Task 1 `RemoteFileReference`。
- Produces:
  - `RemoteMessage.files: [RemoteFileReference]`
  - `RemoteAPI.prompt(..., files: [RemoteFileReference], ...)`（协议签名变化）
  - `RemoteFileReference.referenceLine(_:)`
  - `RemoteFileReference.modelText(_:files:)`
  - `RemoteFileReference.strippingReferenceLines(_:files:)`
  - `RemoteOutboxItem.files`、`RemoteCachedMessage.files`

- [ ] **Step 1: 写失败测试**

```swift
import Foundation
import Testing

@testable import Feral

@Suite("远程文件发送与历史", .serialized)
struct RemoteFileSendTests {
    private let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")
    private let file = RemoteFileReference(name: "a.txt", mime: "text/plain", path: "/tmp/oc/a.txt")

    @Test("reference line 生成与剥离")
    func referenceLines() {
        #expect(RemoteFileReference.referenceLine(file) == "Attached file: `/tmp/oc/a.txt`")
        #expect(
            RemoteFileReference.modelText("hi", files: [file])
                == "hi\nAttached file: `/tmp/oc/a.txt`"
        )
        #expect(
            RemoteFileReference.strippingReferenceLines(
                "hi\nAttached file: `/tmp/oc/a.txt`", files: [file]
            ) == "hi"
        )
    }

    @Test("用户消息从 metadata.attachments 重建文件 chip")
    func decodesHistoryFiles() async throws {
        MockRemoteServer.json(#"""
        {"data":[{"id":"m1","type":"user","text":"hi\nAttached file: `/tmp/oc/a.txt`","metadata":{"attachments":[{"name":"a.txt","mime":"text/plain","path":"/tmp/oc/a.txt"}]}}],"cursor":{}}
        """#)
        let client = RemoteClient(session: MockRemoteServer.session())
        let page = try await client.messagesPage(server: server, sessionID: "s1", cursor: nil)
        #expect(page.messages.first?.text == "hi")
        #expect(page.messages.first?.files == [file])
    }

    @Test("outbox 保留文件引用，旧 JSON 仍可解码")
    func outboxFilesRoundTrip() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("feral-outbox-file-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = RemoteCache(root: root)

        cache.saveOutbox([
            RemoteOutboxItem(
                id: "o1", sessionID: "s1", text: "hi",
                delivery: .queue, files: [file]
            )
        ])
        #expect(cache.loadOutbox().first?.files == [file])

        try Data(#"[{"id":"o0","sessionID":"s1","text":"旧","delivery":"queue"}]"#.utf8)
            .write(to: root.appendingPathComponent("outbox.json"))
        #expect(cache.loadOutbox().first?.files == [])
    }

    @Test("prompt 发送 metadata.attachments 而不是 files")
    func promptBody() async throws {
        MockRemoteServer.json(#"{"data":{"id":"p1","status":"running"}}"#)
        let client = RemoteClient(session: MockRemoteServer.session())

        _ = try await client.prompt(
            server: server, sessionID: "s1", text: "hi",
            images: [], files: [file], delivery: nil, messageID: "m1"
        )

        let body = try #require(MockRemoteServer.lastRequest?.httpBody)
        let text = String(decoding: body, as: UTF8.self)
        #expect(text.contains(#""metadata""#))
        #expect(text.contains(#""attachments""#))
        #expect(text.contains(#""path":"/tmp/oc/a.txt""#))
        #expect(!text.contains(#""files""#))
    }
}
```

- [ ] **Step 2: 跑测试确认失败**

Run: `... -only-testing:FeralTests/RemoteFileSendTests`

Expected: 编译失败，`files` 参数/属性不存在。

- [ ] **Step 3: 实现模型与 prompt**

- `RemoteMessage` 加 `var files: [RemoteFileReference] = []`，init 加参数（默认 `[]`）。
- `RemoteFileReference` 加静态 helper；reference line 必须精确匹配官方格式。
- `RemoteAPI.prompt` 增加 `files: [RemoteFileReference]`；`RemoteClient.prompt` body 增加 `metadata.attachments`，同时 `text` 设置为 `RemoteFileReference.modelText(text, files: files)`。
- `MessagePayload` 增加 `metadata: MetadataPayload?`，`MetadataPayload.attachments: [RemoteFileReference]?`；`message(from:)` 用户分支读 files、剥离 reference line。
- `RemoteMonitorStore.send` 增加 `files:`；乐观消息带 files；调用 `api.prompt(..., files: files, ...)`；失败写入 outbox 时带 files。
- `flushOutbox` 发送 `item.files`；发送前对每个 file 调 `api.fileSize`，404 时从 item 移除并保留文本，`sendError` 提示「文件已过期，请重新上传」。
- `RemoteOutboxItem` / `RemoteCachedMessage` 加 `files`，自定义 decoder 用 `decodeIfPresent` 兼容旧 JSON。
- `RemoteTranscriptView` 用户消息在文本下方显示文件 chip（doc 图标 + name），点击 `onOpenFile(file.path)`。

- [ ] **Step 4: 更新测试替身与调用点**

`FakeRemoteAPI.promptHandler` 签名加 `[RemoteFileReference]`；`promptCalls` 记录 files；更新 Task 1 列出的 4 个测试闭包。

- [ ] **Step 5: 跑测试确认通过**

Run: `... -only-testing:FeralTests/RemoteFileSendTests`，再跑受影响的测试类。

Expected: 4 个测试通过，旧测试全部编译通过。

- [ ] **Step 6: 提交**

```bash
git add Feral/Core/Remote/RemoteModels.swift Feral/Core/Remote/RemoteClient.swift Feral/Core/Remote/RemoteCache.swift Feral/Core/Remote/RemoteMonitorStore.swift Feral/Features/Remote/RemoteTranscriptView.swift FeralTests/FakeRemoteAPI.swift FeralTests/RemoteFileSendTests.swift FeralTests/RemoteFilesShellCacheTests.swift FeralTests/RemoteMonitorStoreTests.swift FeralTests/KimiPromptTests.swift
git commit -m "feat(remote): send file references and restore them in history"
```

---

### Task 8: Kimi 降级、清理与整体验证

**Files:**
- Modify: `Feral/Core/Remote/Kimi/KimiClient+Files.swift`
- Modify: `Feral/Features/Remote/RemoteFileTreeView.swift`（按 `store.supportsFileFind` / `supportsFileUpload` 隐藏按钮）
- Modify: `Feral/Features/Remote/RemoteSessionView.swift`（Kimi 上传入口隐藏）
- Test: `FeralTests/RemoteFileTreeModelTests.swift` 增加 Kimi 用例

**Interfaces:**
- Consumes: Task 3 能力位、Task 4 UI、Task 5 上传。
- Produces: 能力矩阵按 spec 生效。

- [ ] **Step 1: 写失败测试**

```swift
@Test("Kimi 不支持 find/上传，走逐层加载")
func kimiCapabilities() async {
    let api = FakeRemoteAPI()
    api.supportsFileFind = false
    api.listDirectoryHandler = { _, _, _ in
        RemoteFileListing(directory: "/repo", entries: [])
    }
    let store = await makeStore(api)
    #expect(!store.supportsFileFind)
    #expect(!store.supportsFileUpload)
}
```

- [ ] **Step 2: 跑测试确认失败/通过**

Run: `... -only-testing:FeralTests/RemoteFileTreeModelTests`

Expected: 如果能力位未接好，失败；接好后通过。

- [ ] **Step 3: 实现隐藏与回退**

- `RemoteFileTreeView`：
  - `store.supportsFileUpload == false` 时上传按钮不出现（由 composer 控制）。
  - `store.supportsFileFind == false` 时仍显示树，但走 Task 3 的逐层加载。
  - Kimi 的二进制下载/下载全部隐藏：`store.server.provider == .kimiCode` 或 `store.supportsRawDownload == false`（Task 3 已加）。
  - 选择模式仍插入 `@path`。
- `RemoteSessionView`：`allowsRemoteUpload: store.supportsFileUpload`；Kimi 不显示上传。
- `KimiClient` 保持默认 `findFiles`/`fileSize`/`readFileData`/`uploadFile`；`supportsFileFind` 为 false。

- [ ] **Step 4: 全量验证**

Run:
```bash
make generate
make test
```

Expected: 全部测试通过；如果只有既有失败，记录名字并确认与本次改动无关。

- [ ] **Step 5: 手动回归**

- OpenCode：树、预览、下载、下载全部、选择插入、上传、发送、重进会话看历史 chip。
- Kimi：树逐层展开、文本预览、选择插入；没有上传/二进制下载按钮。
- 断网：树显示错误/重试；上传 chip 失败；重连 outbox 补发。
- 深色/浅色、大字体、横屏。

- [ ] **Step 6: 提交**

```bash
git add Feral/Core/Remote/Kimi/KimiClient+Files.swift Feral/Features/Remote/RemoteFileTreeView.swift Feral/Features/Remote/RemoteSessionView.swift FeralTests/RemoteFileTreeModelTests.swift
git commit -m "feat(remote): gate file tree features by provider"
```
