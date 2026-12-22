# OpenCode Mobile 发版亮点 → Feral 需求与实施方案

- 日期：2026-12-22（同日补充 Kimi Code KAP 能力核对，远程需求按总表端范围考虑 **OpenCode + Kimi Code 支持**）
- 来源：
  - `opencode/opencode-mobile`（上游 monorepo `anomalyco/opencode-mobile`）：
    - 本地实现参考 checkout：`246428c2d11069ddac184e84a2802cf412f9e89d`（2026-12-03）。
    - GitHub Releases（先前外部快照）：monorepo 27 条（`ios/v0.528.1`～`ios/v0.575.6`，`android/v0.9.0`～`v0.9.14`），旧仓库 `anomalyco/opencode-android` 39 条（`v0.2.2`～`v0.8.30`）。
    - App 内 What’s New（先前外部快照）：共 216 条（55 个 `feature` + 161 个 `smaller`，2026-10-06～12-20）。当前本地 checkout 的 `ios/OpenCode/Settings/WhatsNew/Entries/` 为 200 条且最新到 2026-11-28，无法用该 checkout 复现 12-20 条目；实现涉及具体条目语义时必须回到对应上游 commit/PR 核对，不把快照计数当作本地可验证事实。
    - 发布文档：`ios/docs/releasing.md`、`android/docs/releasing.md`、`ios/scripts/version.sh`
  - **Kimi Code KAP 原生能力核对**：本机 `/Users/fitz/.kimi-code/bin/kimi`（2026-12-17 构建）内嵌的官方 KAP Runtime Guide（`GET /api/v1/kap.md`，KAP `1.0.0`）与内嵌 OpenAPI Zod schema / TS 客户端代码。只读提取分析，未启动服务、未发请求、未读取任何凭证，临时导出文件已删除。
- 定位：把上游发版日志里有价值的点转成 Feral 可落地的需求清单，**远程 OpenCode 和远程 Kimi Code 都是一等目标**；本地聊天共享的体验同步受益。本文只定义需求、方案和验收标准，**不代表对应功能已经实现**。
- 旧清单关系：`docs/remote-opencode-port-backlog.md` 是 12-06 的粗粒度可搬清单；本文对重叠条目给出了最新 Feral 代码现状与 KAP 能力核对后的方案。旧清单的「已经搬过的」和「明确不做」（如 APNs、Share Extension、语音通话、Kimi 子会话下钻）继续有效。

---

## 0. 方法论与筛选边界

### 0.1 上游日志怎么看

上游 GitHub Release 由 `gh release create --generate-notes` 自动生成，正文基本是 PR 标题列表；真正的产品意图、交互细节和使用示例写在 App 内 What’s New 条目里（一条目一文件，含 `summary` / `details` / `example` / `tryIt`）。所以搬功能时不能只看 PR 标题，要回到对应 What’s New 文件和实现代码核对语义。

同样，**Feral 里 Kimi 的 `capabilities` 硬编码 `false` 或 `KimiClient` 返回 `[]`，只代表「Feral 当时没接」，不代表 Kimi Code KAP 没有这个能力**。本次核对发现 KAP 原生有 `:compact`、`:undo`、`:continue`、`PUT /prompts/{id}` 幂等提交、`/workspace/fs:search`、skills、`POST /api/v1/files` 上传等接口，下文已逐条改为双端方案。

### 0.2 Feral 现状基线（OpenCode 与 Kimi 合并看）

| 领域 | 已有底子（OpenCode / Kimi） | 关键缺口 |
| --- | --- | --- |
| 连接与传输 | OpenCode：多地址并发竞速 `chooseAddress()`（`RemoteMonitorStore.swift:1713`）、SSE watchdog、退避重连。Kimi：官方 relay REST + WebSocket `KimiLive`（固定 `https://code-rc.kimi.com`）、token 过期自动刷新与「重新登录」入口 | 断连横幅无延迟抗闪烁；outbox 无互斥/非单条重试/无防重核对；诊断页只串行探 `/api/info` 且无 RTT/分层原因（对 Kimi 单地址模型也不适配） |
| Outbox 与 prompt | 统一持久化 `outbox`（`RemoteMonitorStore.flushOutbox`），客户端生成稳定 `msg_<UUID>`。OC 放在 body `id`；Kimi 放在 `prompt_id` 且已解析 receipt 的 `status` / `user_message_id`（`KimiClient+Prompts.swift`） | OC `RemoteClient.prompt`（`RemoteClient.swift:656-696`）丢弃 HTTP 响应写死 `.running`；Kimi 用的是官方已标 deprecated 的 `POST /prompts` 和 `/steer`，未用原生幂等 `PUT` |
| Composer | 本地/远程共用 `ChatComposer`；远程有 steer/queue 菜单（两端后端都通）、DeepSeek 听写、服务端文件选择器 | 运行中 Send 多点一次菜单；内联 @ / / 补全缺失；Kimi `commands` 写死 `[]`（其实有 `/skills`）；**Kimi `prompt` 直接忽略 `files` 参数且不显示文件上传按钮**；长粘贴不转卡片 |
| 权限 / 请求 | 两端权限/表单卡、409 恢复、子代理请求根会话归属（OC）。OC `replyPermission` 发 `message`、Kimi `replyPermission` 已发 `feedback` | 权限卡 UI 没传 `message`/`feedback`；问题卡只能「取消/驳回」（OC `cancelForm`、Kimi `dismissed:true`）不能纯本地折叠；Stop 无 stopping 防连点 |
| 子代理 / 后台 | OC 子代理卡片、递归计数条 `RemoteSubagentBarView`、只读子会话嵌套下钻。Kimi 的 `runningShells`/`runningJobs`/`shellOutput`/`stopShell`/`cancelJob` 已映射到 `KimiLive` WS 实时缓存 | Shell/Job 入口深（藏在「电脑控制」）；OC 打开 Shell 页不轮询；无统一后台工作胶囊；`execute` Code Mode 无专属解析；Kimi 子会话下钻按既有边界不做 |
| Transcript / 媒体 | MarkdownUI + `FeralMarkdownTheme`、`CodeBlockCard`（Highlightr，8k 高亮上限、流式不高亮）、Pele Mermaid、`RemoteTurnDocumentsView`（OC 走 `/diff`） | 用户气泡/工具输出无折叠上限；`- [~]` 不支持；无 Quote；图片不能缩放翻页/标注；无 Session Media；链接卡只显示 host；**Kimi compaction 条目被统一写死成「上下文已压缩」，失败也显示成功文案**（`KimiMapping.swift:82`） |
| 编辑会话 | OC 支持 fork/export；Kimi 支持 fork（`:fork`）、archive/restore | 两端都没接手动 compact 和回退/撤销（KAP 有 `:compact` / `:undo` / `:continue`，OC 有 `/compact` 与 `/revert/*`） |
| 语音输入 | `VoiceInputController` + `VoiceRecorder`（16k 单声道 WAV，0.5s–120s），按住说话、上滑取消、右滑转写编辑，本地与两端远程已接入 | 切本地会话不隔离录音归属（可能串发到新会话！）；无 slide-to-lock；录音不保持屏幕常亮；音频转写后即删 |

### 0.2.1 Kimi Code KAP 原生能力速查（本次从官方 Guide + schema 核准）

KAP 请求统一返回 `{code, msg, data, request_id}`，`code === 0` 才算成功（HTTP 200 也可能包非 0 code，`KimiClient.envelope` 已处理该信封）。关键错误码：`40001` 参数校验失败、`40401` 会话/agent 不存在、`40402` 队列项已离开队列（如 abort 时已消费）、`40404` interaction 不存在、`40901` 会话忙、`40902` interaction 已结束、`40927` `prompt_id` 相同但 body 不同（幂等冲突）、`40931` 被其他进程占用、`40940` 当前轮不可 `:continue`、`40941` implicit workspace 主目录不可改、`40943` worktree 未就绪状态冲突、`41001`/`41002` 审批/提问已过期、`41003` 上传文件已过期、`40407` 文件不存在、`41301` 文件过大、`41304` 路径越界。

| 能力 | Kimi KAP 端点与契约（已核准） | Gate / 备注 | Feral 当前接入情况 |
| --- | --- | --- | --- |
| 能力发现 | `GET /api/v1/meta` 返回 `capabilities` | `file_upload` 在 schema 中为可选 `literal(true)`，老 host 或现有 mock 可能只返回部分字段；客户端所有 capability 字段都必须 Optional 解码，缺失按不支持处理 | `KimiClient.info` 只校验了 `product`、`kapVersion` 和 `serverVersion`（≥2.7），**丢弃了 `capabilities`**，在 `RemoteServerInfo` 内存值里保存它做门控即可，无需新建磁盘缓存 |
| 幂等发消息 | **`PUT /api/v1/sessions/{id}/prompts/{prompt_id}`**，body `{content, skills?, delivery?: "queue"\|"steer"}`（body **不含** `prompt_id`） | `baseline`。**`prompt_id` 要求 1–128 字符 `[A-Za-z0-9_-]`**。返回 `{accepted_as: "turn"\|"steer"\|"queue", prompt_id, turn_id?, status?}`。当前实现的 attempt 账本为**进程内 Map**，fingerprint 是 `route + canonical body`，每会话 settled 最多保留 256 条；命中账本时同 fingerprint 重放，不同 fingerprint 报 `40927`，**服务端重启、淘汰或换路由后不能把账本当作持久幂等承诺**。`POST /prompts` 官方已标 deprecated | `KimiClient.prompt` 还在用 `POST /prompts` 和 `POST /steer` |
| 队列查询 / 重排 / 提升 / 撤回 | `GET .../prompts`（只看 `queued`）；WS `queue` 帧（全量 `inputs: [{prompt_id, user_message_id?, ...}]` + `canceled_prompt_ids`）；`POST .../agents/{agent_id}/queue/{prompt_id}:move`（`{before_prompt_id?}` 省略则移到队尾）；`POST .../prompts:steer`（提升排队为插话）；`POST .../prompts/{prompt_id}:abort` | `baseline`；离开队列开始执行的不出现在 `canceled_prompt_ids`（区分取消与消费）。`user_message` item 带 `prompt_ids`（`KimiWire.swift:208` 已解码该字段） | 已接 `GET /prompts` 和 `:abort`；WS `queue` 帧、`:move`、`:steer` 未接；`KimiMapping` 未把 `prompt_ids` 存到 `RemoteMessage` 供对账 |
| 停止 / 继续失败轮 | `POST ...:cancel` body `{agent_id?, include_background?}`；**`POST ...:continue`** | `:cancel` 默认只停前台 turn，`include_background: true` 连带停后台任务；`:continue` gate 为 `session_continue`，对 interrupted / 非阻塞 failed / crash-settled 的末轮继续，不可继续报 `40940` | 已接 `:cancel`（空 body）；`:continue` 未接（而 OC 没有 `:continue` 只能发 steer 提示词） |
| 手动压缩上下文 | **`POST ...:compact`** body `{instruction?, prompt_id?}` → `{accepted_as: "compact"\|"queue", prompt_id}` | `baseline`。**运行中也能调**，自动排到当前 turn 后执行（不占 `queue` 队列项），结束后恢复队列；可用 `/prompts/{prompt_id}:abort` 取消已排程/运行的手动压缩。`agent` 帧带 `compacting`、`compacting_started_at`、`pending_compaction`；`system` 条目 `kind:"compaction"` 有 `trigger` 和 `outcome`（`completed`/`failed`）及 `error` | 未接 `:compact`；`KimiMapping.swift:82` 把所有 compaction 系统条目不辨成败写死显示「上下文已压缩」 |
| 撤回轮次 / 分叉 / 旁路提问 | `POST ...:undo` body **`{turn_id, agent_id?}`** → `{removed_turn_ids}`；`POST ...:fork` body `{turn_index?, title?}`；`POST ...:btw` body `{}`（或目标 agent）→ `{agent_id}`，关闭用 `POST .../agents/{agent_id}:close` | `baseline`。**注意 `:undo` 与 OC 不同：直接从 `turn_id` 移除轮次（SDK 返回 `removed_turn_ids`），没有 `DELETE /revert` 那种可逆快照恢复**。`KimiTurnDTO.turnID`（`KimiWire.swift:160`）已有 `turn_id` | 已接 `:fork`（但没带 `turn_index`）；`:undo`、`:btw` 未接 |
| 文件 / 文件夹搜索 | `POST /api/v1/workspace/fs:search` body `{workspace, query, limit (1..200, 默认50), include_globs?, exclude_globs?, follow_gitignore (默认false!)}` → `{items:[{path,name,kind,score,match_positions}], truncated}`；另有 `POST /api/v1/workspace/fs:suggest`（多 `show_hidden`、`stream`） | `fs_query`。**默认 `follow_gitignore` 是 false，Feral 调时必须显式传 `true`**；注意 `:search` 匹配的是工作区相对还是绝对路径按现有 `fs:list` 规则归一化 | `KimiClient` 只接了 `fs:list`（depth=1）和 `fs:content`，**未接 `fs:search` / `fs:suggest`** |
| 文件上传与下载 | `POST /api/v1/files`（`multipart/form-data` 字段名 `file`）；`GET /api/v1/files/{file_id}` 下载、`DELETE` 删除 | `file_upload` capability。上传返回信封 `data` 为 `{id, name, media_type, size, created_at, expires_at?}`；未显式传 `expires_in_sec` 时**不设置过期时间**。文件缺失可能返回 `40407 FILE_NOT_FOUND`（HTTP 404 或业务信封，以实际路由为准） | 未接。导致 `KimiClient` 无 tmp path 所以文件上传按钮被 `supportsFileUpload` 隐藏（`RemoteMonitorStore` 要求 `serverInfo.paths.tmp`） |
| Prompt 非文本内容块 | `image`：`source` 支持 `{kind:"base64",media_type,data}` / `{kind:"file",file_id}` / `{kind:"session_media",file_id}` / `{kind:"path",path}`。`video`：`{type:"video", source: <同 image source>, name?}`。`file`：`{type:"file", file_id?, path?, name?, media_type?, size?}` | `file_id` 与 `path` **必须二选一**；`file_id` 分支的 `name`、`media_type`、`size` **三个都必填**，`path` 分支不强制。原生支持 `type:"video"`，视频文件直接编 `video` 块交由服务端校验模型能力。**未检索到独立 `audio` 块 schema**，不能自造 `type:"audio"` | `KimiClient.prompt` 目前只拼了 `text` 和 base64 `image`，`files` 参数被完全忽略；`RemoteImageRef` 已支持历史 `session_media` 懒加载下载 |
| Skills（Kimi 的 `/` 能力） | `GET .../sessions/{id}/skills`（会话级）或 `GET /api/v1/workspaces/{wid}/skills`（免会话）；激活 `POST .../sessions/{id}/skills/{name}:activate`（带 `prompt_id` 等 payload） | `baseline` | `KimiClient.commands` 返回 `[]`；可映射到 skills 列表与 `:activate`（也可把 skill 名作为 prompt 文本发送，优先用原生 `:activate` 接口） |
| 模型思考档与设置 | `GET /api/v1/models` 项含 `support_efforts`；`POST .../profile` body `{agent_config:{model?, thinking?, permission_mode?, plan_mode?...}}`；`profile_revision` 单调递增防乱序覆盖 | `baseline` | `KimiClient.switchModel` 写死了 `AgentConfig(model:)`（`KimiClient+Sessions.swift:107` 注释称思考档不可切，落后于新版 KAP schema）。需按设备 `server_version` 实测 `support_efforts` 是否存在再开放 |
| 每轮文件变更与快照 | `GET .../file-history/changes` 与 `/content` | `baseline` | 未接（目前 Kimi 没有 turn diff 数据源，`RemoteTurnDocuments` 只剩工具 `changedFiles`） |
| 目录修改 | `PATCH /api/v1/workspaces/{workspace_id}`（managed workspace 可改 root/additional dirs；**implicit 主目录抛 `40941`**）。**会话本身没有 `:move` 端点**：会话 `cwd` 由创建时的 `workspace_root` 决定（在 git 仓库内时必须在同仓库主 checkout、linked worktree 或其子目录内） | `baseline` | 未接。因此 Kimi 的「目录丢失恢复」不能用 OC 的「原会话 move 后重发」，改用「在目标目录新建同 workspace 会话接续」（见需求 5） |
| 尚未原生提供的能力 | 读回执/Catch Up（`readReceipts`）、全局子会话 parent 树（沿用 backlog 不做 Kimi 子会话下钻）、MCP 开关写接口（`mcp` 仅列表只读）、独立 `audio` prompt 块 | — | 继续按 capability 隐藏，不硬塞 |

