# DeepSeek TTS 语音播报 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 给 Feral 接上 DeepSeek TTS：开关记住后自动实时朗读助手正文，生成完成的消息可单独点播，同时把 ASR/TTS 抽成仓库内的 `DeepSeekTools` Swift Package。

**Architecture:** 新建 `Packages/DeepSeekTools`（Foundation-only）统一 ASR 和 TTS；PCM 播放 vendor 上游 MIT 的 `StreamTTSCore`（`StreamingAudioPipeline`），App 侧只写 provider 和音频会话胶水。`TtsSpeaker` 观察 `ChatStore.streamingText` / `isSending`，经断句器把正文喂给 WebSocket TTS 会话；流式只读正文，历史/刚完成的助手消息通过同一个 `TtsSpeaker.speak` 点播。

**Tech Stack:** Swift 6 toolchain（Swift 5 language mode）、SwiftUI、SwiftData、AVFoundation、URLSessionWebSocketTask、Swift Testing。

**Spec:** `docs/superpowers/specs/2026-12-09-deepseek-tts-design.md`

## Global Constraints

- App deployment target：iOS 26；包平台：iOS 16 / macOS 13；`DeepSeekTools` 用 `swift-tools-version: 6.0` + Swift 5 语言模式；vendored `StreamTTSCore` 保持上游 `swift-tools-version: 5.9`。
- `DeepSeekTools` 只依赖 Foundation，不 import SwiftUI / SwiftData / AVFoundation / 钥匙串；不新增第三方依赖。
- `StreamTTSCore` 从 `joostmbakker/StreamTTS` commit `da1c4bc78c11c606bc7caaf4b960a950582559dd` vendor，MIT，只保留 core，不带 gRPC / ElevenLabs / Google Cloud。
- TTS 参数固定：`voice_id=stella`、`format=pcm`、`filter_markdown=true`；PCM 为 24 kHz、16 位、单声道、小端。
- 只朗读助手消息的 `content`，永不朗读 `reasoning`、搜索记录、子代理轨迹、附件名。
- 钥匙串 service `com.fi2zz.feral.asr`、account `DEEPSEEK_ASR_API_KEY` 保持不变；ASR/TTS 共用这一把 Key。
- 计费字符：汉字 2、其他 1；单条 WS 会话累计 9,000 字符就换新会话。
- 用户可见文案用中文；TTS 失败只影响播报，不影响聊天正文、落库或发送。
- 播报提示一律非模态；`.missingKey` 每次启动最多一次，`.failed` 每轮最多一次。
- 正在生成的流式行没有喇叭按钮；只有已落库的助手消息可以点播。

## Review Focus

- 长回答迟迟没有句号、或整段没有标点：第一声仍要尽快出来，不能等整段结束；300 字无标点必须被切开。（Task 3 硬上限用例）
- 纯代码 / 纯 mermaid 回答：不能朗读代码，按钮禁用，也不应建立 TTS 连接。（Task 3 `hasSpeakableContent` + Task 5 空文本用例）
- 回答刚结束、音频尾巴还在播：刚出现的气泡按钮必须显示「停止」，点它是停而不是从头重读。（Task 5 bind 用例）
- 播报中途关开关 / 离开会话 / 退后台：必须立刻静音且不会在下一批 `feed` 里恢复；重新打开也不补读本轮。（Task 5 mute 用例 + Task 6 停止接线）
- 缺 Key / Key 失效 / 服务报错：聊天照常，只出现一次非模态提示，不反复弹窗。（Task 1 错误映射 + Task 5 notice 去重用例）

---

### Task 1: 抽出 `DeepSeekTools` 包并迁移 ASR

**Files:**
- Create: `Packages/DeepSeekTools/Package.swift`
- Create: `Packages/DeepSeekTools/README.md`
- Create: `Packages/DeepSeekTools/Sources/DeepSeekTools/DeepSeekToolsError.swift`
- Create: `Packages/DeepSeekTools/Sources/DeepSeekTools/DeepSeekToolsClient.swift`
- Create: `Packages/DeepSeekTools/Sources/DeepSeekTools/DeepSeekAsr.swift`
- Create: `Packages/DeepSeekTools/Tests/DeepSeekToolsTests/DeepSeekAsrTests.swift`
- Create: `Feral/Core/Voice/DeepSeekVoiceErrorText.swift`
- Create: `FeralTests/DeepSeekVoiceErrorTextTests.swift`
- Modify: `project.yml`
- Modify: `Makefile`
- Modify: `Feral/Features/Chat/VoiceInputController.swift`
- Rename: `Feral/Core/Voice/AsrKeyStore.swift` → `Feral/Core/Voice/DeepSeekVoiceKeyStore.swift`
- Delete: `Feral/Core/Voice/DeepSeekAsrClient.swift`
- Delete: `FeralTests/DeepSeekAsrClientTests.swift`

**Interfaces:**
- Produces:
  - `public struct DeepSeekToolsError: Error, Sendable, Equatable`，字段 `feature: Feature`（`.asr` / `.tts`）、`kind: Kind`（`.http` / `.server` / `.transport` / `.decoding` / `.audio`）、`status: Int?`、`code: String?`、`message: String`；public init 同名参数。
  - `public struct DeepSeekToolsClient: Sendable`：`init(apiKey: String, session: URLSession = .shared, baseURL: URL = DeepSeekToolsClient.defaultBaseURL)`、`func transcribe(fileURL: URL) async throws -> String`。
  - `enum DeepSeekVoiceKeyStore`：保留 `service` / `account` / `isSaved()` / `savedKey()` / `fingerprint()` / `save(_:)` / `clear()`。
  - `enum DeepSeekVoiceErrorText`：`static func message(for error: any Error) -> String`。
- Consumes: 现有 `KeychainStore`、`KeychainCredentials`。

- [ ] **Step 1: 建包骨架并接进工程**

创建 `Packages/DeepSeekTools/Package.swift`：

