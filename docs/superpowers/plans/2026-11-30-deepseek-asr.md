# DeepSeek ASR 语音输入实现计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 按住麦克风录音、松手调用 DeepSeek ASR 转写并直接发送；录音期间显示 DeepSeek 风格的底部蓝色渐变波形面板；ASR 使用单独保存的 API Key。

**Architecture:** 音频用 `AVAudioRecorder` 直出 16 kHz 单声道 16 位 WAV；`VoiceInputController` 是 `@MainActor` 状态机（idle / recording / transcribing），把录音器、权限、`DeepSeekAsrClient` 和发送回调串起来；UI 层只渲染状态。输入条在录音期间保持挂载，蓝色面板作为不拦截触摸的覆盖层盖在上面，保证手指下的手势不丢。

**Tech Stack:** Swift 6 / SwiftUI / AVFoundation / URLSession / swift-testing / XcodeGen

**Spec:** `docs/superpowers/specs/2026-11-30-deepseek-asr-design.md`

## Global Constraints

- ASR 端点固定 `https://api.deepseek.com/v1/tools/asr`，`multipart/form-data` 的 `file` 字段；不流式。
- 音频：16 kHz、单声道、16 位 PCM WAV；时长 0.5–120 秒；文件 < 8 MiB。
- ASR Key 独立：钥匙串 service `com.fi2zz.feral.asr`，account `DEEPSEEK_ASR_API_KEY`，与对话 Key 无关。
- 松手后直接发送识别结果；结果为空则不发送并提示。
- 上滑超过 60 pt 松手 = 取消；短于 0.5 秒丢弃；到 120 秒自动停止并按松手处理。
- 录音期间输入条与麦克风按钮不能被替换（手势视图身份稳定），面板 `allowsHitTesting(false)`。
- 音频只落临时文件，成功、失败、取消后都删除。
- 不改对话、搜索、附件与 SwiftData 逻辑。

## Review Focus

- 首次按住触发权限弹窗：本次不录音、手抬起后不会误启动，授权后提示再按一次。
- 上滑取消：取消状态与最终是否上传一致，取消后临时文件被删除。
- 录音期间面板出现不改变输入条布局，松手事件仍能到达麦克风。
- 转写失败或结果为空：不发送、不丢用户已输入内容、能再次按住重试。
- 120 秒自动停与手动松手走同一条路径，不会重复上传或重复发送。

---

### Task 1: ASR 客户端、Key 存取与录音规则

**Files:**
- Create: `Feral/Core/Voice/AsrKeyStore.swift`
- Create: `Feral/Core/Voice/DeepSeekAsrClient.swift`
- Create: `Feral/Core/Voice/VoiceRecordingRules.swift`
- Test: `FeralTests/DeepSeekAsrClientTests.swift`
- Test: `FeralTests/VoiceRecordingRulesTests.swift`

**Interfaces:**
- Produces:
  - `AsrKeyStore.service == "com.fi2zz.feral.asr"`、`AsrKeyStore.account == "DEEPSEEK_ASR_API_KEY"`；
    `isSaved() -> Bool`、`savedKey() -> String?`、`fingerprint() -> String?`、`save(_:) throws`、`clear() throws`。
  - `DeepSeekAsrClient(apiKey: String, session: URLSession = .shared)` 与
    `func transcribe(fileURL: URL) async throws -> String`。
  - `VoiceRecordingRules.minDuration == 0.5`、`maxDuration == 120`、`maxBytes == 8 * 1024 * 1024`；
    `shouldTranscribe(_:) -> Bool`、`clock(_:) -> String`。

- [ ] **Step 1: 写失败测试**

`FeralTests/DeepSeekAsrClientTests.swift`：仿 `FeralTests/McpSearchTests.swift` 的 `URLProtocol` 写法，
建 `MockAsrURLProtocol` 捕获请求、返回预设响应，覆盖：

```swift
@Test("成功：POST multipart，带 Bearer，解出 text")
func transcribes() async throws {
    let url = try TemporaryAudioFile.make()
    defer { try? FileManager.default.removeItem(at: url) }
    MockAsrURLProtocol.respond(status: 200, body: #"{"request_id":"r","text":"你好","duration_ms":1200}"#)

    let text = try await client(apiKey: "sk-asr").transcribe(fileURL: url)

    #expect(text == "你好")
    let request = try #require(MockAsrURLProtocol.lastRequest)
    #expect(request.httpMethod == "POST")
    #expect(request.url?.absoluteString == "https://api.deepseek.com/v1/tools/asr")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-asr")
    #expect(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=") == true)
    let body = String(decoding: try #require(request.bodyData), as: UTF8.self)
    #expect(body.contains("name=\"file\""))
    #expect(body.contains("filename=\"speech.wav\""))
}

@Test("401 把 Key 问题和状态码带出来")
func unauthorized() async {
    MockAsrURLProtocol.respond(status: 401, body: #"{"error":{"message":"invalid key"}}"#)
    await #expect(throws: AsrError.self) {
        _ = try await client(apiKey: "bad").transcribe(fileURL: url)
    }
}
```

