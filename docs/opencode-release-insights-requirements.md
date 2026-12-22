# OpenCode Mobile 发版亮点 → Feral 需求与实施方案

- 日期：2026-12-22
- 来源：`opencode/opencode-mobile`（上游 monorepo `anomalyco/opencode-mobile`）
  - GitHub Releases：monorepo 27 条（`ios/v0.528.1`～`ios/v0.575.6`，`android/v0.9.0`～`v0.9.14`），旧仓库 `anomalyco/opencode-android` 39 条（`v0.2.2`～`v0.8.30`）
  - App 内 What’s New：`ios/OpenCode/Settings/WhatsNew/Entries/` 共 216 条（55 个 `feature` + 161 个 `smaller`，2026-10-06～12-20）
  - 发布文档：`ios/docs/releasing.md`、`android/docs/releasing.md`、`ios/scripts/version.sh`
- 定位：把上游发版日志里有价值的点转成 Feral 可落地的需求清单。本文只定义需求、方案和验收标准，**不代表对应功能已经实现**。
- 旧清单关系：`docs/remote-opencode-port-backlog.md` 是 12-06 的粗粒度可搬清单；本文对重叠条目（富权限、语音输入、媒体、链接预览、revert、What’s New 等）给出了最新代码现状与细化方案。旧清单的「已经搬过的」「明确不做」继续有效。

---

## 0. 方法论与筛选边界

### 0.1 上游日志怎么看

上游 GitHub Release 由 `gh release create --generate-notes` 自动生成，正文基本是 PR 标题列表；真正的产品意图、交互细节和使用示例写在 App 内 What’s New 条目里（一条目一文件，含 `summary` / `details` / `example` / `tryIt`）。所以搬功能时不能只看 PR 标题，要回到对应 What’s New 文件和实现代码核对语义。

### 0.2 本次调研确认的 Feral 现状基线

| 领域 | 已有底子 | 关键缺口 |
| --- | --- | --- |
| 连接与传输 | 多地址并发竞速 `chooseAddress()`（`RemoteMonitorStore.swift:1713`）、SSE watchdog（`RemoteStreamWatchdog.swift`）、退避重连、持久化缓存与 outbox | 断连横幅无延迟抗闪烁；outbox 无互斥/非单条重试/无防重核对；诊断只串行探 `/api/info`；无目录丢失恢复 |
| Composer | 本地/远程共用 `ChatComposer`；远程有 steer/queue 菜单、DeepSeek 听写自动发送、slash/@ 文件菜单、文件上传/选服务端文件 | 运行中 Send 多点一次菜单；@ 只列顶层非目录前 30 个、无内联补全；长粘贴不转卡片；模型无收藏/行内思考等级 |
| 权限 / 请求 | `RemotePermissionCard`（once/always/reject + diff）、`RemoteFormCard`（多类型 + 校验 + 「其他…」）、409 冲突恢复、子代理请求根会话归属；`replyPermission(..., message:)` 与 Kimi `feedback` 映射已通 | 权限卡 UI 没有拒绝反馈输入框；问题卡只能「取消」不能本地折叠；Stop 无 stopping 防连点 |
| 子代理 / 后台 | OpenCode 子代理卡片、递归后代计数条 `RemoteSubagentBarView`、只读子会话与嵌套下钻 `RemoteSubagentSheet` | Shell/Job 藏在「电脑控制」且不轮询；无统一后台工作胶囊；`execute` Code Mode 无专属解析 |
| Transcript / 媒体 | MarkdownUI + `FeralMarkdownTheme`、`CodeBlockCard`（Highlightr，8k 高亮上限、流式不高亮）、Mermaid（Pele）、`RemoteTurnDocumentsView`（仅最新一轮变更文档） | 用户气泡/工具输出无长度折叠；`- [~]` 不支持；无跨块 Markdown 序列化选择/Quote；图片不能缩放翻页；无标注；无 Session Media；链接卡只显示 host |
| 编辑会话 | fork、导出/分享 markdown、被动识别 compaction 条目 | 无主动 compact、无 Revert to Here（`/revert/stage`、`/revert` 未接） |
| 语音输入 | `VoiceInputController` + `VoiceRecorder`（16k 单声道 WAV，0.5s–120s），按住说话、上滑取消、右滑转写编辑，本地/远程已接入 | 切本地会话不隔离录音归属（可能串发到新会话！）；无 slide-to-lock；录音不保持屏幕常亮；音频文件转写后即删、不发原声 |

### 0.3 明确不纳入（延续既有产品边界）

以下上游重点方向**不立项**，与 `docs/remote-opencode-port-backlog.md`「明确不做」保持一致：

- **全双工语音通话**：Living Orb / Wisp / 玻璃点阵球、GPT-Live 模型切换、通话音效（breath / shimmer / sigh）、通话 barge-in、通话中放音乐/递 Uber 链接、Mute/End 胶囊通话卡。Feral 语音路线是「按住说话 ASR → 文字发送」+「流式 TTS 播报」，不做实时语音通话。
- **APNs / relay 推送、Share Extension、Live Activity**：沿用排除结论（`RemotePermissionCard` 的本地「静音」目前也只是图标标记）。
- **Client Tools / Agent 请求看屏幕**：`Share Screen with Agents`、`ios_voice_*`、语音触发 App 截屏（即使上游做了闪屏后置与快门声防拾取，仍依赖官方 client tools 大工程）。
- **RuneKit 闭源渲染引擎**：上游用 vendor 的 `RuneKit.xcframework` 画原生 Mermaid 和文件图标；Feral 已有 Pele Mermaid，不引入新的二进制闭源依赖。

### 0.4 暂缓立项、仅作远期参考

- **全量 i18n / 56 语言 / RTL**：Feral 全库无 `.xcstrings`，文案硬编码简体中文（`project.yml` `developmentLanguage: zh-Hans`）。本地化是独立工程，新代码顺手把方向性图标写成 `chevron.forward` 或用语义镜像即可，不单开 i18n 需求。上游翻译用 Gemini 批量翻完即删会话的做法，等 Feral 真要做多语言时再参考。
- **完整 What’s New + `All Experiments` 注册中心**：Feral 目前只有一个实验开关（`feral.chat.subagent`），现在建 `Entries/` 目录 + 生成脚本 + 已读迁移属于过度设计。我们只吸收 What’s New 的三条交互原则并落进具体功能：
  1. **「填入提示词但绝不自动发送」**：所有 Starter prompt、Try It、Revert 恢复文字，一律放进草稿箱，由用户确认后再点发送。
  2. **不覆盖已有草稿**：新提示词/恢复文字追加在现有草稿下方（上游叫 `typeBelow`）。
  3. **开发者工具与普通功能分层**：调试入口收在开发者/高级设置里，不污染普通列表。
- **上游发版工程机制**（留作 Feral 未来上 TestFlight 外测 / CI 自动发版时的参考备忘，当前 Feral `MARKETING_VERSION` 0.1.0 不需要照搬）：
  - iOS 版本号纯由 git diff 推导（基线 `0.528.0`，改动 ≥400 行跳 minor、`type!:` 跳 major，排除 lock/pbxproj），所以上游版本号从 `0.528.1` 跳到 `0.561.2` 是机制使然，不是手动跳号。
  - TestFlight `MARKETING_VERSION` 固定写死 `9.0.0`，防止 App Store 审核通过后该版本号被 Apple 关闭上传；build 号完全交给 Xcode Cloud（手动 `asc`/Organizer 上传抢号曾导致 build 705–712、717–718 分发失败；stray 高版本 build 227 曾遮蔽 228–264）。
  - 禁止手动发版的原因：每次 Release 都会推送通知外部测试员，上游 agent 曾一天手切 8 个 Release。定时任务用 UTC 写 4 个整点再按 `America/Chicago` 过滤，处理夏令时。
  - Android 侧零 GitHub Secrets（OIDC → 限定 `dev` + `release` environment 的 AWS IAM Role → Secrets Manager 逐步取密钥）；先传 Play 成功再打 tag，失败不烧版本号；Play 审核中拒绝上传避免重排队；upload key 与侧载 APK key 分离（两者装的包不能互相覆盖升级）。

