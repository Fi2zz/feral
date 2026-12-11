# 子代理 L1 与 Kimi 形态交接

- 日期：2026-12-05
- 状态：L1 单层子代理、`ask_user`、集群/招募卡片/子代理详情 Sheet 已完成并提交；L2 子代理实时事件流已完成。
- 当前 HEAD：`ca81eb1` + L2 工作区改动（提交后更新）。
- 工作区还有：`.gitignore` 加了 `opencode/`（未提交）；用户提供的参考截图目录已删除，不再保留。
- 下一步：真机验证 L2 的实时过程与单个停止；再决定是否做并行子代理。

## 当前已完成

### 依赖与数据

- `project.yml` 引入 `SwiftusAgent`（不是伞产品，避免带进 Yams / `SwiftusTasks.Task`）。
- `SubAgentRun` + `SubAgentSnapshotCodec`：子代理的任务、状态、简报、轮数、工具。
- `KimiChatMessage.subagentSnapshot`：把子代理记录 JSON 落到助手消息上；`subagentRuns` 解码。
- 老消息没有该字段时解码为空数组，不崩。

### 工具

- `WebSearchTool`：只读 `web_search`，复用 `SearchGateway`（Exa 优先、Parallel 兜底），60 秒超时。
- `AskUserTool`：主代理专用的 `ask_user`，参数 `question` + 可选 `options`。
- `AgentQuestion` / `AgentQuestionBroker`：把工具挂起，等 UI 回答；10 分钟超时；取消会抛 `AgentQuestionError.cancelled`。
- 子代理只拿到 `web_search`，不能继续 spawn，也不能反问用户。

### Agent 运行时

- `AgentRunner`：
  - 主工具表：`spawn_agent` + `ask_user`。
  - 子工具表：只 `web_search`。
  - 最多 3 个子代理；每个最多 4 轮；主循环最多 6 步。
  - 子代理 `spawn_agent` 调用里传 `max_rounds` 会被压回 1...4。
  - 给每次模型请求补 `x-opencode-session` 和 `ChatLlmConfig.requestOptions`（思考档位等）。
  - 每轮创建一个临时内存 `Session` 给 `AgentLoop`；**必须保留**，否则模型看不到本轮 user 消息（曾经出现过模型只回「你好，我是 GoGo」的 bug）。
  - `AgentTurn.steps` 里 `spawn_agent` 的结果转成 `SubAgentRun`。
- `FeralRuntime.runAgent` / `cancelAgent`；`RuntimeStore.runAgent` 做 MainActor → ContextTreeActor 桥接，并把 `AgentCancelled` 映射成 `CancellationError`。

### ChatStore

- `isAgentEnabled` 存 UserDefaults，默认关闭。
- `agentProgress`、`pendingAgentQuestion`。
- 打开子代理时跳过发送前的预搜索，搜索交给子代理的 `web_search`。
- 子代理模式没有逐字流式：先显示工作过程，最后一次性落最终回答。
- 停止 / 切后台会取消主循环、子代理和待回答的问题；后台中断后回到前台自动重发本轮。
- 两种自动降级：
  - 模型返回明确的 tools/function 不支持（400/422）→ 自动关子代理、提示、同轮改用普通对话。
  - 返回正文里含 `DSML` 原生工具标记 → 自动关子代理、提示、同轮改用普通对话。
- 最终回答和 `subagentSnapshot` 一起落库。

### UI

- 模型弹层：「子代理（实验）」开关 + 「最多 3 个子代理，会更耗 token」说明。
- 输入框上方：
  - 没有子代理时不显示任何集群条；主代理工作期间由聊天流里的提示承担。
  - 出现子代理后才显示「Agent 集群 | N 个助手正在运行」胶囊（这是用户明确要求的）。
- 聊天流：
  - 运行中显示「助手招募 | 已招募 N 个助手」卡片：模型给的名字/emoji 头像、任务、状态。
  - 完成后同形态卡片保留在助手消息里，可直接点。
- 子代理详情 Sheet：
  - 任务、状态、轮数、工具、最终简报。
  - 底部头像切换器，可在同一轮的子代理之间切换。
- 胶囊面板：主代理阶段 + 子代理状态 + 「停止全部」。
- `ask_user` 时输入条换成问题卡，有选项按钮和自由输入，支持取消。
- 旧的实时文字/折叠「工作过程」已移除，改为上面的卡片/胶囊。

### 文档与测试

- README 增加了子代理和 `ask_user` 说明。
- 单元测试 212 个全过；`make build` 成功；此前 `make test` 的 UI 测试也全过。
- 关键测试：
  - `SubAgentRunTests`：快照编解码。
  - `WebSearchToolTests`：结果格式、空结果。
  - `AgentRunnerTests`：spawn → 汇总；ask_user → 回答后继续；**断言模型请求里包含用户问题**。
  - `ChatStoreAgentTests`：开关持久化、DSML 检测、tools 不支持检测。
  - `AgentActivityTests`：活动状态机和胶囊标题。

