# 远程文件树与手机文件上传设计

日期：2026-12-09
状态：待实现

## 意图

远程会话里现在只有逐级点进去的列表（`RemoteFilesView`），选文件要一层层返回、看不到层级，也没有上传入口。目标是：

1. 用一个可展开/收起的文件树替换现有文件列表，视觉参考用户给的截图：底部 sheet、标题「全部文件 (N)」、目录与文件混排、展开箭头、类型图标、名称与大小。
2. 同一套树支持两个入口：项目/控制面板打开是浏览、预览、下载；输入条加号打开是选择文件，点文件把 `@相对路径` 插入输入框。
3. 远程会话支持从手机 Files/相册外的文件 App 上传任意文件到电脑，并在发送时作为服务端路径附件交给 agent。

## 目标

- 树：一屏内展开/收起目录；目录优先、隐藏文件靠后；显示文件类型图标和大小；记住展开状态直到关闭。
- 浏览：点文本文件预览；点二进制文件下载/分享；右上角下载全部（多文件分享，不额外做 zip）。
- 选择：点文件插入 `@相对路径` 并关闭；支持从树里直接选择，不再受「只列顶层、只显示前 30 个」限制。
- 上传：任意类型、多选、上传进度、取消、失败重试；上传完成后以服务端绝对路径附件发送。
- 不破坏 Kimi Code：新能力按 provider 能力降级。

## 非目标

- 不做服务端文件编辑、删除、重命名、新建文件夹。
- 不做服务端模糊搜索面板（v1 树已经解决浏览；`@` 实时搜索留到后续）。
- 不把文件内容 inline 成 base64（大文件会撑爆请求）。
- 不改变本地 Chat 模式现有的文本附件逻辑。
- 不做后台断点续传；上传随请求生命周期，失败可重试。

## 约束

- 远程 server 是唯一真相；客户端不缓存文件内容，只缓存大小与树结构到本次 sheet 关闭。
- OpenCode V2 接口（本机 opencode 2.4.3 已验证）：
  - `GET /api/fs/find?location[directory]=…&query=&limit=…` 用空 query 递归返回整棵树（files + directories，目录 path 带 `/`）。
  - `GET /api/fs/list?location[directory]=…&path=…` 只列直接子项，返回 `{path,type}`，**不带大小**。
  - `GET /api/fs/read/<path>?location[directory]=…` 支持 `Range: bytes=0-0`，返回 `Content-Range: bytes 0-0/<total>`，可拿单文件大小。
  - `POST /api/experimental/fs/write?location[directory]=…&path=<absolute>`，body 为 `application/octet-stream`，返回 `{"data":{"path":"<absolute>"}}`。
  - `GET /api/info` 返回 `paths.tmp`；没有它视为不支持上传。
- Kimi Code 没有 `fs/find` / `fs/write` 的对应能力：树走逐层 `listDirectory` 懒加载，上传入口隐藏。
- 路径文件不进 prompt 的 `files`（服务端文档标注 `file:` URL 上限 20 MB），统一走 `metadata.attachments` + reference line；`files` 继续只用于图片。
- iOS 最低版本与现有工程一致；只用 SwiftUI + Foundation，不新增第三方包。

## 方案

### 方案 A：整棵树一次拉取（选中）

用 `GET /api/fs/find` 空 query 一次拿回目录树，客户端拼成节点树；展开/收起纯本地，无网络。文件大小按可见行懒加载。

- 优点：一屏完整树、数量准确、展开无等待；和截图一致；实现比懒加载简单。
- 缺点：超大仓库受 `limit` 限制；需要客户端拼路径；大小仍要额外请求。
- 选择：OpenCode 用 A，`limit=5000`；结果数等于 limit 时底部提示「文件过多，仅显示前 5000 项」。

### 方案 B：逐层懒加载（Kimi 回退）

用 `GET /api/fs/list` 在展开目录时加载子项。

- 优点：无总量限制；服务端压力小。
- 缺点：每次展开有网络等待；总数未知；和截图「全部文件 (N)」不完全一致。
- 选择：只作为 Kimi 与旧 server 的回退。

### 方案 C：只做搜索不做树

用 `GET /api/fs/find` 做 `@` 实时搜索。

- 优点：最快定位深层文件。
- 缺点：不满足这次明确要的树 UI。
- 选择：不做；留作后续增强。

上传方案对比：

- **直接 `fs/write` 流式上传（选中）**：路径引用、支持任意大小、可进度/取消。
- base64 inline：不选；请求体膨胀、内存占用高、大文件不可用。

## 设计

### 1. 数据模型

新增（`Feral/Core/Remote/RemoteModels.swift` 或同目录新文件）：

```swift
struct RemoteFileNode: Identifiable, Equatable {
    let id: String          // 绝对路径；目录带尾随 /
    let path: String        // 相对 location 的路径，用于 @ 提及
    let absolutePath: String
    let name: String
    let isDirectory: Bool
    var byteCount: Int64?   // 已知时显示
    var children: [RemoteFileNode]? // 目录：已加载的子项
}
```

