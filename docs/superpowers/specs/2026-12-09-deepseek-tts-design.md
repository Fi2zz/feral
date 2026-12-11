# DeepSeek TTS 语音播报设计

日期：2026-12-09

## 背景与目的

Feral 已经有完整的 DeepSeek ASR 语音输入：按住说话 → 16 kHz WAV → `POST /v1/tools/asr` → 转写上屏。
会话菜单里的「语音播报」目前只是一个持久化开关（`SpeechSettings`），注释写明「朗读本身还没接」。

这次把朗读补上：

- 用户点过「语音播报」开关后，开关状态记住，之后每条助手回答**自动播报**。
- 正在生成的回答**实时播报**，只读正文 `content`，不读 `reasoning`。
- 生成完成的回答正文可以**单独点播报**，交互和历史消息一样：点喇叭按钮朗读，再点停止。正在生成的正文不可点播报。
- 历史消息可以点某一条上的喇叭按钮单独播放，和刚生成完的回答共用同一套按钮。

语音合成走 DeepSeek TTS，和 ASR 共用同一把 DeepSeek API Key、同一个客户端。客户端这次直接抽成仓库内的本地 Swift Package（`Packages/DeepSeekTools`），App 作为依赖引入；包只依赖 Foundation，设置页、钥匙串留在 App 侧。PCM 播放不自己写音频引擎，vendor 一个 MIT 的流式管道包 `StreamTTSCore`。

## 目标 / 非目标 / 反目标

**目标**

- 开关打开后，新回答从第一句完成时就开始出声，句与句之间连续，听起来像在说话。
- 生成完成的回答正文旁有喇叭按钮，点按即读；再点同一条停止。
- 正在生成的正文不提供点播入口；自动播报关着时，要等这条回答生成完成后再点。
- 只读正文；代码块、mermaid、图片、裸链接不读。
- 语音识别 Key 直接复用，不新增第二把 Key、不改用户已存的钥匙串条目。
- DeepSeek 客户端作为本地 Swift Package 引入，能独立 `swift test`，目录可直接推到独立仓库开源。
- TTS 的任何失败都不影响聊天本身。

**非目标（第一版不做）**

- 不做音色选择器：固定 `stella`（海星，女声）。
- 不做播放进度、拖动、倍速、后台播放。
- 不做音频缓存（每次朗读重新合成）。
- 不朗读思考过程、搜索结果、子代理轨迹、附件文件名。
- 不在「电脑 / Remote 会话」页接播报（`RemoteSessionView` 暂不动）。
- 不做系统离线 TTS 兜底。

**反目标（做到也算失败）**

- 为了等音频阻塞正文流式渲染或发送下一轮。
- 把代码、URL、Markdown 符号念出来。
- 播报关掉后还有声音，或离开会话 / 退到后台后继续播。
- 把 API Key 写进日志、错误文案或落库。
- 一次 TTS 失败弹出打断聊天的大错误，或让消息变成失败态。

## 现状与改动落点

- `Feral/Core/Voice/` 已有 `AsrKeyStore`、`DeepSeekAsrClient`、`VoiceRecorder`，是本次照抄的结构样板。
- ASR 客户端目前是独立的 `DeepSeekAsrClient` + `AsrError`；这次把它和 TTS 合并到一个 `DeepSeekToolsClient`，顺手统一 Key 的命名。
- `SpeechSettings` 已持久化，`HomeView.onChange(of: speechEnabled)` 负责保存。
- 开关入口在 `Feral/Features/Chat/ChatView+Toolbar.swift` 的 `ConversationActionMenu`。
- 正文流式状态在 `ChatStore.streamingText`（约 80 ms 合并发布一次），`isSending` 标记一轮是否结束。
- 助手消息渲染在 `ChatTranscript.messageRow`，流式行在 `streamingRow`。
- 设置页 `SettingSheet` 已放 `AsrKeySection`。

## 约束