**双端实施的两条铁律（Kimi 侧）：**
1. **Relay 方法/路径转发实测**：Feral 走 `https://code-rc.kimi.com/devices/<deviceID>` 官方 relay 代理，不是本机 loopback。`PUT /prompts/{id}`、`POST /api/v1/files`（multipart）、`PATCH /workspaces/{id}`、`/workspace/fs:search` 等**必须先用真机官方 relay 实测确认代理放行对应 HTTP 方法和 Content-Type**；若 relay 拦截（如只允许 GET/POST 或特定白名单路径），立即按各需求里写好的降级路径执行，并在 capability 里关闭原生特性，不静默硬发。
2. **版本与能力门控**：Feral 当前版本门是 Kimi Code ≥2.7、KAP 1.x。2.7 早期小版本与 12 月新构建之间 schema 有增量（如 `support_efforts`、`queue` 帧、`capabilities` 字段）。门控顺序：**先看 `meta.capabilities` → 再看接口返回 404/405（端点未实现则降级并把该 server 的 capability 在会话内缓存为 false）→ 业务错误码按上表语义处理**（如 `40927` 不当作网络错误重试）。

### 0.3 明确不纳入（延续既有产品边界）

以下上游重点方向**不立项**，与 `docs/remote-opencode-port-backlog.md`「明确不做」保持一致：

- **全双工语音通话**：Living Orb / Wisp / 玻璃点阵球、GPT-Live 模型切换、通话音效（breath / shimmer / sigh）、通话 barge-in、通话中放音乐/递 Uber 链接、Mute/End 胶囊通话卡。Feral 语音路线是「按住说话 ASR → 文字发送」+「流式 TTS 播报」，不做实时语音通话。
- **APNs / relay 推送、Share Extension、Live Activity**：沿用排除结论（Feral 本地「静音」目前只是图标标记）。
- **Client Tools / Agent 请求看屏幕**：`Share Screen with Agents`、`ios_voice_*`、语音触发 App 截屏（依赖官方 client tools 大工程）。
- **RuneKit 闭源渲染引擎**：上游用 vendor 的 `RuneKit.xcframework` 画原生 Mermaid 和文件图标；Feral 已有 Pele Mermaid，不引入新的二进制闭源依赖。
- **Kimi 子会话下钻与已读回执/Catch Up**：旧清单与 handoff 已明确 Kimi 隐藏这些能力（Kimi 会话可见性/树模型与 OC `parentID` 不同），本期不推翻；上文 KAP `:btw` 旁路提问如需引入可另立独立小需求，不与子会话下钻混为一谈。
- **外接键盘相关需求**（2026-12-22 用户明确不做）：原需求 16 的 `⌘1–9` 会话切换、`⌘F` 搜索等外接键盘快捷键及配套的 Return/⌘Return 行为开关，以及原需求 14 中的外接键盘 `⌥` 长按听写。后续不实现、不预留专门快捷键框架。

### 0.4 暂缓立项、仅作远期参考

- **全量 i18n / 56 语言 / RTL**：Feral 全库无 `.xcstrings`，文案硬编码简体中文（`project.yml` `developmentLanguage: zh-Hans`）。新代码顺手把方向性图标写成 `chevron.forward` 或注意语义镜像即可，不单开 i18n 项目。上游用 Gemini 批量翻译的做法等以后多语言化再参考。
- **完整 What’s New + `All Experiments` 注册中心**：Feral 目前只有一个实验开关（`feral.chat.subagent`），现在建 `Entries/` 目录 + 生成脚本 + 已读迁移属于过度设计。只吸收三条交互原则落进具体功能：
  1. **「填入提示词但绝不自动发送」**：Starter prompt、Try It、Revert/Undo 恢复文字一律进草稿箱，由用户确认后再发送（例外只有明确点「激活/发送」的指令本身，如 `:activate` 或队列操作，UI 文案须说清是「执行」）。
  2. **不覆盖已有草稿**：新提示词/恢复文字追加在现有草稿下方（上游 `typeBelow`）。
  3. **开发者工具与普通功能分层**：调试入口收在开发者/高级设置里。
- **上游发版工程机制**（留作 Feral 未来上 TestFlight 外测 / CI 自动发版时的参考备忘，当前 Feral `MARKETING_VERSION` 0.1.0 不需要照搬）：
  - iOS 版本号纯由 git diff 推导（基线 `0.528.0`，改动 ≥400 行跳 minor、`type!:` 跳 major，排除 lock/pbxproj），上游 `0.528.1` → `0.561.2` 跳号是机制使然。
  - TestFlight `MARKETING_VERSION` 固定写死 `9.0.0` 防 Apple 审核后锁版本上传；build 号全交给 Xcode Cloud（手动上传抢号曾致 build 705–712、717–718 分发失败；stray build 227 曾遮蔽 228–264）。
  - 禁止手动发版原因：每次 Release 都推送外测用户，上游 agent 曾一天手切 8 个。定时任务用 UTC 写 4 个整点再按 `America/Chicago` 过滤处理夏令时。
  - Android 侧零 GitHub Secrets（OIDC → AWS IAM Role → Secrets Manager）；先传 Play 成功再打 tag，失败不烧版本号；Play 审核中拒绝上传避免重排队；upload key 与侧载 APK key 分离（不能互相覆盖升级）。

---

## 1. 需求优先级总表

「端」列含义：本地 = 本地 LLM 聊天；OC = 远程 OpenCode server；Kimi = 远程 Kimi Code（KAP / relay）。**除明确标注的差异外，OC 和 Kimi 都要实现并通过测试。**

| 批次 | # | 需求 | 端 | 上游灵感来源 | 主要改动面 | 工作量 |
| --- | --- | --- | --- | --- | --- | --- |
| P0 | 1 | Outbox 自动重试防重、单条重试与不确定送达处理（OC 保守对账，Kimi 优先 `PUT` 幂等） | OC + Kimi | 弱网发送绝不重发（10-11） | `RemoteOutboxCoordinator` 拆出、OC `prompt` 解析 receipt、Kimi 改 `PUT /prompts/{id}`（含 relay 降级） | 中 |
| P0 | 2 | 语音听写切会话防串发 + 屏幕常亮 | 本地 + OC + Kimi | 录音不串会话、语音保持唤醒（12-20） | `VoiceInputController`、`ChatComposerHost` | 小 |
| P0 | 3 | 权限卡 Deny 反馈、请求卡本地折叠、Stop 防连点（含 Kimi 过期码映射） | OC + Kimi | Deny 填替代指令（10-12）、折叠问题（11-02）、Stop 立即反馈 | `RemoteRequestCards` 拆子视图、`RemoteMonitorStore` | 小中 |
| P0 | 4 | 连接抗闪烁与分端诊断分层（OC 多地址 RTT；Kimi relay/登录/版本分层） | OC + Kimi | Reconnecting 延迟出现（11-05）、DNS/错误详情（10-16）、RTT 均值（10-27） | `RemoteConnectionBanner`、`RemoteDiagnosticsView`、`KimiClient.info` | 小中 |
| P0 | 5 | 会话目录丢失恢复（OC 原地 `/move` 重发；Kimi 主目录新建会话接续） | OC + Kimi | Sessions Outlive Their Folder（10-31） | OC `/move`；Kimi `listDirectory` 预检 + 带 `workspace_id`/`workspace_root` 建会话 | 中 |
| P1 | 6 | Steer/Queue 一键直达 + 失败运行操作行（Kimi `Try Again` 用原生 `:continue`，两端都有 Compact） | OC + Kimi | Steer While It Works（10-11）、When a Run Fails（10-12） | `ChatComposer`、失败 run 卡、`KimiClient` 加 `:continue`/`:compact` | 中 |
| P1 | 7 | 回退到此处与手动 Compact（OC 可逆 stage；Kimi 分叉 `:fork` + 确认 `:undo`） | OC + Kimi | Revert to Here（10-20） | OC `/revert/stage`、`/revert`、`/compact`；Kimi `:fork`、`:undo`、`:compact` 与 compaction 状态/成败展示 | 中 |
| P1 | 8 | 长内容防爆与 Markdown 细节收口（本地与两端共享渲染） | 本地 + OC + Kimi | 50k/10k 折叠、200 runs 降级（Releases）、`- [~]`（11-28）、Plain Text Code Blocks（12-20） | `FeralMarkdownTheme`、代码卡、两端气泡视图 | 中 |
| P1 | 9 | 统一图片查看器 + 圈点标注 + Quote（本地与两端远程通用） | 本地 + OC + Kimi | Images Like Photos（10-10）、Draw on Images（11-13）、Quote Replies（10-18） | 新 `ImageViewerSheet`、PencilKit、草稿追加 | 中 |
| P1 | 10 | 输入时内联 `@` / `/` 补全（OC 搜文件/命令；Kimi 用 `fs:search` 搜文件/目录 + `/skills` 技能） | OC + Kimi | Composer Autocomplete、`@` 建议文件夹（Android #200） | `ComposerTextEditor`、纯函数 token 解析、`RemoteClient` find 参数透传、`KimiClient` `fs:search` 与 `/skills` | 中 |
| P1 | 11 | 后台工作统一胶囊 + Code Mode 行（OC 轮询，Kimi 复用 WS `KimiLive` 实时缓存） | OC + Kimi（Kimi 聚合 Shell/Job，不含子会话下钻） | Background Scripts（11-19）、Scripts 行展示调用（12-13）、Waiting for output（Android #238） | 统一胶囊/sheet 复用 `runningShells`/`runningJobs` 接口、OC 轮询生命周期、`execute` 解析 | 中 |
| P1 | 12 | Session Media 会话媒体聚合 + OG 链接预览（两端通用 UI） | 本地 + OC + Kimi | Session Media（11-17）、Link Previews（10-12） | 消息聚合模型（Kimi 补 `file-history`）、带 SSRF 防护的 OG 抓取与缓存 | 中 |
| P1 | 18 | **Kimi 专项：原生文件/视频上传与 `file_id`/`path` content 块补齐**（已纳入第一批，见第 6 节；编号 18 排此以保持 1–17 稳定） | Kimi（OC 同步核对文件引用） | 上游 Send Video 本体与附件保真（#179/#180）、多模态原生附件 | `KimiClient` 接 `/api/v1/files` 上传与 `file`/`video` content 块、`supportsFileUpload` 按 `file_upload` capability 判定 | 中 |
| P2 | 13 | 模型选择器升级（OC variants；Kimi 按 `support_efforts` 门控开放 thinking） | OC + Kimi + 本地 | New Model Picker（11-07）、默认/上次模型（11-08/11-20） | `ModelPickerPanel`、偏好存储、`KimiClient.switchModel` 带 `thinking` 与 `profile_revision` | 中 |
| P2 | 14 | 语音听写增强：slide-to-lock 免按录音、原声附件探测 | 本地 + OC + Kimi（原声受模型与 content 块限制） | 听写锁定、12-12 Send Voice as Audio | `VoiceRecordingRules`、录音保留与压缩；OC files 音频验证、Kimi `file` MIME 探测 | 中大 |
| P2 | 15 | 会话列表效率：Hide、拖拽置顶、Starter prompts、跨电脑列表（Kimi 可接批量归档/取消归档） | 本地 + OC + Kimi（跨电脑列表仅远程） | Hide Sessions（11-09）、Drag to Pin（10-18）、StarterPrompts | `RemoteSessionListView`、`UserDefaults` 隐藏集 | 小中 |
| P2 | 17 | 视频选择、首帧时长磁贴与本体发送（OC data URI/文件引用；Kimi 原生 `video` content 块） | OC + Kimi | 视频发成静态帧的修复（12-13、#179/#180/#236） | PhotosPicker `.videos`、`AVAsset` 缩略图、两端 prompt 编码 | 中 |