新增 `RemoteFileAttachment`（上传/树选共用，输入条 chip）：

```swift
struct RemoteFileAttachment: Identifiable, Equatable {
    let id: UUID
    let name: String
    let mime: String
    let absolutePath: String?   // ready 时
    let relativePath: String?   // 树选时
    var status: Status          // uploading(sent:), ready, failed(message)
}

struct RemoteFileReference: Codable, Equatable, Identifiable {
    var id: String { path }
    let name: String
    let mime: String
    let path: String            // 服务端绝对路径
}
```

### 2. 树构建

- `RemoteMonitorStore.loadFileTree(directory:)` 调 `api.findFiles(directory:query:"",limit:5000)`。
- 返回条目按 `/` 分段建树；目录 path 末尾 `/` 去掉后作为 key；根 `/` 忽略。
- 排序：目录在前、文件在后；非隐藏在前、`.` 开头在后；同组 `localizedStandardCompare`。
- 文件数 = 文件节点数，显示在标题「全部文件 (N)」。
- 大小：
  - 文件：可见时懒加载 `fileSize(absolutePath)`，并发上限 6，缓存到本次 sheet。
  - 目录：子项大小已知时求和；未知时显示「N 项 · 计算中…」，全部已知后显示总大小。
  - 服务端不支持 Range 时退回不显示大小，不阻塞树。
- Kimi/旧 server：`api.supportsFileFind == false` 时用 `listDirectory` 逐层懒加载；目录展开时插入 `loading` 子节点，失败显示重试行。

### 3. UI

新文件 `Feral/Features/Remote/RemoteFileTreeView.swift`，替代 `RemoteFilesView` 的浏览入口：

```
┌─────────────────────────────┐
│           全部文件 (30)   ⬇︎ │
├─────────────────────────────┤
│ ˅  📁 output        536 KB  │
│ ˅  📁 app           536 KB  │
│ ˃  📁 assets        296 KB  │
│     📄 README.md      3 KB  │
│     📄 index.html     8 KB  │
│     …                       │
└─────────────────────────────┘
```

- 使用 `.sheet` + `.presentationDetents([.large])`，顶部 grabber，标题居中。
- 行：展开箭头（目录）、图标（folder / 按扩展名的 doc/text/code/image/archive 等）、名称、大小；缩进按深度，每级 16pt；分隔线内缩进对齐图标。
- 图标按 `UTType(filenameExtension:)` 映射，未知用 `doc`；不用彩色图标，保持截图的黑白灰。
- 根目录默认展开；展开状态存 `Set<String>`，sheet 关闭即丢。
- 点击：
  - 目录：切换展开。
  - 文件（浏览模式）：文本文件 -> 现有预览 sheet；二进制 -> 下载到临时文件并弹 share sheet。
  - 文件（选择模式）：把 `@\(relativePath) ` 追加到输入框，关闭 sheet。
- 长按文件：菜单「预览」「下载」「插入 @」。
- 右上角下载（浏览模式）：把树内所有文件下载到临时目录，多 URL 一起弹 share sheet；超过 20 个文件或 100 MB 时先确认。选择模式右上角改为「取消」。
- 空状态、加载中、错误（带重试）沿用现有中文文案风格。
- 目标文件数很大时，展开/滚动不能卡主线程：树构建和排序在后台，SwiftUI 只渲染当前展开的扁平行。

### 4. 入口

- 项目列表的文件按钮（`RemoteSessionListView.swift:156`）-> browse 模式 sheet。
- 控制面板「文件浏览」（`RemoteControlView.swift:85`）-> browse 模式。
- 输入条加号（`ChatComposer.swift`，remote 分支）新增：
  - 「选择文件」-> pick 模式 sheet。
  - 「上传文件」-> `.fileImporter`。
- `RemoteFilesView` 保留给 Kimi 的旧路径或直接删除；新树覆盖所有入口。

### 5. 上传

- `.fileImporter(allowedContentTypes: [.item], allowsMultipleSelection: true)`；每次最多 10 个，单文件上限 100 MB，超出提示。
- 选择后立即开始上传；chip 显示文件名、进度、取消；失败显示重试/删除。
- 目标路径：`<paths.tmp>/uploads/<uuid>/<sanitized name>`；文件名去掉 `/`、`:`、控制字符，保留中文。
- 请求：新 `RemoteAPI.uploadFile(server:directory:fileURL:name:progress:)`，URLSession `upload(for:fromFile:)` 流式发送，`Content-Type: application/octet-stream`；用现有 `RemoteClient.makeRequest` 的鉴权，但内容类型单独设置。
- 返回 `data.path` 作为 absolutePath；`paths.tmp` 缺失或 404 时不显示上传入口，提示「这台电脑的 OpenCode 需要更新后才支持上传」。
- 发送：
  - 有上传中 chip 时发送按钮禁用，chip 显示进度；全部 ready 后恢复。
  - 失败 chip 不移除，发送保持禁用，直到重试成功或用户删除。
  - 路径附件走桌面端格式：prompt 的 `metadata.attachments` 追加 `{name, mime, path: <absolutePath>}`，文本里加一行 ``Attached file: `<absolutePath>` `` 供模型读取路径。**不使用 prompt 的 `files` 字段**：`files` 只用于图片/结构化 mention，且 `file:` URL 在服务端文档里有 20 MB 上限；走路径引用后 100 MB 上传不会在发送时被拒。
  - 远程消息展示时剥掉这行 reference line，用户只看到自己输入的文字 + 文件 chip。