---

## 1. 需求优先级总表

「端」列含义：本地 = 本地 LLM 聊天；OC = 远程 OpenCode server；Kimi = 远程 Kimi Code relay。

| 批次 | # | 需求 | 端 | 上游灵感来源 | 主要依赖/改动面 | 工作量 |
| --- | --- | --- | --- | --- | --- | --- |
| P0 | 1 | Outbox 恰好一次与单条重试 | OC（Kimi 视 inbox 支持） | 弱网发送绝不重发（10-11） | `RemoteMonitorStore` 拆出 `RemoteOutboxCoordinator`、`RemoteClient.prompt` | 中 |
| P0 | 2 | 语音听写切会话防串发 + 屏幕常亮 | 本地 + OC + Kimi | 录音不串会话、语音保持唤醒（12-20） | `VoiceInputController`、`ChatComposerHost` | 小 |
| P0 | 3 | 权限卡 Deny 反馈、请求卡折叠、Stop 防连点 | OC + Kimi | Deny 填替代指令（10-12）、折叠问题（11-02）、Stop 立即反馈（10-11） | `RemoteRequestCards.swift` 拆子视图、`RemoteMonitorStore` | 小中 |
| P0 | 4 | 连接抗闪烁与诊断分层 | OC + Kimi | Reconnecting 延迟出现（11-05）、错误码/DNS 详情（10-16）、RTT 均值（10-27） | `RemoteConnectionBanner`、`RemoteDiagnosticsView` | 小中 |
| P0 | 5 | 会话目录丢失恢复（迁移重发） | OC | Sessions Outlive Their Folder（10-31） | `POST /api/session/:id/move`、失败气泡操作 | 小中 |
| P1 | 6 | Steer/Queue 一键直达 + 失败运行操作行 | OC（部分降级） | Steer While It Works（10-11）、When a Run Fails（10-12） | `ChatComposer`、失败 run 卡 | 中 |
| P1 | 7 | Revert to Here 与手动 Compact | OC | Revert to Here（10-20） | `/revert/stage`、`/revert`、`/compact` | 中 |
| P1 | 8 | 长内容防爆与 Markdown 细节收口 | 本地 + OC + Kimi | 50k/10k 折叠、200 runs 降级（Releases）、`- [~]`（11-28）、Plain Text Code Blocks（12-20） | `FeralMarkdownTheme`、代码卡、气泡视图 | 中 |
| P1 | 9 | 统一图片查看器 + 圈点标注 + Quote | 本地 + OC | Images Like Photos（10-10）、Draw on Images（11-13）、Quote Replies（10-18） | 新 `ImageViewerSheet`、PencilKit、草稿追加 | 中 |
| P1 | 10 | 输入时内联 `@` / `/` 自动补全 | OC 完整，Kimi 简化 | Composer Autocomplete、`@` 建议文件夹（Android #200） | `ComposerTextEditor`、纯函数 token 解析器、`/api/fs/find` | 中 |
| P1 | 11 | 后台工作统一胶囊 + Code Mode 行 | OC 为主 | Background Scripts（11-19）、Scripts 行展示调用（12-13）、Waiting for output（Android #238） | 合并 `RemoteSubagentBarView` 与 shells/jobs、轮询生命周期 | 中 |
| P1 | 12 | Session Media 聚合 + OG 链接预览 | 本地（媒体）/ OC + Kimi（链接） | Session Media（11-17）、Link Previews（10-12） | 消息聚合模型、带 SSRF 防护的 OG 抓取与缓存 | 中 |
| P2 | 13 | 模型选择器升级 | OC（部分本地） | New Model Picker（11-07）、默认/上次模型（11-08/11-20） | `ModelPickerPanel`、偏好存储 | 中 |
| P2 | 14 | 语音听写增强：slide-to-lock、⌥ 键、原声附件 | 本地 + OC | 听写锁定、12-20 ⌥ 听写、12-12 Send Voice as Audio | `VoiceRecordingRules`、音频附件类型与压缩、模型模态判断 | 中大 |
| P2 | 15 | 会话列表效率：Hide、拖拽置顶、Starter prompts、跨电脑列表 | OC（部分通用） | Hide Sessions（11-09）、Drag to Pin（10-18）、StarterPrompts | `RemoteSessionListView`、`UserDefaults` 隐藏集 | 小中 |
| P2 | 16 | 外接键盘快捷键 + Return 行为开关 | 本地 + 远程 | Session Keyboard Shortcuts（12-12）、Return Key 反复史 | `keyboardShortcut`、`ComposerTextEditor` | 小 |
| P2 | 17 | 视频选择、首帧时长磁贴与本体发送 | OC | 视频发成静态帧的修复（12-13、#180、#236） | PhotosPicker `.videos`、`AVAsset` 缩略图 | 中 |

---

## 2. P0：可靠性与防串扰（建议首批实施）

原则：数据安全优先，修掉现有实现里的确定性隐患，不依赖新后端大特性。每项独立实现、独立测试、独立提交合回 `master`。

### 需求 1：Outbox 恰好一次与单条重试加固

- **用户故事**：隧道、地铁、Wi-Fi 切换时发出的消息不丢、不重；点某一条失败消息的重试只重发那一条。
- **现状证据**：
  - `RemoteMonitorStore.flushOutbox()`（`Feral/Core/Remote/RemoteMonitorStore.swift:561` 起）：遍历 `outbox` 快照直接 `api.prompt`；没有并发互斥——`connect()` 成功自动 flush 与用户手动 retry 可同时跑，两边拿同一份快照各发一次。
  - `retryOutbox(_ id:)`（`RemoteMonitorStore.swift:611`）忽略传入的 `id`，直接 `await flushOutbox()` 重试全部。
  - 失败重试是盲重发：超时/断连时服务端可能已收到并入 inbox，直接重发会在服务端产生第二条消息。
  - `RemoteClient.prompt`（`Feral/Core/Remote/RemoteClient.swift:656-696`）丢弃 HTTP 响应，硬编码返回 `RemotePromptReceipt(..., status: .running)`，导致 `RemoteMonitorStore.swift:1004` 附近的 `.queued` 分支成为死代码。
- **实现方案**：
  1. 新建 `Feral/Core/Remote/RemoteOutboxCoordinator.swift`（≤200 行），把 outbox 的 flush、单条 retry、过期文件清理从 `RemoteMonitorStore` 抽出（store 只做转发和 `@Published` 状态投影，避免继续膨胀 2120 行的大文件）。
  2. 互斥：用单个在途 `Task` 句柄复用（或 actor 串行队列）保证同一时刻最多一个 flush；单条 retry 若 flush 正在进行则排队到其后执行，而非并行发。
  3. 重发前 `serverHas(messageID:)` 核对（对齐上游 `SessionFeature+Delivery.swift:348-359`）：先查会话消息列表里是否已有该 `messageID`（Feral 客户端生成的稳定 ID 就是 `msg_<UUID>`，`RemoteClient` 已放在 body `id`），没有则调 `api.inbox(server:sessionID:)`（`RemoteClient.swift:642`）看待处理项是否包含该 ID。只有确认两端都没有才重新 POST。注意区分：查询本身失败（网络仍断）时不重发，保留 outbox 等下次。
  4. `RemoteClient.prompt` 解析服务端真实响应（先核对上游 V2 prompt 返回 JSON 结构，确认 `status` 字段是 `queued` 还是 `running`），补全 `userMessageID` 与状态。
  5. 失败消息气泡本身加「重试」「放回输入框」操作（目前只有 `RemoteTranscriptView.swift:193` 附近的红字，只能去队列里点）。