再覆盖 `413`（提示 8 MiB / 2 分钟）、`429`（请求过多）、`503`（繁忙）、坏 JSON（`invalidResponse`）。

`FeralTests/VoiceRecordingRulesTests.swift`：

```swift
@Test("短于 0.5 秒丢弃，0.5 秒起转写")
func minimumDuration() {
    #expect(VoiceRecordingRules.shouldTranscribe(0.49) == false)
    #expect(VoiceRecordingRules.shouldTranscribe(0.5))
    #expect(VoiceRecordingRules.shouldTranscribe(1.2))
}

@Test("计时显示 m:ss")
func clock() {
    #expect(VoiceRecordingRules.clock(0) == "0:00")
    #expect(VoiceRecordingRules.clock(65) == "1:05")
    #expect(VoiceRecordingRules.clock(120) == "2:00")
}
```

- [ ] **Step 2: 跑测试确认失败**

Run: `make test`
Expected: 编译失败（`AsrError` / `VoiceRecordingRules` / 测试辅助不存在）。

- [ ] **Step 3: 实现**

`AsrKeyStore`：与 `Feral/Core/Search/SearchKeyStore.swift` 同构，service/account 用上面的常量。

`DeepSeekAsrClient`：

```swift
enum AsrError: LocalizedError, Equatable {
    case http(status: Int, message: String)
    case invalidResponse(String)
    case transport(String)
}

struct DeepSeekAsrClient: Sendable {
    static let endpoint = URL(string: "https://api.deepseek.com/v1/tools/asr")!

    let apiKey: String
    var session: URLSession = .shared

    func transcribe(fileURL: URL) async throws -> String
}
```

- 建 boundary `Boundary-\(UUID().uuidString)`；文件字段名 `file`，filename 固定 `speech.wav`。
- 响应 200 解 `{ "text": String }`；非 200 读响应体里的 `error.message`（读不出就用状态码），
  401→「DeepSeek ASR Key 无效或没有权限」，400→「音频格式不对或缺少文件」，408→「上传超时」，
  413→「音频超过 8 MiB」，429→「请求过多」，503/504→「服务繁忙或识别超时」，其余拼状态码。
- 网络错误包成 `.transport`，JSON 解不出包成 `.invalidResponse`。

`VoiceRecordingRules`：三个常量 + `shouldTranscribe`（`>= 0.5`）+ `clock`（`Int` 分秒，向上取整秒）。

- [ ] **Step 4: 跑测试确认通过**

Run: `make test`
Expected: 全部通过。

- [ ] **Step 5: 提交**

```bash
git add Feral/Core/Voice FeralTests/DeepSeekAsrClientTests.swift FeralTests/VoiceRecordingRulesTests.swift
git commit -m "feat(voice): DeepSeek ASR 客户端与独立 Key 存取"
```

---

### Task 2: 录音器与输入状态机

**Files:**
- Create: `Feral/Core/Voice/VoiceRecorder.swift`
- Create: `Feral/Features/Chat/VoiceInputController.swift`
- Test: `FeralTests/VoiceInputControllerTests.swift`

**Interfaces:**
- Consumes: Task 1 的 `VoiceRecordingRules`、`DeepSeekAsrClient`、`AsrKeyStore`。
- Produces:
  - `@MainActor protocol VoiceRecording: AnyObject { func start() throws -> URL; func stop() -> (url: URL, duration: TimeInterval)?; func cancel() }`
  - `@MainActor final class VoiceRecorder: VoiceRecording`（`AVAudioRecorder`，16 kHz 单声道 16 位 WAV）
  - `enum VoicePermission: Equatable { case granted, denied, undetermined }`
  - `@MainActor final class VoiceInputController: ObservableObject`，公开：
    `enum Phase { case idle, recording, transcribing }`、`phase`、`elapsed`、`cancelArmed`、`alert: VoiceAlert?`、
    `onTranscript: ((String) -> Void)?`、`press()`、`dragChanged(translationY: CGFloat)`、`release()`、`dismissAlert()`。

- [ ] **Step 1: 写失败测试（用假录音器/假转写）**

`VoiceInputControllerTests` 注入：

```swift
let controller = VoiceInputController(
    recorder: fakeRecorder,
    hasKey: { true },
    permission: { .granted },
    requestPermission: { true },
    transcribe: { url in "你好" },
    now: { clock.now }
)
```

覆盖：