---

## 2. P0：可靠性与防串扰（建议首批实施，OC 与 Kimi 同批覆盖）

原则：数据安全优先，修掉现有实现里的确定性隐患。**每项交付时必须同时有 OpenCode 和 Kimi 的测试覆盖**，不允许只测 `FakeRemoteAPI` 而漏掉 `KimiClient` 真实 wire 编码。

### 需求 1：Outbox 自动重试防重、单条重试与不确定送达处理

- **用户故事**：隧道、地铁、Wi-Fi 切换时发出的消息尽可能不丢、不重；点某一条消息的重试只处理那一条。客户端在有限自动重试后仍无法确认时保留原消息和状态，不无限后台盲发。
- **现状证据**：
  - `RemoteMonitorStore.flushOutbox()`（`RemoteMonitorStore.swift:561` 起）与 `retryOutbox(_:)`（`:611`）无并发互斥，`retryOutbox` 忽略 `id`；flush 末尾用旧 `remaining` 整体覆盖 `outbox`，会丢掉期间新追加或被取消项。
  - `send` 首尝网络请求前未持久化 outbox，进程在请求途中被杀会丢消息；catch 时把 `delivery == nil` 写成 `.queue`，改变原始 delivery。
  - `RemoteCache.saveOutbox` 磁盘静默 `suffix(50)`，与内存数组不一致；`RemoteCachedMessage` 不保存 status/images，重启后的状态展示要以持久化 outbox 重建。
  - OC 上游明确按 message ID 去重：`OpenCodeClient+Prompts.swift:53-58` 写明「first admission wins」并以 `idempotency: .idempotent` 发送；`SessionFeature+Delivery.swift:329-338,350-358` 在失败后用单条 message 查询 + inbox 对账，再按 `1/2/4/8/15s` 重试。Feral 的 `RemoteClient.prompt` 当前丢弃 HTTP 响应写死 `.running`。
  - Kimi `PUT` 与 legacy POST 共用当前进程内 attempt 账本，幂等边界见 0.2.1，不是跨重启、跨路由的永久承诺。
- **实现方案**：
  1. **持久化模型与迁移**：`RemoteOutboxItem.delivery` 改为 `RemoteDelivery?`；新增 Codable 的 `state`（`.pending` / `.uncertain` / `.conflict` / `.attachmentExpired`）、`lastError`、`autoAttemptCount`（默认 0）、`nextRetryAt`、`submissionMode`（Kimi `.put` / `.post`）、`contentData`（Kimi 首次构造的 content JSON）、`attemptedSubmission` 与 `bodyDigest`。`.pending` 仅表示可调度，`.uncertain` 统一表示**停止自动重试、仅允许手动处理**（重试耗尽、对账不完整、不可重试 4xx 等都由 `lastError` 区分）。`RemoteCache.saveOutbox` 不再让磁盘与内存数量不一致。
     - **旧 JSON**：OC 项可默认 `.pending`。Kimi 旧项在写入前已经尝试过 legacy POST，缺失 `submissionMode` 时迁移为 `.post`、`attemptedSubmission = true`；缺失 `contentData` 的旧项一律迁移为 `.uncertain`，禁止升级后第一次自动 flush。旧项 body 只含 text/images、可能漏掉 files，升级后不得按新 builder 重建并沿用原 ID，只允许对账或编辑后以新 ID 重发。
     - **新项**：首次网络请求**前**持久化完整 `text/images/files/delivery/directory` 快照；Kimi 同时保存首次构造的 `contentData`，后续重试原样使用该 JSON，builder 升级不得改变在途项 wire body。
  2. **互斥、退避与预算**：新建 `@MainActor RemoteOutboxCoordinator`（≤200 行，决策逻辑拆纯函数），任务尾链只串行化**单次对账 + 单次网络尝试**，不得在尾链中持有 `1/2/4/8/15s` 退避等待。等待通过持久化 `nextRetryAt` 到期后重新入队，手动 retry(B) 和 cancel 不被 A 的退避阻塞。任务执行时按 id 读取最新 outbox，逐项增量保存，绝不整体覆盖数组。自动 flush 只选择 `.pending && autoAttemptCount < 5 && (nextRetryAt == nil || nextRetryAt <= now)`；自动预算在每次请求发出**前**递增并落盘，进程在请求途中被杀也不能重置次数，重连和重启沿用持久化值。第 5 次仍失败则转 `.uncertain`，普通 4xx、缺附件信息等不可重试错误立即转 `.uncertain`。手动 retry 只处理指定 id，执行一次对账与单次尝试，不重置自动预算。取消后迟到回调不得复活项。
  3. **统一回执终态**：`.running/.queued` 或 `serverHas` 命中表示已受理，移除 outbox；queued 更新 inbox。`code == 0` 但 `status == .blocked/.failed` 表示**已受理但执行受阻/失败**，同样移除 outbox、不得进入 inbox 或任何自动重试，对应气泡标 `.failed`（无 reason 时用固定文案「已送达，但执行受阻/失败」）。只有抛出的网络/服务端错误才按状态机保留 outbox，不得让 `.failed` 气泡卡成 `.sending` 或被当作未送达重发。
  4. **OpenCode（采用已拍板的服务端去重策略）**：
     - `RemoteClient.prompt` 容错解析非空响应 status，空 2xx body 回落 `.running`，`receipt.promptID` 对齐请求 `messageID`；blocked/failed 按上一条终态处理。
     - `RemoteAPI` 增加只读 `message(server:sessionID:messageID:)`，`serverHas` 对齐上游查单条消息与 inbox；查询失败只表示对账不完整，不断言未送达。
     - status-less 传输错误、超时及 5xx 使用同一 ID/body 做上述持久化有限重试；每次尝试前 `serverHas` 命中即清项。普通 4xx 不自动重试，耗尽后转 `.uncertain` 显示「重试已达上限，仍未确认」。
  5. **Kimi（固定路由、同 body 重放）**：
     - 新项默认 `.put`，使用首次 `contentData` 与可选 delivery，body 不含 `prompt_id`；解析 `accepted_as` 的 queue/turn/steer 与 status。
     - `RemoteError` 由传输层提供 `endpointUnavailable`：只接受 HTTP 404/405 且**非 KAP 业务信封、非 relay `error` 对象**，并有明确路由未注册/方法不允许特征。relay 的 `device tunnel is offline` 404 永不视为端点缺失。判据不确定就不降级。
     - 会话已知 PUT 不可用时，新项创建即 `.post`。已有项只允许在**第一次网络请求**收到 `endpointUnavailable` 时一次性切 `.post`；只要此前已有 PUT 尝试（尤其超时），后续 404/405 必须先对账，查不到则转 `.uncertain`，绝不自动 POST 同 ID。切换后持久固定 POST，重启不切回 PUT。
     - `.post` 的 `.steer` 走 `/steer`，其余走 `/prompts`；legacy body 只带 `prompt_id` 与首次 `contentData`，不带 delivery。
     - 自动重试前对账 inbox 的 active/queued 与完整分页 `promptIDs`；找到即清项。对账读取失败（包括任何 404/40407）、游标不前进或历史不完整都转 `.uncertain`，不得据此判附件过期或未送达。无命中且属网络/超时/5xx 时，按与 OC 相同的持久化预算和退避、仅沿原路由原 body 重试；`40927` 标 `.conflict`，其他不可重试错误标 `.uncertain`。
  6. **共享错误封装与状态 UI**：错误封装是第 6 节独立前置 commit，包含 `RemoteError.code/urlErrorCode/endpointUnavailable`、`KimiError.map` 透传业务 code，以及 `KimiClient.send` 的轻量 `{code}` 解码（`data:null` 或缺 data 时非零 code 也必须抛错，不要求完整 payload 可解码）。`RemoteOutboxRows` 展示各状态与「重试」「编辑后重发」「取消」，纯图片/文件项显示摘要。编辑重发把可用内容放回草稿，原项在新项快照成功落盘后才移除。
  7. **附件失效范围**：OC tmp `fileSize` 404，或**本次 prompt 提交的 content 快照含 `fileID != nil` 附件且该次 prompt 请求自身返回 `code == 41003/40407`**，才标 `.attachmentExpired`。保留原快照与附件列表，不删附件后用原 ID，也不直接丢弃纯文件项。`byteCount` 缺失同样停止自动重试并标附件信息不完整；对账读取接口的任何错误都不能触发附件失效状态。
- **测试与验收**：
  - 通用：并发 flush 与 retry(A) 时 A 在途数为 1；A、B 队列中 retry A 不发送 B；flush 中新增/取消项不被覆盖；首尝前磁盘快照完整且 nil delivery 不变 queue；退避不阻塞 retry(B)/cancel；重试计数与 nextRetryAt 跨重启一致。
  - 预算与迁移：耗尽后转 `.uncertain`，再次 connect 和重建 store 后 prompt 次数不增加；普通 4xx、缺 `byteCount` 不被下次 flush 重发。模拟无 `submissionMode/contentData` 且含 files 的旧 Kimi JSON，加载后必须为 `.post + .uncertain`，自动 prompt 次数为 0。
  - 回执与路由：`.blocked/.failed` 清 outbox、气泡失败、inbox 无该项且后续无重试。第一次 PUT 遇明确 endpointUnavailable 可切 POST；已有 PUT 超时后遇 405 不得切 POST；业务 404 与 relay 离线 404 都不切路由、不写负缓存。
  - 对账与附件：active/queued/`prompt_ids` 命中后不再发送；对账读取 40407 不标附件过期。只有 prompt 提交含 fileID 且自身返回 41003/40407 才保留原项并标附件过期，编辑后走新 ID。OC/KAP 服务端去重另用状态化 Fake 与受控真机契约验证。

### 需求 2：语音听写「切会话防串发」保护 + 屏幕常亮（本地 + OC + Kimi）

- **用户故事**：我在会话 A（本地、OpenCode 远程或 Kimi 远程）按住说话，中途切到会话 B，转写回来后这句话绝不能自动发进 B。
- **现状证据**：
  - `VoiceInputController`（`Feral/Core/Voice/VoiceInputController.swift`）不知道录音归属哪个会话，`onTranscript` 注释写明「宿主写入输入框并立即发送」。本地与远程共用这套语音控制器（`RemoteSessionView` 也已接入，且默认自动发送）。
  - `ChatStore.switchTo`（`Feral/Features/Chat/ChatStore.swift:158`）切换会话时不取消录音/转写；远程切换 `RemoteMonitorStore` 当前 session 或切换电脑 store 时同理可能把回调交给新宿主状态。
  - 全仓库未使用 `isIdleTimerDisabled`，听写时屏幕会自动熄灭。
- **实现方案**：
  - **先修控制器取消语义**：现有 `VoiceInputController.cancel()` 只取消 ticker/recorder，不能取消 `finishRecording` 内正在飞的 ASR Task，也不能阻止迟到结果触发 `onTranscript` 或 `.failed` alert。为控制器增加 `transcribeTask` 与单调递增 generation，`cancel()` 同时取消任务并递增 generation；异步返回与 catch 都先核对 `Task.isCancelled` 和 generation，过期任务只清理临时 wav，不改状态、不弹错、不回调。补 `deinit` 清理任务。
  1. **两个宿主分别接线**：`ChatComposerHost` 只覆盖本地；远程由 `RemoteSessionView` 自己持有 voice 和草稿。共用纯函数 `VoiceSessionKey` 与投递裁决：本地详情用 conversation UUID，本地列表根输入框用该 Host 实例的稳定 draft UUID（不能用 `willStartConversation` 前的旧 `store.conversationID`），远程用 `serverID + session.id`。录音开始时经 `onRecordingStarted`（或等价同步钩子）记录 `boundKey`，普通转写和「转写编辑」交付时都比对 `boundKey` 与当前 key。
  2. **不一致一律丢弃 + toast**：仓库目前没有跨会话草稿存储，本期不新建草稿箱；key 不一致或 `boundKey` 缺失时，文字既不写当前草稿也不发送，显示「已取消切走后完成的语音输入，避免发错会话」。同 key 保持各宿主原有投递行为（远程同会话 busy 行为不顺手改变）。远程投递必须给 `RemoteMonitorStore.send` 增加显式 `sessionID` 参数并固定到当前视图 `session.id`，不得在 `onTranscript` 提前核对后再隔 Task 读取可能漂移的 `selectedSessionID`；store 按该显式目标执行发送，归属裁决不通过时不调用 send。
  3. **取消时机补齐**：切 session key、视图 `onDisappear`、`scenePhase != .active`（含本地已有的 `.inactive` 策略）都调用已修复的 `voice.cancel()`；远程 `scenePhase` 当前只停 speaker，需补 `voice.cancel()`。切会话后默认不弹迟到转写提示，归属裁决的不一致分支作为极端竞态兜底。
  4. **屏幕常亮**：新增 `@MainActor ScreenAwakeController`（共享实例 + token 引用计数 + `scenePhase == .active` 门控），录音与 transcribing 期间持有 token，idle/取消/失败/离开页面立即释放。只能在自己置 `true` 且持有集合为空时恢复 `false`，不覆盖其他持有者或外部已开启的 flag。通过注入读写闭包做单测，另在 hosted test 断言 `UIApplication.shared.isIdleTimerDisabled` 恢复正确。
