# Chat 工具与子代理统一设计

- 日期：2026-12-11
- 状态：待确认（Draft for approval）
- 范围：`Feral/Core/Runtime`、`Feral/Core/Chat`、`Feral/Features/Chat`、`Feral/Core/Models`
- 目标版本：Chat 0.2 的第一刀

## 1. 为什么做

现在的 Chat 有两条完全分开的路径：

- 普通对话：`ChatStore.receive` → `RuntimeStore.askStream` → `FeralRuntime.askStream`，只走
  `chatStream`，不传任何 tools。
- 子代理模式：`ChatStore.receiveAgent` → `RuntimeStore.runAgent` → `AgentRunner` →
  `AgentLoop`，主代理只有 `spawn_agent` / `ask_user`，子代理只有只读 `web_search`。

结果是：

- 子代理的 L1/L2 已经能跑（实时轨迹、单独停止、落库都有），但它像一个独立实验，
  普通 Chat 并不会“干活”。
- 普通 Chat 的搜索是发送前的一次性预搜索，模型不能自己决定再搜、不能抓某个链接、
  不能回看附件。
- 用户真正想要的是同一个 Chat：需要查就查，需要读附件就读，需要拆任务就派子代理，
  而不是先打开一个“子代理”开关再换一套行为。

本设计把两条路径合成一条：**Chat 默认还是普通对话；打开 Agent 模式后，主模型进入
`AgentLoop`，拿到一套只读工具，`spawn_agent` 只是其中一个工具。**

## 2. 目标与非目标

### 目标

1. 普通 Chat 在 Agent 模式下可以直接调用工具，不再只有子代理才能用工具。
2. 主对话和子代理共用一套 `ToolRegistry` 与工具实现；子代理不能嵌套，不能反问用户。
3. 工具调用在聊天流里可见，完成后随助手消息落库，翻历史还能看到。
4. 第一版只放只读、低风险工具：`web_search`、`fetch_url`、`list_files`、`read_file`、
   `ask_user`、`spawn_agent`。
5. 模型不支持 tools 或返回 DSML 时，回退到普通对话，不转圈、不丢这一轮。
6. 流式正文、思考、工具事件和停止行为保持现在的体验。

### 非目标

- 不做 write_file、shell、本地终端、远程电脑工具、MCP 工具。
- 不做多层子代理、并行子代理、后台执行。
- 不做工具审批 UI；第一版工具全部只读，没有需要审批的副作用。
- 不改 Computer 模式和远程 `RemoteClient`。
- 不引入新的第三方依赖。
- 不改 `spawn_agent` 的 3 个上限、4 轮上限、单层限制。

### 反目标

- 不能让普通对话在用户没打开 Agent 模式时偷偷传 tools。
- 不能让工具拿到当前会话以外的附件或任意文件路径。
- 不能把工具输出全文塞进上下文；必须有截断。
- 不能因为一个模型不支持 tools 就把所有模型的 Agent 模式永久关掉。

## 3. 约束

- iOS 26，Swift 6，`SWIFT_STRICT_CONCURRENCY: minimal`。
- `AgentLoop` / `ToolRegistry` / `Tool` 都在 `@ContextTreeActor` 上；UI 状态在
  `MainActor`，跨 actor 只能通过 `Sendable` 事件回传。
- `KimiChatMessage` 是 SwiftData 模型；新增字段必须是带默认值的轻量迁移。
- 现有 `SubAgentRun` / `SubAgentLiveStore` / 招募卡 / 详情 Sheet 不改形状，只复用。
- 现有 `isAgentEnabled` 的 UserDefaults key `feral.chat.subagent` 保留，避免用户设置丢失；
  只改界面文案和含义。
- 子代理工具白名单仍然只能读；这是第一版的安全边界。

## 4. 方案对比

### 方案 A：只扩展子代理工具

主 Chat 仍然纯对话，只把子代理从 `web_search` 扩成 `web_search` + `fetch_url` + 附件工具。

- 优点：改动最小，不影响普通对话。
- 缺点：用户还是要先打开“子代理”开关，普通 Chat 还是不会干活；和“chat 的 tools 接起来”不符。

### 方案 B：基础工具常开，子代理单独开关

普通对话始终带 `web_search` / `fetch_url` / 附件工具；`spawn_agent` 仍由现有开关控制。