```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DeepSeekTools",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "DeepSeekTools", targets: ["DeepSeekTools"])],
    targets: [
        .target(name: "DeepSeekTools", swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(
            name: "DeepSeekToolsTests",
            dependencies: ["DeepSeekTools"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
```

`project.yml` 的 `packages:` 下加：

```yaml
  DeepSeekTools:
    path: Packages/DeepSeekTools
```

Feral target 的 `dependencies:` 下加：

```yaml
      - package: DeepSeekTools
        product: DeepSeekTools
```

`FeralTests` target 的 `dependencies:` 下也加同一项，测试里要直接构造 `DeepSeekToolsError`。

`Makefile` 增加目标并把包测试接进 `test`：

```make
test-package: ## 跑 DeepSeekTools 包单测
	@swift test --package-path Packages/DeepSeekTools

test: test-package generate ## 模拟器上跑全部用例
```

把 `test-package` 加进 `.PHONY` 列表。`Packages/DeepSeekTools/README.md` 先写标题、`DeepSeekToolsClient` 的最小用法和「Milestone: ASR」占位。

- [ ] **Step 2: 写失败的包内 ASR 用例**

把 `FeralTests/DeepSeekAsrClientTests.swift` 的核心用例迁到 `Packages/DeepSeekTools/Tests/DeepSeekToolsTests/DeepSeekAsrTests.swift`，`@testable import Feral` 改为 `@testable import DeepSeekTools`，断言改成结构化错误：

```swift
@Suite("DeepSeek ASR", .serialized)
struct DeepSeekAsrTests {
    @Test("成功：POST multipart，带 Bearer，解出 text")
    func transcribes() async throws { /* 保留原请求体/multipart 断言 */ }

    @Test("401 归到 http + asr + 401")
    func unauthorized() async throws {
        // ...
        } catch let error as DeepSeekToolsError {
            #expect(error.feature == .asr)
            #expect(error.kind == .http)
            #expect(error.status == 401)
            #expect(error.message.contains("invalid key"))
        }
    }

    @Test("413 / 429 / 503 / 504 保留状态码")
    func statuses() async throws { /* 逐个断言 error.status */ }

    @Test("坏 JSON 归到 decoding")
    func invalidJSON() async throws { /* #expect(error.kind == .decoding) */ }
}
```

- [ ] **Step 3: 跑包测试确认失败**

Run: `swift test --package-path Packages/DeepSeekTools`
Expected: FAIL，`DeepSeekToolsClient` / `DeepSeekToolsError` 不存在。

- [ ] **Step 4: 实现包内 ASR**

- `DeepSeekToolsError.swift`：按上面的字段定义，`Feature` / `Kind` 都是 `String` 原始值。
- `DeepSeekToolsClient.swift`：保存 `apiKey` / `session` / `baseURL`；`defaultBaseURL = URL(string: "https://api.deepseek.com")!`；实现 `transcribe(fileURL:)` 调用 `DeepSeekAsr.multipartBody`。
- `DeepSeekAsr.swift`：把原 `DeepSeekAsrClient` 的 multipart 构造、`Response.text` 解码、`error.message` 提取搬进来。HTTP 非 200 → `DeepSeekToolsError(feature: .asr, kind: .http, status:, code: nil, message: serverMessage)`；文件读取 / URLSession 失败 → `.transport`；JSON 失败 → `.decoding`；超过 8 MiB → `.http(status: 413, ...)`。
- 不保留任何中文提示；提示交给 App。

- [ ] **Step 5: 跑包测试确认通过**

Run: `swift test --package-path Packages/DeepSeekTools`
Expected: PASS，ASR 全部用例通过。

- [ ] **Step 6: 写失败的中文错误映射用例**

`FeralTests/DeepSeekVoiceErrorTextTests.swift`：

```swift
import Testing
import DeepSeekTools
@testable import Feral

@Suite("DeepSeek 语音错误文案")
struct DeepSeekVoiceErrorTextTests {
    @Test("ASR 401 说 Key 无效，不重复状态码")
    func asrUnauthorized() {
        let error = DeepSeekToolsError(
            feature: .asr, kind: .http, status: 401, code: nil, message: "invalid key"
        )
        let text = DeepSeekVoiceErrorText.message(for: error)
        #expect(text.contains("Key 无效"))
        #expect(text.contains("401") == false)
    }

    @Test("TTS 内容审核说未通过审核")
    func ttsContentFilter() {
        let error = DeepSeekToolsError(
            feature: .tts, kind: .server, status: nil, code: "content_filter", message: ""
        )
        #expect(DeepSeekVoiceErrorText.message(for: error).contains("未通过审核"))
    }

    @Test("服务端原文附在括号里，但绝不带 Key")
    func serverMessage() {
        let error = DeepSeekToolsError(
            feature: .asr, kind: .http, status: 503, code: nil, message: "busy"
        )
        let text = DeepSeekVoiceErrorText.message(for: error)
        #expect(text.contains("服务繁忙"))
        #expect(text.contains("busy"))
        #expect(text.contains("sk-") == false)
    }
}
```

- [ ] **Step 7: 实现映射、改 Key 名、切到包客户端**

- `Feral/Core/Voice/DeepSeekVoiceErrorText.swift`：先 `import DeepSeekTools`，按 `feature` 分 ASR / TTS，再按 `status`、`code` 和 `kind == .audio` 给中文原因；已知原因不重复状态码，未知原因带「（HTTP n）」；服务端 `message` 非空时附在括号里。
- `AsrKeyStore.swift` 改名 `DeepSeekVoiceKeyStore.swift`，类型名同步改，service/account 不动；`AsrKeySection.swift` 与 `VoiceInputController` 的引用一起改。
- `VoiceInputController` 默认 `transcribe` 改为读取 `DeepSeekVoiceKeyStore.savedKey()` 后调 `DeepSeekToolsClient(apiKey:).transcribe(fileURL:)`；缺 Key 抛 `DeepSeekToolsError(feature: .asr, kind: .http, status: 401, code: nil, message: "缺少 Key")`。
- 失败分支 `alert = .failed(error.localizedDescription)` 改为 `alert = .failed(DeepSeekVoiceErrorText.message(for: error))`。
- 删除 `Feral/Core/Voice/DeepSeekAsrClient.swift` 与 `FeralTests/DeepSeekAsrClientTests.swift`。
- `FeralTests/VoiceInputControllerTests.swift` 顶部加 `import DeepSeekTools`，抛 `AsrError.http(...)` 改成 `DeepSeekToolsError(feature: .asr, kind: .http, status: 503, code: nil, message: "")`，原「服务繁忙」断言保留。