- **测试与验收**：控制器单测覆盖 transcribing 中 `cancel()` 后迟到成功/失败都不回调、不弹 alert、清理临时文件，以及旧 generation 不影响新录音；纯函数覆盖本地 A→B、远程跨 server 同 sessionID、编辑转写归属不符和同会话原行为。宿主投递逻辑抽成内部可调用方法（或提供内部 voice 注入接缝），测试直接模拟「已切到新 key 后收到旧 boundKey 文本」，分别断言当前 draft 未写入、`ChatStore.send` / `FakeRemoteAPI.prompt` 次数为 0 且出现指定 toast；另保留控制器「切 key 后 cancel 不回调」用例，两条路径分开验证。远程 wire 测试断言 voice 发送携带显式目标 sessionID，而非发送时漂移后的 selectedSessionID。屏幕常亮测试覆盖双 token、后台释放、外部已开 flag 不被误关（涉及全局 flag 的 suite 串行）；模拟器验证属性与生命周期，不声称肉眼能观察自动锁屏。

### 需求 3：权限卡 Deny 反馈、请求卡本地折叠与 Stop 防连点（双端）

- **现状证据**：
  - `RemoteClient.replyPermission`（`RemoteClient.swift:732`）发送 `message`；`KimiClient.replyPermission`（`KimiClient+Interactions.swift:81`）发送 `decision: "approved"|"rejected"`（`.always` 加 `scope:"session"`）和 **`feedback`**，非空才带。权限正文的 `message`/`feedback` 底层已支持、UI 未传；信封错误吞没则需下方错误封装前置修复。`RemotePermissionCard`（`Feral/Features/Remote/RemoteRequestCards.swift`）当前只有三个按钮。
  - Kimi `cancelForm` 发 `{kind:"question", dismissed:true}`（`KimiClient+Interactions.swift`）；OC `cancelForm` 发 DELETE。两者都是**服务端取消请求**，绝不能拿来当本地折叠用。
  - 停止接口两端不同但都已通：OC `POST /api/session/:id/interrupt`（`interrupt?resume=true` 语义），Kimi `POST ...:cancel`（KAP 支持 body `include_background: true` 连带停止后台任务，Feral 目前空 body 只停前台轮次）。`RemoteMonitorStore.stop()` 无 stopping 状态，可连点。
  - Kimi 特有错误码（KAP Guide 已核准）：`40902` interaction 已结束、`40404` 不存在、`41001` 审批过期、`41002` 提问过期。当前 `KimiClient.send` 只查 HTTP 200，不读信封 code，权限/表单回复与停止可能把 HTTP 200 + `code:40902` 当成成功；`KimiError.map` 也会丢原始 code。第 6 节的**共享错误封装独立 commit** 是本需求的前置，不能只在 store 看 `statusCode`，也不得把需求 1 的 Outbox 改动混入本需求提交。
- **实现方案**：
  1. 权限卡 Deny 反馈：「拒绝」保持一键快捷；「拒绝并说明…」展开输入框，trim 后非空才允许提交，纯空白不提交。UI 回调封装 `RemotePermissionReply{decision, message}`，store/API 现有 `replyPermission(..., message:)` 签名不变（OC 发 `message`、Kimi 发 `feedback`）。`replyPermission/replyForm/cancelForm` 三处统一把 `statusCode == 409` 或 `code` 属于 `40902/40404/41001/41002` 识别为失效：先按当前 requestID 从本地 `pendingPermissions/pendingForms` 移除该卡并清理其折叠/草稿，再显示「已在别处处理或已过期。」并刷新 `pendingRequests`；刷新失败也不得恢复已知失效卡。普通错误保留原文案。
  2. 本地折叠：权限卡与表单卡都提供收起按钮（下拉手势非必做），折叠为 composer 上方紧凑胶囊。折叠只改页面内存 `collapsedRequestIDs`，**绝不调用** `replyPermission` 或 `cancelForm`。折叠容器按 requestID 同时持有表单的 `answers`、`otherKeys`（自定义选项与输入框显隐）以及权限 Deny 说明草稿，全部以 Binding/等价状态传递，避免卸载子视图后重置或自定义答案消失；切 session、离开页面或 requestID 消失时统一清理，重进页面恢复展开。权限卡、表单字段和折叠容器拆成各 ≤200 行新文件。
  3. Stop 防连点：`stoppingSessionIDs` 在主 actor 同步插入防重并生成 attempt token；HTTP 在飞期间只由请求自身超时结束，不启动 20s 应用超时。HTTP 成功只表示受理，先核对 token 仍有效，再从**成功返回时**启动 **20s** 终态等待；普通流事件不得清除，`.executionEnded`、会话删除、HTTP 失败、超时四种退出统一走同一个按 token 校验的结束函数，原子移除 stopping、删除 attempt token 并取消 timeout task，任一先完成后其余迟到路径不得再清理或提示。HTTP 失败忽略取消错误；超时仅在 `selectedSessionID == 该 sessionID` 时写 `sendError`「停止结果未知，请确认会话状态后重试。」，切走后只清理自身状态，避免跨会话 toast。独立 Stop 状态模型可放新文件，store 的私有 `api/sendError/generation` 等只在原文件用薄胶水接入，不在跨文件 extension 访问 private 成员。`ChatComposer` 增加 `isStopping`，即使 `isSending` 已变 false 也显示 `ProgressView`、禁用停止并设 label「正在停止」。本批只含主会话 `stop()`，不含 `stopSubagent` 与 `include_background`。
- **测试与验收**：
  - OC 用 mock `URLSession` 断言 `replyPermission` HTTP body 含 `message`；Kimi 用 mock `URLSession` 断言 HTTP body JSON 含 `"feedback":"..."` 和 `"decision":"rejected"`；store 再用 Fake 验证 message 透传。
  - Kimi `41001`/`41002`/`40902`/`40404` 在 HTTP 200 信封（包含 `data:null` 或省略 data）与 HTTP 409/404 两种承载下都识别为失效，权限/表单回复/取消三个接口均覆盖；已知失效卡先移除再刷新，刷新失败不复活；mock wire 验证 `KimiClient.send` 不把非 0 code 当成功。
  - 折叠权限卡和 question 表单卡前后 Fake API 无任何 reply/cancel 调用，折叠展开后 `answers/otherKeys` 与 Deny 草稿均保留。连续点 Stop 只发一次 interrupt/cancel；HTTP 在飞超过 20s 不得开放重试，成功返回后普通流事件仍保持 stopping，终态/失败/超时只清理一次；旧 token 的迟到失败或超时不能影响新 attempt，A 会话超时不得在 B 会话弹 toast。

### 需求 4：连接状态抗闪烁与分端诊断分层

- **现状差距**：
  - 两端共用 `RemoteConnectionBanner`（`RemoteSessionListView.swift:66-74` 一 `.connecting` 立即显示）；详情页状态变化立即换 spinner。Kimi 还有 `401` token 失效（`RemoteConnectionBanner` 已有「重新登录」分支逻辑）与普通断连的区别。
  - 连接模型差异（实施必须尊重）：
    - **OC**：`server.candidateURLs` 有多个候选地址，`chooseAddress()` 并发竞速 `/api/info` 有意义。
    - **Kimi**：`KimiClient.deviceBase` 强制 `KimiRelay.isOfficial(root)`（`code-rc.kimi.com`）+ `/devices/<deviceID>`。候选 `alternateURLs` 也必须指向官方 relay，所以**不存在 LAN/Tailscale 多地址竞速场景**；Kimi 的失败层级是「本机网络 → 官方 relay 可达 → OAuth token 是否过期（401）→ 远端设备是否在线/被唤醒 → KAP `/meta` 产品、KAP 版本与 server_version ≥2.7 门控 → WS 订阅流是否活着（`KimiLive`）」。Kimi `info` 目前把产品/KAP 版本不符统一抛「这台设备不是受支持的 Kimi Code。」（`KimiClient.swift`），太笼统。
- **实现方案**：
  - **先修错误与 401 基础**：复用共享错误 commit 的 `RemoteError.urlErrorCode`，`RemoteClient` 与 Kimi 超时/其他 URLError 都保留原始 code。`KimiAuthStore.refresh` 必须保留 token 响应 HTTP status，**只在 HTTP 401/403 或 OAuth `error == "invalid_grant"` 时清凭证并产生认证失效**；5xx、429、解码失败与 `.invalidResponse` 保留凭证并按服务/网络错误处理。`KimiClient.perform` 仅把 `.notLoggedIn` 和上述明确认证失效映射为 `statusCode: 401`，其余 AuthError、Keychain 错误与 URLError 均不得产出 401。
  - **meta 错误可编程识别**：`KimiClient` 校验失败抛专门的 `KimiMetaGateError`（`Equatable/Sendable`，覆盖 product 缺失/不符、KAP 缺失/非 1.x、server_version 缺失/非法/过低），六层汇总按类型分支并展示其具体文案，不匹配中文 message，也不与网络/超时错误混淆。
  1. **抗闪烁（两端共用，不改业务 phase）**：store 保持实时 `phase` 供发送/重连判断，另提供 `presentedBannerPhase: Phase?`（nil 表示隐藏）。首次未连接立即展示；已连接后进入本次掉线时锚定一个 outage 起点，`.disconnected` 与重连 `.connecting` 之间切换不重置该起点，满 2.5s 才展示当时最新 phase；恢复 `.connected` 或 `.unauthorized` 取消任务。`.unauthorized` 永远立即展示重新登录。进入 `.idle` 立即取消并清空本次 outage 计时、投影置 nil，但保留 `connectedOnce`，回前台自动重连开启新的 2.5s 宽限。列表 `isProblem`、详情 `showsConnectionStatus` 与 `connectionStatusButton` 三处全部按该投影计算，手动点击重试的 600ms `isRetrying` 只在详情叠加即时反馈。
  2. **401 修复链路接通**：`ComputerRootView` 给 `RemoteSessionView` 补传现有 `onRepair`；`HomeView` 配对成功后执行 `computer.add(server)` 并对同 id 复用的 store 调 `retry()`。纯 OAuth 重新登录可能不触发 `onPaired`、只留在登录 sheet，因此还必须在修复 sheet 的 `onDismiss` 对当前 Kimi store 无条件补一次 `retry()`（或确认本次登录状态转为已登录后触发），覆盖「OAuth 完成后不选设备、直接关闭 sheet」的路径。诊断页的 401 先 dismiss 诊断 sheet，再在 `onDismiss` 打开配对/登录 sheet，避免两个 sheet 同时呈现冲突。
  3. **OC 诊断升级**：`RemoteDiagnosticsView` 注入当前 store，store 提供 internal 只读 `diagnosticsAPI`（封装 private `api`）与 `kimiLiveStatusSnapshot()` 访问口，不在 View 直接访问私有成员或对外暴露 Kimi cast 细节。用 `withTaskGroup` 并发探测全部 `candidateURLs`（不复用会取消其余地址的 `chooseAddress`），结果按候选地址原顺序输出；探测任务由 `.task(id:)` 管理。RTT 由调用方用 `ContinuousClock` 测量，按规范化候选地址分别保存 `[String:[TimeInterval]]`，每行保留该地址最近最多 5 个成功样本（本次诊断 sheet 生命周期），失败样本不追加也不清空旧窗口。只有本轮 generation 仍最新且未取消时才一次性提交样本，旧探测组不得写回。按 `urlErrorCode` 归类 DNS/无网络/连接失败/超时/TLS/ATS，按真实 HTTP `statusCode` 归类 401/404/其他；`.ts.net` 域名附 Tailscale 开启提示，401 提供重新配对。
  4. **Kimi 六层诚实归因**：一次 `api.info` 是复合端到端探测，不能拆成六个独立探针。一次诊断周期并发采集：①当前 store 的一次 `api.info`（约 8s 探测超时上限）；②现有 `KimiDeviceLoading.devices()`；③通过 store 的 `kimiLiveStatusSnapshot()` 读当前 `KimiLive` 只读快照（不新建 client，也不调用 `events()`）。**只有没有独立探针的 meta 层**在拿到 meta payload 之前因网络/401/offline 失败时标「未测到（前层阻断）」；`devices()` 已返回结果就展示设备在线状态，WS 始终展示当前快照，不被 meta 失败抹掉。`KimiLive` 增加 `openRequested`、`lastFrameAt`、`subscriptionPending`、`subscriptionAcknowledged`、`lastError` 快照字段：只有收到服务端帧才算数据通道已通，只有 `code == 0` 的订阅响应才算订阅确认，`opened` 仅表示发起过打开。本机网络行标「由连接结果推断」，HTTP 响应证明 relay 前置可达；401 表示最终登录失效；meta 层展示版本/KAP 或 `KimiMetaGateError` 具体文案；RTT 仅写「`api.info` 往返耗时」。Kimi 不展示 OC 候选地址平铺列表。