```swift
@Test("没有 Key：不录音，提示去设置")
func missingKey() { ... }        // press() 后 recorder.started == false，alert == .missingKey

@Test("上滑取消：不转写、删文件")
func cancelBySliding() { ... }   // press, dragChanged(-80), release; transcribe 未被调用，recorder.cancelled

@Test("短于 0.5 秒丢弃")
func tooShort() { ... }          // fake stop 返回 0.3 秒；transcribe 未调用

@Test("正常松手：转写后回调文本")
func happyPath() async { ... }   // fake stop 返回 1.2 秒；等待 phase 回 idle；onTranscript 收到 "你好"

@Test("转写失败：报错且不发送")
func failure() async { ... }     // transcribe 抛错；onTranscript 未调用，alert 有原因

@Test("到 120 秒自动停：只转写一次、只发送一次")
func autoStopAtTwoMinutes() async { ... } // press 后推进 now 到 +120，tick()；再 tick()/release() 不重复
```

首次权限为 `.undetermined` 时：`requestPermission` 被调用、`recorder.started == false`，并给出「请再按住说话」的提示。

- [ ] **Step 2: 跑测试确认失败**

Run: `make test`
Expected: 编译失败（`VoiceInputController` 不存在）。

- [ ] **Step 3: 实现 `VoiceRecorder`**

- `start()`：检查权限；`AVAudioSession.sharedInstance().setCategory(.record, mode: .default)`、`setActive(true)`；
  临时路径 `FileManager.default.temporaryDirectory/<UUID>.wav`；settings：

```swift
[
    AVFormatIDKey: Int(kAudioFormatLinearPCM),
    AVSampleRateKey: 16_000.0,
    AVNumberOfChannelsKey: 1,
    AVLinearPCMBitDepthKey: 16,
    AVLinearPCMIsFloatKey: false,
    AVLinearPCMIsBigEndianKey: false,
]
```

  `AVAudioRecorder` prepare/record；失败抛 `VoiceRecorderError`。
- `stop()`：停录音、`setActive(false, options: .notifyOthersOnDeactivation)`，用文件属性/时长返回 `(url, duration)`。
- `cancel()`：停、恢复音频会话、删除临时文件。

- [ ] **Step 4: 实现 `VoiceInputController`**

- `press()`：`phase == .idle` 才处理；`hasKey()` 假 → `alert = .missingKey`；权限 `.denied` → `.permissionDenied`；
  `.undetermined` → 异步请求，授权后 `alert = .permissionGranted`（「已授权，请再按住说话」），本次不录音；
  `.granted` → `recorder.start()`，`phase = .recording`，启动 0.1 秒循环更新 `elapsed`，到 120 秒自动 `finish(auto: true)`。
- `tick()`（internal，测试可直接调用）：刷新 `elapsed`；第一次到达 `maxDuration` 时触发自动 `finish(auto: true)`，
  并靠 `phase` 守卫保证只触发一次。
- `dragChanged(translationY:)`：recording 时 `cancelArmed = translationY < -60`。
- `release()`：`cancelArmed` → `recorder.cancel()`、回 idle；否则 `finish`：
  `stop()` 得到时长；`!shouldTranscribe` → 丢弃文件回 idle；否则 `phase = .transcribing`，
  `Task { try await transcribe(url); onTranscript(text) }`，失败 `alert = .failed(ErrorText.reason(error))`，
  结束删文件、回 idle。
- `onTranscript` 由 ChatView 设置：写入 `draft` 并立即 `send()`；空串不发送，提示「没有识别到内容」。

- [ ] **Step 5: 跑测试确认通过**

Run: `make test`
Expected: 全部通过。

- [ ] **Step 6: 提交**

```bash
git add Feral/Core/Voice/VoiceRecorder.swift Feral/Features/Chat/VoiceInputController.swift FeralTests/VoiceInputControllerTests.swift
git commit -m "feat(voice): 按住录音状态机与 WAV 录音器"
```

---

### Task 3: 蓝色录音面板与界面接线

**Files:**
- Create: `Feral/Features/Chat/VoiceRecordingPanel.swift`
- Create: `Feral/Features/Chat/VoiceHoldButton.swift`
- Create: `Feral/Features/Chat/AsrKeySection.swift`
- Modify: `Feral/Features/Chat/ChatComposer.swift`（右下角麦克风换成 `VoiceHoldButton`）
- Modify: `Feral/Features/Chat/ChatView.swift`（持有 controller、面板覆盖、`onTranscript`、错误弹窗）
- Modify: `Feral/Features/Chat/CoachSettingsSheet.swift`（插入 `AsrKeySection`）
- Modify: `project.yml`（`NSMicrophoneUsageDescription`）