- [ ] **Step 8: 跑 App 侧用例与构建**

Run: `make generate`
Run: `xcodebuild test -project Feral.xcodeproj -scheme Feral -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:FeralTests/DeepSeekVoiceErrorTextTests -only-testing:FeralTests/VoiceInputControllerTests`
Expected: PASS。

Run: `make test-package`
Expected: PASS。

Run: `make build`
Expected: BUILD SUCCEEDED，App 正常 import `DeepSeekTools`。

- [ ] **Step 9: 提交**

```bash
git add Packages/DeepSeekTools project.yml Makefile Feral Core FeralTests
git commit -m "refactor(voice): extract DeepSeek tools package with ASR"
```

---

### Task 2: 包内 TTS WebSocket 会话

**Files:**
- Create: `Packages/DeepSeekTools/Sources/DeepSeekTools/DeepSeekTtsTransport.swift`
- Create: `Packages/DeepSeekTools/Sources/DeepSeekTools/DeepSeekTtsSession.swift`
- Create: `Packages/DeepSeekTools/Tests/DeepSeekToolsTests/DeepSeekTtsTests.swift`

**Interfaces:**
- Produces:
  - `public enum DeepSeekTtsVoice: String, Sendable { case stella, tide }`
  - `public enum DeepSeekTtsFormat: String, Sendable { case pcm, wav, opus }`
  - `public enum DeepSeekTtsEvent: Sendable, Equatable { case audio(Data); case finished(code: String, message: String) }`
  - `public final class DeepSeekTtsSession`：`func sendText(_ text: String) async throws`、`func finishText() async throws`、`func events() -> AsyncThrowingStream<DeepSeekTtsEvent, Error>`、`func cancel()`。
  - `DeepSeekToolsClient.makeTtsSession(voice: DeepSeekTtsVoice = .stella, format: DeepSeekTtsFormat = .pcm) -> DeepSeekTtsSession`。
  - internal `protocol TtsTransport: AnyObject`：`sendText` / `finishText` / `receive() async throws -> TtsIncoming` / `cancel()`；internal `enum TtsIncoming { case audio(Data); case finish(code: String, message: String) }`。
  - internal `struct DeepSeekTtsRequest { static func url(baseURL: URL, voice:, format:) -> URL; static func urlRequest(apiKey: String, baseURL: URL, voice:, format:) -> URLRequest }`。

- [ ] **Step 1: 写失败的 TTS 包内用例**

```swift
@Suite("DeepSeek TTS", .serialized)
struct DeepSeekTtsTests {
    @Test("URL：wss、路径、voice/format/filter_markdown 查询参数")
    func requestURL() {
        let url = DeepSeekTtsRequest.url(
            baseURL: URL(string: "https://api.deepseek.com")!,
            voice: .stella, format: .pcm
        )
        #expect(url.absoluteString.hasPrefix("wss://api.deepseek.com/v1/tools/tts?"))
        #expect(url.query?.contains("voice_id=stella") == true)
        #expect(url.query?.contains("format=pcm") == true)
        #expect(url.query?.contains("filter_markdown=true") == true)
    }

    @Test("发送 text / finish_text 的 JSON，PCM 原样透传")
    func streamsAudio() async throws { /* FakeTtsTransport 预置 .audio / .finish success */ }

    @Test("finish code 非 success 抛 DeepSeekToolsError(.tts, .server)")
    func serverError() async throws { /* content_filter → 断言 code / message */ }
}
```

Fake transport：

```swift
final class FakeTtsTransport: TtsTransport {
    var sent: [String] = []
    var didFinish = false
    var incoming: [TtsIncoming] = []
    func sendText(_ text: String) async throws { sent.append(text) }
    func finishText() async throws { didFinish = true }
    func receive() async throws -> TtsIncoming { incoming.removeFirst() }
    func cancel() {}
}
```

`sendText` 的断言直接看原始 JSON：`#expect(fake.sent == [#"{"event":"text","text":"你好"}"#])`；`finishText` 断言 `#"{"event":"finish_text"}"#`。

- [ ] **Step 2: 跑测试确认失败**

Run: `swift test --package-path Packages/DeepSeekTools --filter DeepSeekTtsTests`
Expected: FAIL，符号不存在。

- [ ] **Step 3: 实现请求构造、传输和会话**

- URL：`https` 换 `wss`、`http` 换 `ws`；路径 `/v1/tools/tts`；查询 `voice_id` / `format` / `filter_markdown=true`；`Authorization: Bearer <key>`。
- `URLSessionTtsTransport`：`URLSession.shared.webSocketTask(with: request)`，`.resume()`；`sendText` / `finishText` 发 `.string`；`receive()` 把二进制包成 `.audio`，文本解 `finish` 事件。
- `DeepSeekTtsSession.events()`：循环 `transport.receive()`；`.audio` 直接 yield；`finish(code: "success")` yield 后结束；其他 code 抛 `DeepSeekToolsError(feature: .tts, kind: .server, status: nil, code:, message:)`。
- 握手 / 传输错误：尽量从 `task.response as? HTTPURLResponse` 取状态码，有状态码 → `.http`，否则 `.transport`。
- `cancel()` 调 `transport.cancel()`。
- `DeepSeekToolsClient.makeTtsSession` 用同一个 `baseURL` / `session` / `apiKey` 创建 `URLSessionTtsTransport`。

- [ ] **Step 4: 跑测试确认通过**