## 已知限制

- 实时过程只在当前轮内存里；落库时保存紧凑轨迹（去掉回答行、每行截断 400 字），翻历史也能看到思考/搜索/工具行。
- 子代理是顺序执行的，不是并行。
- 单个停止只停当前子代理；主代理会收到「已停止」简报并继续汇总。全局停止会级联取消所有子代理。
- 取消是「停止等待」而不是强杀底层请求：迟到的模型/工具事件会按 generation 丢掉，不会污染下一轮。
- 子代理模式最终回答不逐字流式；跑完才出现。
- `web_search` 60 秒超时；其他工具/模型请求依赖底层超时。
- DeepSeek V4.1 Flash 在 OpenCode Go 上会吐原生 DSML；目前是自动关闭子代理并回退，不是修复网关解析。
- 新增 `subagentSnapshot` 需要 SwiftData 轻量迁移；测试库是新建的，真机老库还要再验一次。
- 后台不是真正持续生成：切后台会中断，回前台自动重发。

## L2 子代理实时事件流（已完成）

落地结果：

- 复制 `SpawnAgentTool` 为 `LocalSpawnAgentTool`，给子 `AgentLoop` 接入 `onEvent` / `onStream` 和工具中间件；`spawn_agent` 增加 `name` / `avatar` 参数，由模型决定子代理的名字与人设，名字也写进子代理 system prompt。
- 新增 `SubAgentLiveEvent` 与 `SubAgentLiveState`：思考、搜索/工具、回答按到达顺序成行；文本增量按 80ms 攒批。
- `AgentRunner` 改用 `LocalSpawnAgentTool`，通过 `onLive` 把事件送到 `ChatStore`；每个子代理有独立 `AgentCancel`，`cancelSubagent(id)` 只停一个，`cancelRun()` 级联全部。停止状态落为 `stopped`，UI 显示「已停止」。
- `ChatStore.liveSubagents` 是 `@Observable` 的 `[Int: SubAgentLiveState]`，详情 Sheet 直接读它，所以打开着也能实时刷新；每轮用 generation 隔离，取消后迟到的旧事件会被丢弃。
- 详情 Sheet 显示「思考 / 正在搜索网页 | 词 / 使用 N 个工具」，运行中提供「停止这个助手」；实时模式下整组子代理从实时状态重建，Sheet 打开后新招募的助手也会出现。
- 落库时把紧凑轨迹写进 `SubAgentRun.trace`（老快照没有该字段也能解码），历史详情同样能看过程。
- 停止是「停止等待」：按钮立即结束当前助手，已经发出的模型/搜索请求可能稍后返回；迟到事件会被丢弃。
- 测试：`SubAgentLiveTests` 覆盖状态映射；`AgentRunnerTests` 覆盖实时事件、单个停止、全局级联。

目标：详情页能显示子代理自己的实时过程，接近参考图：

```text
思考已完成
正在搜索网页 | 通义灵码 官网 2025...
使用 1 个工具
```

并支持单个子代理停止。

### 推荐方案

1. 复制 `SwiftusAgent/Sources/SwiftusAgent/SubAgent.swift` 里的 `SpawnAgentTool` 到 Feral（约 100 行），做成 `LocalSpawnAgentTool`。
2. 在 `LocalSpawnAgentTool` 里给子 `AgentLoop` 加：
   - `config.onEvent`：`agent.round` / `agent.finished`。
   - `config.onStream`：子代理正文/思考增量（如果详情页要逐字）。
   - 工具中间件：`web_search` 的 started / finished / 参数摘要。
3. 定义 `SubAgentLiveEvent`（建议和 `AgentProgressEvent` 分开）：
   - `started(id, task)`
   - `round(id, round)`
   - `toolStarted(id, name, detail)`
   - `toolFinished(id, name, ok)`
   - `text(id, delta, isReasoning)`
   - `finished(id, status, output)`
4. `AgentRunner` 改用 `LocalSpawnAgentTool`，把事件通过 `@Sendable` 回调送到 `ChatStore`。
5. `ChatStore` 用 `[Int: SubAgentLiveState]` 保存每个子代理的实时状态；最终仍用 `SubAgentRun` 落库。
6. 详情 Sheet 读实时状态，显示子代理自己的「思考 / 搜索 / 工具」行；底部头像切换器已经在了。
7. 单个停止：
   - `LocalSpawnAgentTool` 给每个子代理一个 `AgentCancel`。
   - 详情页「停止这个助手」调用对应 cancel；主代理会拿到该子代理的失败/取消简报并继续汇总。
8. 测试：
   - 脚本化子代理 provider 产生 round/tool/text 事件；
   - 详情页状态映射；
   - 单个停止；
   - 全局停止仍然级联。