- 优点：普通 Chat 立刻有工具；子代理保持实验性。
- 缺点：所有模型、所有对话都多一次工具 schema 和潜在工具调用；不支持 tools 的模型会频繁
  回退；用户没有“今天只想聊天”的开关；搜索与现有预搜索会重复。

### 方案 C：统一 Agent 模式（推荐，已选）

保留一个开关，含义从“子代理（实验）”升级为“Agent 模式（工具 + 子代理）”。

- 打开：主模型进 `AgentLoop`，拿到只读工具；`spawn_agent` 也在同一张表里。子代理拿到同一套
  只读工具的子集，不能继续 spawn。
- 关闭：完全保持现在的普通对话 + 预搜索。
- 优点：一套运行时、一套工具、一个用户开关；普通 Chat 和子代理不再是两套逻辑；后续加
  write/shell/远程工具只需往注册表里加。
- 缺点：Agent 模式仍然是“实验”开关，不是默认；第一版需要改 `ChatStore` 路由、工具事件、
  落库和 UI，工作量中等偏大。

**选择 C。** 原因是它直接消除两条路径的分叉，同时把风险收在一个用户可关闭的模式里。

## 5. 设计

### 5.1 用户看到的行为

模型弹层里的开关改成：

```text
Agent 模式（实验）
让模型自己搜网页、读网页、看附件；可再派最多 3 个子代理，更耗 token
```

- 关闭（默认）：和现在完全一样。发送前按需搜索，正文流式输出，不传 tools。
- 打开：
  - 跳过发送前的预搜索，搜索由模型通过 `web_search` 决定。
  - 主模型可以调用只读工具；工具调用在聊天流里逐行出现。
  - 如果模型调用 `spawn_agent`，出现现有的“助手招募”卡片和子代理详情。
  - 最终回答仍然流式输出；工具调用发生在回答之前或中间。
- 停止：和现在一样停整轮；子代理、工具调用、待回答的问题一起取消。
- 切后台：和现在一样中断，回前台自动重发。

### 5.2 工具清单

所有工具都在 `@ContextTreeActor` 上执行，参数用 `ParamSpec` 声明。

#### `web_search`

沿用现有 `WebSearchTool`，不改协议。主代理和子代理都可用。60 秒超时。

#### `fetch_url`（新）

- 参数：`url`（必填字符串）、`max_chars`（可选整数，默认 8000，封顶 20000）。
- 只允许 `https`。`http` 在 v1 直接拒绝：App 的 ATS 只放开了本地网络，公网明文
  `http` 本来就会被系统拦掉；不为了这个工具去加 `NSAllowsArbitraryLoads`。
- 拒绝 `localhost`、回环、私有网段、链路本地、组播、`.local` 等本地目标；解析域名后对
  所有地址做同样检查，避免 DNS rebinding 的基础路径。
- 30 秒超时；响应体上限 2 MB；重定向最多 5 次；只接受 `text/html` / `text/plain` /
  `application/json` / `application/xml` 等文本类型。
- HTML 用轻量提取器去掉 `script` / `style` / 标签并解码常见实体；失败时退回原始文本。
- 输出格式：

  ```text
  URL: https://example.com/a
  Title: ...
  ---
  正文（截断到 max_chars）
  ```

- 错误收敛为 `ToolResult.failure`：URL 不合法、目标被拒绝、超时、非文本、空正文。

#### `list_files`（新）

- 无参数。
- 只列**当前会话**的附件，不碰文件系统。
- 输出每行：`文件名 · 类型（文本/图片） · 大小`；文本附件附字符数。
- 没有附件时返回“当前会话没有附件。”

#### `read_file`（新）

- 参数：`name`（必填，文件名）、`max_chars`（可选，默认 12000，封顶 20000）。
- 只在当前会话附件里按文件名精确匹配；重名取最新一条。
- 只读文本附件；图片返回失败“图片请直接在消息里看”。
- 输出正文，超出截断并标注。
- 不暴露附件 id、消息 id 或 SwiftData 细节。

#### `ask_user`

沿用现有 `AskUserTool`，只给主代理。子代理不能反问用户。

#### `spawn_agent`

沿用现有 `LocalSpawnAgentTool`，只在 Agent 模式下注册。子代理注册表：

```text
web_search, fetch_url, list_files, read_file
```

不能注册 `spawn_agent` / `ask_user`。最多 3 个子代理，每个最多 4 轮。