- **测试与验收**：纯函数覆盖首次连接立即出横幅、已连接后 1s 不出、4s 出、disconnected↔connecting 不重置计时、401 在 0s 立即出、idle 清 outage 但保留 connectedOnce；验证 outage 投影不改变业务 phase，列表 section 与详情 spinner 都由投影驱动。`urlErrorCode` 经两端真实请求路径保留。OC 并发探测结果顺序稳定，RTT 按地址只收成功样本且各留 5 个，已取消旧组不写回，错误分类含 DNS/TLS/HTTP 与 Tailscale 提示。Kimi `info` 抛对应 `KimiMetaGateError`；refresh 的 5xx/429/解码失败保留凭证且不映射 401，401/403 与 invalid_grant 才清凭证；OAuth 后直接关闭修复 sheet 也触发 retry。六层汇总覆盖 meta 失败但 devices/WS 已有独立结果时不标未测到；`KimiLive.statusSnapshot()` 用 `FakeKimiTransport` 验证收到帧/订阅成功响应后才转对应状态，且不触发第二次 `events()`。

### 需求 5：会话目录丢失恢复（OC 原地迁移重发；Kimi 新建同仓会话接续）

- **用户故事**：电脑上的临时 worktree 或工作目录被删了，不管是 OpenCode 会话还是 Kimi Code 会话，手机上发消息失败时都能一键恢复到有效目录继续干活，不丢原话。
- **现状与契约差异（关键，不能共用同一套 move 实现）**：
  - **OpenCode**：有原地迁移接口 `POST /api/session/{id}/move`，body `{"directory":"..."}`，超时 15s（`OpenCodeClient+Sessions.swift:210-225`），**非幂等禁止自动重试**。目录丢失错误消息为固定串 **`"The folder is gone"`**（`OpenCodeClientError.folderGoneMessage`）。目标目录 = 会话所属 project 根目录（须不同于当前 `session.directory` 且非 home 目录，上游 `missingFolderMoveTarget`）。迁移成功后原 sessionID 不变，可直接重发原消息。
  - **Kimi Code KAP**：**没有会话级 `:move` 接口**；`PATCH /api/v1/workspaces/{id}` 只能改 managed workspace 的根目录（implicit 抛 `40941`），且不会改变已创建非根会话的 `cwd`（KAP Guide 明确「会话 cwd 由创建时的 `workspace_root` 决定；从根目录启动的跟随根变化，在别处的保持自己的目录」）。但 KAP 允许用同一个 `workspace_id` 加另一个 `workspace_root` 创建新会话，规则是：**`workspace_root` 必须等于 workspace root，或属于同一 git 仓库（主 checkout、linked worktree 或其子目录）**，否则 `40001`。Feral 已有 `KimiClient.createSession(server:directory:)`（按 root 匹配 workspace，找不到匹配 workspace 时退化为只传 `workspace_root`——注意官方 Guide 提醒：只传 `workspace_root` 且落在 git 子目录/worktree 时会路由到 `implicit` workspace，所以**已有 `session.workspace_id` 时应显式传 `workspace_id` 保证落在原 workspace**）。
  - Kimi 如何判定「目录丢失」：客户端无法在电脑本地 `stat`，但可用现成接口 `listDirectory(server:directory: session.directory, path: session.directory)`（KAP `fs:list` 路径不存在会报 `FS_PATH_NOT_FOUND`）做轻量预检，或在发送失败时捕获 KAP 目录不存在类错误（实施时以 mock + 真机确认 cwd 不存在时 `POST /prompts` 返回的精确 code，避免靠中文 message 匹配）。
- **实现方案**：
  1. `RemoteAPI` 扩展两个能力方法（默认抛不支持）：
     - `moveSession(server:sessionID:directory:)` → 仅 OC `RemoteClient` 实现（`POST .../move`）。
     - 复用现有 `createSession(server:directory:)` 但**扩展一个可选 `workspaceID` 参数或新增 `createSession(server:workspaceID:directory:)`**（注意参数 ≤4 个：可传一个小 struct `SessionCreateTarget{workspaceID, directory}` 或 extension 专用方法 `createSession(inWorkspace:directory:server:)`），让 Kimi 重建会话时优先带原 `workspaceID` 与原模型 `agent_config.model`（Kimi `createSession` 目前 body 没带 `agent_config`，新建会话延续原模型避免跳默认模型，扩展 `CreateSessionBody` 支持可选 `agent_config`）。OC 不需要这个方法（走原地 move）。
  2. `RemoteCapabilities` 增加明确的恢复模式枚举或布尔（状态词命名，如 `sessionFolderRecovery: .moveInPlace / .recreateInDirectory / .none`）：OC 为 `.moveInPlace`（并按服务端版本/404 降级），Kimi 为 `.recreateInDirectory`。
  3. 失败气泡恢复操作（OC）：显示「移到「{项目名}」并重发」+「编辑后重发」。点击 → `moveSession`（期间防连点、不自动重试）→ 本地立即更新 `session.directory`（不等 SSE `.sessionMoved`）→ 调需求 1 的单条重试接口重发原消息（OC 同一 `messageID` 先过 `serverHas` 核对）。
  4. 恢复操作（Kimi）：显示「在原项目「{项目名}」目录新建会话继续」+「编辑文字」。点击 → 用原 `workspaceID`（若有）与项目根目录 `workspace_root` 调 `createSession` → 得到**新 sessionID** 的新会话 → 导航切到新会话，并把失败消息的文字和文件引用放入新会话草稿（**默认填入草稿让用户确认再发**；若用户希望无感也可提供开关，但首版遵守不自动发送原则，避免跨会话误发带副作用命令）→ 旧会话保留并提示可手动归档（`setArchived` 已支持）。若目标 `workspace_root` 因 git 仓库边界被 KAP 拒 `40001`，原样展示「目标目录不在同一仓库内，不能迁入该工作区」，保留草稿不丢。
- **测试与验收**：
  - OC：模拟 `"The folder is gone"` → `/move` 调用一次且 body 正确 → 原 `messageID` 重发一次成功；`/move` 失败时不发 prompt、outbox 保留。
  - Kimi：模拟 cwd 目录不存在 → 触发恢复 → 断言 `POST /api/v1/sessions` body 带上了原 `workspace_id` 和项目根 `workspace_root` 及原模型 → 新会话草稿包含原失败文本、未自动 POST prompt、原会话未被删除或归档。

---

## 3. P1：核心交互与阅读体验（双端默认支持）

### 需求 6：Steer / Queue 一键直达 + 失败运行操作行（OC + Kimi）

- **现状差距**：`ChatComposer.swift:504-521` 运行中 Send 变 Menu 固定多点一下；`RemoteSessionView.swift:14` 有未读取的死状态 `delivery`。失败 run 只有红字。上游 `When a Run Fails`（10-12）给 Edit / Compact / Switch Model / Try Again 动作，而**两端后端都有比上游 OC 原方案更原生的接口**：
  - OC：重试靠发 steer 继续提示词（上游 `SessionFeature+Send.swift:114-125` 做法，因为 V2 无 retry 端点）；压缩 `POST /api/session/:id/compact`。
  - Kimi：Steer/Queue 后端已通（且 `PUT` 可用 `delivery` 字段）；**失败继续有原生 `POST :continue`**（`session_continue` gate，不可继续报 `40940`）；**压缩有原生 `POST :compact`**（运行中可调用，自动排到当前轮后执行）。
- **实现方案**：
  - **前置依赖**：需求 7 先提供双端 compact/revert API、状态刷新与 capability 门控；本需求只接入失败操作行，不重复实现底层回退与压缩接口。
  1. 一键直达：记住用户默认 delivery（`UserDefaults` 如 `feral.remote.delivery`，默认 `.steer`）。运行中点 Send 直接按默认方式发送；旁边小 chevron / 长按菜单切换「插话优先 / 排队优先」。两端 `RemoteDelivery` 编码都已支持，清理 `RemoteSessionView` 死 `@State delivery`。
  2. 失败 run 卡操作行（按端映射，四个按钮两端都尽量有）：
     - `Try Again`（继续执行）：OC 发「请继续完成刚才中断的任务」steer prompt（新 `messageID`）；**Kimi 优先调 `POST :continue`**（body `{}` 即可）。仅当 `meta.capabilities` 缺 `session_continue` 或端点明确返回 404/405 时，才自动降级为发同样的继续 prompt（`/prompts` 普通或 steer，按当前 activity 判断）。返回 `40940` 时先刷新会话与末轮状态，不自动改发 prompt；只有确认目标末轮仍是同一个可重试失败轮次，才允许用户再次明确确认后使用降级 prompt，避免另一客户端已继续造成重复执行。
     - `Compact`（压缩上下文）：OC 调 `POST /compact`；**Kimi 调 `POST :compact`**（body `{}` 或带可选 `instruction`/`prompt_id`），若当前正在运行则 toast 提示「已排在本轮结束后压缩」（依据返回 `accepted_as: "queue"`），并在 composer/状态区显示 Kimi `agent` 帧带来的 `compacting` 状态（`KimiLive` 已有 `agent` 帧处理，需确认是否已把 `compacting` 字段透传出来，没有就补上），排程中的手动压缩允许在请求卡/状态胶囊上取消（调 `/prompts/{prompt_id}:abort`）。Kimi `KimiMapping` 同步修正：compaction `system` 条目按 `outcome` 区分 `completed`（「上下文已压缩」）与 `failed`（「上下文压缩失败：{error.message}」），`trigger` 可标「手动/自动」（需给 `KimiItemDTO` 补解码 `outcome`/`error` 字段）。
     - `Edit`（撤回编辑）：OC 走需求 7 的 `revert/stage`；Kimi 走需求 7 的「确认后 `:undo` + 文字进草稿」，**必须先弹确认框说明会直接移除这些轮次**。
     - `Switch Model`：打开 `ModelPickerPanel`；仅停止/空闲态可选并立即调 `switchModel`（两端都已实现模型切换；运行中失败的末轮已停，只要 `activeSessionIDs` 不包含它就不应锁死）。
- **测试与验收**：Fake 单测覆盖 Kimi `:continue` 成功路径、capability/404/405 降级路径，以及 `40940` 只刷新状态且不自动发送 prompt；确认末轮未变化后才允许用户再次确认降级。另覆盖 Kimi `:compact` 返回 `queue` 时显示排程提示与 abort 取消；Kimi compaction `outcome:"failed"` 映射成失败文案而非「上下文已压缩」。

### 需求 7：回退到此处与手动 Compact（OC 可逆 stage；Kimi 分叉或确认撤回）

- **上游语义**：OC 的 `POST /api/session/:id/revert/stage {messageID}` 回滚轮次和文件改动、文字回输入框，`DELETE /api/session/:id/revert`（幂等）在发新消息前可 Undo 恢复全部。
- **Kimi 对应能力差异（必须如实反映在 UI，不能伪装成可逆）**：
  - KAP `POST ...:undo {turn_id, agent_id?}` 从指定 turn 直接移除轮次并返回 `removed_turn_ids`（无 staged/恢复接口）；`KimiTurnDTO.turnID`（`turn_id`）在 DTO 层已存在，但 `KimiMapping` 生成 `RemoteMessage` 时目前只放消息自身 id（`itemID`），**需要给 `RemoteMessage` 增加可选 `turnID: String?` 字段并在 `KimiMapping.userMessage` 填入 `turn.turnID`**（OC 侧默认 nil，不影响现有解析）。
  - KAP `POST ...:fork {turn_index?, title?}` 可从指定 `turn_index`（0-based `Turn.ordinal`）分叉出新会话而不破坏原会话，Feral 已实现不带参数的 `forkSession`，扩展可选 `turnIndex` 即可。**对 Kimi 来说「分叉」其实是更安全的 Revert to Here 等价物**（原会话保留、文件不丢、可以从新会话重新发指令）。
- **实现方案**：
  1. `RemoteAPI` 增加回退与压缩抽象（默认抛不支持）：OC 实现 `stageRevert`、`clearRevert`、`compactSession`；Kimi 实现 `undoTurns(turnID:)`（调 `:undo`）与带分叉点的 `forkSession(..., turnIndex:)` 及需求 6 的 `compactSession`（调 `:compact`）。用 `capabilities` 区分两端可用的具体动作（如 `sessionUndoStyle: .reversibleStage / .turnRemoval / .none`）。
  2. **OC UI（Revert to Here）**：长按用户消息 → 「Revert to Here」→ 运行中禁用 → `stageRevert` 成功后文字/附件追加到草稿（不覆盖草稿）→ composer 上方显示「已回退到此处 · 撤销」胶囊，点撤销调 `clearRevert`（只移除本次恢复进草稿的那段文字，不删用户新打的字）→ 发送新消息后清除 Undo 胶囊。同步解析 SSE revert staged/cleared/committed 事件刷新列表（先确认 `RemoteEvent` 是否已解析，缺则补容错解析）。
  3. **Kimi UI（长按用户消息给两个清晰选项）**：
     - 「从这一点分叉」（推荐主按钮，安全无损）：调 `forkSession` 带该轮 `turn_index` → 打开分叉出的新会话，把该用户消息文字放进草稿供修改（不自动发送）。
     - 「撤回此处及之后轮次」（次级、destructive 确认）：弹确认框写明「将移除这一轮及其之后的 N 轮对话（服务端直接删除，不可在 App 内恢复）」→ 确认后调 `:undo`（带 `turn_id`，需要时可传主 agent id 或 nil）→ 成功后刷新 turns（注意 `turns.removed` WS 帧，`KimiFrameRouter`/`RemoteEvent` 是否已支持移除事件？**先检查 `RemoteEvent` 与 `KimiFrameRouter` 对 `turns.removed` 的处理**，若未处理需补 `messagesReplaced` 或重拉 `messages` 兜底——对 Kimi 直接重拉当前页 `messagesPage` 最稳妥）→ 把被撤回首条消息文字追加进草稿。因为服务端没有恢复接口，**不显示假的「撤销恢复」按钮**。
  4. 会话 `...` 菜单「压缩上下文」：OC 与 Kimi 都显示（调各自 `compact`）。