- iOS 26，Swift 5，`SWIFT_STRICT_CONCURRENCY: minimal`；不新增第三方依赖。
- TTS 接口：
  - WebSocket `wss://api.deepseek.com/v1/tools/tts`，查询参数 `voice_id=stella`、`format=pcm`、`filter_markdown=true`。
  - 鉴权用 `Authorization: Bearer <Key>` 请求头。
  - 文本消息 `{"event":"text","text":"…"}`，结束发 `{"event":"finish_text"}`。
  - 音频为二进制消息：24 kHz、16 位、单声道小端 PCM。
  - 会话以文本消息 `{"event":"finish","code":"success|invalid_input|content_filter|input_timeout|service_error","message":"…"}` 结束。
  - 单会话最多 10,000 计费字符 / 64 KiB 文本；60 秒没收到文字服务端会结束；单会话最长 30 分钟。
  - 计费字符：汉字 2，其他字符 1。
  - 每个账号最多 50 个并发请求。
- WebSocket 使用 `URLSessionWebSocketTask`；服务端每 25 秒的 ping 由系统自动回 pong，不额外处理。
- 音频播放用 vendored `StreamTTSCore`（MIT，`StreamingAudioPipeline`）：PCM 分帧、Int16→Float32、`AVAudioEngine` 连续调度和背压都由包负责；App 只做音频会话、会话启停和中断处理。
- `StreamTTSCore` 以本地包 `Packages/StreamTTSCore` 引入，固定上游 commit `da1c4bc78c11c606bc7caaf4b960a950582559dd`，只保留 core（不带 ElevenLabs / Google Cloud 适配器和 gRPC 依赖）。
- 音频会话：朗读用 `.playback` + `.spokenAudio`（静音键下也能播），`.duckOthers`；结束时 `setActive(false, options: .notifyOthersOnDeactivation)`。
- ASR 录音会把音频会话切成 `.record`，这会打断播放；播放侧按中断处理停止即可。

## 方案与选择

**方案 A：HTTP 整段合成，答完再播。** 最小实现，但长回答要等全文合成完才出声，不满足「实时」。

**方案 B：HTTP 按句合成，播放器排队。** 实现简单，但句间可能有几十到几百毫秒停顿，读长回答能听出「一句一句蹦」。

**方案 C（选定）：WebSocket 流式 + PCM 连续播放。** 回答流式生成时按句喂文本，服务端回 PCM 帧直接推进播放引擎，句间连续；历史消息用同一条连接一次喂全文，复用同一套播放路径。播放引擎不手写，vendor `StreamTTSCore` 的 `StreamingAudioPipeline`。代价是要管理连接、断句和播放生命周期，但和「像在说话」的目标一致。

方案 C 内部再做两点收敛：

- 传输层抽成协议（`TtsTransport`），真实实现包 `URLSessionWebSocketTask`，测试用假传输直接推事件。
- 断句、清洗、计费字符统计做成纯函数 / 纯状态机，不碰音频和网络，便于用例覆盖。

## 设计

### 总览与数据流

```
ChatStore.streamingText ──→ ChatView.onChange
                                  │
                                  ▼
                           TtsSpeaker（@MainActor）
                           ├─ TtsSentenceFeeder   原始正文 → 可朗读句子
                           ├─ DeepSeekToolsClient DeepSeek 客户端：WS 发句子 / 收 PCM
                           └─ StreamTTSCore        PCM → 连续播放（vendored）
```

- `ChatStore` 不感知语音，避免把播放状态耦合进对话状态机。
- `ChatView` 持有 `@StateObject TtsSpeaker`，观察 `streamingText` / `isSending` / `speechEnabled` / `scenePhase`，驱动播报。
- 历史消息按钮直接调 `TtsSpeaker.speak(message)`。
- 同一个 `TtsSpeaker` 同时只播一条：新的请求先 `stop()` 旧的。

### Swift Package：DeepSeekTools

ASR 和 TTS 现在就抽成仓库内的本地 Swift Package，不再等以后：

```
Packages/DeepSeekTools/
├── Package.swift
├── README.md
├── Sources/DeepSeekTools/
│   ├── DeepSeekToolsClient.swift
│   ├── DeepSeekAsr.swift
│   ├── DeepSeekTtsSession.swift
│   ├── DeepSeekTtsTransport.swift
│   └── DeepSeekToolsError.swift
└── Tests/DeepSeekToolsTests/
    ├── DeepSeekAsrTests.swift
    └── DeepSeekTtsTests.swift
```