Run: `swift test --package-path Packages/DeepSeekTools --filter DeepSeekTtsTests`
Expected: PASS。

- [ ] **Step 5: 跑全量包测试并提交**

Run: `make test-package`
Expected: PASS。

```bash
git add Packages/DeepSeekTools
git commit -m "feat(deepseek): add streaming TTS session to tools package"
```

---

### Task 3: 正文清洗、断句与计费字符

**Files:**
- Create: `Feral/Core/Voice/Tts/TtsSpeechText.swift`
- Create: `FeralTests/TtsSpeechTextTests.swift`

**Interfaces:**
- Produces:
  - `enum TtsSpeechText`：`static func cleaned(_ raw: String) -> String`、`static func billingCharacters(_ text: String) -> Int`、`static func hasSpeakableContent(_ raw: String) -> Bool`。
  - `struct TtsSentenceFeeder`：`mutating func append(_ fullText: String) -> [String]`、`mutating func finish() -> [String]`、`mutating func reset()`。
- Consumes: 无。

- [ ] **Step 1: 写失败的清洗 / 断句用例**

```swift
@Suite("TTS 文本清洗与断句")
struct TtsSpeechTextTests {
    @Test("去掉围栏代码与 mermaid，只留正文")
    func removesCode() {
        let raw = "前文\n```swift\nlet x = 1\n```\n后文\n```mermaid\ngraph TD;\n```"
        #expect(TtsSpeechText.cleaned(raw).contains("前文"))
        #expect(TtsSpeechText.cleaned(raw).contains("后文"))
        #expect(TtsSpeechText.cleaned(raw).contains("let x") == false)
        #expect(TtsSpeechText.cleaned(raw).contains("graph TD") == false)
    }

    @Test("图片去掉，链接留文字，标题/列表/表格符号不念")
    func stripsMarkdown() {
        let raw = "# 标题\n- 第一项\n| 甲 | 乙 |\n|---|---|\n![图](https://x/y.png) 见[文档](https://a/b)。"
        let text = TtsSpeechText.cleaned(raw)
        #expect(text.contains("标题"))
        #expect(text.contains("第一项"))
        #expect(text.contains("文档"))
        #expect(text.contains("![") == false)
        #expect(text.contains("https://") == false)
        #expect(text.contains("|---") == false)
    }

    @Test("（已停止）不读")
    func dropsStoppedSuffix() {
        #expect(TtsSpeechText.cleaned("讲完了。\n\n（已停止）") == "讲完了。")
    }

    @Test("同一前缀多次喂入不重复、不丢句")
    func incrementalNoDuplicate() {
        var feeder = TtsSentenceFeeder()
        #expect(feeder.append("第一句。") == ["第一句。"])
        #expect(feeder.append("第一句。第二句。") == ["第二句。"])
        #expect(feeder.append("第一句。第二句。第三句") == [])
        #expect(feeder.finish() == ["第三句"])
    }

    @Test("未闭合代码围栏内不出声")
    func unclosedFence() {
        var feeder = TtsSentenceFeeder()
        #expect(feeder.append("正文。\n```swift\nlet x = 1。") == ["正文。"])
        #expect(feeder.finish() == [])
    }

    @Test("无标点长文在逗号或硬上限处切开")
    func longSentenceSplit() {
        var feeder = TtsSentenceFeeder()
        let commaText = String(repeating: "甲", count: 130) + "，" + String(repeating: "乙", count: 130)
        let chunks = feeder.append(commaText)
        #expect(chunks.first?.count ?? 0 <= 200)
        let hard = String(repeating: "丙", count: 450)
        var hardFeeder = TtsSentenceFeeder()
        let hardChunks = hardFeeder.finish() + hardFeeder.append(hard)
        #expect(hardChunks.allSatisfy { $0.count <= 200 })
    }

    @Test("汉字算 2 个计费字符")
    func billing() {
        #expect(TtsSpeechText.billingCharacters("你好") == 4)
        #expect(TtsSpeechText.billingCharacters("ok 你好") == 7)
    }

    @Test("纯代码 / 纯图片没有可播内容")
    func noSpeakableContent() {
        #expect(TtsSpeechText.hasSpeakableContent("```swift\nlet x = 1\n```") == false)
        #expect(TtsSpeechText.hasSpeakableContent("![图](https://x/y.png)") == false)
        #expect(TtsSpeechText.hasSpeakableContent("有字。"))
    }
}
```

- [ ] **Step 2: 跑测试确认失败**

Run: `make generate && xcodebuild test -project Feral.xcodeproj -scheme Feral -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:FeralTests/TtsSpeechTextTests`
Expected: FAIL，`TtsSpeechText` 不存在。

- [ ] **Step 3: 实现清洗与断句**

- 清洗顺序：去围栏代码 → 去图片 → 链接留文字 → 去 HTML → 表格行/竖线 → 标题/列表/引用/强调符号 → 裸 URL → 「（已停止）」「（模型没返回内容）」→ 压缩空白。
- `TtsSentenceFeeder` 维护 raw 游标与围栏状态；句末集合 `。！？!?；;…` 与 `\n\n`；长句 120 字在最近 `，,、` 或空格切、硬上限 200 字；`finish` 清洗后吐剩余；空串丢弃。
- `billingCharacters`：CJK 统一表意文字算 2，其他 UTF-16 字符算 1。
- `hasSpeakableContent` = `cleaned(raw)` 非空且含至少一个字母 / 数字 / 汉字。

- [ ] **Step 4: 跑测试确认通过**

Run: `xcodebuild test ... -only-testing:FeralTests/TtsSpeechTextTests`
Expected: PASS（8 个用例全过）。

- [ ] **Step 5: 提交**

```bash
git add Feral/Core/Voice/Tts/TtsSpeechText.swift FeralTests/TtsSpeechTextTests.swift
git commit -m "feat(tts): add speech text cleaning and sentence feeder"
```

---

### Task 4: Vendor `StreamTTSCore`，接 DeepSeek Provider 与播放适配层

**Files:**
- Create: `Packages/StreamTTSCore/Package.swift`
- Create: `Packages/StreamTTSCore/Sources/StreamTTSCore/AudioBufferAccumulator.swift`
- Create: `Packages/StreamTTSCore/Sources/StreamTTSCore/StreamingAudioPipeline.swift`
- Create: `Packages/StreamTTSCore/Sources/StreamTTSCore/StreamingTTSController.swift`
- Create: `Packages/StreamTTSCore/Sources/StreamTTSCore/TTSProvider.swift`
- Create: `Packages/StreamTTSCore/Sources/StreamTTSCore/Errors.swift`
- Create: `Packages/StreamTTSCore/Tests/StreamTTSCoreTests/…`（上游 core 测试）
- Create: `Packages/StreamTTSCore/LICENSE`
- Create: `Packages/StreamTTSCore/README.md`
- Create: `Feral/Core/Voice/Tts/DeepSeekTtsProvider.swift`
- Create: `Feral/Core/Voice/Tts/TtsPlayback.swift`
- Create: `FeralTests/DeepSeekTtsProviderTests.swift`
- Modify: `project.yml`
- Modify: `Makefile`

**Interfaces:**
- Produces:
  - `Packages/StreamTTSCore` 的 `StreamTTSCore` library：`StreamingTTSController`、`StreamingAudioPipeline`、`TTSProvider`、`StreamTTSError`。
  - `protocol TtsSessioning`：`sendText` / `finishText` / `events()` / `cancel()`；`extension DeepSeekTtsSession: TtsSessioning {}`。
  - `final class DeepSeekTtsProvider: TTSProvider`：`init(apiKey: String, billingLimit: Int = 9_000, makeSession: @escaping (String) -> any TtsSessioning = { DeepSeekToolsClient(apiKey: $0).makeTtsSession(voice: .stella) })`；`var outputFormat: AVAudioFormat`；`func stream(text: AsyncStream<String>) -> AsyncThrowingStream<Data, Error>`。
  - `@MainActor protocol TtsPlayback: AnyObject`：`func start() async throws`、`func yield(text: String)`、`func finish() async`、`func cancel()`。
  - `@MainActor final class StreamTtsPlayback: TtsPlayback`：`init(provider: any TTSProvider)`。
- Consumes: Task 2 `DeepSeekToolsClient.makeTtsSession`、`DeepSeekTtsEvent`。

- [ ] **Step 1: vendor 上游 core**

从 `https://github.com/joostmbakker/StreamTTS` 的 commit `da1c4bc78c11c606bc7caaf4b960a950582559dd` 复制：