- **测试与验收**：OC 测试 `stage → clear` 与 `stage → send` 两路径；Kimi 测试 `fork(turnIndex)` body 正确、`:undo` 收到精确 `turn_id` 且失败后草稿不丢、移除后触发消息重拉；映射单测确认 `KimiMapping` 输出 `RemoteMessage.turnID` 等于 `turn_id`。

### 需求 8：长内容防爆与 Markdown 细节收口（本地 + OC + Kimi 共享）

- **上游对照**：展开用户气泡最多排版 50,000 字符（#170）、折叠 10,000（#466）、单段未换行 16 KiB（#314）、超 200 样式 run 后纯文本（#487）；`- [~]` 进行中任务框且复制/引用还原（11-28）；无语言/`text`/`plaintext`/`markdown` 代码围栏不做语法高亮（12-20 PR #361）。
- **Feral 现状**：远程用户气泡 `Text(message.text)` 无折叠（`RemoteTranscriptView.swift:186-192`），本地 `ChatTranscript` 用户气泡同样全文展开（两端视图不同，需共用折叠逻辑或组件）；展开工具 output 无截断（`RemoteTranscriptView.swift:458-479`）；`CodeBlockCard` 把 `language ?? "plaintext"` 交给 `CodeHighlightCache`（`CodeHighlightCache.swift:61`），需确认无语言与 `text`/`markdown` 不被 Highlightr 染色（8k 上限已有）。
- **实现方案**：
  1. 抽共享小组件 `CollapsibleUserBubble`（或通用 `CappedTextBlock`）供本地 `ChatTranscript` 与远程 `RemoteTranscriptView` 的用户气泡同时使用：超 12 行或 2,000 字默认折叠显示「展开全文」，展开超 50,000 字截断并提供「全屏查看」只读 `UITextView` 页。工具 output 展开同样用 `CappedTextBlock` 限前 50,000 字符（Kimi 工具 output 也走同一 `toolRow` 组件，自动覆盖）。
  2. `- [~]` 预处理：在与 `MarkdownImagePreprocessor` 同层的纯函数里处理，**跳过代码围栏内部**（避免把 shell 代码里的 `- [~]` 改掉）；渲染成 accent 色进行中标记；整条复制用原始字符串自然保留 `- [~]`（若将来做富文本复制需单独序列化，本期保持复制原文 Markdown）。
  3. 纯文本围栏：语言为 `nil`、空、`text`、`plaintext`、`plain`、`markdown`（或 `md`）时直接走无高亮等宽文本，不进 Highlightr；其余语言保持现有流式不高亮、落库高亮、8k 上限和 LRU 缓存不变。
- **测试与验收**：预处理纯函数单测（围栏内 `- [~]` 不动、正文 `- [~]` 生效、正文 `text` 围栏不染色）。性能在 iPhone 17 真机 Release 构建验证：100KB 用户气泡和 200KB 工具输出的展开响应均低于 500ms，连续滚动无超过 100ms 的主线程卡顿，并保留 Instruments 记录。

### 需求 9：统一图片查看器 + 圈点标注 + 引用回复（本地 + OC + Kimi）

- **现状差距**：本地图片不能点开全屏（`ChatTranscript`）；远程 `RemoteImagePreview`（`RemoteTranscriptView.swift:511-539`）不支持缩放与左右翻页（Kimi 历史图片经 `RemoteImageRef` 懒加载拿到字节后也应进同一个查看器）；附件编辑只有 Mantis 裁剪（`ImageAttachmentEditorFlowView`）不能画圈；无 Quote。
- **实现方案**：
  1. `ImageViewerSheet`（共享）：接收 `[ImageViewerItem]`（可直接持 `UIImage` 或异步加载闭包，兼容 Kimi `session_media` 懒加载）+ 初始 index。用 `UIViewRepresentable` 包 `UIScrollView`（原生 pinch/double-tap/pan 最稳）承载 `UIImageView`，外层 `TabView(.page)` 或自定义横向容器翻页（缩放 >1x 时禁用横向翻页手势），支持下拉关闭（仅 1x 时）、保存相册、分享。本地 `ChatTranscript` 图片、远程 `message.images`、Markdown 已加载内联图片都接它。
  2. 标注：用 `PencilKit` `PKCanvasView`（`UIViewRepresentable` ≤100 行）叠图，系统画笔/撤销重做；保存时把 drawing 合成到原图像素尺寸画布导出**新** `UIImage`（原图 Data 不变），经压缩后走现有附件添加流程（不自动发送），遵守 `ImageLoader.maxImages` 上限。
  3. Quote：本地 `ChatTranscript` 与远程 `RemoteTranscriptView` 的用户/助手消息长按菜单统一加「引用」（消息级引用稳定，不依赖跨 MarkdownUI 块选择）：逐行加 `> ` 生成 blockquote，追加到草稿末尾（已有草稿先补换行，不覆盖不发送）。
- **测试与验收**：标注导出图像非空且原图字节未变单测；Quote 格式化纯函数单测；模拟器验证缩放与翻页手势协调、Kimi 懒加载大图点开有占位加载态。

### 需求 10：输入时内联 `@` / `/` 自动补全（OC 与 Kimi 双端完整做）

- **现状差距**：只有 `+` 菜单里「提及文件」顶层前 30 个非目录项；输入 `@` 无内联候选。Kimi `commands` 返回 `[]`（斜杠菜单对 Kimi 隐藏），但 KAP 有 `fs:search` 和 `/skills`：
  - OC 文件/目录：`RemoteClient` 已支持 `/api/fs/find`（`supportsFileFind = true`），需确认 store 层 `findFiles` 是否写死了 `query: ""` 并改成透传搜索词；OC 命令走已有 `store.commands`（`/api/command`）。
  - Kimi 文件/目录：新增 `KimiClient` 方法调 `POST /api/v1/workspace/fs:search`，body `{workspace: <解析出的 workspace root>, query, limit: 50, follow_gitignore: true, exclude_globs: [".git", ".git/**"]}`，返回 `items` 含 `kind`（directory/file，命中目录也返回——正好实现上游 Android #200「@ 建议文件夹」），结果按现有 `KimiClient.listDirectory` 同样的规则把相对 `path` 归一成绝对路径（先读 `fs:search` 返回 `path` 是 workspace 相对还是绝对，写纯函数处理两种输入并单测）。门控：`meta.capabilities.fs_query`（schema 中必需 true，老版本若 404 则降级为仅当前目录列表过滤）。`workspace` 参数解析沿用现有 `listDirectory` 的 root/最长前缀 owning workspace 规则。
  - Kimi `/` 补全（对应上游 slash 菜单）：拉 `GET /api/v1/sessions/{id}/skills`（新会话或已有 sessionID 时），把每个 skill 映射成候选（名称 + 描述）。选中后的行为要区分「补全文本」与「执行技能」：点击候选只把技能引用写进输入框（例如 `/<skill-name> ` 文本——**需先实测 Kimi Code prompt 文本是否原生解析 `/skill` 触发**，若不解析则改为在该技能候选行右侧放一个明确的「激活」小按钮，点击才调 `POST .../skills/{name}:activate`，或者选中后在草稿上方出现一个可点的「技能：xxx（点此激活）」chip）。**原则：补全选中本身绝不偷偷发送 prompt，明确点「激活」才走 `:activate`。**
- **通用实现**：
  1. 纯函数 `ComposerMentionParser`（≤200 行）：输入 `text` 与 `selection`（UTF-16 `NSRange`），返回 `Trigger`（kind：file / command，query，replaceRange）。`@` 在光标前非空白片段触发；`/` 只在「整个草稿以 `/` 开头且尚未输入空格」时触发命令补全（避免把文件路径 `/usr/...` 误判成命令）。光标移出 token 返回 nil。
  2. 数据层防抖 150ms（新输入取消旧 `Task`），键盘上方弹候选列表，文件和目录用不同 SF Symbol（`folder` vs `doc`），命令/技能显示描述。
  3. 选中替换 `replaceRange` 为 `@相对路径 `（目录同样带尾空格）并保持 `UITextView` 光标在其后、键盘不收起；两端选中文件 token 后，最终发送时除了文本里的 `@path` 引用外，还要走需求 18 的正式 `files` content 块（Kimi）/ OC 文件引用编码，不能只在文本里拼 `Attached file:` 字符串了事。
  4. **结构化引用与持久化**：草稿同时保存文本 token 与 `RemoteFileReference` 的明确关联，不允许发送时仅靠字符串反推附件。引用随草稿和 outbox 持久化；用户编辑导致 token 与引用无法对应时，该 token 退化为普通文本且不发送文件块。重名文件、路径含空格、草稿重启恢复和 outbox 重试必须保持引用一致，body 变化遵守需求 1 的新 ID 规则。
- **测试与验收**：解析器单测覆盖中文、emoji 代理对 `NSRange`、光标在中间、`@a/b` 路径、非行首 `/` 不触发；Kimi `fs:search` mock `URLSession` 断言 body 带 `follow_gitignore: true` 与正确 `workspace`、结果含目录；skills 候选不自动发送、点「激活」才请求 `:activate`。另覆盖重名与空格路径、token 删除/替换后引用失效、草稿与 outbox 重启恢复，以及编辑附件后生成新 `messageID`。

### 需求 11：后台工作统一胶囊 + Code Mode 行（OC 轮询；Kimi 用 WS 实时缓存）

- **现状差距**：`RemoteShellsView`（`RemoteFilesView.swift:4-104`）藏在「电脑控制」里且不轮询；subagent 胶囊 `RemoteSubagentBarView` 独立。但 Kimi 的 `runningShells` / `shellOutput` / `stopShell` / `runningJobs` / `cancelJob`（`KimiClient+Files.swift`）**已经全部接到 `KimiLive` 的 WS `task.list` / `task.output` / `task.stop` 实时缓存上**——Kimi 的任务状态是 WebSocket 实时推送的，根本不需要轮询！`RemoteAPI` 接口两端签名一致，统一胶囊可以直接调这些接口。
- **实现方案**：
  1. 合并胶囊：composer 上方把子代理胶囊与 Shell/Job 合并成一个「后台工作」胶囊：
     - OC：计数 = 活跃/等待子代理（`RemoteSubagentPresenter`）+ 运行中 shells + 运行中 jobs。子代理计数显示与刷新沿用现有（OC shells/jobs 在胶囊可见且会话打开时低频轮询，比如 5s，点开后 sheet 打开期间 2–3s 轮询；无活跃 shell/job 时可只维持已有 subagent 刷新机制，不额外空跑网络）。
     - Kimi：计数 = 运行中 shells（`KimiLive` task kind `shell` & running）+ 运行中后台 jobs（其余 kind）；**不显示子会话下钻入口**（遵守 backlog），数据来源走 WS 实时缓存——由于 `KimiLive` 收到 `task` 帧会更新内部状态，胶囊/sheet 需要能被通知刷新：把 `KimiLive` 的 task 版本号或 `RemoteEvent` 已有的 `.tasks`/`.context` 更新接入 store 的 `@Published` 触发重算（`RemoteEvent` 已有 tasks 事件处理链路，复用之），无需定时器轮询。
  2. 统一 sheet：三段（子代理仅 OC / Shell / 后台任务）。Shell 行显示命令、运行状态、输出摘要（无输出且运行中显示「等待输出…」，上游 Android #238），点击看输出（OC 拉 `/output` 并在 sheet 打开时随轮询刷新；Kimi 直接读 `shellOutput` 的 WS 缓冲），提供停止按钮；Job 行显示 kind/status 和取消按钮。关闭 sheet 或切后台立即停掉 OC 轮询 `Task`。
  3. Code Mode `execute` 行：`RemoteActivitySummary.kind`（`RemoteModels.swift:703` 附近）给 `execute` 增加专属 kind；先用只读方式查上游 `opencode-mobile` 中 execute 行解析代码确认内层调用字段结构，再写纯函数解析器输出 `[ScriptCallSummary]`（内部工具名、命令/文件摘要、重复合并 `×N`、失败标红）。OC 完整支持；Kimi 若工具调用本身有内嵌脚本/多调用字段（KAP `tool_call` 的 `input`/`display`/`fields`）则按同规则解析，结构不符时安全回退普通工具行，不硬解析失败。
- **测试与验收**：execute 解析纯函数单测（合并计数、失败标红、缺字段回退）；OC sheet 关闭后轮询计数不再增长；Kimi 侧 Fake `KimiLive`/帧回放触发 task 更新后胶囊计数即时变化且未启动定时器轮询。

### 需求 12：Session Media 会话媒体聚合 + OG 链接预览（两端通用）