- **适用端**：OpenCode 完整支持（`/inbox` 与客户端 `messageID` 已具备）；Kimi 需确认 `inbox` 返回项的 `id` 是否等于客户端 messageID（若不等则仅对 OpenCode 开启 `serverHas` 预检，Kimi 仍享互斥与单条重试）。
- **测试与验收**（扩展 `FeralTests/MockRemoteServer.swift` 或 `FakeRemoteAPI`，Swift Testing）：
  - 模拟 POST 超时但 inbox 已存在该 messageID：再次 flush 时 `prompt` 调用次数为 0，outbox 条目被清掉。
  - 并发同时调用 `flushOutbox()` 和 `retryOutbox(id)`：服务端只收到一次该消息。
  - `retryOutbox(A)` 时 outbox 里还有 B：只重试 A。

### 需求 2：语音听写切会话防串发 + 录音屏幕常亮

- **用户故事**：我在会话 A 按住说话，没松手切到了会话 B，说完松手后这句话绝不能自动发进 B。
- **现状证据**：
  - `VoiceInputController`（`Feral/Core/Voice/VoiceInputController.swift`）只有 `phase` / `cancelArmed` / `editArmed` 等状态，不知道「这次录音属于哪个会话」；`onTranscript` 回调注释直接写明「宿主写入输入框并立即发送」。
  - `ChatStore.switchTo`（`Feral/Features/Chat/ChatStore.swift:158`）切换会话时不处理正在进行的录音/转写；`ChatComposerHost` 收到 `onTranscript` 后往当前草稿写并立即发送，存在跨会话串话风险。
  - 全仓库未使用 `isIdleTimerDisabled`，听写时屏幕会按系统时间自动熄灭。
- **实现方案**：
  1. 在宿主层（`ChatComposerHost` 及远程录音宿主处）给每次录音打「归属标签」：开始录音时记录 `sessionID`（新建会话草稿态用草稿标识）；`onTranscript` 闭包捕获该 ID，交付时比对当前活跃会话 ID。
  2. 归属不一致时：**绝不自动发送**；文字优先写回「原会话的草稿存储」或留在原草稿，并给出轻提示（如「录音文字已存回原会话草稿」）；若原草稿不存在对应存储机制，则直接丢弃并提示，不写入当前会话。
  3. 切会话/退后台中断策略明确化：本地切会话默认 `voice.cancel()`（最简单且无歧义），若用户开启「后台继续听写」类偏好再保留并走第 2 步归属保护；本期默认切会话取消录音，仅给「转写已发出但尚未返回」的异步窗口做第 1、2 步保护。
  4. 录音/转写期间设置屏幕常亮：封装一个小型 `ScreenAwakeController`（按 scene 或 app 级引用计数管理 `UIApplication.shared.isIdleTimerDisabled`，进入 `.active` scene 时同步，录音结束/取消/退后台立即恢复），参考上游 12-20 `Voice Stay-Awake` 条目提到的跨 active scenes 重新应用问题。
- **测试与验收**：单测覆盖「转写异步返回时会话已切换 → 不触发 `send`」；模拟器/真机验证录音超过自动锁屏时间屏幕不灭、结束后恢复自动锁屏。

### 需求 3：权限卡 Deny 反馈、请求卡本地折叠与 Stop 防连点

- **用户故事**：拒绝一个危险操作时顺手告诉 agent「别删，改成移动」；agent 问的问题暂时不想答可以先折叠收起，而不是被迫点「取消」；按停止键立刻知道已经在停了。
- **现状证据**：
  - 链路早已就绪：`RemoteClient.replyPermission`（`RemoteClient.swift:732`）已在 body 里发送 `message`；`KimiClient+Interactions.swift:81-86` 把 `message` 映射为 Kimi 的 `feedback`；store 方法 `replyPermission`（`RemoteMonitorStore.swift:1979` 附近）也接受 `message: String?`。**唯独 UI 没传**：`RemotePermissionCard`（`Feral/Features/Remote/RemoteRequestCards.swift:1-60`）只有「允许一次 / 始终允许 / 拒绝」三个按钮。
  - `RemoteFormCard` 或权限卡固定在 `RemoteSessionView` 的 `bottomBanners`（`RemoteSessionView.swift:578` 附近），只有取消（服务端取消 `cancelForm`），没有纯本地收起。
  - `RemoteMonitorStore.stop()`（`RemoteMonitorStore.swift:1030`）`await api.interrupt` 期间没有任何本地 stopping 状态，按钮还是同一个 `stop.fill` 圆圈，可连续点击。
  - 上游参考：Deny 把打字作为接下来要做的事（10-12）；下拉折叠成胶囊、失败等 Retry（11-02）；上游还有专门的 `StopAttempt(acknowledged:)` 结构（`SessionFeature+State.swift:74` 附近）。
- **实现方案**：
  1. 权限卡交互：点「拒绝」直接拒（保持快捷），旁边加「拒绝并说明…」展开输入框（或长按拒绝弹出），填入文字点发送后调 `onDecision` 扩展回调携带 `message: String?`。注意把回调参数从单枚举改为小结构体或元组封装（控制参数 ≤4 个），同步更新 Kimi/OpenCode 两侧 store 调用；Kimi `.always` 目前写死 `scope: "session"`（`KimiClient+Interactions.swift:83`），本期不改 scope。
  2. 本地折叠：权限卡/表单卡右上角加收起 chevron（或下拉手势），本地状态 `collapsedRequestIDs: Set<String>` 存在视图/store 内存里（不落盘，重新打开 App 恢复展开以保证不错过审批）；折叠后在原位置显示一行紧凑胶囊（图标 + action 摘要 + 展开箭头），**绝不触发 `cancelForm` 或 `reject`**。放在 `RemoteRequestCards` 的新拆子文件里（如 `RemoteCollapsibleRequestCard.swift`），函数 ≤40 行、新文件 ≤200 行。
  3. Stop 状态：store 增加 `stoppingSessionIDs: Set<String>`，调 `stop()` 入口先 guard 不在集合中 → 插入集合 → `defer` 或收到流/会话状态变更确认已停后移除（interrupt 请求失败要移除并提示错误）；composer Stop 按钮在集合中时显示 `ProgressView` 并禁用重复点击，加无障碍标签「正在停止」。
- **测试与验收**：Fake API 断言 OpenCode `replyPermission` 收到 `message`、Kimi HTTP body 收到 `feedback`；折叠前后 Fake API 的 `cancelForm` 调用次数为 0；连续点击 Stop 只触发一次 `interrupt`。

### 需求 4：连接状态抗闪烁与诊断分层

- **用户故事**：拉一下控制中心、解锁手机、Wi-Fi 短暂切蜂窝，界面不闪「重连中」；真连不上时能一眼看出是地址错了、Tailscale 没开还是电脑服务没启动。
- **现状证据**：
  - 多地址并发竞速（`chooseAddress`）和 SSE watchdog 已有，但 `RemoteConnectionBanner`（`Feral/Features/Remote/RemoteConnectionBanner.swift`）在 `RemoteSessionListView.swift:66-74` 对 `.connecting` / `.disconnected` 立即展示；会话详情工具栏在状态变化时立刻换 spinner。
  - `RemoteDiagnosticsView`（`Feral/Features/Remote/RemoteDiagnosticsView.swift:63-84`）按顺序串行探测 `candidateURLs`，只调 `/api/info` 打印版本/pid 或错误文本，无 RTT 计时、无 DNS/TCP/HTTP 分层。