### 5.3 运行时结构

新增 `ChatToolbox`（`@ContextTreeActor`）负责装配**只读工具**：

```swift
struct FetchedDocument: Sendable, Equatable {
    let url: URL
    let title: String?
    let text: String
}

struct ChatToolContext: Sendable {
    let sessionID: UUID
    let attachments: [ChatAttachmentSnapshot]
    let search: @Sendable (String, Int, UUID) async throws -> SearchBundle
    let fetch: @Sendable (URL, Int) async throws -> FetchedDocument
}

enum ChatAgentMode: Sendable {
    case chat          // 不开 Agent 模式，不走这里
    case tools         // 工具，但没有 spawn_agent
    case toolsAndSubagents
}

@ContextTreeActor
enum ChatToolbox {
    /// 只装配 web_search / fetch_url / list_files / read_file。
    static func readOnlyTools(_ context: ChatToolContext) throws -> [any Tool]
}
```

- `ChatToolbox` 只返回四个只读工具；它不碰 `Context`、`LlmProvider`、`AgentQuestionBroker`
  这些运行时对象，所以可以独立测试。
- `AgentRunner` 负责运行时装配：
  - 新建 `childTools`，注册 `ChatToolbox.readOnlyTools`。
  - 新建 `parentTools`，注册同一批只读工具 + `AskUserTool`；如果
    `mode == .toolsAndSubagents` 再注册 `LocalSpawnAgentTool`。
  - `LocalSpawnAgentTool` 的 `tools` 参数就是 `childTools`，`defaultTools` 固定为四个
    只读工具名，避免模型传奇怪的名字。
- `AgentRunner` 接收 `ChatToolContext` + `mode`，不再自己 new `WebSearchTool`。这样测试可以
  注入固定的搜索/抓取实现，运行时装配仍留在 `AgentRunner`。

`ChatAttachmentSnapshot` 是 `Sendable` 值类型：

```swift
struct ChatAttachmentSnapshot: Sendable, Equatable {
    let name: String
    let kind: AttachmentKind
    let text: String?      // 文本附件正文
    let byteCount: Int
    let createdAt: Date
}
```

`ChatStore` 在每轮开始时（MainActor）从当前会话消息里收集附件，生成快照数组，传给
`RuntimeStore.runAgent`。工具不直接碰 `ModelContext`。

### 5.4 工具事件

新增 `ChatToolEvent` / `ChatToolLiveState` / `ChatToolLiveStore`（`@MainActor @Observable`），
和 `SubAgentLiveStore` 平行：

```swift
enum ChatToolEvent: Sendable, Equatable {
    case started(id: Int, name: String, summary: String?)
    case finished(id: Int, name: String, ok: Bool, summary: String?, durationMs: Int)
}

struct ChatToolLiveState: Identifiable, Equatable, Sendable {
    let id: Int
    let name: String
    var summary: String?
    var status: Status  // running / succeeded / failed / stopped
    var output: String?
    var durationMs: Int?
}
```

- `AgentRunner` 在 `parentTools` 上挂一个 `use` 中间件，对除 `spawn_agent` 以外的工具发
  `started` / `finished`。`spawn_agent` 继续走 `AgentProgressEvent` 和子代理卡。
- 工具 `summary` 规则：
  - `web_search`：query
  - `fetch_url`：URL 的 host + path（去掉 query，避免把 token 打进历史）
  - `list_files`：nil
  - `read_file`：文件名
  - `ask_user`：问题文本
- 事件通过 `@Sendable` 回调送到 `ChatStore`；`ChatStore` 在 MainActor 上 `ingest`。
- 每轮开始 `ChatToolLiveStore.beginTurn()` 清空并换 generation；迟到事件丢弃。

### 5.5 落库

`KimiChatMessage` 新增：

```swift
/// 本轮工具调用记录（JSON）。空字符串表示没有工具调用。
var toolSnapshot: String = ""

var toolRuns: [ChatToolRun] { ChatToolSnapshotCodec.decode(toolSnapshot) }
```

`ChatToolRun`：

```swift
struct ChatToolRun: Codable, Equatable, Sendable, Identifiable {
    let id: UUID
    let name: String
    let summary: String?
    let status: String      // success / failed / stopped
    let output: String?     // 截断到 400 字，只用于展示
    let durationMs: Int
}
```