- 只依赖 Foundation；`import SwiftUI` / `SwiftData` / 钥匙串 / AVFoundation 一律不进包，将来把目录推到独立仓库就能直接开源。
- `swift-tools-version: 6.0`，平台 `.iOS(.v16)` / `.macOS(.v13)`，target 用 Swift 5 语言模式，和 App 的编译设置一致；包自己在 macOS 上跑 `swift test`。
- 公开 API：

```swift
public struct DeepSeekToolsClient: Sendable {
    public init(apiKey: String, session: URLSession = .shared, baseURL: URL = .deepSeek)

    public func transcribe(fileURL: URL) async throws -> String
    public func makeTtsSession(
        voice: DeepSeekTtsVoice = .stella,
        format: DeepSeekTtsFormat = .pcm
    ) -> DeepSeekTtsSession
}

public struct DeepSeekTtsSession: Sendable {
    public func sendText(_ text: String) async throws
    public func finishText() async throws
    public func events() -> AsyncThrowingStream<DeepSeekTtsEvent, Error> // .audio(Data) / .finished(code:message:)
    public func cancel()
}

public enum DeepSeekTtsVoice: String, Sendable { case stella, tide }
public enum DeepSeekTtsFormat: String, Sendable { case pcm, wav, opus }
```

- `apiKey`、`URLSession`、`baseURL`、`Authorization` 头、错误类型统一一份；ASR 与 TTS 共用。
- 统一错误 `DeepSeekToolsError`，带 `feature: .asr / .tts`、`kind`（`.http` / `.server` / `.transport` / `.decoding`）、状态码与服务端 code/message。包本身只提供结构化原因，不写面向用户的整句文案。
- `TtsTransport` 与 `URLSessionTtsTransport` 留在包内，默认 `internal`；测试用 `@testable import` 注入假传输。App 侧需要造假的不是传输，而是下面说的 `TtsSessioning` 适配协议。
- 包不引用 Feral 的模型或错误；App 通过 `import DeepSeekTools` 使用。

**App 侧接线**

- `project.yml` 增加本地包并只给 Feral target 链接：

```yaml
packages:
  DeepSeekTools:
    path: Packages/DeepSeekTools

targets:
  Feral:
    dependencies:
      - package: DeepSeekTools
        product: DeepSeekTools
```

- `DeepSeekTtsSession` 在 App 侧通过一个薄适配协议接进 `TtsSpeaker`，这样 `TtsSpeakerTests` 不用依赖包内实现：

```swift
protocol TtsSessioning: AnyObject {
    func sendText(_ text: String) async throws
    func finishText() async throws
    func events() -> AsyncThrowingStream<DeepSeekTtsEvent, Error>
    func cancel()
}
extension DeepSeekTtsSession: TtsSessioning {}
```

- App 侧新增 `DeepSeekVoiceErrorText` 把 `DeepSeekToolsError` 翻成中文提示；ASR 和 TTS 各自按 `feature` 取文案。
- `AsrKeyStore` 改名 `DeepSeekVoiceKeyStore`（钥匙串 service `com.fi2zz.feral.asr`、account `DEEPSEEK_ASR_API_KEY` 保持不变，已存 Key 无缝迁移），语音输入与播报都从这里取 Key。
- `make test-package` 跑 `swift test --package-path Packages/DeepSeekTools`；`make test` 先跑包测试，再跑 App 的模拟器用例。

### 文本清洗与断句

新增 `TtsSpeechText`（纯函数）+ `TtsSentenceFeeder`（增量状态机）。

**清洗规则**（`cleaned(_:)`，对一句话或整段文本都能用）：

- 去掉围栏代码块 ```` ``` ```` 与 `~~~` 整块内容（mermaid 也在围栏里，自然去掉）。
- 去掉行内代码的反引号，但保留其中文字（短标识符念出来可接受）。
- 图片 `![alt](url)` 整段去掉；链接 `[text](url)` 只留 `text`；裸 URL 替换成「链接」或直接去掉。
- 去掉 HTML 标签、表格分隔行（`|---|`）、表格竖线；标题 `#`、列表符号、引用 `>`、强调 `* _ ~` 去掉但保留文字。
- 去掉收尾的「（已停止）」「（模型没返回内容）」。
- 压缩连续空白；清洗后为空则整句跳过。

**断句规则**（增量喂入全文快照，绝不重复朗读）：