- `Sources/StreamTTSCore/` 下 5 个 `.swift` 文件。
- `Tests/StreamTTSCoreTests/` 整个目录（`AudioBufferAccumulatorTests`、`StreamingAudioPipelineTests`、`StreamingTTSControllerTests`、`MockTTSProvider`）。
- `LICENSE` 原文。
- `README.md` 改成简短说明：来源仓库、commit、MIT、只保留 core、我们只做了打包适配。

`Packages/StreamTTSCore/Package.swift`：

```swift
// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "StreamTTSCore",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "StreamTTSCore", targets: ["StreamTTSCore"])],
    targets: [
        .target(name: "StreamTTSCore"),
        .testTarget(name: "StreamTTSCoreTests", dependencies: ["StreamTTSCore"]),
    ]
)
```

`project.yml` 的 `packages:` 下加 `StreamTTSCore: { path: Packages/StreamTTSCore }`；Feral target 的 dependencies 加 `- package: StreamTTSCore` / `product: StreamTTSCore`。`Makefile` 的 `test-package` 在 DeepSeekTools 之后再跑：

```make
	@swift test --package-path Packages/StreamTTSCore
```

- [ ] **Step 2: 跑 vendored 包测试**

Run: `swift test --package-path Packages/StreamTTSCore`
Expected: PASS（上游 core 测试全过）。若 `StreamingAudioPipelineTests` 在无音频设备的 CI 环境失败，保留 `AudioBufferAccumulatorTests` 和 `StreamingTTSControllerTests`，并在 README 记录原因。

- [ ] **Step 3: 写失败的 provider 用例**

`FeralTests/DeepSeekTtsProviderTests.swift`（`import StreamTTSCore` / `import AVFoundation` / `import DeepSeekTools`）：

```swift
@Suite("DeepSeek TTS Provider")
struct DeepSeekTtsProviderTests {
    @Test("输出格式：24 kHz / Int16 / 单声道")
    func outputFormat() {
        let provider = DeepSeekTtsProvider(apiKey: "sk-test", makeSession: { _ in FakeSession() })
        #expect(provider.outputFormat.sampleRate == 24_000)
        #expect(provider.outputFormat.commonFormat == .pcmFormatInt16)
        #expect(provider.outputFormat.channelCount == 1)
    }

    @Test("文字块逐句进会话，音频原样出流，结束发 finish_text")
    func bridgesTextAndAudio() async throws { /* 收集 provider.stream 的输出，断言 Data 相等 */ }

    @Test("计费字符超过 billingLimit 换新会话")
    func billingRollover() async throws {
        let factory = CountingSessionFactory()
        let provider = DeepSeekTtsProvider(apiKey: "sk-test", billingLimit: 8, makeSession: factory.make)
        // 喂两句 7 字汉字，断言 factory.count == 2
    }

    @Test("会话错误交给输出流")
    func sessionError() async { /* FakeSession events 抛错，断言 stream 抛 DeepSeekToolsError */ }
}
```

`FakeSession` 实现 `TtsSessioning`，`events()` 用 `AsyncThrowingStream` continuation；`sendText` 记录到线程安全数组。

- [ ] **Step 4: 跑测试确认失败**

Run: `make generate && xcodebuild test ... -only-testing:FeralTests/DeepSeekTtsProviderTests`
Expected: FAIL，`DeepSeekTtsProvider` / `TtsSessioning` 不存在。

- [ ] **Step 5: 实现 Provider 与播放适配层**

