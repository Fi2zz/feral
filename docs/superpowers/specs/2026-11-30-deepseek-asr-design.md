# DeepSeek ASR 语音输入设计

- 日期：2026-11-30
- 状态：已批准

## 意图

给对话输入条接上 DeepSeek 的语音识别：按住输入框空白处说话，松手后整段音频上传到
`POST https://api.deepseek.com/v1/tools/asr`，转写出的文字填入输入框。ASR 使用**单独保存的
DeepSeek API Key**，与对话提供商、对话 Key 都不共用。

## 目标

- 输入为空时，按住输入框空白处可录音；松手转写，识别完成后**直接发送**。
- 上滑超过阈值再松手 = 取消，不转写、不上传。
- 按住时底部升起整块蓝色渐变录音面板（约 320 pt 高）：白色「松手发送，上滑取消」文案 + 小号计时 +
  底部白色波形条；聊天流仍在上方可见，输入条继续挂载在被覆盖的位置（保证手指下的手势不丢）。
- 录音上限 120 秒（接口限制），到点自动停止并按正常松手处理；短于 0.5 秒视为误触丢弃。
- 录音 16 kHz、单声道、16 位 PCM WAV（120 秒约 3.8 MB，低于 8 MiB 上限）。
- 设置页新增独立「语音识别」区，Key 存钥匙串 service `com.fi2zz.feral.asr`、account
  `DEEPSEEK_ASR_API_KEY`；与对话用的 `com.fi2zz.feral.deepseek` 互不影响。
- 未配置 Key、未授权麦克风、服务端错误（400 / 408 / 413 / 429 / 503 / 504）都明确提示。
- 音频只写临时文件，上传结束或取消后删除；转写文本不额外落库。

## 非目标

- 不做流式识别（接口不支持），不做实时字幕。
- 不替换系统听写，不接 Apple Speech。
- 不做真实音量波形；波形只是按住期间的装饰动画，不反映麦克风电平。
- 不把 ASR Key 并入提供商 Key 区，也不随提供商切换。
- 不改对话发送、搜索、附件与持久化逻辑。

## 约束

- iOS 17，SwiftUI；音频用 AVFoundation（`AVAudioRecorder`）。
- 接口无语言参数，语种自动识别；双声道只认左声道，我们直接录单声道。
- 录音需要 `NSMicrophoneUsageDescription`，由 XcodeGen 从 `project.yml` 写进 Info.plist。
- 首次按住触发系统权限弹窗会打断当前手势，授权后需再按一次；界面要说明。
- 录音期间不能替换手指下的手势视图，否则松手事件会丢；输入框占位区保持同一身份。

## 方案

| 方案 | 取舍 |
|---|---|
| A. `AVAudioRecorder` 直出 WAV，松手后 multipart 上传（选定） | 代码最少，WAV 参数由 recorder 保证；整段上传符合接口语义 |
| B. `AVAudioEngine` 手动收 PCM 再封 WAV | 可控但多一层缓冲、格式转换与错误处理，这个需求用不上 |
| C. 系统 Speech 实时转写 | 不是 DeepSeek ASR，且用户明确要用自己的 Key / 额度 |

按住手势用 `DragGesture(minimumDistance: 0)`：一次手势同时拿到按下、位移（上滑取消）和松手，
比 `LongPressGesture` + 松手检测可靠，也能避免长按判定延迟。

### 结构

- `Feral/Core/Voice/AsrKeyStore.swift`：钥匙串读写门面（对齐 `SearchKeyStore`）。
- `Feral/Core/Voice/DeepSeekAsrClient.swift`：multipart 请求、响应解码、状态码到中文原因的映射。
- `Feral/Core/Voice/VoiceRecorder.swift`：权限、音频会话、录音、120 秒上限、临时文件生命周期。
- `Feral/Features/Chat/VoiceInputController.swift`：`@MainActor` 状态机（idle / recording / transcribing），
  把录音与上传串起来，输出 `elapsed`、`cancelArmed`、`error` 和转写结果。
- `Feral/Features/Chat/HoldToTalkModifier.swift`：按住/上滑/轻点手势（视图身份在录音期间不变）。
- `Feral/Features/Chat/VoiceRecordingPanel.swift`：底部蓝色渐变面板、文案与波形动画。
- `Feral/Features/Chat/AsrKeySection.swift`：设置页 Key 区。
- 修改：`ChatComposer`（占位区 + 按住手势）、`ChatView`（持有 controller、面板覆盖、转写后发送、错误弹窗）、
  `CoachSettingsSheet`（插入 Key 区）、`project.yml`（麦克风用途文案）、README。

### 交互细节

- 输入为空时，占位区可按住说话。轻点聚焦打字；按住约 100ms 开始录音（按下即高亮 + 触感）。
  按住后底部升起蓝色渐变面板，覆盖输入区与部分聊天流；面板顶部渐隐到背景色，底部为饱和蓝色，
  中间是「松手发送，上滑取消」，底部一排白色波形条（`TimelineView(.animation)` 驱动，
  正弦相位差，不额外起 Timer）。
- 按住期间输入条保持挂载、被面板盖住（面板 `allowsHitTesting(false)`），不要在手指下替换占位区。
- 上滑超过 60 pt：文案变「松开取消」，波形变色；松手即取消。
- 松手且时长 ≥ 0.5 秒：面板文案变「正在识别…」，波形继续；转写成功后**先在蓝色面板显示识别文字**
  （带「已识别」标记），同时立即上屏发送；面板停留约 0.6 秒后收起。
  识别结果为空（静音）则恢复输入条并提示「没有识别到内容」，不发送。
  若此时正在生成回复或联网搜索，转写文本留在输入框草稿里，不静默丢弃。
- 达到 120 秒上限：在 119.5 秒自动停止（留半秒余量，避免上传越过接口限制），
  面板显示「已达 2 分钟，正在识别…」。
- 手势被系统取消（权限弹窗、来电、控制中心、退到后台）：停录音、删临时文件，不发送。
- 首次按住但未授权：发起系统权限请求，本次不录音，提示「已授权，请再按住说话」；被拒绝则弹窗
  提供「去设置」。
- 未配置 ASR Key：不录音，弹窗提供「去设置」直接打开设置页。
- 转写失败：面板收起，弹窗说明状态码与原因；这次内容不发送。

## 验证

- 单元测试：multipart 请求体与鉴权头、成功解码、401/413/429/503 错误映射、坏 JSON；
  录音时长规则（0.5 秒下限、119.5 秒自动停、120 秒展示上限）与计时格式。
- `make test` 全绿；`make web-check` 不受影响。
- 真机 `make run`：授权麦克风 → 按住出现蓝色渐变面板与波形 → 说一句松手 → 自动发出并收到回答；
  上滑取消；无 Key 时的弹窗；120 秒自动停。
- README 补「语音输入」与独立 Key 的说明。