- `TtsSentenceFeeder.append(fullText:) -> [String]`：内部记 raw 游标和围栏状态，只处理新增部分。
- 正常文本里遇到 `。！？!?；;…` 或段落换行 `\n\n` 视为句末；句末后的右引号 / 右括号 / 空白一起吞掉。
- 围栏代码内部不产生句子；围栏未闭合时一直等待。
- 未完成的句子留在缓冲里，等下一批增量或 `finish()` 再吐。
- 长句保护：待发缓冲超过 120 个字符时，在最近的 `，,、` 或空格处切一刀，保证第一声不会等太久；硬上限 200 字符。
- `finish()` 把剩余文本清洗后吐出，然后标记结束。
- 计费字符按「汉字 2、其他 1」估算；单条 WS 会话累计到 9,000 就收尾，后续句子自动开新会话，避免撞 10,000 上限。

### TTS 会话与 WebSocket 传输

`DeepSeekToolsClient` 与 TTS 会话在 `Packages/DeepSeekTools/Sources/DeepSeekTools/`；`TtsTransport` 是包内注入点，便于测试：

**`TtsTransport` 协议**

```swift
protocol TtsTransport: AnyObject {
    func sendText(_ text: String) async throws
    func finishText() async throws
    func receive() async throws -> TtsIncoming   // .audio(Data) / .finished(code:message:)
    func cancel()
}
```

**`URLSessionTtsTransport`（真实实现）**

- 用 `URLRequest` 设 `Authorization`，URL 拼好 `voice_id` / `format=pcm` / `filter_markdown=true`，交给 `URLSession.shared.webSocketTask(with:)`，`resume()`。
- `sendText` 发 `.string` JSON；`finishText` 发结束事件。
- `receive` 循环读 `.data` / `.string`，二进制原样返回，文本解 `finish` 事件。
- `cancel` 调 `task.cancel(with: .goingAway, reason: nil)`。
- 握手失败时尽量从 `task.response as? HTTPURLResponse` 取状态码，401 / 429 翻成人话；取不到就是「连接失败」。

**`DeepSeekTtsSession`**

- 由 `DeepSeekToolsClient.makeTtsSession(voice:)` 创建，内部持有 transport，暴露 `sendText(_:)`、`finishText()`、`events()`、`cancel()`。
- 把服务端 `finish.code != success` 映射成统一的 `DeepSeekToolsError`：`invalid_input`「文本为空或格式不对」、`content_filter`「内容未通过审核」、`input_timeout`「太久没收到文字」、`service_error`「服务繁忙」，服务端 `message` 附在括号里。
- 错误类型只有一份：`DeepSeekToolsError { feature: .asr/.tts, kind: .http/.server/.transport/.audio, … }`，ASR 也改用它；面向用户的整句文案在 App 侧按 feature 翻译，客户端不打印 Key。

### 音频播放（vendored StreamTTSCore）

不手写 PCM 引擎。`Packages/StreamTTSCore` 来自 `joostmbakker/StreamTTS` @ `da1c4bc`，MIT，只保留 core 的 5 个文件：

- `AudioBufferAccumulator.swift`：按帧对齐累积任意字节块。
- `StreamingAudioPipeline.swift`：Int16→Float32、采样率转换、`AVAudioPlayerNode.scheduleBuffer`、播放水位、背压、播完等待。
- `StreamingTTSController.swift`、`TTSProvider.swift`、`Errors.swift`。
- 保留上游 `LICENSE`、`README.md` 和 `Tests/StreamTTSCoreTests/`；包版本固定，不跟随远端更新。
- `Package.swift` 只声明 `StreamTTSCore` 一个 library，不引入 gRPC / protobuf / 任何第三方依赖；平台 iOS 16 / macOS 13。

App 侧只写两层胶水：

**`DeepSeekTtsProvider: TTSProvider`**

- `outputFormat` 固定 `AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24000, channels: 1, interleaved: false)`。
- `stream(text: AsyncStream<String>) -> AsyncThrowingStream<Data, Error>`：开一条 DeepSeek WS 会话，消费文字块并 `sendText`，把 `.audio(Data)` 原样 yield；文字结束时 `finishText`。
- 累计计费字符到 9,000 时关闭当前 WS（`finishText` 并等 `finish`），为后续文字开新会话。
- 缺 Key / 会话错误直接让 stream 抛出 `DeepSeekToolsError`。