- **实现方案**：
  1. 抗闪烁策略：区分「首次从未连上」（立即显示连接中）和「已连接后短暂掉线/重连」（延迟 2.5s 才显示断连/重连横幅）。用一个可取消的 `Task` 延迟任务管理，状态在 2.5s 内恢复 `.connected` 即取消任务，横幅从未出现。会话详情工具栏 spinner 同理加延迟，避免一闪而过。
  2. 诊断并发与指标：候选地址用 `withTaskGroup` 并发探测（注意限制并发数或直接按 `candidateURLs` 数量，通常 2–3 个）；记录每次 `/api/info` 的往返毫秒数，内存里保留最近 5 次成功样本显示均值。
  3. 分层错误文案：识别 `URLError.code`（`.cannotFindHost` / `.dnsLookupFailed` → DNS 解析失败；`.cannotConnectToHost` → 对端拒绝连接/端口未开；`.timedOut` → 连接超时，提示可能在不同网络；`.secureConnectionFailed` → HTTPS/证书问题）与 `RemoteError.statusCode`（401/403 → 配对 token 失效，引导重新配对；404 → 不是 OpenCode 服务或版本过旧）。若地址是 `*.ts.net` 或 Tailscale 域名解析到非公网地址异常，提示「确认本机 Tailscale 已开启」（参考上游 10-16 条目）。
- **测试与验收**：用可注入时钟/休眠的 banner 状态逻辑单测 1s 抖动不出横幅、4s 持续断开出横幅；诊断解析函数单测覆盖各 `URLError` 分类。

### 需求 5：会话目录丢失恢复（worktree 被删后一键迁移重发）

- **用户故事**：电脑上的临时 git worktree 删掉了，手机里对应的旧会话发消息报错时，能一键把它搬到项目主目录接着发，不用在电脑终端手动处理。
- **现状证据**：
  - Feral 已解析 `.sessionMoved` SSE 事件并更新 `session.directory`（`Feral/Core/Remote/RemoteEvent.swift:176-178`），但 `RemoteClient` 没有 move 接口，发送失败也没有恢复入口。
  - 上游精确契约（已核对源码）：
    - 判断错误：服务端 location 不存在时返回固定错误消息 **`"The folder is gone"`**（`OpenCodeClientError.folderGoneMessage`，`OpenCodeClientError.swift:32`；`isLocationMissing` 比较 `message == folderGoneMessage`；上游客户端把该消息透传为 failed send 的 `reason`）。
    - 迁移接口：`POST /api/session/{id}/move`，JSON body `{"directory": "<target>"}`，超时 15s（`OpenCodeClient+Sessions.swift:210-225`）。上游标注 **非幂等（`.unsafe`）**：重复调用会再排一次移动，**绝不能自动重试**，失败后只能由用户手动再点。
    - 目标目录选择：`missingFolderMoveTarget`（`SessionFeature+State.swift:64-69`）= 会话所属 project 的根目录，且必须满足 `project.directory != session.directory` 且项目不是 home 目录（`!isHomeFolder`）。没有满足条件的目标时不显示「迁移重发」按钮。
- **实现方案**：
  1. `RemoteAPI` 增加 `moveSession(server:sessionID:directory:)`，默认在协议扩展里抛不支持错误，`KimiClient` 不实现；`RemoteClient` 实现上述 `POST .../move`，并加单测断言请求 method、path、body 与超时。
  2. 在 `RemoteCapabilities`（`Feral/Core/Remote/RemoteModels.swift:10` 附近）或现有 feature 判断中加 `supportsSessionMove`（OpenCode true，Kimi false），并检查 OpenCode 服务端版本门槛（实施时核对上游 `/move` 引入版本或按 404 优雅降级）。
  3. 失败识别与错误透传：确认 `RemoteClient` 的 `send` 把服务端返回的错误 message 保留在 `RemoteError` 里（实施时先读 `RemoteClientError`/`RemoteError` 的 message 提取逻辑），把 `"The folder is gone"` 识别为 folder-gone 原因存到 outbox item / 失败气泡视图模型上。
  4. UI：folder-gone 失败项显示目标项目名 + 按钮「移到「{项目名}」并重发」和次按钮「编辑后重发」。点击后：调 `moveSession` → 本地立即更新 `session.directory`（上游注释说明：不能干等 SSE move 事件，客户端自己先推进状态）→ 触发该条消息的单条重发（复用需求 1 的单条重试入口）。迁移过程中该条显示进度并防重复点击；迁移失败保留 outbox 原项和原草稿，提示迁移失败原因。
- **测试与验收**：Fake API 模拟首次 `prompt` 抛 `"The folder is gone"` → 用户点迁移 → 断言 `/move` 收到正确目标目录且只调用一次 → 断言原消息（同一 `messageID`）自动重发成功；move 失败时不重发消息、草稿不丢。

---

## 3. P1：核心交互与阅读体验

### 需求 6：Steer / Queue 一键直达 + 失败运行操作行

- **现状差距**：`ChatComposer.swift:504-521` 在会话运行中把 Send 变成一个点开再选「插话/排队」的 Menu，发一条插话固定多点一次；`RemoteSessionView.swift:14` 的 `@State private var delivery` 从未被读取（死代码）。失败 run 只有红字，上游 `When a Run Fails`（10-12）给一条平白原因 + 单一明确出路（Edit / Compact / Switch Model / Try Again）。
- **实现方案**：
  1. 记忆用户默认 delivery（`UserDefaults` key 如 `feral.remote.delivery`，默认 `.steer`）：运行中点 Send 直接按默认方式发送；Send 旁提供小箭头或长按菜单切换本次/默认 delivery。保留 `ComposerTrailingControls` 现有结构，抽纯函数控制分支。
  2. 删除未读取的 `delivery` State，消除死代码。
  3. 失败 run 卡（`RemoteTranscriptView` 错误展示处）新增操作行：
     - `Try Again`：OpenCode V2 没有专门的 retry 端点，上游做法是发一条固定「继续/重试」prompt 且 `delivery: .steer`（`SessionFeature+Send.swift:114-125`）。Feral 复用该策略，提示词文案定成中文或上游一致的简短指令（实施时定稿为「请继续完成刚才中断的任务」）。
     - `Edit`：走需求 7 的 revert/stage（OpenCode），Kimi 降级为把失败前的用户消息复制回草稿。
     - `Compact`：调 `POST /api/session/:id/compact`（仅 OpenCode 显示，Kimi 隐藏）。
     - `Switch Model`：打开现有 `ModelPickerPanel`（注意当前 `RemoteSessionView` 在运行中禁止切模型，需允许失败停止态切换）。
- **验收**：运行中单击 Send 只点一次即发出 steer/queue；失败卡四个动作各自触达对应接口或 UI，按 capability 隐藏不可用项。

### 需求 7：Revert to Here 与手动 Compact（OpenCode 限定）