- `DeepSeekTtsProvider.outputFormat`：`AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24_000, channels: 1, interleaved: false)!`。
- `stream(text:)`：`AsyncThrowingStream<Data, Error>`；`Task` 里开 session，`for await chunk in text` 累加计费字符、`sendText(chunk)`，超过 `billingLimit` 时 `finishText` 并重建；并发消费 `events()`，`.audio` 原样 `continuation.yield`，`.finished` 结束；错误 `continuation.finish(throwing:)`。
- `TtsPlayback` + `StreamTtsPlayback`：`AVAudioSession` `.playback` / `.spokenAudio` / `.duckOthers`；`start` → `try await controller.start()`；`yield` → `controller.yield(text:)`；`finish` → `controller.finish()` + `await controller.waitUntilFinished()` + 释放会话；`cancel` → `controller.cancel()` + 释放会话。
- 监听 interruption / route change：`cancel()` 当前播放，不自动续播。
- 引擎失败抛 `DeepSeekToolsError(feature: .tts, kind: .audio, ...)`。

- [ ] **Step 6: 跑测试确认通过并构建**

Run: `xcodebuild test ... -only-testing:FeralTests/DeepSeekTtsProviderTests`
Expected: PASS。

Run: `make test-package`
Expected: DeepSeekTools 与 StreamTTSCore 两个包都 PASS。

Run: `make build`
Expected: BUILD SUCCEEDED。

- [ ] **Step 7: 提交**

```bash
git add Packages/StreamTTSCore Feral/Core/Voice/Tts/DeepSeekTtsProvider.swift \
  Feral/Core/Voice/Tts/TtsPlayback.swift FeralTests/DeepSeekTtsProviderTests.swift \
  project.yml Makefile
git commit -m "feat(tts): vendor streaming audio core and add DeepSeek provider"
```

---

### Task 5: `TtsSpeaker` 状态机

**Files:**
- Create: `Feral/Core/Voice/Tts/TtsSpeaker.swift`
- Create: `FeralTests/TtsSpeakerTests.swift`

**Interfaces:**
- Produces:
  - `struct TtsSpeechItem: Identifiable, Equatable { let id: UUID; let text: String }`
  - `enum TtsNotice: Identifiable, Equatable { case missingKey; case failed(String) }`。
  - `@MainActor final class TtsNoticeGate`：`func consumeMissingKey() -> Bool`、`func reset()`。
  - `@MainActor final class TtsSpeaker: ObservableObject`：
    - `init(hasKey: @escaping () -> Bool = { DeepSeekVoiceKeyStore.isSaved() }, makePlayback: @escaping (String) -> any TtsPlayback = { StreamTtsPlayback(provider: DeepSeekTtsProvider(apiKey: $0)) }, noticeGate: TtsNoticeGate = TtsNoticeGate.shared)`
    - `@Published private(set) var phase: Phase`、`@Published private(set) var speakingMessageID: UUID?`、`@Published var notice: TtsNotice?`
    - `func beginTurn(autoPlay: Bool)`、`func feed(_ fullText: String)`、`func endTurn(committed: TtsSpeechItem?)`、`func speak(_ item: TtsSpeechItem)`、`func toggle(_ item: TtsSpeechItem)`、`func stop()`、`func presentMissingKey()`、`func clearNotice()`。
- Consumes: Task 3 `TtsSpeechText` / `TtsSentenceFeeder`、Task 4 `TtsPlayback` / `StreamTtsPlayback` / `DeepSeekTtsProvider`。

- [ ] **Step 1: 写失败的状态机用例**

用 `FakePlayback`（记录 `started`、`yielded: [String]`、`finished`、`cancelled`，`start()` 可直接成功或抛错）；测试文件顶部 `import StreamTTSCore`：

```swift
@Suite("TTS 播报状态机", .serialized)
@MainActor
struct TtsSpeakerTests {
    @Test("feed 只发完整句子，按顺序 yield 给播放器")
    func feedSentences() async { /* beginTurn(true); feed("第一句。第二句"); 断言 yielded */ }

    @Test("流式读过的回合：endTurn 绑定刚提交的消息")
    func bindsCommitted() async {
        // beginTurn(true), feed("读过的。"), 等 playback yields
        // endTurn(committed: item(id: X, text: "读过的。"))
        // #expect(speaker.speakingMessageID == X)
        // toggle(item) → cancelled，不重发第一句
    }

    @Test("没流式读过的回合：endTurn 补播 committed（子代理模式）")
    func speaksCommittedWhenSilent() async { /* 流式阶段无正文；endTurn(committed:) 后 yielded 含整段 */ }

    @Test("stop 后本轮 feed 不再出声，beginTurn 恢复")
    func stopMutesTurn() async { /* stop(); feed("新句子。") → yielded 不变；beginTurn(true); feed(...) → yield */ }

    @Test("播报中开新一轮先停旧的")
    func newTurnStopsPrevious() async { /* 第一轮 playback.cancelled; 第二轮新 playback */ }

    @Test("缺 Key：不建播放器，每次启动只提示一次")
    func missingKey() {
        // hasKey false; beginTurn(true); feed("句子。")
        // #expect(factoryCount == 0); notice == .missingKey
        // presentMissingKey() 第二次不再变
    }

    @Test("播放失败：只影响本轮，每轮最多一条失败提示")
    func playbackFailure() async { /* FakePlayback.start throws; notice .failed once */ }

    @Test("纯代码没有可播内容：不建播放器")
    func codeOnly() { /* feed("```swift\nlet x = 1\n```") → 不 yield */ }
}
```

- [ ] **Step 2: 跑测试确认失败**

Run: `make generate && xcodebuild test ... -only-testing:FeralTests/TtsSpeakerTests`
Expected: FAIL，`TtsSpeaker` 不存在。

- [ ] **Step 3: 实现状态机**

`TtsSpeaker.swift` 先 `import StreamTTSCore`。