- 助手消息落库时，把 `liveTools.states` 里已完成的工具转成 `ChatToolRun`，和
  `subagentSnapshot` 一起写入。
- 老消息没有 `toolSnapshot` 时解出空数组，不崩。
- 工具输出只存截断后的展示文本；模型上下文里的完整工具结果不落库。

### 5.6 聊天路由

`ChatStore` 的 `performSend` 改成一个入口：

```text
if isAgentEnabled {
    receiveAgent(...)   // 现在也负责普通工具
} else {
    receive(...)        // 现有普通流式路径
}
```

`receiveAgent` 不再只叫“子代理”，内部：

1. `liveTools.beginTurn()`、`liveSubagents.beginTurn()`。
2. 收集当前会话附件快照。
3. 调 `runtime.runAgent(... mode: .toolsAndSubagents)`。
4. `onStream` 进入 5.7 的 `ChatAgentStreamReducer`：正文/思考按 step 缓冲，工具步骤的文字
   进“过程”，最后一个无工具步骤才是最终回答。
5. `onTool` 更新 `liveTools`。
6. `onEvent` / `onLive` 保持现有子代理逻辑。
7. 结束后 `commitAgentAnswer`：
   - 正文用 `turn.reply`（`AgentLoop` 的最终回答），`streamingText` 只负责展示；
     两者不一致时以 `turn.reply` 为准。
   - 写 `subagentSnapshot` + `toolSnapshot`；`reasoning` 写最后一个无工具步骤的思考。
8. 失败回退：
   - tools 不支持 / DSML：**不写 `setAgentEnabled(false)`**，只把当前模型记进
     `ChatStore.unsupportedToolModels`（会话内 `Set<String>`，不落 UserDefaults）。
   - 记录一条失败说明，同轮改用普通 `receive`；同轮不重新跑预搜索，避免再叠一层延迟。
   - 同一模型后续轮次直接走普通 `receive`（带正常预搜索）；换到支持 tools 的模型或重开
     App 后自动再试。

`FeralRuntime.runAgent` 增加参数：

```swift
mode: ChatAgentMode
attachments: [ChatAttachmentSnapshot]
onStream: @Sendable (LlmStreamEvent) -> Void
onTool: @Sendable (ChatToolEvent) -> Void
```

`RuntimeStore.runAgent` 负责 MainActor → `@ContextTreeActor` 桥接，和现在一样。

### 5.7 流式与展示顺序

`AgentLoop` 的 `onStream` 会对**每次**模型调用发正文/思考增量，包括最终会调用工具的 step。
不能直接把所有增量拼成最终回答，否则会出现“先显示一段话，工具一调用又换一段”的重复/残留。

新增 `ChatAgentStreamReducer`（MainActor，`ChatStore` 内部）：

```text
state:
  stepText        // 当前模型调用的正文
  stepReasoning   // 当前模型调用的思考
  narrationText   // 工具步骤留下的过程文字，只展示不落库
  finalText       // 最后一个无工具 step 的正文
  finalReasoning  // 最后一个无工具 step 的思考
```

- `.textDelta` / `.reasoningDelta`：先写进 `stepText` / `stepReasoning`，按现有 80ms
  节流发布到 `streamingText` / `streamingReasoning`，所以最终回答仍然逐字出现。
- `.done`：
  - `done.toolCalls.isEmpty`：这是最终回答。`finalText = stepText`，
    `finalReasoning = stepReasoning`，保留当前 `streamingText`。
  - `done.toolCalls` 非空：这个 step 只是过程。把 `stepText` 追加到 `narrationText`，
    清空 `stepText` / `stepReasoning` / `streamingText` / `streamingReasoning`，然后等下一个
    step。UI 上刚才那段文字不会消失，而是移到工具行上方的“过程”区。
- 一轮结束：`commitAgentAnswer` 用 `turn.reply` 作为正文、`finalReasoning` 作为思考。
  `narrationText` 只在实时界面显示，不落库（v1 不做过程快照）。

聊天流里一行工具调用的位置：

```text
[过程] 我先查一下最新资料…                 ← narration（仅实时）
[🔍 正在搜索网页 | Swift 6 并发]        ← live 工具行
[🌐 已读取网页 | example.com/a]
[助手招募 | 已招募 1 个助手]              ← 子代理卡（如果有）
回答正文...                                ← finalText，逐字流式
```