**`TtsPlayback` 协议 + `StreamTtsPlayback`**

```swift
@MainActor protocol TtsPlayback: AnyObject {
    func start() async throws
    func yield(text: String)
    func finish() async
    func cancel()
}
```

- `StreamTtsPlayback` 包 `StreamingTTSController`：`start` 时设置 `AVAudioSession` `.playback` / `.spokenAudio` / `.duckOthers` 并 `setActive(true)`，然后 `try await controller.start()`。
- `yield` 转给 controller；`finish` 调 `controller.finish()` 后 `await controller.waitUntilFinished()`，再 `setActive(false, options: .notifyOthersOnDeactivation)`。
- `cancel` 调 `controller.cancel()` 并释放音频会话。
- 监听 `interruptionNotification` 与 `routeChangeNotification`（拔耳机 / ASR 录音切 `.record`）：直接取消当前播放，不自动续播。
- 引擎启动失败统一抛 `DeepSeekToolsError(feature: .tts, kind: .audio, …)`。

### TtsSpeaker 状态机

`@MainActor final class TtsSpeaker: ObservableObject`

```swift
enum Phase: Equatable { case idle, speaking }

@Published private(set) var phase: Phase
@Published private(set) var speakingMessageID: UUID?   // 正在播的落库消息；流式阶段为 nil
@Published var notice: TtsNotice?

private struct Turn {
    var autoPlay: Bool        // 本回合开始时开关是否为开
    var muted: Bool           // 用户中途 stop() 后，本回合不再出声
    var didSpeak: Bool        // 本回合是否真的发过句子
    var feeder: TtsSentenceFeeder
    var playback: (any TtsPlayback)?
}
```

对外方法：

- `beginTurn(autoPlay: Bool)`：新一轮开始，停掉上一轮；重建 feeder、播放器；记录 `autoPlay`，`muted = false`，`didSpeak = false`。
- `feed(_ fullText: String)`：把最新正文交给 feeder，吐出完整句子后确保播放器已开、逐句 `yield`。本回合 `autoPlay == false` 或 `muted == true` 时只更新游标不出声；没有可读句子就什么都不做（不提前建播放器）。
- `endTurn(committed: TtsSpeechItem?)`：一轮结束。若本回合 `didSpeak` 且 `committed != nil`，把 `speakingMessageID` 绑到这条消息，让刚生成完的气泡按钮在音频尾巴还没播完时显示「停止」；若本回合没出过声且 `autoPlay` 为真，则直接 `speak(committed)`（覆盖子代理模式这种没有 `streamingText` 的回答）。最后 `playback.finish()`，等音频自然播完回 idle。
- `speak(_ item: TtsSpeechItem)`：生成完成的消息和历史消息的朗读。清洗全文、按句子切段，走同一个 `TtsPlayback`；`speakingMessageID` 设为该条 id。
- `stop()`：取消播放器、清空队列；如果本轮还在生成，把 `muted` 置为 true，后续 `feed` 不再出声，直到下一轮 `beginTurn`。
- `toggle(_ item: TtsSpeechItem)`：喇叭按钮用；`speakingMessageID == item.id` 就停，否则停掉别的并播这条。
- `presentMissingKey()`：开关守卫用，发一次 `.missingKey` 提示。

计费字符和 9,000 换会话下沉到 `DeepSeekTtsProvider`，`TtsSpeaker` 不再自己计数。

`TtsNotice`（`Identifiable, Equatable`，非模态）：

- `.missingKey`：「还没有 DeepSeek 语音 Key」，带「去设置」动作。
- `.failed(String)`：「语音播报失败：…」，只影响本次播报。
- 缺 Key 在真正要开连接时才检查（复用 `DeepSeekVoiceKeyStore.savedKey()`）。
- 去重：`.missingKey` 每次启动最多提示一次；`.failed` 每轮最多一次。自动播报失败不弹窗，不打断聊天。

### 界面与交互

**会话内自动播报**