- `Turn` 保存 `autoPlay` / `muted` / `didSpeak` / `feeder` / `playback`，加一个串行 `pumpTask` 保证 `start` 完成后再 `yield`。
- `feed`：feeder 吐句子；若 `!autoPlay || muted` 则丢弃；否则 `ensurePlayback()`，把句子排进串行任务，等 `start()` 成功后逐句 `playback.yield(text:)`；第一句 yield 时 `didSpeak = true`、`phase = .speaking`。
- `ensurePlayback()`：`hasKey()` 为 false → `presentMissingKey()`、停止本轮；否则 `makePlayback(key)`，`Task { try await playback.start() }`；失败 → `.failed`（每轮一次）+ `stop()`。
- `speak(item)`：先 `stop()`（不污染 turn），设 `speakingMessageID = item.id`，用 `TtsSpeechText.cleaned` 全文切句，走同一个播放器；空文本直接返回。
- `endTurn(committed:)`：`didSpeak && !muted && committed != nil` → 绑定 id；`!didSpeak && autoPlay && !muted && committed != nil` → `speak(committed)`；否则如果有播放器则 `Task { await playback.finish(); phase = .idle; speakingMessageID = nil }`。完成后清空 turn。
- `stop()`：`playback?.cancel()`、`pumpTask?.cancel()`、`phase = .idle`、`speakingMessageID = nil`；若有 turn 则 `muted = true`。
- `toggle(item)`：`speakingMessageID == item.id` → `stop()`；否则 `speak(item)`。
- notice 去重：`TtsNoticeGate` 管 `.missingKey`；每轮 `failureNotified` 标志管 `.failed`。

- [ ] **Step 4: 跑测试确认通过**

Run: `xcodebuild test ... -only-testing:FeralTests/TtsSpeakerTests`
Expected: PASS（8 个用例全过）。

- [ ] **Step 5: 提交**

```bash
git add Feral/Core/Voice/Tts/TtsSpeaker.swift FeralTests/TtsSpeakerTests.swift
git commit -m "feat(tts): add speech speaker state machine"
```

---

### Task 6: ChatView 自动播报接线与非模态提示

**Files:**
- Create: `Feral/Features/Chat/TtsNoticeBar.swift`
- Modify: `Feral/Features/Chat/ChatView.swift`

**Interfaces:**
- Consumes: Task 5 `TtsSpeaker` / `TtsSpeechItem` / `TtsNotice`。
- Produces: ChatView 持有 `@StateObject var speaker = TtsSpeaker()`（不加 `private`，因为 `ChatView+Toolbar.swift` 的扩展要访问）；`private func lastAssistantSpeechItem() -> TtsSpeechItem?`。

- [ ] **Step 1: 写非模态提示条**

`TtsNoticeBar`：

```swift
struct TtsNoticeBar: View {
    let notice: TtsNotice
    let onOpenSettings: () -> Void
    let onDismiss: () -> Void
}
```

- `.missingKey`：文案「还没有 DeepSeek 语音 Key」，右侧「去设置」+ 关闭。
- `.failed(String)`：文案「语音播报失败：…」+ 关闭。
- 样式跟 `ChatDisclaimerBar` 一致（小字、material 背景），不占模态层。

- [ ] **Step 2: 接入 ChatView**

- `ChatView` 加 `@StateObject var speaker = TtsSpeaker()`（internal，供工具栏扩展使用）。
- `.onChange(of: store.streamingText) { _, text in speaker.feed(text) }`。
- `.onChange(of: store.isSending) { _, sending in
    if sending { speaker.beginTurn(autoPlay: speechEnabled) }
    else { speaker.endTurn(committed: lastAssistantSpeechItem()) }
  }`。
- `lastAssistantSpeechItem()`：只在 `store.messages.last?.role == .assistant` 时返回 `TtsSpeechItem(id: $0.id, text: $0.content)`；最后一条是失败消息或用户消息时返回 nil，避免把上一轮回放一遍。
- `speechEnabled` 变 false → `speaker.stop()`。
- `store.conversationID` 变化 → `speaker.stop()`。
- `scenePhase` 离开 `.active` → `speaker.stop()`。
- `.onDisappear { speaker.stop() }`。
- `bottomBar` 顶部、输入条上方插入 `TtsNoticeBar`（`speaker.notice` 非空时）；「去设置」调 `onOpenSettings` 并 `speaker.clearNotice()`。

- [ ] **Step 3: 构建并手工验证接线**

Run: `make build`
Expected: BUILD SUCCEEDED。

手工（需要真机或模拟器 + 已存 DeepSeek Key）：
1. 打开「语音播报」，发一条会分多段的回答，确认生成中开始出声、句间连续。
2. 生成中关开关，确认 1 秒内静音且不再复读。
3. 打开子代理模式完成一轮，确认落库后从头朗读一次。
4. 切会话 / 退后台，确认立即静音。

- [ ] **Step 4: 提交**

```bash
git add Feral/Features/Chat/ChatView.swift Feral/Features/Chat/TtsNoticeBar.swift
git commit -m "feat(tts): auto-play assistant replies in chat view"
```

---

### Task 7: 助手消息喇叭、开关守卫与设置文案

**Files:**
- Create: `Feral/Features/Chat/MessageSpeechButton.swift`
- Modify: `Feral/Features/Chat/ChatTranscript.swift`
- Modify: `Feral/Features/Chat/ChatView.swift`（把 speaker 传进 transcript）
- Modify: `Feral/Features/Chat/ChatView+Toolbar.swift`
- Modify: `Feral/Features/Chat/SettingSheet.swift`
- Modify: `Feral/Features/Chat/AsrKeySection.swift`
- Modify: `Feral/Features/Chat/VoiceInputController.swift`
- Modify: `Feral/Core/Chat/SpeechSettings.swift`

**Interfaces:**
- Consumes: Task 5 `TtsSpeaker.toggle(_:)` / `speakingMessageID`、Task 3 `TtsSpeechText.hasSpeakableContent`。
- Produces: `ChatTranscript` 新参数 `speaker: TtsSpeaker`；`MessageSpeechButton(speaker:item:)`。