- **上游语义核对**（避免做成「一键永久删历史」）：
  - `POST /api/session/{id}/revert/stage`，body `{"messageID": "<id>"}`：把会话回退到该消息边界（隐藏该消息及之后轮次、回滚文件改动），文字可放回输入框（上游 `SessionFeature+Send.swift:127-141` 的 Edit/Undo 同款接口）。
  - `DELETE /api/session/{id}/revert`：撤销 staging（恢复被隐藏的轮次与文件改动），幂等。
  - 发送下一条新消息后 staging 被服务端提交生效，Undo 机会消失。
  - 对应上游 What’s New（10-20）：*Revert to Here* —— 文字、照片、文件回到输入框；在发出新消息之前都能用 Undo 把轮次和文件改动恢复回来。
- **实现方案**：
  1. `RemoteAPI` 新增 `compactSession`、`stageRevert`、`clearRevert` 三个方法（默认抛不支持；`KimiClient` 保持默认，通过 `capabilities` 暴露 `supportsRevert` / `supportsCompact`）。
  2. 在 `RemoteMonitorStore`（或新的 `RemoteSessionEditStore` 辅助类型）维护 `stagedRevert: RemoteStagedRevert?`（含 `messageID`、恢复的文本、是否进行中）；状态同步依赖 SSE `session.revert.staged` / `cleared` / `committed` 事件（`RemoteEvent.swift` 需先确认是否已解析这三类事件，没解析就补上 payload 解析，解析失败安全忽略）。
  3. UI 入口：
     - 长按用户消息气泡（当前用户消息无 context menu，顺手补上复制 + Revert）→ 「Revert to Here」：运行中禁用；确认后调 `stageRevert` → 成功后文字追加到草稿（`typeBelow` 规则，不覆盖已有草稿）→ composer 上方显示「已回退到此处 · 撤销」胶囊。
     - 点「撤销」→ 调 `clearRevert` → 成功后移除胶囊、恢复原草稿前文本（避免覆盖用户回退后新打的字，只移除本次恢复进去的那段）。
     - 会话 `...` 菜单加「压缩上下文」→ 确认后调 `compactSession`（复用现有 compaction 系统提示展示）。
- **测试与验收**：Fake API + 事件回放测试 `stage → Undo(clear)` 恢复与 `stage → 发送新消息` 提交两条路径；阶段进行中重复点击被拦截。

### 需求 8：长内容防爆与 Markdown 细节收口（本地 + 远程共享）

- **上游对照**：上游合并了 inline runs 线性化（Android #283），并给各处设上限：展开的用户气泡最多排版 50,000 字符（#170）、折叠态 10,000（#466）、单段未换行 16 KiB（#314）、超过 200 个样式 run 后按纯文本显示（#487）。另有两条很直观的细节：
  - `- [~]` 渲染为「进行中」复选框，复制/引用还原为 `- [~]`（11-28）。
  - `text` / `plaintext` / `markdown` 或无语言围栏**不做语法高亮**，避免普通英文单词和撇号被染色（12-20 PR #361）。
- **Feral 现状**：
  - 远程用户气泡 `Text(message.text)` 无折叠无上限（`RemoteTranscriptView.swift:186-192`）；本地用户气泡 `ChatTranscript.swift` 同样直接全文渲染。
  - 展开工具 `toolRow` 的 output 无长度/高度限制（`RemoteTranscriptView.swift:458-479`），只在 `RemoteActivitySheet` 里看，超长输出会卡布局。
  - `CodeBlockCard` 把 `language ?? "plaintext"` 交给 `CodeHighlightCache`（`Feral/Core/Support/CodeHighlightCache.swift:61`），高于 8,000 字符已跳过高亮（这点已具备）；需核实 Highlightr 的 `plaintext` 语言是否真的原样返回，以及 `text` / `markdown` 围栏是否被当成语言染色。
- **实现方案**：
  1. 折叠与截断：用户气泡超过阈值（默认折叠超过 12 行或 2,000 字符，展开态软上限 50,000 字符超出截断并提供「查看完整文本」全屏页）默认折叠显示「展开全文」；工具 output 展开默认只排前 50,000 字符并提示「已截断，点查看全部」，全屏查看页用只读 `UITextView`（或分页 Text）承载超大字符串。
  2. `- [~]` 支持：放在 Markdown 预处理层（与 `MarkdownImagePreprocessor` 同层），匹配行首任务标记 `- [~]` 转成 MarkdownUI 支持的自定义呈现（或先转成带符号前缀的列表项 + 自定义主题样式，选改动最小的方式）；提供纯函数测试确保普通代码块里的 `- [~]` 不被误替换（只在围栏外替换！）。复制整条消息用原文，天然保留 `- [~]`。
  3. 纯文本围栏：在代码块入口处（`CodeBlockCard` 或 MarkdownUI code block 配置）对 `nil`、空串、`text`、`plaintext`、`plain`、`markdown`（markdown 源码块通常也不该当代码染）直接走无高亮的等宽文本视图，不进 Highlightr；其他语言保持现状（流式期间不高亮、落库后高亮、8k 上限、64 条 LRU 缓存均不变）。
- **测试与验收**：预处理与纯文本语言判断抽纯函数做单测；用 100KB 用户消息和 200KB 工具输出验证滚动流畅不卡死。

### 需求 9：统一图片查看器 + 圈点标注（Draw on Image）+ 引用回复（Quote）

- **现状差距**：
  - 本地 `ChatTranscript` 的图片只能内联显示不能点开（`ChatTranscript.swift:136` 附近）；Markdown 网络图片点卡片加载后也不能放大。
  - 远程 `RemoteImagePreview`（`RemoteTranscriptView.swift:511-539`）是一张固定 `scaledToFit` 图片加关闭按钮，不能捏合缩放、双击放大、左右翻页。
  - 附件编辑只有 Mantis 裁剪/旋转（`ImageAttachmentEditorFlowView`），不能圈画；Mantis 裁剪和画标注是两个动作，上游是「全屏看图 → Draw on Image → 画圈 → Add to Prompt（原图不变，标注副本进草稿，不自动发送）」（11-13）。
  - 没有 Quote：本地/远程都没有把选中或某段回复以 blockquote 插入草稿的功能（只有整条复制 `MessageCopyButton`）。
- **实现方案**：
  1. `ImageViewerSheet`（放 `Feral/Core/Support/` 或 `Feral/Features/Chat/`，本地远程共用）：
     - 接收 `[UIImage]`（或可懒加载的 provider）+ 初始 index；用 `TabView(.page)` 左右翻页（外层套缩放容器，缩放非 1x 时禁用翻页滑动冲突，注意手势协调）。
     - 缩放：双击 1x↔2x 切换 + 捏合 `MagnifyGesture`（缩放范围 1x–4x）+ 拖动平移，下拉关闭手势在缩放为 1x 时生效。用 UIKit `UIScrollView` 包装（`UIScrollView` 自带 `viewForZooming`、双击、边界回弹最稳，比纯 SwiftUI 手写手势少踩坑）包装成 `UIViewRepresentable`，内部继承/组合 UIImageView。
     - 底部操作：分享/保存到相册（`UIImageWriteToSavedPhotosAlbum`）、以及「标注」入口（若当前图来自附件或允许标注）。
  2. 标注：用 `PencilKit` 的 `PKCanvasView`（`UIViewRepresentable` 薄包装，≤100 行）叠在图片上，系统自带画笔/橡皮/颜色选择与撤销重做，不手写绘图引擎；保存时 `drawing.image(from:scale:)` 或绘制到原图 canvas 生成**新** `UIImage` 导出压缩，原图字节不动；返回结果接入现有 `PendingAttachment.image` / `pendingImages` 附件流（遵守现有最多 4 张图限制 `ImageLoader.maxImages`）。
  3. Quote：
     - 每条助手回复/用户消息长按菜单加「引用本条」（最稳，不依赖跨 MarkdownUI 块选择）。同时保留 `.textSelection(.enabled)` 系统选择，若系统菜单能接 `UIEditMenuInteraction` 自定义「引用」动作可二期再加，本期先做消息级引用。
     - 生成 Markdown 引用：逐行前缀 `> `，空行保留为 `>`，追加到草稿末尾（草稿非空先补换行，不覆盖草稿，不自动发送）。