- **现状差距**：`RemoteTurnDocumentsView` 只展示最新一轮变更文件卡，且 Kimi 因无 `/diff` 缓存只能依赖工具 `changedFiles`；链接卡只显示首个 URL 的 host（`RemoteTranscriptView.swift:280-299`）。上游 Session Media（11-17）聚合全会话图片/视频/文件/链接。
- **实现方案**：
  1. Session Media 客户端聚合（两端通用，无需 OC 专属新接口）：
     - 数据源：当前会话已加载 `messages`（两端用户图片附件——Kimi 的 `RemoteImageRef` 懒加载缩略图也可入网格；两端文本中的图片/文件链接与 URL）+ OC 的 diff `changedFiles` + **Kimi 的 `GET .../file-history/changes`（和 `/content` 读快照）**（在 `KimiClient` 新增只读方法，门控 404 降级为仅用工具 `changedFiles`）。
     - 聚合纯函数去重（同一文件路径或规范化 URL 只保留最新一张卡），分为「媒体（图片/视频）」「文件」「链接」三个分段。入口放会话 `...` 菜单「媒体与文件」。
     - 图片点开复用需求 9 的 `ImageViewerSheet` 左右滑；文件复用 `PreviewTempStore` + QuickLook/文本预览；链接复用需求 12.2 的预览卡；未加载更早历史时提供「加载更早消息补全」手动按钮（走 `messagesPage` 分页）。
  2. OG 链接预览（两端助手回复都可用，本地聊天同样受益）：
     - 新建 `LinkPreviewFetcher`（actor + 内存/磁盘缓存），**安全校验必做**：仅 `http`/`https`；拦截 `localhost`、`.local`、环回 `127/8` 与 `::1`、私网 `10/8`、`172.16/12`、`192.168/16`、`fc00::/7`、链路本地 `169.254/16`、未指定地址及其他非公网地址——**私网/内网链接不自动抓取**（仍显示可点击 host 卡，避免探测内网服务和隐私泄露）。重定向最多 3 次，每次 DNS 解析和每次跳转后都校验全部解析结果；实现必须保证实际连接使用的 IP 与通过校验的 IP 一致，防止校验后再次解析造成 DNS rebinding。若所选网络栈无法提供该保证，本期暂缓自动 OG 抓取，只保留 host 卡。
     - 限制：超时 5s、最多读前 512KB 响应体、只解析 `<head>` meta（`og:title`/`og:description`/`og:site_name`/`og:image`/`title`/favicon，不引新依赖），对 X/Twitter 链接合并 `x.com`/`twitter.com` 别名并剥离 `s`/`t` 参数去重（上游 12-18）。
     - 只在流式结束后对每条回复前 3 个外链异步抓取，失败静默回退现有 host 卡；缩略图遵循现有 `TapToLoadImageProvider` 点击加载思路或受控缓存加载。
- **测试与验收**：聚合去重单测（含 Kimi `file-history` DTO 映射与 404 降级）；OG 校验单测覆盖私网/环回/302 跳内网、公网域名解析到私网、校验后 DNS 结果变化、IPv4-mapped IPv6（均断言未发起底层连接），并验证实际连接 IP 与校验结果绑定；另覆盖 meta 属性乱序/单双引号/entity 解析。模拟器验证两端会话媒体页都能打开查看；若无法绑定连接 IP，则验收降级 host 卡且不发起 OG 请求。

### 需求 18（P1，Kimi 专项）：原生文件/视频上传与 `file_id`/`path` content 块补齐

> 编号定为 18 是为了不打乱前面 1–17 的引用，但优先级属于 **P1**，排在 P1 小节末尾。

- **为什么必须做**：Kimi 当前 `supportsFileUpload` 被 OC 的 `paths.tmp` 卡死；`KimiClient.prompt` 忽略 `files`，`RemoteFileTreeView` 的「选择」又只往草稿插 `@path` 文本，并不产生 `files` 参数。KAP 已有上传与 `file`/`video` content schema，需把模型、UI 选择和发送一起接通。
- **实现方案**：
  1. **capabilities 门控**：`KimiMeta` 解码 `capabilities` 为全 Optional 字段的小 DTO（兼容现有只有 `{"websocket":true}` 的响应），`RemoteServerInfo` 增加 Optional `capabilities` 内存值；`supportsFileUpload` 对 OC 仍看 `paths.tmp`，对 Kimi 看 `file_upload == true` 且本会话未被明确的 `endpointUnavailable` 标记上传不支持。不要在 `meta` 整体验证里强制 `file_upload` 存在。
  2. **上传与引用模型**：
     - `RemoteFileReference` 新增 Optional `fileID: String?` 与 `byteCount: Int?`，`id` 改为 `fileID ?? path`；全部 Optional 默认值保证旧缓存 `decodeIfPresent` 兼容。
     - `RemoteAPI` 新增默认抛不支持的 `uploadPromptAttachment(server:sourceURL:name:mime:) -> RemoteUploadedFile`，返回 struct 含 `fileID, size, name, mime`（不能只用 String 返回 ID，因为 `file_id` 块强制要 `size`）。Kimi 实现 `POST /api/v1/files` multipart 字段 `file`，`Content-Type` 使用带 boundary 的 multipart（修改 HTTP 层不得强制覆盖为 `application/json`），从信封 `data.id` 读文件 ID，并解析 `size/name/media_type`。
     - store 与 `RemoteFileAttachment` 的上传流程改为传递完整 `RemoteFileReference`（`byteCount` 必须取自上传响应的 `RemoteUploadedFile.size`），OC 分支仍产原 tmp path 引用；Kimi 上传后引用 `path` 只作展示兜底，不冒充服务端路径。
  3. **content builder（纯函数）**：
     - `images` 保持 base64 `image`；Kimi 不再拼接 `RemoteFileReference.modelText` / `Attached file:` 重复行，OC 原编码不变。
     - `fileID != nil` 且为普通文件：编码 `{"type":"file","file_id":...,"name":...,"media_type":...,"size":...}`，**不得同时带 `path`**；`byteCount` 缺失时不发送缺 `size` 的请求，outbox 标 `.attachmentExpired` 并以「附件信息不完整，请重新选择」停止自动重试。
     - `fileID != nil` 且 `mime` 为 `video/*`：统一编码原生 `{"type":"video","source":{"kind":"file","file_id":...},"name":...}`，不在本地猜测模型视频能力，也不退化为 `file` 或图片；模型不支持由服务端错误返回。若提供服务端 `path` 的视频引用，也可用 `source:{kind:"path",path:...}`，但手机上传优先 `file_id`。
     - `fileID == nil` 的电脑服务端文件：编码 `{"type":"file","path":绝对路径,"name":...,"media_type":...}`，不触发 `/files` 上传。修正并用单测验证 `KimiClient.listDirectory` 的 path 归一化（相对返回路径与已带目录前缀返回值都不能拼错目录），发送前断言路径为绝对路径。
  4. **电脑文件选择与历史展示接通**：
     - 对 Kimi，文件树选中项除可保留文本提及外，必须形成明确 `RemoteFileReference` 供 `files` 参数使用（与纯文字 `@` 提及区分，可单独维护已选服务端引用列表并提供移除）；OC 原选择行为不变。
     - `KimiMapping.userMessage` 把 `promptIDs` 和可识别的非图片附件映射到 `RemoteMessage`（用于对账与卡片显示）；合并刷新时避免丢失本地乐观消息的文件 chips。
     - `fileID` 卡片只保证名称/图标正常展示，**不再拿展示用 `path` 去会话目录读取**；本批不接 `/api/v1/files/{id}` 下载，因此 `fileID` 卡片不提供基于服务端路径的打开动作（path 引用仍可原路径预览）。
  5. **错误、过期与清理**：`41301`（含 HTTP 200 信封）或 HTTP 413 显示文件过大及 relay 限制提示；只有明确的 `endpointUnavailable` 才隐藏上传按钮并做会话内负缓存，relay 设备离线 404 不得隐藏，手机本地文件**不做隐式降级或丢附件**（服务端 `path` 引用只对明确选中的电脑文件可用）。prompt 含 `file_id` 时，收到 `41003` 或 `40407`（兼容 HTTP 非 200 与 HTTP 200 信封，以 `code` 为准）标 `.attachmentExpired`，按需求 1 保留原项、用户重新选择附件后生成新 ID；不能把所有 `40407` 都误判成会话不存在。上传默认不写 `expires_in_sec`，UI 不承诺固定过期时长。上传后未发送的孤立服务端 `file_id` 清理 `DELETE /files/{id}` 留作可选增强，本期非必做。
- **测试与验收**：mock `URLSession` 断言 multipart 字段名 `file`、Content-Type 为带 boundary 的 multipart、响应从 `data.id` 读取且 `byteCount == data.size`；`file_id` 普通块含 `name/media_type/size` 且无 `path`，视频为原生 `video` 块，`path` 块不触发 `/files` 上传，文本不重复 `Attached file:`；`file_upload=true` 显示按钮，部分 capabilities JSON 不影响 `info`，手机文件在上传不支持时不被静默丢弃，relay 离线 404 不隐藏上传按钮。仅 prompt 提交含 fileID 且自身返回 `41003/40407` 时保留原 outbox 并标附件过期；不含 fileID 的 prompt 返回 40407、或对账接口返回 40407 时都不得标附件过期，缺 `byteCount` 不得进入下次自动 flush。文件树选择产生 `path` 引用且路径绝对正确，刷新后 chips 不消失，`fileID` 卡片不触发按展示路径读文件。OC 上传、过期策略与编码回归测试同步更新并通过。

---

## 4. P2：体验增强与后续批次（双端按需挑选）

### 需求 13：模型选择器升级（OC + Kimi + 本地）
- **上游参考**：New Model Picker（11-07，行内直接切 thinking level、Favorites 收藏置顶、底部搜索）；默认/上次模型两次修正（11-08 默认模型 + 上次思考等级，11-20 未设默认时用上次手选模型）。
- **Feral 现状**：`ModelPickerPanel` 只有底部一行 `Picker(.menu)` 给当前选中模型切 effort；无收藏；远程只有 `feral.remote.lastModel.<serverID>`。Kimi `switchModel` 写死只发 `agent_config.model`（注释称无思考档），但 KAP schema 中 `/models` 有 **`support_efforts`** 且 `agent_config` 支持 **`thinking`**（还有 `permission_mode` 等），并带 `profile_revision` 防 WS/HTTP 乱序覆盖。
- **实现要点**：
  - 收藏模型按 `serverID + modelID` 存 `UserDefaults`，列表排序「收藏 > 最近使用 > 其余」，滑动或长按切收藏；每行 `trailing` 放紧凑 level 菜单，点 level 直接选「该模型 + 该 level」关闭面板。
  - **Kimi thinking 支持**：`KimiMapping.model` 映射 `support_efforts` 到 `RemoteModelInfo.variants`（先核对字段实际返回），`KimiClient.switchModel` 把 `variant` 编码进 `agent_config.thinking`；加 `profile_revision` 或最新 `agent` 帧状态对齐（若本地 variant 与服务端 `thinking` 不一致，以服务端最新 revision 为准刷新 UI）。对不支持 `support_efforts` 的老版本 Kimi Code 保持隐藏 level 菜单（现状不变）。
  - 设置加可选「默认模型」；不设置时保持现有 `lastModel` 回退行为，老用户无感。OC 运行中切模型限制按现状保留或按上游松开（上游允许在运行会话里切并打分隔线，可二期）。
- **测试与验收**：收藏/最近使用排序与按 server 隔离单测；Kimi mock `URLSession` 验证 `thinking` 编码、旧版本无 `support_efforts` 时隐藏档位，以及 `profile_revision` 乱序响应不会覆盖较新状态；本地与远程分别验证默认模型和上次模型回退。

### 需求 14：语音听写增强：slide-to-lock 免按录音、原声附件探测（音频部分先做 spike）
- **slide-to-lock（免按录音）**：上游手势是按住说话、上滑锁定、左滑取消（10-08）。Feral 现在**上滑是取消**（`VoiceRecordingRules` / `HoldToTalkModifier`），不能直接翻转手势坑老用户。默认采用「按住说话时录音面板出现『免按锁定』按钮（或向右滑锁定）」，锁定后松手继续录，面板给「取消 / 转写编辑 / 发送」三个明确按钮；状态机逻辑放 `VoiceRecordingRules` 纯函数并补全单测。本地、OC、Kimi 共用一套控制器自动同时受益。
- **原声附件（Send Voice as Audio）**：
  - 上游 PR #165（12-12）把录音原声发给支持 audio 输入的模型听语气停顿，「Stop」则只给转写文字。
  - Feral 现状：`AttachmentKind` 只有 `image`/`textFile`；WAV 16k 单声道 120s 约 3.8MB，转写后即删（`VoiceInputController`）。OC `RemoteClient.prompt` 的 `files` 目前只装图片 data URI；KAP prompt content 已核准有 `text`/`image`/`video`/`file`（`file` 支持 `file_id` 与 `media_type`），**未发现独立 `audio` 内容块 schema**。
  - 实现路径（先做技术验证 spike 再立项完整 UI）：
    1. 本地多模态模型请求层确认支持音频 content part（`input_audio` 等）的模型名单。
    2. OC 侧核对上游 PR #165 把音频放在哪个字段（`files` data URI `audio/...` 还是专门 part），用只读上游代码核实后实现。
    3. Kimi 侧通过 `POST /api/v1/files` 上传 m4a 后以 `{type:"file", file_id, media_type:"audio/mp4"}` 试发，实测服务端/模型是否把音频转成音频输入而非当二进制文件拒绝；若 KAP 不接受音频输入，Kimi 明确只保留 ASR 转文字路径并在 UI 文案中不承诺「听语气」，**不盲目塞未知 `type:"audio"` 撞 40001**。
    4. 录音格式用 `AVAssetExportSession` 转 AAC/m4a 控制体积；保留录音临时文件直到发送成功（失败进 outbox 供重试），成功后清理。
  - **Spike 退出条件**：本地、OC、Kimi 分别记录可接受的 wire 编码、支持模型和一次受控端到端验证结果；协议或模型链路不支持的端明确排除。只有至少一个目标端通过验证后，才立项原声附件 UI；slide-to-lock 可独立交付，不被音频 spike 阻塞。