### 备选

- 用子代理的 `Session` 事件日志 / `Telemetry` 反推过程：需要拿到子代理的 `Session`，而现成 `SpawnAgentTool` 不暴露；复制工具更直接。
- 不改 `SpawnAgentTool`，只用最终简报：就是现在 L1 的形态，无法满足详情页实时过程。

### 注意事项

- 不要把 `AgentRunner` 里的临时 `Session` 删掉；没有它 `AgentLoop` 看不到 user 输入。
- 子代理名字/头像由模型在 `spawn_agent` 的 `name` / `avatar` 参数里决定；没给时回退为「助手」/ 🤖。持久化记录按数组顺序，不要重排 `subagentRuns`。
- `AgentActivityItem.id` 是顺序索引，详情页的 `live-` id 和落库 `UUID` 是两套；切换器里注意不要混用。
- 子代理工具白名单仍然只能读；不要借 L2 加写文件/shell。
- DSML / tools 不支持的回退逻辑在 `ChatStore.receiveAgent`，改 spawn 工具时别绕开。

## 关键文件

- `Feral/Core/Runtime/AgentRunner.swift`：主/子工具表、限制、事件、Session。
- `Feral/Core/Runtime/LocalSpawnAgentTool.swift`：本地 `spawn_agent`，子代理实时事件与单独取消。
- `Feral/Core/Runtime/SubAgentLive.swift`：`SubAgentLiveEvent` / `SubAgentLiveState` / `SubAgentLiveStore`。
- `Feral/Core/Runtime/AgentQuestion.swift`：ask_user 桥。
- `Feral/Core/Runtime/AskUserTool.swift`：ask_user 工具。
- `Feral/Core/Search/WebSearchTool.swift`：只读搜索，60s 超时。
- `Feral/Core/Chat/SubAgentRun.swift`：快照。
- `Feral/Core/Models/ChatMessage.swift`：`subagentSnapshot`。
- `Feral/Features/Chat/ChatStore.swift`：开关、路由、事件、回退、落库。
- `Feral/Features/Chat/AgentActivityView.swift`：胶囊、集群条、招募卡、详情 Sheet、面板。
- `Feral/Features/Chat/AgentQuestionCard.swift`：问题卡。
- `Feral/Features/Chat/ChatView.swift`：集群条/胶囊/问题卡挂载。
- `Feral/Features/Chat/ChatTranscript.swift`：招募卡片、详情 Sheet、消息渲染。
- `Feral/Features/Chat/ModelPickerPanel.swift`：子代理开关。

## 验证命令

```bash
make build
xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests
make test   # 含 UI 测试，较慢
```

真机手测清单：

- 子代理开关关闭：普通对话不受影响。
- 打开：简单问题直接回答；复杂问题出现集群条 → 胶囊 → 招募卡。
- 点助手：详情 Sheet 能切换；完成后有简报。
- 停止：胶囊面板「停止全部」和输入框停止都能收尾。
- 切后台再回来：本轮能自动重发。
- 换 DeepSeek V4.1 Flash：若吐 DSML，应自动关开关并回退普通对话。
- 换不支持 tools 的模型：应自动关开关并回退。

## 提交

L1 相关提交（从旧到新）：

```text
dcf0055 docs: add subagent mode implementation plan
62b9d6f feat(chat): add subagent run snapshot model
63dea36 feat(search): add read-only web search tool for subagents
e9ffd55 feat(chat): add single-level subagent runner
0b7639c feat(chat): route chat turns through subagent mode
e6585f6 feat(chat): add subagent mode toggle and process view
beebbf5 feat(chat): cap subagent count and rounds
a21c74c fix(chat): keep subagent turns resumable after backgrounding
2d3e704 docs: describe experimental subagent mode
246ad97 fix(chat): fall back when the model rejects tools
0330982 feat(chat): let the main agent ask clarifying questions
9f81e55 docs: note ask_user in subagent mode
5baab31 fix(chat): fall back when a model returns raw DSML tool markup
090dc79 feat(chat): add subagent activity capsule and panel
9160082 fix(chat): give the agent loop its user turn
1779ad3 feat(chat): show completed subagents inline and cap search waits
9140091 feat(chat): style subagent team card and detail sheet
7310511 fix(chat): show the cluster capsule only after subagents appear
```

## 参考

- `opencode/opencode-mobile/ios/OpenCode/Session/AgentActivity/AgentActivitySource.swift`：子代理状态机参考。
- `opencode/opencode-mobile/ios/OpenCode/Session/BackgroundWorkPanel.swift`：胶囊/后台面板参考。
- `opencode/opencode-mobile/ios/OpenCodeTests/SubagentStackTests.swift`：嵌套子代理导航参考。
- `opencode/opencode-mobile/ios/docs/transcript.md`：子代理卡片/notice 约定。