- [ ] **Step 1: 做消息喇叭按钮**

`MessageSpeechButton`：

```swift
struct MessageSpeechButton: View {
    @ObservedObject var speaker: TtsSpeaker
    let item: TtsSpeechItem
}
```

- `speaker.speakingMessageID == item.id` → `stop.fill` + 「停止播报」。
- 否则 `speaker.wave.2` + 「朗读」。
- `TtsSpeechText.hasSpeakableContent(item.text) == false` → `.disabled(true)`，仍显示但淡。
- 点击 `speaker.toggle(item)`；`.buttonStyle(.plain)`；加 `accessibilityIdentifier("message.speech.\(item.id)")`。

- [ ] **Step 2: 接进 ChatTranscript**

- `ChatTranscript` 增加 `let speaker: TtsSpeaker`。
- `messageRow` 的 `.assistant` 分支：在 `Markdown` 下方加 `MessageSpeechButton(speaker: speaker, item: TtsSpeechItem(id: message.id, text: message.content))`。
- `streamingRow` 不加任何喇叭 / 停止按钮（生成中不可点播）。
- `ChatView` 构造 `ChatTranscript` 时传 `speaker`。

- [ ] **Step 3: 开关守卫与文案**

- `ChatView+Toolbar` 的 `onToggleSpeech`：

```swift
onToggleSpeech: {
    if !speechEnabled, !DeepSeekVoiceKeyStore.isSaved() {
        speaker.presentMissingKey()
    } else {
        speechEnabled.toggle()
    }
}
```

- `AsrKeySection`：section 加 header「DeepSeek 语音」，footer「同一把 Key 用于语音识别和语音播报；只存钥匙串，不进仓库。」输入框 placeholder 改「DeepSeek 语音 API Key」。
- `VoiceInputController`：`.missingKey` 标题「还没有 DeepSeek 语音 Key」，正文「去设置里填一把 DeepSeek 语音 Key（语音识别和语音播报共用）。」
- `SpeechSettings.swift` 顶部注释从「朗读本身还没接」改成说明它同时驱动自动播报开关。
- `SettingSheet` 无需改结构，`AsrKeySection` 自带 header/footer。

- [ ] **Step 4: 构建并手工验证**

Run: `make build`
Expected: BUILD SUCCEEDED。

手工：
1. 关掉自动播报，点一条历史助手消息的喇叭 → 朗读；再点 → 停止。
2. 自动播报正在读当前消息时，按钮显示停止；点一下立即停。
3. 纯代码回答的按钮是禁用态。
4. 没存 Key 时点「语音播报」开关 → 开关不打开，出现「去设置」提示条。
5. 设置页显示「DeepSeek 语音」区。

- [ ] **Step 5: 提交**

```bash
git add Feral/Features/Chat Feral/Core/Voice
git commit -m "feat(tts): add per-message playback and voice settings"
```

---

### Task 8: 录音抢占停播、README 与收尾验证

**Files:**
- Modify: `Feral/Features/Chat/ChatComposer.swift`
- Modify: `Feral/Features/Chat/ChatComposerHost.swift`
- Modify: `Feral/Features/Chat/ChatView.swift`
- Modify: `README.md`

**Interfaces:**
- Consumes: Task 5 `TtsSpeaker.stop()`。
- Produces: `ChatComposer.onWillStartRecording: () -> Void`、`ChatComposerHost.onWillStartRecording: () -> Void`（默认 `{}`）。

- [ ] **Step 1: 录音前停播**

- `ChatComposer` 加 `var onWillStartRecording: () -> Void = {}`；`voiceModeBar` 的 `onPress` 改为先 `onWillStartRecording()` 再 `voice.press()`。
- `ChatComposerHost` 加 `var onWillStartRecording: () -> Void = {}` 并传给 `ChatComposer`。
- `ChatView` 创建 `ChatComposerHost` 时传 `onWillStartRecording: { speaker.stop() }`。
- `ConversationListView` 不传，保持默认空实现。

- [ ] **Step 2: 更新 README**

在「语音输入」之后加「语音播报」一节，写明：

- DeepSeek TTS，和 ASR 共用一把 Key；设置页「DeepSeek 语音」。
- 开关记住；回答生成中实时读正文，不读思考与代码；历史/刚完成的消息点喇叭播报。
- WebSocket 流式 PCM，24 kHz；9000 计费字符自动换会话。
- PCM 播放用 vendored `StreamTTSCore`（MIT，上游 commit 固定），不自己写音频引擎。
- `Packages/DeepSeekTools` 是本地 Swift Package，ASR/TTS 共用客户端；`Packages/StreamTTSCore` 是 vendored 播放包；`make test-package` 两个都跑。
- 目录结构补 `Packages/DeepSeekTools` 与 `Packages/StreamTTSCore`。

- [ ] **Step 3: 全量验证**

Run: `make test-package`
Expected: PASS。

Run: `make test`
Expected: PASS，App 与包用例全过。

Run: `make build`
Expected: BUILD SUCCEEDED。

真机 `make run` 手测清单：
1. 首次开启缺 Key → 提示去设置；填 Key 后开启成功。
2. 普通回答实时朗读；思考内容不出声；代码块不读。
3. 关闭开关立即静音，重开不补读本轮，下一轮恢复。
4. 历史消息点播 / 停止；正在播的消息切换时旧的立即停。
5. 按住说话时播报立即停，录音正常。
6. 来电 / 拔耳机 / 退后台 / 切会话都会停。
7. 子代理模式回答在完成后朗读一次，不重复。
8. 长回答跨 9000 字符仍连续（可临时调小 `billingLimit` 用测试验证）。

- [ ] **Step 4: 提交**

```bash
git add Feral/Features/Chat/ChatComposer.swift Feral/Features/Chat/ChatComposerHost.swift Feral/Features/Chat/ChatView.swift README.md
git commit -m "feat(tts): stop playback before recording and document voice playback"
```