- **测试与验收**：slide-to-lock 覆盖手势状态机、取消/转写编辑/发送及本地与两端远程共用路径；音频 spike 只提交协议证据与结论，不把 mock 成功写成模型已支持。

### 需求 15：会话列表效率（本地 + OC + Kimi；跨电脑列表仅远程）
- **本地 Hide**（上游 11-09）：本机 `hiddenSessionIDs` 按 `serverID` 隔离存 `UserDefaults`（不动服务端 Archive），列表隐藏但搜索仍能找到，长按菜单可「取消隐藏」（或撤销条）。OC 与 Kimi 通用（Hide 不依赖后端）。拖拽置顶修正 `touch(_:)` 排序忽略 pin 权重的小不一致。
- **拖拽置顶**（上游 10-18）：长按拖入 Pinned 区固定位置、拖回取消；两端通用本地状态。
- **Starter prompts**：空会话不显示干巴巴的「等待输出…」，改为项目名 + 3 个可点建议卡（如「总结这个仓库的结构」「跑一下测试看看失败项」「检查未提交改动」）。**点击只把提示词填进草稿并聚焦键盘，绝不自动发送**；本地与两端远程通用。
- **多电脑会话入口**：复用 `RemoteComputerStatusStore` 已抓取的 `sessions`/`runningSessions` 加可选折叠区「其他电脑」，点击切换 `ComputerHomeModel` 活跃 store 后打开对应会话（不打破单 server store 假设）。OC 与 Kimi 设备混排都支持。
- **Kimi 批量操作加分项**：KAP 支持 `POST /api/v1/sessions:archive` 和 `:restore` body `{ids:[...]}`（返回 `data.results` 和 `data.failed`）——如果 Feral 做多选归档/恢复，Kimi 可直接走批量端点，OC 逐个 PATCH（失败项保留并提示）。
- **测试与验收**：Hide/搜索找回/取消隐藏按 server 隔离；拖拽排序同时遵守 pin 权重；Starter 点击只追加草稿且不覆盖、不发送；跨电脑打开会话后活跃 store 与会话归属一致。Kimi 批量归档/恢复覆盖部分失败，失败项保持原状态并提示。

> 原需求 16（外接键盘快捷键 + Return 行为开关）已于 2026-12-22 确认不做并移出需求表，编号 16 保留空缺不重排。

### 需求 17：视频选择、首帧时长磁贴与本体发送（OC + Kimi；OC 编码先做 spike）
- **上游教训**：PR #179（不要发成静态帧，要发视频本体）、PR #180 / Android #236（显示首帧缩略图 + 时长磁贴而非通用文件卡）。
- **Feral 现状**：`PhotoAttachmentPicker` 只 `matching: .images`；视频变成通用 `doc.text` 图标；OC `RemoteClient.prompt` 的 `files` body 只放图片 data URI；Kimi `prompt` 忽略 `files` 且只拼图片块。
- **实现要点**：
  - PhotosPicker 改支持视频；`PHAsset` / `AVURLAsset` 生成首帧缩略图与时长角标（如 `0:12`）；`loadTransferable` 拿**原始视频文件**拷贝临时目录（不是 UIImage 截帧），QuickLook 支持点击预览播放视频。
  - **OC 发送（spike）**：核对 OpenCode prompt 对视频文件的编码（`files` URI 支持哪些 mime / 上游 PR #165 或附件编码方式，或先上传到服务端路径后以 file 引用 + `metadata.attachments`），确保发的是视频文件而非只写个文件名。退出条件是确认 wire schema、大小/MIME 限制和一次受控端到端结果；确认前只实现选择、缩略图与预览，不进入 OC 发送 UI。
  - **Kimi 发送**：直接复用需求 18 做好的 `/api/v1/files` 上传 → `{type:"video", source:{kind:"file", file_id}, name}` 原生 `video` 内容块（`videoContentSchema` 已核准存在，`source` 同 `imageSourceSchema` 也支持 base64 小视频）；模型不支持视频输入时按服务端错误原样提示，不退化成静态图片糊弄用户。
- **测试与验收**：视频选择后保留原始文件并正确生成首帧与时长；QuickLook 可播放。OC 在 spike 完成后补真实 wire 编码与服务端接收验证，Kimi 用 mock `URLSession` 断言原生 `video` 块；任一端不支持时都显示明确错误，不以静态帧代替视频发送。

---

## 5. 全局实施约束（后续每个批次都要遵守）

1. **最小侵入与复用**：复用 `ChatComposer`、`ModelPickerPanel`、`RemoteFileTreeView`、`CodeBlockCard`、`RemoteCache`、`PreviewTempStore` 与 `RemoteCapabilities` 能力门控；新增抽象解决当前真实重复或边界问题（Outbox 抽取、OG 抓取器、内联 token 解析纯函数），不提前造未来框架。
2. **按端交付与真实 wire 验收是硬指标**：按需求总表「端」列实现和测试，未列出的端只做现有行为回归，不要求新增同等能力；任何降级都需明确记录并经用户同意。测试替身要测到真实请求编码（用 mock `URLSession` / `URLProtocol` 或 Fake HTTP 层断言 Kimi HTTP body/方法/路径，不能只 mock `KimiClient` 上层方法后自说自话）。
3. **Kimi 能力门控与 Relay 兼容**：
   - `KimiClient` 启动 `info` 时解析并缓存 `meta.capabilities`（Optional 字段），功能开关先看 capability；只有传输层按需求 1 判定的 `endpointUnavailable` 才表示端点未实现或 relay 不放行；KAP 业务 404、relay `error` 对象与设备离线 404 都不触发路由降级或上传负缓存。
   - 新 HTTP 方法（尤其 `PUT`）和 multipart 上传上线前必须按第 6 节的授权与隔离要求，在官方 relay `code-rc.kimi.com` 真机链路做一次受控转发验证。
   - 错误处理以 KAP 信封 `code` 为准（保留业务 code 到 `RemoteError`/`KimiError` 供分支判断），不解析易变的中文/英文 message 文本做逻辑分支（OC 的 `"The folder is gone"` 是上游固定常量除外，但也需配合 HTTP/status 确认）。
4. **代码约束与文件拆分**：新代码函数 ≤40 行、新文件 ≤200 行、参数 ≤4 个（超了封装小 struct）、`if/else/switch` ≤3、嵌套 ≤2、无嵌套三元、early return 优先；新布尔用状态词（如 `collapsed`、`recordingLocked`），不强改周边既有 `isSending` 等造成无关 diff。改大文件（`RemoteMonitorStore.swift` 2120 行、`ChatComposer.swift` 734 行、`ChatStore.swift` 842 行）时把新增逻辑抽到邻近 extension 或新小组件文件。
5. **分层边界**：视图只装配渲染，解析/去重/防重/状态机规则下沉纯函数或 store/coordinator；网络统一走 `RemoteAPI` / `KimiClient` 封装，UI 不直接建 `URLRequest`。
6. **数据安全**：
   - outbox、缓存、草稿原子写；重启后持久层自洽、内存态可重建。
   - 非幂等请求禁止盲目自动重试（OC `/move`、`:undo`）。OC prompt 在固定 message ID 与 body 下依赖上游已核实的 first-admission 去重并做有界对账重试；Kimi `PUT`/POST 只在原 submissionMode 与原 contentData 下使用持久化预算有限重试；除首次请求前按会话能力选定路由或第一次 PUT 即 `endpointUnavailable` 的一次性降级外，不跨路由切换。附件过期或任何 body 变化都必须经用户确认后使用新 `messageID`。
   - 草稿保护：引用 / Revert / Starter / 分叉恢复文字一律进草稿不自动发送、不覆盖已有草稿。跨会话恢复（如 Kimi 目录丢失新建会话）只在用户明确点按钮后发生并给出说明。
   - 外部输入入界校验：OG URL 与重定向防 SSRF、HTML 长度上限、文件路径标准化与越界拦截（对齐 `RemoteGitignore` 和 KAP `fs` 规则）。
7. **文案与可访问性**：沿用简体中文硬编码文案，图标按钮补中文无障碍 label（如「正在停止」）；收起/展开不破坏 VoiceOver；危险操作（Kimi `:undo` 移除轮次）必须保留清晰后果确认。
8. **工程生成与测试**：
   - 新增/删除 Swift 文件后跑 `make generate`（或 `xcodegen generate`），`Feral.xcodeproj` 不入库。
   - 单测用 Swift Testing（`@Suite`/`@Test`/`#expect`），测试替身沿用项目手写 Fake + `URLProtocol` 拦截 `KimiClient` HTTP，不引第三方 Mock 框架；测公开接口行为。
   - 验证用裸 `xcodebuild test ... -only-testing:FeralTests/<Suite>`（**不要只看 `make test` 退出码**，其管道有 `|| true`）；UI 手势/布局改动在 `iPhone 17` 模拟器实际跑场景验证；涉及 relay 的新请求有条件时真机连 Kimi Code 设备实测。
9. **提交与落地节奏**：第一批按**共享错误封装 → 需求 3 → 需求 2 → 需求 1 → 需求 4 → 需求 18**推进；需求 5 与未列入第一批的 P1/P2 后续按需。每个前置/功能项独立 commit、独立测试通过后 push 到 `master`（遵循 `git-commit` skill 与全局 §5，多逻辑不混一个 commit）。

---

## 6. 推荐第一批最小落地包（按各项端范围交付，已确认包含需求 18）

第一批为 **1 个共享错误封装前置 commit + 5 项功能**，按各项「端」列范围交付并通过测试。固定顺序：**共享错误封装 → 需求 3 → 需求 2 → 需求 1 → 需求 4 → 需求 18**；需求 2 覆盖本地、OC、Kimi，需求 18 以 Kimi 为实现目标、OC 验证回归：

0. **开工前先做两个受控 relay 写入验证**：
   - 该验证会创建测试 prompt 和上传测试文件，不属于只读操作。只能在专用测试会话与隔离工作区执行，使用固定无害提示词、固定 `prompt_id` 和小型测试文件，记录创建的服务端资源；未经明确授权不发起真机请求。
   - 在满足上述条件的真机 Kimi Code 设备上通过官方 relay `code-rc.kimi.com` 实测：
     - `PUT /api/v1/sessions/{id}/prompts/{prompt_id}` 是否被官方代理放行（决定需求 1 走原生 `PUT` 还是回退路径）。
     - `POST /api/v1/files`（`multipart/form-data`）是否被官方代理放行上传（决定需求 18 本地上传分支；电脑本地 `path` content 块分支不受 multipart 上传影响，始终可交付）。
   - 若手上暂时没有在线 Kimi 真机或未取得写入授权，先按接口契约 + mock 测试实现完整代码与自动降级，并在提交说明/最终汇报中把「relay 真机实测」标为**待验证项**，绝不写成已验证通过。
1. **共享错误封装（独立前置 commit）**：`RemoteError.code/urlErrorCode/endpointUnavailable`；`KimiError.map` 透传 KAP 业务码并区分路由端点缺失与 relay 离线；`KimiClient.send` 用轻量 `{code}` 解码识别 HTTP 200 非零业务码（含 data:null/缺 data），不依赖完整 payload。此 commit 只交付共享错误基础设施及测试，不含 Outbox、诊断或卡片功能。
2. **权限卡 Deny 反馈输入框 + Stop 防连点 + 请求卡本地折叠**（需求 3 全部）：
   - OC 发 `message`、Kimi 发 `feedback`；失效码先移除已知失效卡，再统一提示并刷新。
   - 折叠保留 `answers/otherKeys` 与 Deny 草稿，绝不触发服务端取消；Stop 在 HTTP 受理后启动 20s 终态等待，超时与迟到回调不跨会话提示。
3. **语音听写切会话防串发 + 录音屏幕常亮**（需求 2 全部）：
   - 本地与远程分别接宿主，远程按显式 sessionID 发送；取消、归属兜底和常亮生命周期分别验收。
4. **Outbox 互斥、单条重试与双端防重**（需求 1 全部）：
   - 持久化快照、重试预算与 nextRetryAt；耗尽/不可重试后不再被 connect 自动激活；旧 Kimi JSON 安全迁移。
   - OC 解析回执并做 `serverHas` + 同 ID 有界重试；Kimi 固定 submissionMode/contentData，只对账后按原路由重试，严格限制一次性 PUT→POST 降级。
5. **断连横幅延迟抗闪烁 + 分端诊断可读性**（需求 4）：
   - `Phase?` 投影驱动列表与详情，401 与 OAuth 关闭页恢复链路完整；诊断复用当前 store 的 API/live，RTT 按地址统计，meta 错误可编程识别。
6. **Kimi 原生文件/视频上传与 `file_id`/`path` content 块补齐**（需求 18 全部）：
   - capabilities Optional 解码，`RemoteFileReference` 增加 Optional `fileID/byteCount`，byteCount 来自上传 `data.size`；multipart 从 `data.id` 读取文件 ID。
   - `file_id` 块带齐 name/media_type/size，视频统一原生 `video`，服务端文件树选择形成绝对 `path` 引用；`fileID` 卡片不按展示路径读取。
   - 仅 prompt 含 fileID 且自身返回 `41003/40407` 时标附件过期，重新选择后生成新 ID；对账错误不误标，缺 byteCount 不自动重试。