- `ChatView` 观察 `store.streamingText`，始终调 `speaker.feed(newValue)`；是否出声由 `TtsSpeaker` 内部按 `Turn` 状态决定。
- `store.isSending` 变 true：`speaker.beginTurn(autoPlay: speechEnabled)`。
- `store.isSending` 变 false：取最后一条助手消息（`role == .assistant`）包装成 `TtsSpeechItem`，调 `speaker.endTurn(committed:)`。流式阶段已经读过的回答由 `didSpeak` 去重，不会重读；子代理模式一次性落库的回答在这里开始读。
- 没有新的助手消息（失败 / 空回复）：`speaker.endTurn(committed: nil)`。
- `speechEnabled` 变 false、`scenePhase` 离开 active、`ChatView.onDisappear`：`speaker.stop()`。关闭开关只静音本轮，重新打开不会把本轮已经生成的部分补读，下一轮照常自动播。
- 使用 `voice.press()` 开始录音时也 `speaker.stop()`（音频会话切到 `.record` 前先主动收尾）。

**生成完成的正文点播**

- 流式行不显示喇叭按钮：正在生成的正文不可点播。
- 回答结束、`commitAnswer` 落成助手消息后，`ChatTranscript.messageRow` 渲染的喇叭按钮就是入口，和更早的历史消息完全一致。
- 自动播报正在读这条时按钮显示「停止」；读完后恢复可点，再点从头重读。

**助手消息按钮**

- `ChatTranscript` 的助手消息（`message.role == .assistant`）在内容下方加一个小喇叭：
  - 空闲：`speaker.wave.2`，点按朗读。
  - 正在播这条：`stop.fill`（或 `speaker.slash`），点按停止。
  - 这条消息清洗后为空（纯代码 / 纯图片）：按钮禁用。
- 按钮状态通过 `@ObservedObject` 观察 `TtsSpeaker`，不把播放状态塞进 SwiftData。

**开关与 Key**

- `ChatView+Toolbar` 的开关动作增加守卫：当前是关、且 `DeepSeekVoiceKeyStore.isSaved() == false` 时不打开，调 `speaker.presentMissingKey()` 显示非模态提示，附「去设置」。
- 打开后由 `HomeView.onChange` 原有逻辑持久化，重启后自动生效。
- `AsrKeySection` 改名「DeepSeek 语音」，文案说明同一把 Key 同时用于语音识别和语音合成；钥匙串 service 仍是 `com.fi2zz.feral.asr`，已存 Key 不用重填。
- `VoiceInputController` 的缺 Key 文案从「DeepSeek ASR Key」统一成「DeepSeek 语音 Key」。

**设置页不放音色选择器**，固定 `stella`；将来要加就放在这个区。

### 错误与边界

- 缺 Key：不建连接，发一次非模态提示（每次启动最多一次）；自动播报开关保持用户选择，下次回答再试。
- 401 / 429 / 503 / 内容审核 / 超时：停止本次播报，发一条非模态失败提示（每轮最多一次），聊天正文和消息落库不受影响。
- 连接中途断开：视为本次播报失败，已播部分保留，停止并释放会话；下一次回答重新建连接。
- 文本超过 9,000 计费字符：自动滚动到新会话，声音尽量连续（上一个会话 `finish_text` 后立刻建下一个）。
- 生成中途被用户停止：`endTurn()` 正常收尾，剩余已生成的句子读完；「（已停止）」不读。
- 生成中途关闭播报：本轮 `muted`，不再出声；重新打开不补读本轮，下一轮恢复自动播。
- 切会话 / 返回列表 / 退后台：立即停止并释放音频会话。
- 同时只能有一条播报；历史按钮、自动播报、ASR 录音都会抢占停止。

## 文件清单

新增：

