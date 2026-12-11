# 远程会话发图 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 让远程会话输入条可以选照片、随文字（或单独）发给电脑上的 OpenCode，并在会话里看到发出的图片。

**Architecture:** 图片用 `ImageLoader` 压缩成 JPEG，以 `data:` URL 内联进 `POST /api/session/{id}/prompt` 的 `files`；服务端回传的 user message 从 `files[]` 解回图片。发送失败时图片随 outbox 落盘重试。

**Tech Stack:** SwiftUI / Observation / URLSession / Swift Testing（iOS 26）

**Spec:** `docs/superpowers/specs/2026-12-06-remote-image-prompt-design.md`

## Global Constraints

- 复用 `ImageLoader`：最多 4 张、长边 2048、JPEG 0.8；复用 `PendingAttachment`。
- 图片只内联，不调用 `/api/experimental/fs/write`。
- 只发图不写字是合法输入；`text` 可以为空字符串。
- 旧 `outbox.json` 没有 `images` 字段时必须仍能解码。
- 本地消息缓存 `RemoteCachedMessage` 不保存图片。
- 所有中文文案沿用现有风格。

## Review Focus

- 只选图、不输入文字时，发送按钮可用且请求体为 `text: ""` + `files: [...]`。
- 发送失败后重试，图片必须还在，不能只补发文字。
- 旧版本写下的 `outbox.json`（无 `images`）在升级后不能丢消息。
- 服务端可能用 `files[].data`、`files[].uri` 或 `files[].source.uri` 三种形态回传 data URL。
- 超过 4 张或解码失败的图片不能崩，也不能悄悄发一张空图。

---

### Task 1: 图片模型与服务端往返

**Files:**
- Modify: `Feral/Core/Remote/RemoteModels.swift`（`RemoteMessage` 附近）
- Modify: `Feral/Core/Remote/RemoteClient.swift`（协议 `RemoteAPI.prompt`、`RemoteClient.prompt`、`MessagePayload` 与 `message(from:)`）
- Modify: `FeralTests/FakeRemoteAPI.swift`
- Modify: `FeralTests/RemoteFilesShellCacheTests.swift`、`FeralTests/RemoteMonitorStoreTests.swift`（`promptHandler` 闭包多一个参数）
- Test: `FeralTests/RemoteClientTests.swift`

**Interfaces:**
- Produces:

```swift
nonisolated struct RemoteImage: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var data: Data
    var mime: String
    var name: String?
}

// RemoteMessage 增加：
var images: [RemoteImage] = []

// RemoteAPI 与 RemoteClient：
func prompt(
    server: RemoteServer, sessionID: String, text: String,
    images: [RemoteImage], delivery: RemoteDelivery?, messageID: String
) async throws
```

- [ ] **Step 1: 写失败测试（client 发送与解码）**

在 `RemoteClientTests` 加两个用例：

```swift
@Test("prompt 把图片内联成 data URL")
func promptEncodesImages() async throws {
    MockRemoteServer.json("", status: 200)
    let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")
    let image = RemoteImage(id: "img-1", data: Data([1, 2, 3]), mime: "image/jpeg", name: "a.jpg")

    try await client().prompt(server: server, sessionID: "s1", text: "", images: [image], delivery: nil, messageID: "msg_1")

    let body = try #require(MockRemoteServer.lastRequest?.bodyData)
    let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
    let files = try #require(json["files"] as? [[String: Any]])
    #expect(files.first?["uri"] as? String == "data:image/jpeg;base64,\(Data([1, 2, 3]).base64EncodedString())")
    #expect(files.first?["name"] as? String == "a.jpg")
}

@Test("user 消息从 files 解出图片")
func decodesUserImages() async throws {
    MockRemoteServer.json(#"""
    {"data":[{"id":"m1","type":"user","text":"","files":[
      {"mime":"image/jpeg","data":"AQID","name":"a.jpg"},
      {"mime":"image/png","uri":"data:image/png;base64,BAU=","name":"b.png"},
      {"mime":"image/webp","source":{"uri":"data:image/webp;base64,Bgc="},"name":"c.webp"}
    ]}]}
    """#)
    let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")

    let messages = try await client().messages(server: server, sessionID: "s1")

    #expect(messages.first?.images.map(\.data) == [Data([1, 2, 3]), Data([4, 5]), Data([6, 7])])
    #expect(messages.first?.images.map(\.mime) == ["image/jpeg", "image/png", "image/webp"])
}
```

`bodyData` 测试辅助：`URLSession` 会把 body 转成 stream，用例里按 `MockRemoteServer.lastRequest` 的 `httpBody` / `httpBodyStream` 两种形态读取（参考 `FeralTests/DeepSeekAsrClientTests.swift:174`）。

- [ ] **Step 2: 运行测试确认失败**

```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/RemoteClientTests
```

Expected: 编译失败，`prompt` 没有 `images` 参数。

- [ ] **Step 3: 实现模型与 client**