- 运行中：`ChatTranscript.streamingRow` 在 `isAgentWorking` 时依次渲染 narration、
  `ChatToolList`、招募卡和流式正文。
- 完成后：助手消息的 `toolRuns` 渲染在 `subagentRuns` 上方、Markdown 正文上方。
- 工具行样式：图标 + 中文动作（搜索网页 / 读取网页 / 查看附件 / 读取附件 / 向你提问）+
  摘要 + 状态（转圈 / 勾 / 叉）+ 耗时（>1 秒才显示）。
- `ask_user` 仍然用现有问题卡；问题卡消失后，历史里保留一行“向你提问 · 已回答”。
- `spawn_agent` 不重复出现在工具行里，只出现在子代理卡里。

### 5.8 安全与隐私

- 所有工具只读，不改文件、不发写请求。
- `fetch_url` 只允许 https；SSRF 策略见 5.2，不允许本机和局域网目标。
- 附件快照只来自当前会话；不传其他会话、不传文件系统路径。
- 工具 summary 里的 URL 去掉 query，避免把签名参数写进历史。
- 工具输出在进模型上下文前截断（`fetch_url` 20k 字符、`read_file` 20k 字符、
  `web_search` 现有格式）；落库只存 400 字展示摘要。
- 不记录工具调用的完整请求头、Cookie、响应头。

### 5.9 错误与回退

| 情况 | 行为 |
|---|---|
| 模型 400/422 且消息含 tools/function | 当前模型记入 `unsupportedToolModels`（会话内），不关全局开关；记录失败说明；同轮改普通对话，不重跑预搜索 |
| 模型返回 DSML 原生工具标记 | 同上 |
| 单个工具失败 | 工具返回 `ToolResult.failure`，模型继续；UI 工具行显示失败 |
| 工具超时 | `fetch_url` 30s、`web_search` 60s；失败结果回到模型 |
| 达到最大步数 | 返回 `（已达到最大步数 6，未收口）`，工具和子代理记录照常落库 |
| 用户停止 | 取消 `AgentLoop` / 子代理 / 工具；保留已完成工具/子代理，按 5.9.1 落部分结果 |
| 切后台 | 现有中断与自动重发逻辑不变 |

#### 5.9.1 用户停止时的落库

`AgentCancelled` 不再只写一条“已停止生成”。`ChatStore` 在 catch 里做：

1. 取 `liveTools` 和 `liveSubagents` 的当前快照。
2. 如果 `streamingText` 非空，写一条 `.assistant` 消息：正文
   `streamingText + "\n\n（已停止）"`，`reasoning` 用当前已收到的思考，
   `toolSnapshot` / `subagentSnapshot` 带上快照。
3. 如果既没有正文也没有工具/子代理，保留现在的 `.failure` 消息“已停止生成。”。
4. 未完成的工具行在快照里标 `stopped`；子代理状态用 `SubAgentLivePhase.stopped`。

这样“翻历史还能看到”对停止的轮次也成立，而不是只剩一条系统提示。

### 5.10 文件改动

新增：

- `Feral/Core/Runtime/ChatToolbox.swift`
- `Feral/Core/Runtime/ChatToolEvents.swift`
- `Feral/Core/Runtime/ChatAgentStreamReducer.swift`
- `Feral/Core/Runtime/FetchURLTool.swift`
- `Feral/Core/Runtime/AttachmentTools.swift`
- `Feral/Core/Chat/ChatToolRun.swift`
- `Feral/Features/Chat/ChatToolList.swift`
- 测试：`FeralTests/ChatToolboxTests.swift`、`FeralTests/FetchURLToolTests.swift`、
  `FeralTests/ChatToolRunTests.swift`、`FeralTests/AttachmentToolsTests.swift`、
  `FeralTests/ChatAgentStreamReducerTests.swift`、`FeralTests/ChatStoreToolTests.swift`

修改：

- `Feral/Core/Runtime/AgentRunner.swift`：工具装配、mode、附件、工具事件。
- `Feral/Core/Runtime/FeralRuntime.swift`、`RuntimeStore.swift`：透传新参数。
- `Feral/Features/Chat/ChatStore.swift`：路由、liveTools、落库、回退。
- `Feral/Features/Chat/ChatView.swift`、`ChatTranscript.swift`：工具行挂载。
- `Feral/Core/Composer/ModelPickerPanel.swift`：开关文案。
- `Feral/Core/Models/ChatMessage.swift`：`toolSnapshot`。
- `README.md`：子代理段落改成 Agent 模式说明。