- **测试与验收**：标注合成图像尺寸/非空与「原图 Data 不变」单测；Quote 格式化纯函数单测（多段/代码/列表行加 `> `）；模拟器验证缩放与翻页手势不打架。

### 需求 10：输入时内联 `@` / `/` 自动补全（含文件夹）

- **现状差距**：目前只有 `+` 菜单里的「提及文件」（`ChatComposer.swift:420` 附近，顶层目录前 30 个非目录项）和 `RemoteFileTreeView` 手动选择；输入 `@` 不弹内联候选，目录被过滤掉了。OpenCode 的 `RemoteClient` 已实现 `/api/fs/find`（`supportsFileFind = true`），Kimi 默认 `supportsFileFind = false`。
- **实现方案**：
  1. 纯函数解析器 `ComposerMentionParser`（新文件 ≤200 行，纯函数零 UI 依赖）：
     - 输入 `text` + `selection`（NSRange），只看光标前、且从光标往前回溯到行首/空白分隔符的片段。
     - 匹配 `@query`（`query` 不含空白；排除 `@@` 等）或**行首** `/query`（斜杠只在行首或空白后触发，避免把路径 `/usr/bin` 中间段误判成命令，规则定死：仅整个输入以 `/` 开头且未含空格时触发命令补全，最简单可靠）。
     - 输出 `Trigger`（kind：file / command，query：String，replaceRange：NSRange）；光标移出 token 立即返回 nil。写足单测（中英文、空格、光标在中间、emoji 代理对范围计算——`NSRange` 用 UTF-16 长度，UITextView 天然兼容）。
  2. 候选数据：
     - 文件/文件夹：`store` 侧加防抖（150ms）查询，OpenCode 走 `findFiles`（确认 `RemoteMonitorStore` 现有 `findFiles` 是否硬编码 `query: ""`，若是改为透传 query 参数）返回文件 + 目录两类行，复用 `RemoteGitignore` 过滤；Kimi 无 find 能力时退化为对最近目录 `listDirectory` 结果的内存过滤，标注只支持当前层。
     - 命令：用 `store.commands`（OpenCode `/api/command` 已加载）按名称/描述过滤，显示名称 + 一行描述；选中插入 `/name ` 留在草稿不发送。
  3. 插入与焦点：选中候选替换 `replaceRange` 为 `@相对路径 `（文件夹也带尾部空格），通过 `UITextView` 的 `selectedTextRange` 保持光标在插入内容之后，键盘不收起（参考上游「键盘不掉下来」细节）。
- **测试与验收**：解析器单测覆盖特殊光标位置；Fake API 断言输入 `@foo` 调了 `/api/fs/find`（OpenCode）且候选含目录；选中插入后光标位置正确。

### 需求 11：后台工作统一胶囊（Subagent + Shell + Job）与 Code Mode 行

- **现状差距**：
  - `RemoteSubagentBarView` 只聚合子代理；shells 和 jobs 在 `RemoteShellsView`（`Feral/Features/Remote/RemoteFilesView.swift:4-104`），入口藏在「电脑控制 → Shell 面板」，只 `.task` 加载一次 + 手动下拉刷新，开着的时候新输出不会自己刷新。
  - `RemoteActivitySummary.kind`（`RemoteModels.swift:703-718`）不认识 `execute` 工具，归入 `.other` 只统计成「N 个工具」。上游 PR #185（open Code Mode scripts into the calls they made）和 12-13 `Clearer Script Rows` 专门展示了脚本内部调了什么命令、读/写了什么文件，重复调用合并计数、失败标红。
- **实现方案**：
  1. 合并入口胶囊：在 composer 上方把现有 subagent 胶囊扩展为「后台工作」胶囊（显示子代理 + 运行中 shell + 运行中 job 的总数和分项小图标；没有活跃项时不显示，和现状一致）。点击打开统一 sheet：
     - 分三区或分段控件：子代理（复用现有卡片与 `RemoteSubagentSheet` 下钻）、Shell（命令、运行状态、最近输出摘要、停止按钮）、后台任务（job kind/status + 取消按钮）。
     - 轮询生命周期：sheet 打开且 scene active 时用 `.task` 循环每 3s 拉取运行中 shells/jobs 与 active sessions，离开/关闭 sheet 自动 cancel（严禁在后台空转轮询）。Kimi 侧复用现有 `shell`/`job` API 映射结果（若无对应接口则只显示已有的子代理/活动项）。
     - 无输出 shell：最近输出为空且仍在运行时，行内显示「等待输出…」（上游 Android #238 的小细节）。
  2. `execute` 脚本行：
     - 先核对 OpenCode V2 SSE/消息里 `execute` 工具的 `input` / `output` / metadata 结构（可直接查 `opencode/opencode-mobile/ios` 中 execute 行渲染代码，确认内层调用列表字段名，不在 Feral 里瞎猜 schema）。
     - 解析器做成独立纯函数（输入 `RemoteTool` 字典/JSON，输出 `[ScriptCallSummary]`：工具名、目标摘要如命令/文件路径、计数、是否失败），容错字段缺失回退 `.other`。
     - 折叠行标题显示「脚本 · 调用 N 个工具」（或上游同款「Used N」中文风格），展开按内部调用逐行列出，同名连续调用合并 `×N`，失败项标红。
- **测试与验收**：execute 解析纯函数单测（正常、嵌套缺失字段、重复合并、失败标红）；sheet 关闭后 Fake API 计数确认轮询停止。

### 需求 12：Session Media 会话媒体聚合 + OG 链接预览（带安全边界）

- **现状差距**：
  - 上游 `Session Media`（11-17）把会话分享过的图片、视频、语音、文件、链接聚合到一个地方（按月/列表，全屏滑动）。Feral 的 `RemoteTurnDocumentsView` 只展示**最新一轮已完成 turn** 的变更文件卡（`RemoteTurnDocuments.swift` 过滤 changedFiles + 最新 diff），不是全session媒体库。
  - 链接卡片：只取回复里第一个 URL（`LinkDetector.firstURL`）显示静态链接图标 + host + 原始 URL（`RemoteTranscriptView.swift:280-299`），没有标题/缩略图，多个链接只显示第一个。