- 树选文件：同样进 `metadata.attachments`；文本里已经插入 `@relativePath`，不再加 reference line。
- 发送后的文件引用要能重建：`MessagePayload` 解析 `metadata.attachments`，`RemoteMessage` 增加 `files: [RemoteFileReference]`；`RemoteCachedMessage` 和 `RemoteOutboxItem` 持久化同样的引用。历史消息的文件 chip 从 metadata 读，不依赖本次 sheet 的本地状态。
- outbox 重试前检查 `absolutePath` 是否还在：`GET /api/fs/read/...` 带 `Range: bytes=0-0` 成功则重发；404 则把该附件标记为过期，保留文本并提示重新上传。

### 6. Provider 能力矩阵

| 能力 | OpenCode | Kimi Code |
| --- | --- | --- |
| 树数据 | `fs/find` 一次拉全树 | 逐层 `fs:list` 懒加载 |
| 大小 | Range 懒加载 | 不显示 |
| 文本预览 | 有 | 有 |
| 二进制下载 / 下载全部 | 有 | 隐藏 |
| 选择插入 `@path` | 有 | 有 |
| 上传 | `paths.tmp` 存在时显示 | 隐藏 |
| `metadata.attachments` | 发送 | 不发送（Kimi prompt 只支持文本 + base64 图片） |

Kimi 选择模式只插入 `@relativePath` 文本，不生成文件 chip；这样共享 UI 不会出现点了没反应的按钮。

### 7. API 与 store 改动

- `RemoteServerInfo` 增加 `paths.tmp` 解码。
- `RemoteAPI` 增加：
  - `findFiles(server:directory:query:limit:) -> [RemoteFileEntry]`
  - `fileSize(server:directory:path:) -> Int64?`
  - `uploadFile(server:directory:fileURL:name:progress:) -> String`
  - `supportsFileFind` / `supportsUpload` 能力位（默认 false，OpenCode 按 info/tmp 判断）。
- `RemoteClient` 实现上述；`KimiClient` 提供 `findFiles` 的逐层回退或返回空，`uploadFile` 抛「不支持」。
- `RemoteMonitorStore` 增加 `loadFileTree`、`loadFileSize`、`uploadFile`；树 UI 状态放在 `RemoteFileTreeModel`（`@Observable`）里，避免把展开状态塞进全局 store。
- `RemoteClient.prompt` 的 `Body` 增加 `metadata.attachments`（`[RemoteFileReference]`），与现有 images 的 `files` 并存；不把路径文件塞进 `files`。

## 错误与边界

- server 断线：树显示错误 + 重试；上传中断显示失败 chip。
- `fs/find` 返回 500/404：回退逐层 `fs/list`；仍失败显示错误。
- 文件过大/不是文本：浏览时按二进制处理，不尝试 UTF-8 预览。
- 文件名冲突：上传目录按 UUID 隔离，天然不冲突。
- 取消上传：取消 URLSession task，删除 chip，不发送。
- 下载全部失败：逐个文件失败不阻塞其他文件，最后汇总「N 个文件下载失败」。

## 测试

- 树构建：路径拆分、目录/文件排序、隐藏文件靠后、根节点忽略、limit 截断提示。
- 大小格式化：B/KB/MB、未知、文件夹求和。
- 上传：文件名清洗、目标路径、MIME、prompt `metadata.attachments` 结构、reference line 剥离。
- 历史与 outbox：从 `metadata.attachments` 重建文件 chip；缓存/outbox 保留引用；重试时路径 404 标记过期。
- 选择：插入 `@relativePath`、去重、末尾空格。
- provider 能力：OpenCode 有 `paths.tmp` 才显示上传；Kimi 不显示上传/二进制下载/下载全部；`fs/find` 不可用时回退。
- 手动：大仓库展开滚动、弱网上传取消/重试、二进制文件下载分享、深色/浅色。

## 留给实现者

- 具体图标映射表、行高/缩进数值、sheet detent。
- 大小请求的并发数与是否对超过 200 个文件的仓库关闭自动大小。
- 「下载全部」是否要限制总大小；v1 用多 URL 分享，不做 zip。
- 是否在后续版本加 `@` 实时搜索和结构化 mention 范围。