### 5.11 测试

单元测试：

1. `ChatToolboxTests`：只读工具名固定为四个；注入固定搜索/抓取实现；不依赖 Context/LLM/broker。
2. `FetchURLToolTests`：https 通过；http、localhost、私有 IP、file URL 拒绝；HTML 提取；
   超长截断；非文本拒绝。
3. `AttachmentToolsTests`：列出文本/图片；按名字读文本；重名取最新；图片拒绝；跨会话不可见。
4. `ChatToolRunTests`：快照编解码；空串/坏 JSON 解出空数组。
5. `AgentRunnerTests` 扩展：
   - 脚本化模型先调 `web_search` / `fetch_url`，再流式回答；工具事件顺序正确。
   - `ChatAgentStreamReducer`：工具步骤文字进 narration，最后无工具步骤进 finalText；
     思考只保留最终 step。
   - Agent 模式关闭时不注册工具（现有普通路径）。
   - 子代理只能拿到只读工具；`spawn_agent` 仍最多 3 个。
6. `ChatStoreToolTests`：
   - Agent 模式打开时走 `runAgent`，关闭时走 `askStream`。
   - 工具事件进入 live store；完成后 `toolSnapshot` 落库。
   - tools 不支持 / DSML 回退普通对话，且全局 `isAgentEnabled` 保持 true。
   - 同一模型第二次发送直接走普通 `askStream`。
   - 停止时保留部分正文 + 工具/子代理快照，并标“（已停止）”。

手工验证：

- 默认模型 `deepseek-v4.1-flash` 打开 Agent 模式：应回退并提示；换一个支持 tools 的模型
  （如 `kimi-k3` / `glm-5.4`）能正常调用。
- 搜索 → 抓网页 → 回答；工具行顺序正确。
- 附件对话里让模型读附件；没有附件时工具返回空。
- 子代理招募、实时轨迹、单独停止、历史回看仍然正常。
- 切后台再回来，整轮自动重发。

## 6. 工作量

中等偏大：新增 6 个源文件 + 5 个测试文件，改 8 个现有文件。核心风险在普通 Chat 路由、
流式收口和 SwiftData 迁移；工具本身都是只读，风险可控。

## 7. 留给实现者的决定

- `ChatToolLiveState` 的具体 UI 文案和图标。
- `fetch_url` 的 HTML 提取器实现细节（正则 vs 轻量解析）。
- 工具输出截断的具体字符数（本设计给的是上限，可再收紧）。
- 是否在模型弹层给支持 tools 的模型加一个小标记；本设计不做，留到后续。
- narration 区的具体排版（一行截断 vs 多行折叠）。

## 8. 设计评审后的决定

1. **模型不支持 tools 时不关全局开关。** `isAgentEnabled` 保持 true；把模型记进会话内的
   `unsupportedToolModels`，该模型后续轮次直接走普通对话。换模型或重开 App 自动重试。
   同轮回退不重跑预搜索，避免再叠加一次搜索延迟。
2. **工具步骤的文字不进入最终回答。** 用 `ChatAgentStreamReducer` 按 step 缓冲；有工具
   调用的 step 文字移到“过程”区，最后一个无工具 step 才是最终回答。最终回答仍然逐字流式。
3. **`ChatToolbox` 只装配四个只读工具。** `AskUserTool`、`LocalSpawnAgentTool` 这些需要
   `Context` / `LLM` / `Broker` 的运行时工具由 `AgentRunner` 装配。
4. **停止时保留部分结果。** 有正文或工具/子代理快照时写一条 `.assistant` 消息并标
   “（已停止）”；什么都没有才写原来的 `.failure`。
5. **`fetch_url` 只收 https。** 不为公网明文 HTTP 改 ATS；测试按 https-only 写。

## 9. 已确认的决定

- 采用方案 C：一个 Agent 模式开关，主对话和子代理共用工具层，`spawn_agent` 只是工具之一。
- 第一版只读：`web_search`、`fetch_url`、`list_files`、`read_file`、`ask_user`、
  `spawn_agent`。
- 写文件、shell、远程电脑工具、MCP 不在第一版。
- 保留现有 `isAgentEnabled` 存储 key 和子代理 UI。
