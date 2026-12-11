# DeepSeekTools

DeepSeek 语音工具（ASR / TTS）的 Foundation-only Swift 包，App 与测试共用同一份客户端。

## 用法

```swift
import DeepSeekTools

let client = DeepSeekToolsClient(apiKey: key)
let text = try await client.transcribe(fileURL: wavURL)
```

失败抛 `DeepSeekToolsError`，只给结构化原因（`feature` / `kind` / `status` / `code` / `message`）；
面向用户的中文文案由 App 侧决定，包里不写提示语。

## Milestone

- ASR：`transcribe(fileURL:)`，整段 WAV 上传，返回整段文字。
- TTS：WebSocket 实时合成（占位，后续里程碑）。