- **实现方案**：
  1. Session Media 第一版纯客户端聚合（不依赖新的后端 media 接口）：
     - 数据源：当前会话已加载的 `messages`（用户图片附件、Markdown 中的图片/文件链接、链接 URL）+ 已拉取的各轮 diff/changedFiles（复用 `loadTurnDiff` 结果缓存）+ `RemoteTurnDocuments` 的路径提取规则。
     - 模型：`SessionMediaItem`（kind：image / file / link，id 去重 key 用 URL 或路径+消息 ID，title，createdAt，预览缩略数据），抽纯函数聚合 + 去重（同一文件多次提及只保留一张卡，上游 #453 也是这个细节）。
     - UI：会话 `...` 菜单加「媒体与文件」，打开分页 Tab（媒体网格 / 文件列表 / 链接列表），图片点进需求 9 的 `ImageViewerSheet` 左右滑，文件走现有 QuickLook/文本预览（`PreviewTempStore`）。
     - 历史分页提示：未加载更早消息时提供「加载更早内容以补全」按钮（复用 `messagesPage` 游标分页），不偷偷一次性拉爆整段历史。
  2. OG 链接预览（受控、安全优先）：
     - 新建 `LinkPreviewFetcher`（actor，内存 NSCache + 磁盘缓存，key 为规范化 URL）：
       - **入界与安全校验（必须做）**：只接受 `http` / `https`；解析主机后拦截 localhost、`.local`、`.internal`、环回 `127.0.0.0/8` / `::1`、私网 `10/8`、`172.16/12`、`192.168/16`、`fc00::/7`、链路本地 `169.254/16` —— 防 SSRF 把内网路由器/电脑服务网页抓回来渲染，也避免外发请求打到敏感内网（即使请求发自手机本机，图片卡片内容也可能误导用户）。**注意**：OpenCode 会话里用户本来就可能想预览局域网服务链接——所以对私网地址采取「不自动抓取，仍显示可点击的 host 卡」的折中策略，并在代码注释写明理由。
       - 请求限制：`URLSession` 超时 5s、最大响应体读取限制（流式读取前 512KB 即可解析 `<head>`，不下载几十 MB 整页）、重定向最多 3 次且每次重定向后重新过 SSRF 检查（防公网 URL 302 跳到 127.0.0.1）。
       - HTML 解析只提取 `<meta property="og:title" ...>`、`og:description`、`og:site_name`、`og:image`、`<title>` 与 favicon（手写轻量属性扫描器即可，不引入新 HTML parser 依赖；实体转义处理常见 `&amp;` 等）。
       - 只对**流式已结束**的消息抓取，同一回复最多自动抓取前 3 个外链（避免一屏发 50 个请求），图片缩略图走已有 `TapToLoadImageProvider` 或点击加载策略，失败静默回退现有 host 卡。对 X/Twitter 链接去重规范化（上游 12-18 `Share Link Dedupe` 提到合并 `x.com`/`twitter.com` host 别名、剥离 `s`/`t` 参数）可顺手在链接去重函数里做。
- **测试与验收**：聚合去重纯函数单测；OG URL 安全校验单测覆盖私网/环回/重定向跳内网（用注入的 URLProtocol/Fake session 测试不发起连接）；HTML meta 解析单测（属性顺序颠倒、单双引号、HTML entity）。

---

## 4. P2：体验增强与后续批次（按需挑选）

### 需求 13：模型选择器升级
- **上游参考**：New Model Picker（10-12 / 11-07，行内直接改 thinking level、Favorites 收藏滑动置顶、搜索框在底部、输入模型名后空格直接跟 level 过滤）；默认模型策略两次修正（11-08 用默认模型 + 上次思考等级，11-20 未设默认时用上次手选模型而非最新模型）。
- **Feral 现状**：`ModelPickerPanel`（`Feral/Core/Composer/ModelPickerPanel.swift`）底部只有一行 `Picker(.menu)` 给当前选中模型切 effort（`204-224` 行）；无收藏；远程只有 `feral.remote.lastModel.<serverID>` 上次模型记忆（`RemoteMonitorStore.swift:666`），没有独立「默认模型」设置；运行中禁止切模型（`RemoteSessionView.swift:424-448`）。
- **实现要点**：
  - `ModelPickerOption` 或包装层加收藏状态，按 `serverID + providerID/modelID` 存 `UserDefaults`（Codable 数组/集合），列表排序「收藏 > 最近使用 > 其余」，行滑动或长按切换收藏（注意与点按选择手势不冲突）。
  - 每行 `trailing` 放紧凑 level 菜单（仅该模型有 variants 时显示），点 level 直接选该模型 + 该 level 一并关闭面板，不再先点模型再去底部改。
  - 设置 › 会话/模型增加可选「默认模型」（不选则沿用现有 `lastModel` 行为，保证老用户无感）。

### 需求 14：语音听写增强（不含通话）
- **slide-to-lock（免按录音）**：上游手势是按住说话、上滑锁定免提、左滑取消（10-08 条目）。Feral 现在上滑 60pt 是取消（`VoiceRecordingRules` / `HoldToTalkModifier`），**不能直接改上滑含义否则老用户肌肉记忆全乱**。建议改为：按住说话 → 右滑或点录音条上的「锁定」按钮切换 hands-free 模式（或上滑锁定、左滑取消，但需产品拍板，默认推荐「点按锁定按钮」最不容易误触）。锁定后进入松手持续录音，点击「完成」转写、「发送」直接发（需松手不自动发，面板提供两个明确按钮）。改 `VoiceRecordingRules` 纯函数状态机并补全单测。
- **外接键盘 ⌥ 长按听写**（上游 12-20 条目）：在 Composer 加 `onKeyPress` 监听 Option 按下/松开（或硬件键盘快捷键设置里可配修饰键），开始/结束听写；注意模拟器无实体键盘时仅在 `GCKeyboard` 存在时启用，不与 Option 特殊字符输入冲突（按住 ≥300ms 才触发录音）。
- **Send Voice as Audio（语音原声发给多模态模型）**：
  - 上游 PR #165（12-12 `Send Voice as Audio`）把录音音频直接作为附件发给支持 audio 输入的模型，让模型听语气和停顿；点「Stop/编辑」则只给转写文本。
  - Feral 差距：`AttachmentKind` 只有 `image`/`textFile`；`VoiceInputController` 转写后立即删除 WAV（`VoiceInputController.swift:239-253`），120s 16k WAV 约 3.8MB；本地 LLM 请求层只拼文本与图片 content part；远程 `RemoteClient.prompt` 的 `files` 目前只装图片 data URI；Kimi prompt 只编码 `text` 和 `images`（`KimiClient+Prompts.swift:13-27`）。
  - 实现路径（只有确有需要才做）：先给 OpenCode prompt 验证音频附件格式（MIME `audio/wav` 或转 m4a `audio/mp4` data URI 放 `files`），加模型模态能力判断（不支持 audio 的模型不显示该开关，走原 ASR 文字路径），保留一份录音临时文件直到发送成功或用户删除（失败重试需要它，发完清理临时文件并保证进程重启后能从 outbox 记录找到或标记附件失效）。体积优化：用 `AVAssetExportSession` 转 AAC/m4a 而非裸 WAV。工作量偏大，明确放 P2 末尾。

### 需求 15：会话列表效率（Hide、拖拽置顶、Starter prompts、跨电脑列表）
- **本地 Hide**（上游 11-09 `Hide Sessions`）：与服务端 Archive 区分——只把 session ID 加进本机 `hiddenSessionIDs`（存 `UserDefaults` 按 serverID 隔离），列表默认隐藏，搜索仍能搜到，上下文菜单可「取消隐藏」。上游 Android 11 月还有一条「从选择菜单去掉 Hide 但保留 Unhide」（#241），说明他们对入口位置收敛过：Feral 把 Hide 放长按菜单即可，不做多选批量 Hide。
- **拖拽置顶**（上游 10-18）：`List` 或拖拽手势把 session 拖到 Pinned 分组固定位置，拖回 Recents 取消置顶；注意修正现有 `touch(_:)` 只按 `updatedAt` 排序忽略置顶权重的小不一致（`RemoteMonitorStore.swift:2077` 附近）。
- **Starter prompts**（backlog 第 10 项 + 上游 10-28 首配对就绪会话）：空会话不显示干巴巴的「等待输出…」，改为居中显示项目名 + 3 个可点建议（例如「总结这个仓库的结构」「跑一下测试看看有没有失败」「最近有哪些未提交的改动」）；**点击只填入草稿并聚焦键盘，绝不自动发送**（对齐 What’s New `tryIt` 铁律）。点一次后可正常编辑再发。
- **其他电脑会话入口**（上游 Android #431 实验「显示其他 server 的会话」）：`RemoteComputerStatusStore` 已经抓到了其他电脑的 `sessions`/`runningSessions`，在会话列表加一个可选折叠区「其他电脑」，只展示标题和在线状态；点击时切换 `ComputerHomeModel` 的活跃 store 并打开该会话（不直接在当前 store 上跨 server 加载，避免打破单 server store 假设）。