**Interfaces:**
- Consumes: Task 2 的 `VoiceInputController`。
- Produces:
  - `VoiceRecordingPanel(phase:elapsed:cancelArmed:)`
  - `VoiceHoldButton(onPress:onDrag:onRelease:)`
  - `AsrKeySection()`（自行读写 `AsrKeyStore`）

- [ ] **Step 1: 录音面板**

- 高度 320 pt，贴底，`.ignoresSafeArea(edges: .bottom)`。
- 背景：`LinearGradient(colors: [.clear, Color(red: 0.16, green: 0.42, blue: 0.98).opacity(0.92)], startPoint: .top, endPoint: .bottom)`。
- 中间白色文案：recording 且未上滑 → 「松手发送，上滑取消」；上滑 → 「松开取消」；transcribing → 「正在识别…」。
- 文案下方小号白色计时 `VoiceRecordingRules.clock(elapsed)`。
- 底部波形：48 根 `Capsule`，宽 2、间距 4，高度 `4 + 16 * (0.5 + 0.5 * sin(t * 4 + i * 0.5))`，
  `TimelineView(.animation(minimumInterval: 1.0 / 30.0))` 驱动；上滑取消时波形改成红色调。
- 整块 `.allowsHitTesting(false)`。

- [ ] **Step 2: 按住按钮**

`VoiceHoldButton`：与现在麦克风同尺寸的圆形按钮，用
`DragGesture(minimumDistance: 0).onChanged { onDrag($0.translation.height) }` 首次触发 `onPress()`、
`.onEnded { onRelease() }`；录音时图标变红、无额外布局变化（保证手势视图身份稳定）。

- [ ] **Step 3: 接线**

- `ChatView` 增加 `@StateObject private var voice = VoiceInputController.live()`；
  `voice.onTranscript = { text in draft = text; send() }`（空串时让 controller 直接给提示）。
- body 用 `ZStack(alignment: .bottom)` 包住现有 `VStack`；`voice.phase != .idle` 时覆盖 `VoiceRecordingPanel`。
- `ChatComposer` 增参 `voice: VoiceInputController`，`trailingControl` 的麦克风分支换成
  `VoiceHoldButton(onPress: voice.press, onDrag: voice.dragChanged, onRelease: voice.release)`。
- 弹窗：`voice.alert` 用 `.alert(item:)`；`.missingKey` 提供「去设置」→ `isShowingSettings = true`；
  `.permissionDenied` 提供「去设置」→ `UIApplication.openSettingsURLString`；其余「好」。
- 设置页：`AsrKeySection` 放在运行时状态之后、智能搜索之前；footer 说明「DeepSeek 语音识别需要单独一把
  Key，与对话 Key 分开保存；音频只用于本次转写」。
- `project.yml` 的 `info.properties` 增加：
  `NSMicrophoneUsageDescription: 按住说话需要录音，音频会发送给 DeepSeek 转写成文字。`

- [ ] **Step 4: 编译并装到手机**

Run: `make run`
Expected: `BUILD SUCCEEDED`，安装并启动成功。

- [ ] **Step 5: 真机手动验证**

- 设置里填 ASR Key → 返回输入页按住麦克风：底部蓝色渐变面板、波形、文案出现。
- 说一句松手：显示「正在识别…」，随后这句话自动发出并收到回答。
- 再按住上滑：文案变「松开取消」，松手后不发送。
- 不填 Key 按住：弹窗能跳设置。首次授权：本次不录音，再按可录。
- 录满 120 秒自动停（可临时把 `VoiceRecordingRules.maxDuration` 改小验证后还原，或只验规则测试）。

- [ ] **Step 6: 提交**

```bash
git add Feral/Features/Chat Feral/Features/Chat/ChatView.swift project.yml
git commit -m "feat(voice): 按住说话的蓝色录音面板与设置页 Key"
```

---

### Task 4: README 与最终验证

**Files:**
- Modify: `README.md`

- [ ] **Step 1: 补 README**

在「选提供商、填 API Key」之后加「语音输入」：
- 按住麦克风、上滑取消、松手直接发送；上限 120 秒。
- 设置页独立 ASR Key（与对话 Key 分开），音频发给 `https://api.deepseek.com/v1/tools/asr`，
  只在本次转写中使用，不落库。
- 首次使用会弹麦克风权限。

- [ ] **Step 2: 全量测试**

Run: `make test`
Expected: 全部通过。

Run: `make test-llm`
Expected: 全部通过（联调用例不受影响）。

- [ ] **Step 3: 装到手机确认**

Run: `make run`
Expected: 安装启动成功，按 Task 3 的手动清单再走一遍。

- [ ] **Step 4: 提交**

```bash
git add README.md
git commit -m "docs(voice): 补语音输入与独立 ASR Key 说明"
```