- `RemoteImage` 如上；`RemoteMessage` 增加 `images` 参数（默认 `[]`）。
- `RemoteAPI.prompt` 与 `RemoteClient.prompt` 增加 `images` 参数；body 增加可选 `files`，元素 `{uri, name}`，`uri` 为 `"data:\(mime);base64,\(data.base64EncodedString())"`，`name` 用 `name ?? "image-\(index + 1).jpg"`。
- `MessagePayload` 增加：

```swift
private struct UserFilePayload: Decodable {
    var mime: String?
    var data: String?
    var uri: String?
    var name: String?
    var source: Source?
    struct Source: Decodable { var uri: String? }
}
```

- `message(from:)` 的 `user` 分支：对 `payload.files` 中 `mime` 以 `image/` 开头的文件，依次取 `data` 的 base64、`uri` 的 `data:` 前缀后部分、`source.uri` 的 `data:` 前缀后部分；解出的 `Data` 非空才加入 `images`，`id` 为 `"\(payload.id)-img-\(index)"`。
- `FakeRemoteAPI.prompt` 与 `promptCalls` 元组增加 `images`；所有 `promptHandler` 调用方补 `_` 参数。

- [ ] **Step 4: 运行测试确认通过**

```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/RemoteClientTests
```

Expected: PASS。

- [ ] **Step 5: Commit**

```bash
git add Feral/Core/Remote/RemoteModels.swift Feral/Core/Remote/RemoteClient.swift \
  FeralTests/FakeRemoteAPI.swift FeralTests/RemoteClientTests.swift \
  FeralTests/RemoteFilesShellCacheTests.swift FeralTests/RemoteMonitorStoreTests.swift
git commit -m "feat: send and decode inline images in remote prompts"
```

---

### Task 2: outbox 持久化图片 + store 发送

**Files:**
- Modify: `Feral/Core/Remote/RemoteCache.swift`（`RemoteOutboxItem`）
- Modify: `Feral/Core/Remote/RemoteMonitorStore.swift`（`send`、`flushOutbox`）
- Test: `FeralTests/RemoteFilesShellCacheTests.swift`、`FeralTests/RemoteMonitorStoreTests.swift`

**Interfaces:**
- Consumes: `RemoteImage`（Task 1）
- Produces:

```swift
// RemoteOutboxItem 在 delivery 之后增加（旧 JSON 缺字段按空数组）：
var images: [RemoteImage]

// RemoteMonitorStore：
func send(_ text: String, images: [RemoteImage] = [], delivery: RemoteDelivery? = nil) async
```

- [ ] **Step 1: 写失败测试**

`RemoteFilesShellCacheTests` 增加：

```swift
@Test("outbox 往返保留图片，旧 JSON 仍可解码")
func outboxImagesRoundTrip() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("feral-outbox-img-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let cache = RemoteCache(root: root)
    let image = RemoteImage(id: "img", data: Data([9]), mime: "image/jpeg", name: "a.jpg")
    cache.saveOutbox([RemoteOutboxItem(id: "o1", sessionID: "s1", text: "", delivery: .queue, images: [image])])
    #expect(cache.loadOutbox().first?.images == [image])

    // 旧版本写下的 outbox 没有 images 字段。
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data(#"[{"id":"o0","sessionID":"s1","text":"旧","delivery":"queue"}]"#.utf8)
        .write(to: root.appendingPathComponent("outbox.json"))
    #expect(cache.loadOutbox().first?.images == [])
}
```

`RemoteMonitorStoreTests` 增加：

```swift
@Test("只发图的失败消息带图进 outbox，重试仍带图")
@MainActor
func imageOnlySendRetriesWithImages() async {
    let api = FakeRemoteAPI()
    api.promptHandler = { _, _, _, _, _, _ in throw RemoteError("断线了") }
    let store = await connectedStore(api)
    let image = RemoteImage(id: "img", data: Data([1]), mime: "image/jpeg", name: "a.jpg")

    await store.send("", images: [image], delivery: nil)

    #expect(store.messages.last?.images == [image])
    #expect(store.outbox.first?.images == [image])
    #expect(api.promptCalls.last?.images == [image])
    #expect(api.promptCalls.last?.text == "")
}
```

（`connectedStore` 已有，见该文件；若 `promptCalls` 元组是具名参数，按其现有风格取字段。）

- [ ] **Step 2: 运行测试确认失败**

```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/RemoteFilesShellCacheTests -only-testing:FeralTests/RemoteMonitorStoreTests
```

Expected: 编译失败（`images` 参数/字段不存在）。

- [ ] **Step 3: 实现**

- `RemoteOutboxItem` 增加 `images` 并手写 `init(from:)`：`decodeIfPresent(... ) ?? []`；保留成员初始化器，默认 `images: [RemoteImage] = []`。
- `RemoteMonitorStore.send(_:images:delivery:)`：本地 pending `RemoteMessage` 带 `images`；调用 `api.prompt(..., images: images, ...)`；失败时 `outbox.append` 的 `RemoteOutboxItem` 带 `images`。
- `flushOutbox` 调用 `api.prompt(..., images: item.images, ...)`。

- [ ] **Step 4: 运行测试确认通过**

同 Step 2 命令，Expected: PASS。

- [ ] **Step 5: Commit**