### 需求 16：外接键盘快捷键 + Return 行为开关
- **上游参考**：12-12 `Session Keyboard Shortcuts`（`⌘1`–`⌘9` 打开侧边栏前九个会话、`⌥⌘↑`/`⌥⌘↓` 上下切换、`⌘F` 打开并聚焦搜索、`⇧⌘N` 新会话；按住 `⌘` 弹出系统快捷键一览）。上游 Return 键两天反转：10-18 加开关默认回车发送 → 10-20 改成默认回车换行、⌘Return 发送。Feral 当前 `ComposerTextEditor`（`Feral/Core/Composer/ComposerTextEditor.swift:185-193`）回车固定调 `onSend()`，换行只能长按菜单点「换行」。
- **实现要点**：
  - 在会话列表/详情用隐藏按钮 `.keyboardShortcut` 实现上述快捷键（注意在文本框聚焦输入 `/` 或数字时不被 `⌘1` 抢——`⌘` 修饰键组合不会与普通输入冲突，安全）。
  - Return 策略给开关：「回车键发送」设置项（建议默认保持 Feral 现状开，避免老用户突变；开启时外接键盘 `⌘Return` 仍可发送、Shift+Return 换行）。开关逻辑在 `ComposerTextEditor` 的 `keyCommands` / `pressesBegan` 层处理并加单测（抽纯判断函数）。

### 需求 17：视频选择、首帧时长磁贴与本体发送
- **上游教训**：`fix(ios): send photo-grid videos as the video, not a still frame`（PR #179）和「相册选的视频显示为首帧缩略图 + 时长的磁贴而不是文件卡」（PR #180 / Android #236）——都是很实际容易踩的坑。
- **Feral 现状**：`PhotoAttachmentPicker` 只 `matching: .images`（`Feral/Core/Attachments/PhotoAttachmentPicker.swift:22`），文件选择器选到的视频只显示通用 `doc.text` 图标（`ChatComposer.swift:593-649`），且远程 prompt 只把图片放进 `files`，其他文件作为服务端路径文本引用（视频二进制根本没传给模型/ agent 内容流，只给了路径）。
- **实现要点**：PhotosPicker 改 `.any(of: [.images, .videos])`；用 `PHAsset` / `AVURLAsset` 取首帧缩略图与 `duration` 秒数，附件 chip 显示缩略图 + 右下角时长角标（如 `0:12`）；发送时走 `loadTransferable(type: VideoTransferable.self)` 拿到视频原始文件拷贝到临时目录上传（不是拿 `UIImage` 截帧！）。模型侧是否支持视频输入另说，至少要保证发给 agent 的是完整视频文件路径且附件卡可预览播放（QuickLook 自带视频播放）。

---

## 5. 全局实施约束（后续每个批次都要遵守）

1. **最小侵入与复用**：优先复用 `ChatComposer`、`ModelPickerPanel`、`RemoteFileTreeView`、`CodeBlockCard`、`RemoteCache`、`PreviewTempStore` 与 `RemoteCapabilities` 能力门控；新增抽象必须解决当前真实问题（如 Outbox 抽取、OG 抓取器、内联 token 解析纯函数），不为未来扩展提前建通用框架。
2. **代码约束与文件拆分**：新代码遵循函数 ≤40 行、新文件 ≤200 行、参数 ≤4 个、`if/else/switch` ≤3、嵌套 ≤2、无嵌套三元、early return 优先；新布尔变量优先用状态词（如 `collapsed`、`recordingLocked`），但不强行批量改名周边既有的 `isSending` 等造成无关 diff。改大文件（`RemoteMonitorStore.swift` 2120 行、`ChatComposer.swift` 734 行、`ChatStore.swift` 842 行）时把新增职责放到邻近 extension 或新小组件文件，不继续往 `body` 里堆视图。
3. **分层边界**：视图只装配与渲染，业务规则/解析/去重/防重判断下沉到纯函数或 store/coordinator；UI 不直接拼 URLSession 请求，统一走 `RemoteAPI` / 对应 client 协议，方便 Fake 测试。
4. **数据安全**：
   - 持久化 outbox、缓存、草稿保持原子写（先写临时文件再 rename 或沿用 `RemoteCache` 现有原子写方式），任何时刻杀进程重启后持久层自洽，内存态可从持久层重建。
   - 非幂等接口绝不盲目自动重试（`POST /move`、prompt 未确认未送达前、stage revert 连续点）。
   - 草稿保护：所有「引用 / Revert / Starter / 语音编辑交付」默认填草稿不自动发送，且不覆盖用户已有草稿。
   - 外部输入入界校验：OG URL 与重定向防 SSRF、HTML 长度上限、工具/文件路径规范化。
5. **文案与可访问性**：沿用项目现状（简体中文硬编码字符串），图标按钮补中文无障碍 label（如 Stop 转圈时 label 为「正在停止」）；折叠/展开不破坏 VoiceOver 顺序；长文本提供 `textSelection(.enabled)` 或复制出口。
6. **工程生成与测试**：
   - 新增/删除/移动 Swift 文件后运行 `make generate`（或 `xcodegen generate`），`Feral.xcodeproj` 不入库但测试依赖它包含新文件。
   - 单测使用 Swift Testing（`@Suite` / `@Test` / `#expect`），测试替身沿用项目手写 Fake（如 `FakeRemoteAPI`、`FakeKimiLoginHTTP` 模式），不引第三方 Mock 框架；测试通过公开接口验证行为，不依赖私有内部状态。
   - 验证命令用裸 `xcodebuild test` 加 `-only-testing:FeralTests/<Suite>`（**不要直接信 `make test` 退出码**，其管道末尾有 `|| true`）；全量回归时检查输出里的失败标记。
   - 触达 UI 手势/布局的改动除单测外在模拟器（`iPhone 17`）实际跑一遍对应场景验证。
7. **提交与落地节奏**：P0 的 5 项按 `1 → 2 → 3 → 4 → 5` 顺序，**每项独立分支或独立 commit、独立测试通过后合回 `master` 并 push**（遵循 `git-commit` skill 与全局 §5）；P1 由用户指定下一批打包范围；P2 按需排期。不要把功能、重构和顺手优化混进一个 commit。

---

## 6. 推荐第一批最小落地包

如果只想先拿一批「投入小、感知强、几乎无副作用」的需求练手，推荐第一批只做这 4 项（全部在 P0）：

1. **权限卡 Deny 反馈输入框 + Stop 防连点**（需求 3 的 1、3 两块）：链路已通，半天量级，立即提升远程审批体验。
2. **语音听写切会话防串发**（需求 2）：修掉一个真实存在的数据串扰隐患，改动小。
3. **Outbox 互斥与单条重试 + `serverHas` 防重**（需求 1 的互斥与防重，不含 store 大拆分也能先在小扩展里收口）：保护消息不丢不重。
4. **断连横幅延迟抗闪烁**（需求 4 的前半）：纯客户端体验改善，几十行代码级别。

这 4 项合计不涉及新后端协议探索，全部能用现有 Fake/Mock 测试覆盖。其余 P0（目录丢失恢复）与 P1 按兴趣点后续单独立项实施。
