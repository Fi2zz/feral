# 远程会话发图（短设计）

日期：2026-12-06
状态：待批准

## 背景与目标

远程会话的输入条目前固定 `imagesAllowed: false`，只能发文字。目标：在 iPhone 上选照片（最多 4 张），
和文字一起发给电脑上的 OpenCode；只发图、不写字也可以。发送后能在会话里看到发出的图。

## 范围

做：

- 远程输入条的加号菜单增加「照片」入口。
- 复用 `ImageLoader`（长边 2048、JPEG 0.8）和 `PendingAttachment` 做压缩与预览。
- 发送失败时图片随 outbox 一起落盘，重试时带上图片。
- 会话 transcript 的用户消息显示图片缩略图，点开看大图。
- 服务端回传的 user message 里的图片也解析出来，重连/刷新后仍能看到。

不做：

- 远程文件附件、图片上传到电脑磁盘。
- 按模型是否支持视觉做前端拦截（交给服务端报错）。
- 本地消息缓存（`RemoteCachedMessage`）保存图片，缓存里只保留文字。

## 服务端契约

沿用 OpenCode V2，和官方 iOS 客户端一致：

```json
POST /api/session/{id}/prompt
{
  "id": "msg_…",
  "text": "用户文字，可为空",
  "delivery": "steer",
  "files": [
    { "uri": "data:image/jpeg;base64,…", "name": "image-1.jpg" }
  ]
}
```

服务端回传的 user message 里，`files[]` 带 `mime` 和 base64 `data`（或 `data:` 形式的 `uri`）。

## 方案选择

- **A 内联 data URL（采用）**：图片压缩后直接以 base64 data URL 放进 `files[].uri`。一次请求，
  不需要额外的上传接口，官方 iOS 就是这么发的。代价是请求体较大（每张通常几百 KB，base64 再 +33%）。
- **B 先上传再引用（放弃）**：先 `POST /api/experimental/fs/write` 写到电脑 tmp，再引用路径。
  请求体小，但多一次请求、依赖 `/api/info` 的 `paths.tmp`，失败与重试都要多写一层。

## 实现要点

1. `RemoteModels.swift`
   - 新增 `RemoteImage`（`id: String`、`data: Data`、`mime: String`、`name: String?`，`Codable`）。
   - `RemoteMessage` 增加 `images: [RemoteImage]`，默认空。
2. `RemoteCache.swift`
   - `RemoteOutboxItem` 增加 `images: [RemoteImage]`；旧 `outbox.json` 缺字段时按空数组解码。
   - `RemoteCachedMessage` 不保存图片。
3. `RemoteClient.swift`
   - `prompt` 增加 `images` 参数，body 增加 `files`。
   - `MessagePayload` 增加 `files`；user 消息把 `mime` 为 `image/*` 且有 base64 `data`/`data:` URI 的文件
     解成 `RemoteImage`，id 用 `"{messageID}-img-{index}"`。
4. `RemoteMonitorStore.swift`
   - `send` 增加 `images` 参数；先插本地 pending 气泡（带图片），再请求；失败时连同图片写入 outbox。
   - `flushOutbox` 重试时带上 outbox 里的图片。
5. `ChatComposer.swift`
   - 远程分支的加号菜单增加「照片」按钮（`onPickPhotos`、`imagesAllowed` 已有），
     附件条和发送按钮逻辑不用改。
6. `RemoteSessionView.swift`
   - 新增附件集合、PhotosPicker 选择、`addImages`（复用 `ImageLoader.load`）、错误提示。
   - 发送时把图片转成 `RemoteImage` 传给 store；发送后清空输入和附件。
7. `RemoteTranscriptView.swift`
   - 用户消息有图时显示横向缩略图（无文字就只显示图），点按弹全屏大图。
8. `FeralTests/FakeRemoteAPI.swift` 与相关用例同步 `prompt` 新参数，并增加：
   - store 发图时本地气泡带图、prompt 收到图片、失败进 outbox、重试带图；
   - client 编码 body 含 data URL、解码 user message 的图片。