```bash
git add Feral/Core/Remote/RemoteCache.swift Feral/Core/Remote/RemoteMonitorStore.swift \
  FeralTests/RemoteFilesShellCacheTests.swift FeralTests/RemoteMonitorStoreTests.swift
git commit -m "feat: keep prompt images through the remote outbox"
```

---

### Task 3: 输入条支持远程选照片

**Files:**
- Modify: `Feral/Features/Chat/ChatComposer.swift`（`plusButton`）
- Modify: `Feral/Features/Remote/RemoteSessionView.swift`
- Verify: build + 手工在模拟器点一次

**Interfaces:**
- Consumes: `RemoteImage`（Task 1）、`RemoteMonitorStore.send(_:images:delivery:)`（Task 2）、`ImageLoader.load(data:)`、`PendingAttachment.image`
- Produces: 无新类型

- [ ] **Step 1: 改 `ChatComposer` 的远程加号菜单**

`isRemote` 分支在命令/提及文件之前加：

```swift
Button {
    onPickPhotos()
} label: {
    Label(imagesAllowed ? "照片" : "照片（当前模型不支持）", systemImage: "photo")
}
.disabled(!imagesAllowed)
```

远程的 accessibility label 保持「插入命令或文件」不变。

- [ ] **Step 2: 在 `RemoteSessionView` 接上附件状态**

- `import PhotosUI`。
- 状态：`@State private var attachments: [PendingAttachment] = []`、`photoSelection: [PhotosPickerItem] = []`、`isPickingPhotos = false`、`attachmentError: String?`。
- `ChatComposer` 调用改为传 `attachments: attachments`、`imagesAllowed: true`、`onRemoveAttachment: { id in attachments.removeAll { $0.id == id } }`、`onPickPhotos: { isPickingPhotos = true }`；`onPickFiles` 保持 `{}`。
- 视图上挂 `.photosPicker(isPresented: $isPickingPhotos, selection: $photoSelection, maxSelectionCount: ImageLoader.maxImages, matching: .images)`、`.onChange(of: photoSelection)`（按剩余名额 `prefix`，异步 `ImageLoader.load(data:)` 追加，失败写 `attachmentError`）、以及显示 `attachmentError` 的 alert。
- `send(_:text:)`：guard 条件改为文字非空或 `attachments` 非空；把 `attachments.compactMap` 成 `RemoteImage`（`id: UUID().uuidString`, `data`, `mime`，用 `PendingAttachment` 的 image data/mimeType）后调用 `store.send(text, images: images, delivery: selectedDelivery)`；发送后清空 `draft` 和 `attachments`。

只发图时不要伪造「请描述图片内容」之类的文字，`text` 保持空串。

- [ ] **Step 3: 编译并手工验证**

```bash
make build
```

Expected: 编译通过。在模拟器打开一台电脑的会话，点加号 → 照片，选 1 张，发送；确认输入条出现缩略图、发送后输入条清空。

- [ ] **Step 4: Commit**

```bash
git add Feral/Features/Chat/ChatComposer.swift Feral/Features/Remote/RemoteSessionView.swift
git commit -m "feat: attach photos in the remote session composer"
```

---

### Task 4: 会话里显示用户图片

**Files:**
- Modify: `Feral/Features/Remote/RemoteTranscriptView.swift`
- Verify: build + 手工看模拟器

**Interfaces:**
- Consumes: `RemoteMessage.images`（Task 1）

- [ ] **Step 1: 用户消息渲染图片**

- 用户分支：`message.images` 非空时在气泡上方（或文字气泡位置）显示横向缩略图，单张最大 180×180、圆角 14，`Image(uiImage:)` + `scaledToFill` + `clipped`。
- 文字为空时只显示图片，不渲染空气泡。
- 点缩略图弹 `sheet`：黑底、`Image` 等比适配、右上角「关闭」，`.presentationDetents([.large])` 或全屏；选中项用 `@State private var preview: RemoteImage?`，用 `Identifiable` 驱动。
- 保持现有失败原因文字（`message.status == .failed`）在图片下方显示。

- [ ] **Step 2: 编译并手工验证**

```bash
make build
```

Expected: 编译通过。模拟器里发一张图后本机气泡立即显示；退出会话再进（缓存只有文字时允许不显示历史图，服务端刷新后应重新出现）。

- [ ] **Step 3: Commit**

```bash
git add Feral/Features/Remote/RemoteTranscriptView.swift
git commit -m "feat: show sent images in the remote transcript"
```

---

### Task 5: 全量验证与收尾

**Files:** 无新增（含上一项 `RemoteComputerView.swift` 刷新按钮）

- [ ] **Step 1: 跑全部测试**

```bash
make test
```

Expected: 无 `error:`、无 `✘`。

- [ ] **Step 2: 确认刷新按钮**

`Feral/Features/Remote/RemoteComputerView.swift` 顶部 trailing 有 `arrow.clockwise`，连接中转旋转、点击走 `store.retry()`，`accessibilityLabel` 为「刷新电脑连接」。

- [ ] **Step 3: Commit**

```bash
git add Feral/Features/Remote/RemoteComputerView.swift
git commit -m "feat: add refresh control to the computer page"
```