- `Packages/DeepSeekTools/Package.swift`：本地 Swift Package，`DeepSeekTools` library product，iOS 16+ / macOS 13+，Swift 5 语言模式。
- `Packages/DeepSeekTools/Sources/DeepSeekTools/DeepSeekToolsClient.swift`：统一客户端与 base URL / 鉴权。
- `Packages/DeepSeekTools/Sources/DeepSeekTools/DeepSeekAsr.swift`：ASR multipart 请求与解码。
- `Packages/DeepSeekTools/Sources/DeepSeekTools/DeepSeekTtsSession.swift`：TTS 会话与事件解析。
- `Packages/DeepSeekTools/Sources/DeepSeekTools/DeepSeekTtsTransport.swift`：`TtsTransport` / `URLSessionTtsTransport`。
- `Packages/DeepSeekTools/Sources/DeepSeekTools/DeepSeekToolsError.swift`：统一结构化错误。
- `Packages/DeepSeekTools/Tests/DeepSeekToolsTests/…`：ASR / TTS 包内测试。
- `Packages/DeepSeekTools/README.md`：包的用法与接口说明，开源时直接带走。
- `Packages/StreamTTSCore/Package.swift`：vendored 包，只有 `StreamTTSCore` 一个 library，无外部依赖。
- `Packages/StreamTTSCore/Sources/StreamTTSCore/…`：上游 5 个 core 文件（`AudioBufferAccumulator` / `StreamingAudioPipeline` / `StreamingTTSController` / `TTSProvider` / `Errors`）。
- `Packages/StreamTTSCore/Tests/StreamTTSCoreTests/…`：上游 core 测试。
- `Packages/StreamTTSCore/LICENSE` / `README.md`：保留 MIT 版权和上游 commit 说明。
- `Feral/Core/Voice/Tts/TtsSpeechText.swift`：清洗、断句、计费字符估算。
- `Feral/Core/Voice/Tts/DeepSeekTtsProvider.swift`：`TTSProvider` 适配，桥接 DeepSeek WS，负责 9,000 字符换会话。
- `Feral/Core/Voice/Tts/TtsPlayback.swift`：`TtsPlayback` 协议 + `StreamTtsPlayback`（音频会话、控制器生命周期、中断）。
- `Feral/Core/Voice/Tts/TtsSpeaker.swift`：`TtsSpeaker`、`TtsNotice`、`TtsSpeechItem`。
- `Feral/Core/Voice/DeepSeekVoiceErrorText.swift`：把 `DeepSeekToolsError` 翻成中文提示。

修改：

- `project.yml`：加本地包 `DeepSeekTools` 和 `StreamTTSCore`，Feral target 链接两个产品。
- `Makefile`：加 `test-package`，并让 `test` 先跑两个包的测试。
- `Feral/Core/Voice/DeepSeekAsrClient.swift`：内容移入包，删掉独立客户端与 `AsrError`；`AsrKeyStore.swift` 改名 `DeepSeekVoiceKeyStore.swift`（钥匙串 service / account 不变）。
- `Feral/Features/Chat/VoiceInputController.swift`：改用 `DeepSeekToolsClient.transcribe`，Key 文案统一。
- `Feral/Features/Chat/ChatView.swift`：持有并驱动 `TtsSpeaker`，渲染非模态播报提示。
- `Feral/Features/Chat/ChatTranscript.swift`：助手消息喇叭按钮。
- `Feral/Features/Chat/ChatView+Toolbar.swift`：开关缺 Key 守卫。
- `Feral/Features/Chat/SettingSheet.swift` / `AsrKeySection.swift`：改「DeepSeek 语音」区。
- `Feral/Features/Chat/ChatComposerHost.swift`：录音开始时停播（若 `ChatView` 拿不到 voice 实例，则通过回调）。
- `FeralTests/DeepSeekAsrClientTests.swift`：迁到包内 `DeepSeekAsrTests`。
- `FeralTests/VoiceInputControllerTests.swift`：改用 `DeepSeekToolsError` 或测试用错误。
- `README.md`：语音播报与本地包一节。

## 测试

单元测试不碰真实网络和音频设备：

- `TtsSpeechTextTests`
  - 代码块 / mermaid / 行内代码 / 图片 / 链接 / HTML / 表格清洗。
  - 增量喂入不重复、不丢句；跨批次的句子边界；未闭合围栏不出声。
  - 长句在逗号处切开；`finish()` 吐尾句。
  - 汉字计费字符 = 2。
  - 「（已停止）」「（模型没返回内容）」不读。
- 包内 `DeepSeekToolsTests`（`swift test`，假 `TtsTransport` + URLProtocol）
  - ASR 迁移过来的用例：multipart、Bearer、`text` 解码、401 / 413 / 429 / 503 / 504、坏 JSON。
  - TTS：URL、查询参数、`Authorization` 与 ASR 共用同一份配置。
  - 逐句发 `text` 事件，结束发 `finish_text`。
  - 二进制 PCM 原样交给调用方；`finish code` 与握手状态码映射成对应 `DeepSeekToolsError`。
- 包内 `StreamTTSCoreTests`：直接使用上游 core 测试，验证 vendored 代码可编译、累积器和管道行为未在搬运中损坏。
- App 侧 `DeepSeekVoiceErrorTextTests`：ASR / TTS 的结构化错误都翻成中文，且不带 Key。
- App 侧 `DeepSeekTtsProviderTests`（假 `TtsSessioning` 工厂）
  - `outputFormat` 是 24 kHz / Int16 / 单声道。
  - 文字块逐句进会话，音频块原样进输出流，文字结束发 `finish_text`。
  - 计费字符超过 9,000 时关闭旧会话、开新会话。
  - 会话错误原样抛给播放层。
- `TtsSpeakerTests`（假 `TtsPlayback`）
  - `feed` 只发完整句子；新句子按顺序 `yield`。
  - `endTurn` 排空后回 idle；`didSpeak == false` 的回合用 `committed` 补播（子代理模式）。
  - `didSpeak == true` 的回合把 `speakingMessageID` 绑到刚提交的消息，尾巴播放期间 `toggle` 是停止而不是重读。
  - 助手消息 `speak` / `toggle` 切换与停止。
  - 缺 Key 不建播放器、发 `.missingKey`，每个启动周期只提示一次。
  - 播报中开新一轮会先停旧的。
  - 中途 `stop()` 后本轮 `feed` 不再出声；`beginTurn` 后恢复。
  - 中途失败只影响本次播报。
- 现有 `SpeechSettingsTests` 保留；补一个「开关打开缺 Key 不生效」的视图层用例（如可测）。

验证命令：`make test`（先 `swift test` 跑两个包，再在模拟器跑 App 全量）；真机手测 `make run`，重点听首句延迟、句间连续性、切后台/来电/录音打断。

## 留给实现者

- `StreamTTSCore` 的音频会话由 App 侧管：只设置 `.playback` / `.spokenAudio` / `.duckOthers`，不调用 AudioKit 之类的全局引擎。
- `StreamTtsPlayback.finish()` 的等待时机：`controller.finish()` 后等 `waitUntilFinished()` 再释放会话。
- `TtsSpeaker` 的播放器是「首句才建」还是 `beginTurn` 就建——倾向前者，避免用户只看思考时白建引擎。
- 滚动换会话时，旧 provider `finishText` 与新会话建立的重叠时序。
- 喇叭按钮的具体图标与摆放（内容下方 vs 与复制按钮同排）。
- 非模态提示条的具体样式、自动消失时长和「去设置」跳转。
- `ChatComposerHost` 里停播回调的最小改法。
- vendored 包的 LICENSE / 上游 commit 说明；目录结构保持能直接替换成上游远端包。

## 决策记录

| 决策 | 取值 | 原因 |
|---|---|---|
| 播报时机 | 开关记住，新回答自动播；生成完成后可点按播 | 用户明确要求 |
| 点播范围 | 仅生成完成的正文；生成中不可点播 | 用户明确要求 |
| 实时实现 | WebSocket 流式 PCM | 句间连续，符合「像在说话」 |
| 只读内容 | 仅 `content`，不读 `reasoning` | 用户明确要求 |
| Key | 复用 ASR 的 DeepSeek Key | 同一账号同一把 Key，不增加配置负担 |
| 客户端组织 | ASR + TTS 合并为 `DeepSeekToolsClient`，现在抽成 `Packages/DeepSeekTools` 本地包 | 共用 Key、传输和错误；用户要求现在就作为依赖引入，便于开源 |
| 自动播报范围 | 所有助手回答，包括子代理模式一次性落库的回答 | 不漏读，且用 `didSpeak` 去重 |
| 关闭开关 | 本轮静音、不补读；下一轮恢复 | 避免「关掉还在响」 |
| 失败提示 | 非模态提示，自动播报不弹窗 | 不打断聊天 |
| 音色 | 固定 `stella` | 第一版不做选择器 |
| 播放引擎 | vendored `StreamTTSCore`（MIT，固定上游 commit） | 不手写 PCM 引擎，又不引入 gRPC 和远端依赖 |
| 失败策略 | 只停播报，不影响聊天 | TTS 是增强，不是主链路 |
