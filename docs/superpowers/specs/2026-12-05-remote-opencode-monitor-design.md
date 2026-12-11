# 远程 OpenCode monitor 设计

- 日期：2026-12-05
- 状态：待确认
- 方案：A（双通道 + 侧栏入口）
- 范围：分阶段实现，v1 先跑通“看得见、动得了”，其余按阶段推进

## 意图

Feral 现在是一个独立的本地 chatbot：会话与消息都在 SwiftData 里，模型走 OpenCode Go 的
OpenAI 兼容接口。

新增一条**远程通道**：配对电脑上运行的 OpenCode server 之后，打开 App 就能看到电脑上正在跑的
session、实时输出和等待处理的权限/提问，并能继续发指令、插话、批准权限、停止任务。

远程数据与本地数据**完全分开**：不写进 SwiftData，不进本地搜索，不改变现有聊天链路。远程
session 以 server 为准，App 只是一个前台客户端；关掉 App 就断开，不做后台监控。

入口收进现有侧栏：侧栏增加一个「电脑」区，列出已配对的电脑；点一台电脑进入远程 monitor。

## 目标

分阶段实现。v1（阶段 1）必须能独立使用；后续阶段不改变 v1 的数据边界。

### 阶段 1：基础 monitor（本轮先做）

- 侧栏新增「电脑」区：已配对电脑列表 + 「添加电脑」。
- 配对：扫描二维码或粘贴 `opencode pair --remote` 输出的配对码；也支持手动填地址作为兜底。
- 连接：打开远程界面时连接；前台断线自动重连；离开界面或 App 进入后台时断开。
- 侧栏电脑状态：打开侧栏时探测在线/离线与运行中会话数，不常驻轮询。
- 会话列表：显示电脑上的根 session，按最近活动排序，能看出 working、未读、等待处理；
  连接期间随 SSE 实时增删和重排。
- 会话详情：REST 拉取最近消息作为基线，SSE 增量更新；能看到正文、思考、工具调用状态和运行状态。
- 发送：空闲时发新 prompt；运行中可以「插话」（steer）或「排队」（queue）；可以停止当前任务；
  能看见并取消排队中的消息。
- 待处理请求：权限卡（允许一次 / 始终允许 / 拒绝）和表单/提问卡（回答或取消）；
  子代理 session 的请求也要出现在根会话里，不能把根任务卡死。
- 阅读回执：打开会话后写 `viewed`，未读状态与电脑端保持一致。
- 连接失败、配对失败、code 过期、地址不可达都有可读的中文错误和重试入口。
- 远程状态只存在内存；服务器地址与 token 存 Keychain。

### 阶段 2：远程会话管理

- 创建会话：选择电脑上的 project 或目录，新建根 session。
- 重命名、删除、归档/取消归档、fork。
- 分享与导出：分享 Markdown/文本，导出 server 的会话文件。
- 列表支持归档筛选；删除、归档等操作有确认和失败恢复。

### 阶段 3：远程控制面

- 查看并切换当前 session 的模型和 agent（不改 server 的 provider key）。
- 查看 MCP server 状态，连接/断开 MCP server（不改配置文件）。
- 文件浏览：在 project 目录内列目录、读文件；只读，不写。
- Shell 面板：查看正在运行的 shell 与输出、取消 job；不提供任意命令输入框。

### 阶段 4：离线与缓存

- 远程消息缓存：最近一次会话快照写入独立文件区，断网/重开 App 时可读，带“已过期”标记。
- 离线 outbox：断网时输入的文字先落本地 outbox，重连后按顺序发送；可取消、可重试。
- 排队消息持久化：缓存 server 的 inbox 视图，重开后仍能看到排队中的消息。

## 非目标

- 后台监控、锁屏推送、通知 relay。
- 本地会话与远程会话混排、统一搜索、互相迁移、互相置顶。
- 远程附件、图片、语音消息上传；语音输入仍可转成文字后发送。
- 子代理 session 的完整下钻；v1 只展示根 session，但会展示子代理发起的待处理请求。
- 旧版 OpenCode server 路由的兼容。
- 在 `KimiChatMessage` 或任何现有 SwiftData 表里保存远程内容。
- 远程缓存进入本地搜索索引，或反向写回本地聊天。

## 反目标

以下情况视为失败，即使功能“能跑”：

- 远程消息出现在本地会话列表或本地搜索里。
- 为了远程复用而改坏现有 `ChatStore` / `RuntimeStore` / 本地聊天。
- 打开 App 后假装已连接，显示空列表而不是连接错误。
- 为了拿状态而在启动时对所有 project/directory 发 `location[directory]` 读，导致 server 启动
  大量 MCP 进程。
- 常驻后台连接，或依赖 iOS 不允许的后台 SSE。
- 子代理的权限/提问被过滤掉，导致根任务一直卡着但手机上看不到。
- 断线重连后只重试旧地址，换了网络就永远连不上。

## 约束

- iOS 26，SwiftUI，Swift Testing；文案沿用现有中文风格。
- 远程接口只支持 OpenCode V2。阶段 1 用到：
  - `/api/info`
  - `/api/session`（列表、创建）
  - `/api/session/{id}`（详情、重命名、归档）
  - `/api/session/{id}/message`
  - `/api/session/active`
  - `/api/event`
  - `/api/session/{id}/prompt`
  - `/api/session/{id}/inbox`（GET / DELETE）
  - `/api/session/{id}/interrupt`
  - `/api/session/{id}/view`
  - `/api/permission/request`
  - `/api/form`
  - `/api/session/{id}/permission/{requestID}/reply`
  - `/api/session/{id}/form/{formID}/reply`
- 阶段 2 增加：`/api/project`、`/api/session/{id}/fork`、`/api/experimental/session/{id}/export`。
- 阶段 3 增加：`/api/model`、`/api/agent`、`/api/session/{id}/model`、`/api/session/{id}/agent`、
  `/api/mcp`、`/api/fs/list`、`/api/fs/read/{path}`、`/api/shell`、`/api/shell/{id}/output`、
  `/api/experimental/job`。
- 不实现旧版路由；server 不认的路径直接报错。
- 服务器地址可能有多个（LAN、Tailscale、`--remote` 隧道）。连接和每次重连都并行探测
  `/api/info`，取第一个可用地址；其余地址保留为备用。
- token 存 Keychain，不写 UserDefaults、文件、日志。
- SSE 解析和事件合并不能放在视图 body 里；高频增量要合并后再交给主线程刷新。
- 本地数据库 schema 不变；不新增 `@Model`。
- `scenePhase` 不是 `.active` 时断开 SSE；回到前台重新拉快照并订阅。
- `location[directory]` 读只对当前打开的 session 所在目录做，且同一时间最多一个目录；不跨历史
  fan-out。

## 方案

| 方案 | 取舍 |
|---|---|
| A. 双通道，独立 Remote 功能树，侧栏加入口（选定） | 本地聊天零风险；远程按 server 语义自由实现；代价是两套会话列表和部分 UI 重复 |
| B. 一个会话列表，两种来源 | 找东西更集中；但排序、置顶、搜索、未读要跨两套来源统一，远程实时状态和本地静态状态语义冲突 |
| C. 同一套聊天界面，来源可切换 | 复用最多；但 `ChatStore` 到处假设消息在本地，容易把两套状态搅在一起，改动最深 |

选 A。B 可以等远程稳定后再把侧栏升级成混合列表，不需要重写远程层；C 不在本轮考虑。

## 整体结构

```
Feral/
  Core/Remote/
    OpenCodePairingLink.swift        // 配对码解析（JSON / pair page / deep link / 直链）
    RemoteServer.swift               // 地址、token、备用地址、名称
    RemoteServerStore.swift          // Keychain 读写、选择、删除
    RemoteClient.swift               // REST + SSE 传输
    RemoteWireModels.swift           // session / message / part / permission / form 解码
    RemoteEvent.swift                // SSE 事件类型与 payload
    RemoteSessionStore.swift         // @MainActor @Observable，远程界面唯一状态源
    RemoteSessionListStore.swift     // 会话列表、活跃集合、侧栏状态
    RemoteCache.swift                // 阶段 4：独立文件缓存与 outbox
  Features/Remote/
    RemoteComputerSection.swift      // 侧栏「电脑」区
    RemotePairingView.swift          // 扫码 / 粘贴 / 手动地址
    RemoteSessionListView.swift      // 电脑上的会话列表
    RemoteSessionView.swift          // 会话详情 + 输入框
    RemoteTranscriptView.swift       // 远程消息渲染
    RemoteRequestCards.swift         // 权限卡 / 表单卡
    RemoteInboxRows.swift            // 插话/排队中的消息
    RemoteConnectionBanner.swift     // 连接中 / 断开 / 重试
```

- `ChatStore`、`RuntimeStore`、`FeralRuntime`、`FeralSchema` 不动。
- 复用现有渲染原语：MarkdownUI 渲染、代码块、气泡样式、输入框视觉。能直接复用就复用；需要
  抽公共组件时只抽纯展示 View，不把远程状态塞进 `ChatStore`。
- 远程状态是值类型 + `@Observable`，不进入 SwiftData；阶段 4 的缓存是独立文件，不是数据库。

## 侧栏

`ConversationListDrawer` 顶部加一个 `Section("电脑")`：

```
电脑
  ● 工作室 MacBook       在线 · 正在运行 2 个会话   >
  ● 家里的 Mac mini      离线                       >
  + 添加电脑
历史会话
  今天
    ...
  更早
    ...
```

- 已配对电脑一行一台：名称、在线状态、正在运行的会话数；长按可重命名/移除/重新配对。
- 没有电脑时只显示「添加电脑」，副标题说明需要先在电脑上运行 `opencode pair --remote`。
- 点电脑：关闭侧栏，整页打开 `RemoteSessionListView`（`fullScreenCover`，和现有搜索页一样，
  不塞进抽屉的窄导航栈）。
- 本地会话区保持原样；「电脑」区不参与本地搜索、置顶、删除。

侧栏状态怎么来：

- 只在侧栏打开时探测，不在 App 启动时探测，也不常驻轮询。
- 对每台已配对电脑并行发 `GET /api/info` 和 `GET /api/session/active`，各 3.5 秒超时；
  成功显示在线和运行中数量，失败显示离线。
- 结果只记在内存里，供本次 App 运行期间显示；关闭侧栏不保留后台任务。
- 没有已选电脑时，不建立 SSE；侧栏状态不是实时推送，是“打开侧栏时的一次快照”。

## 配对流程

1. 电脑上运行 `opencode pair --remote`（任意网络）或 TUI 里的 `/pair`（同局域网）。
2. 手机打开「添加电脑」，扫码或粘贴。解析以下形态，规则参考
   `opencode/opencode-mobile/ios/OpenCode/Server/OpenCodePairingLink.swift`：
   - JSON：`{"code":"…","urls":[…],"name":"…"}`
   - pair 页面：`https://opencode.ai/pair#<base64url JSON>`
   - deep link：`opencode-ios://pair?code=…&url=…`
   - 直链：`https://<server>/auth/connect/<code>`
3. 校验 code；过滤 loopback；按 `(scheme, host, effective port)` 去重；保留全部候选地址。
4. 对所有候选地址并发 `GET /auth/connect/<code>`：
   - 15 秒超时，不跟随重定向，不重试（code 一次性）。
   - 第一个成功返回 `{token, device:{name}}` 的地址胜出。
   - 401 提示 code 过期或已使用；404 提示 server 不支持配对；都失败给最具体的错误。
5. 用 token 构造 `RemoteServer`，再 `GET /api/info` 校验确实连到同一台 server；把 server
   自报的 `urls` 并入备用地址。
6. 保存到 Keychain，关闭配对页，进入该电脑的会话列表。

手动入口：填地址 + 可选用户名/密码/自定义 header。v1 至少支持地址 + token 直接填；用户名
固定 `opencode`，密码就是 token。手动地址不经过 `/auth/connect`，直接探测 `/api/info`。

## 连接流程

`RemoteSessionStore.connect()`：

1. **每次连接和每次重连都重新选地址**：并行探测所有候选地址的 `GET /api/info`（3.5 秒，不跟随
   重定向，校验 server 身份），第一个可用的成为当前地址。不要只重试上次选中的地址；从家里 Wi-Fi
   切到 Tailscale/蜂窝网络时，旧 LAN 地址已经死了。
2. `GET /api/session?limit=50&parentID=null&archived=false&order=desc` 拉根会话；v1 只取第一页
   50 条，不做无限滚动。
3. `GET /api/session/active` 拿正在运行的 session ID 集合。
4. 打开 `GET /api/event` SSE，按已知 session ID 过滤。
5. 如果已有选中的 session：
   - `GET /api/session/{id}/message` 拉最近消息作为基线；
   - `GET /api/session/{id}/inbox` 拉当前插话/排队项；
   - `GET /api/permission/request?location[directory]=…` 和 `GET /api/form?location[directory]=…`
     重新拉权限/表单快照（60 秒超时，首次读会启动该目录的 service graph）。
6. 打开会话并写入阅读回执（见下）。

**重连和回到前台必须重新拉第 5 步的快照**：SSE 断开期间产生的 `permission.asked` /
`form.created` 不会重放，只靠增量会漏掉，根任务会一直卡着。

离开远程界面、点返回、`scenePhase != .active` 时：取消所有 task，关闭 SSE，清空临时状态。
回到前台且仍在远程界面：重新走 1-6。

前台断线重连：

- 1s / 2s / 4s / 8s，上限 15s；用户可手动「重试」立即重连。
- 每次重连都先重新选地址，再重新拉 REST 快照；SSE 只负责增量。
- 连续失败显示连接横幅，不把会话列表清空成“没有会话”。

## 远程会话列表

每行显示：

- 标题（server 的 `title`，空则「未命名会话」）
- 项目/目录（v1 优先 server 的 project 名，没有则 `directory` 的目录名）
- 最近活动时间
- 状态：运行中（`/api/session/active` 或 SSE execution 事件）、未读（`time.viewed` 与
  `time.idle`）、等待处理（权限/表单；见下一节）

连接期间列表是活的：

- `session.created` / `session.forked`：新根会话加入列表。
- `session.deleted`：移除。
- `session.archived` / `session.unarchived`：从当前筛选里移除/加入。
- `session.renamed`：更新标题。
- `session.moved`：更新项目/目录。
- 任意该会话的活动事件（execution、text、tool、inbox 等）：把 `updatedAt` 推到当前时间并重排。

v1 不做：置顶、搜索、无限分页、子代理 session 列表。

## 会话详情

- REST 基线：`GET /api/session/{id}/message`（最近一页，默认 100 条）；不做“加载更早”。
- SSE 增量映射：
  - `session.text.started` / `session.text.delta` / `session.text.ended` → 正文
  - `session.reasoning.started` / `.delta` / `.ended` → 思考增量（折叠区）
  - `session.tool.input.*` / `session.tool.called` / `session.tool.progress` /
    `session.tool.success` / `session.tool.failed` → 工具行状态
  - `session.execution.started` / `succeeded` / `failed` / `interrupted` → 运行状态和停止按钮
  - `permission.asked` / `form.created` / `permission.replied` / `form.replied` / `form.cancelled`
    → 请求卡
  - `session.inbox.enqueued` / `delivery.changed` / `delivered` / `cancelled` → 插话/排队行
  - `session.renamed` / `session.deleted` / `session.moved` / `session.viewed` → 列表和未读状态
  - `session.created` / `session.forked` / `session.archived` / `session.unarchived` → 列表
- 事件解码参考 `OpenCodeClient+Events.swift` 的 `handledTypes`；v1 处理上面这些，未识别事件忽略。
- 同一 part 的增量按 `(messageID, partID/ordinal)` 合并；REST 与 SSE 冲突时以 REST 快照为准。
- 运行中显示 working 指示和停止键；结束后回到普通发送键。

## 阅读回执与未读

- 打开某个 session 时，取它最新的 `time.idle` 水位，发
  `POST /api/session/{id}/view`，body `{idle}`。server 保留最新水位，重复发送安全。
- 会话在屏幕上且收到新的 `session.idle` / execution 结束事件时，如果水位前进，再发一次。
- 收到其他客户端触发的 `session.viewed` 事件时，更新本地未读状态；不再显示蓝色未读点。
- 如果用户只是快速划过列表，不算已读；只有真正打开并停留的 session 才写回执。
- 未读定义保持和电脑端一致：`time.idle > time.viewed`。

## 发送、插话、排队、停止

- 发送体最小化：`{id, text, delivery?}`；`id` 是客户端生成的 message ID，由 server 首次接收去重。
- 空闲时：`POST /api/session/{id}/prompt`。
- 运行中：输入框发送键旁提供「插话 / 排队」二选一，默认「插话」：
  - `delivery: "steer"` 立即打断当前 step 并带上新指令；
  - `delivery: "queue"` 排队等当前任务结束。
- 发送后先插一条本地 pending 气泡；server 的 inbox 或 SSE 事件到达后，把它替换成真正的
  插话/排队行；投递后再替换成消息。
- 打开会话和重连时用 `GET /api/session/{id}/inbox` 补齐；不要只依赖本轮 SSE。
- 排队行显示「插话中 / 排队中」和取消按钮；取消走
  `DELETE /api/session/{id}/inbox/{inputID}`。
- 停止：`POST /api/session/{id}/interrupt`（带 `resume=true`，与官方客户端一致），成功后等
  SSE 的 execution 结束事件。
- v1 不做离线 outbox；发送失败就是失败，保留原文供重试。阶段 4 才做持久化 outbox。
- 不在 v1 支持：附件、图片、文件引用、`@` 提及、agent/skill 选择。

## 权限与表单

- 只对当前打开 session 所在 directory 读取，且每次连接/重连/回前台都重新读一次：
  - `GET /api/permission/request?location[directory]=…`
  - `GET /api/form?location[directory]=…`
  - 超时放宽到 60 秒：首次读会启动该目录的 server service graph。
- 之后靠 SSE 的 `permission.asked` / `form.created` / `permission.replied` / `form.replied` /
  `form.cancelled` 增量维护。
- **范围是根 session 加它的所有子代理 session**。子代理卡在权限/提问上时，根任务也会停住，
  所以不能只按根 session ID 过滤：
  - 从 session 列表和 `session.created` 事件维护 `sessionID -> parentID`。
  - 权限/表单的 `sessionID` 不在表里时，用 `GET /api/session/{id}` 补一次 lineage；只对当前
    待处理请求做，数量有上限。
  - 归到根 session，卡片上标注「子代理」和子代理名称（如果 server 有）。
- 权限卡：标题、说明、命令/路径（如有）、允许一次 / 始终允许 / 拒绝。
  - `POST /api/session/{id}/permission/{requestID}/reply`，body `{decision, message?}`，
    decision 为 `once` / `always` / `reject`。
- 表单/提问卡：按 server 的字段定义渲染单选、多选、文本；提交
  `POST /api/session/{id}/form/{formID}/reply`，body `{answer}`；取消
  `DELETE /api/session/{id}/form/{formID}`。
- 卡片固定在输入框上方；多个请求按创建顺序排列。
- 409、已处理、已被其他客户端处理：刷新列表并提示“已在别处处理”，不重复提交。
- 子代理的请求被批准/拒绝后，根 session 的卡片随之消失；不要留下幽灵卡片。

## 阶段 2：远程会话管理

- 列表增加「新建会话」：
  - `GET /api/project` 拉 project 列表；需要选目录时用 `/api/fs/list`。
  - `POST /api/session`，body `{id, location:{directory}}`；客户端生成 id，重复请求不会建两条。
- 重命名：`PATCH /api/session/{id}`，body `{title}`。
- 归档/取消归档：`PATCH /api/session/{id}`，body `{archived}`；列表按归档筛选。
- 删除：`DELETE /api/session/{id}`；二次确认，删除后从列表移除。
- Fork：`POST /api/session/{id}/fork`，返回新根 session，直接打开。
- 分享：用系统 share sheet 分享当前会话的 Markdown 文本；不依赖 server。
- 导出：`GET /api/experimental/session/{id}/export`，把返回的文件交给 share sheet。
- 所有写操作失败时保留原状态，并给可重试的错误；不要乐观删除。

## 阶段 3：远程控制面

- 模型/agent：
  - `GET /api/model`、`GET /api/agent` 拉可选列表。
  - `POST /api/session/{id}/model`、`POST /api/session/{id}/agent` 切换当前 session。
  - 只影响当前 session，不改 server 的默认配置。
- MCP：
  - `GET /api/mcp` 看 server 状态。
  - `POST /api/experimental/mcp/{name}/connect` / `disconnect`。
  - v1 阶段 3 只做连接/断开，不编辑 server 的 MCP 配置文件。
- 文件浏览：
  - `GET /api/fs/list?path=…` 列目录，`GET /api/fs/read/{path}` 读文件。
  - 只读；不提供写入、删除、重命名。
- Shell 面板：
  - `GET /api/shell`、`GET /api/shell/{id}/output` 看正在运行的 shell 和输出。
  - `POST /api/experimental/job/{id}/cancel` 取消 job。
  - 不提供任意命令输入框；只管理 agent 已经启动的 shell/job。

## 阶段 4：离线与缓存

- 远程消息缓存：
  - 存在 `Application Support/RemoteCache/<serverID>/`，按 session 分文件；JSON，不加密存放
    消息正文（iOS 数据保护仍然生效），token 不写入。
  - 只作为展示缓存，标记“已过期”；重连成功后用 REST 快照替换。
  - 不进入 SwiftData，不进本地搜索；移除电脑时一起删除。
- 离线 outbox：
  - 断网时输入的文字存 `Application Support/RemoteCache/<serverID>/outbox.json`。
  - 重连后按顺序发送；运行中的 session 默认用 `queue`，空闲时用普通 prompt。
  - 失败保留在 outbox，可重试或删除；session 已被删除时标记失败。
- 排队消息持久化：
  - 缓存 server 的 inbox 视图；重开 App、断网时仍能看到“排队中”的消息。
  - 以重连后的 `GET /api/session/{id}/inbox` 为准，缓存只负责过渡显示。

## 数据与存储

- `RemoteServer`（Codable）：`id`、`name`、`url`、`token`、`alternateURLs`。
- 全部已配对电脑存 Keychain 的一个 JSON blob：
  - service：`com.fi2zz.feral.remote-servers`
  - account：`servers`
- 阶段 1-3：远程 session、message、part、permission、form 只存在 `RemoteSessionStore` 的内存里。
- 阶段 4：缓存和 outbox 存在独立文件区，和 SwiftData 完全分开。
- 不修改 `FeralSchema`；不新增 SwiftData model；不写本地搜索索引。
- 日志只记 ID、数量、状态、耗时；不记 token、地址、配对码、消息正文。

## 状态与错误

远程界面至少有五种状态：

1. 未配对：引导添加电脑。
2. 连接中：显示进度，可取消。
3. 已连接：正常列表/详情。
4. 断线：保留最后快照，顶部横幅 + 重试；不清空内容。
5. 认证失败（401）：提示重新配对，提供入口。

配对错误要区分：不是配对码、code 过期/已用、server 不支持、只监听 localhost、地址不可达、
server 身份不匹配。

## 测试

- 单元测试（`FeralTests`）：
  - 配对码四种形态解析、去重、loopback 过滤、坏地址拒绝。
  - 候选地址并发兑换：第一个成功、401、404、全部失败。
  - `/api/info` 身份校验与备用地址选择；重连时重新选地址。
  - SSE 事件解码：text/reasoning/tool/execution/permission/form/inbox/viewed/created/archived。
  - REST + SSE 合并：不重复追加、REST 覆盖、删除/重命名/归档/新增。
  - 会话列表实时增删和重排。
  - prompt/steer/queue/interrupt 的请求体与方法；inbox GET/DELETE。
  - 阅读回执：打开才写、水位前进才写、其他客户端 viewed 清未读。
  - 权限/表单 reply body、子代理 lineage 归属、409 “已在别处处理”。
  - 侧栏状态探测：只开侧栏时发、3.5 秒超时、失败显示离线。
  - 本地数据隔离：远程操作后 `KimiChatMessage` 数量和内容不变。
- 集成测试：`URLProtocol` mock server，覆盖配对 → 连接 → 列表 → 详情 → 发送 → 插话/排队 →
  权限 → 停止 → 重连。
- 手工验证：真实 `opencode pair --remote`，在电脑上跑一个会话，手机连接后发指令、批准权限、停止。

## 实施顺序

1. **配对 + 服务器存储**：`RemoteServer`、Keychain、`OpenCodePairingLink`、扫码/粘贴、手动地址。
2. **连接 + 会话列表**：`RemoteClient`、`/api/info` 每次选路、`/api/session`、`/api/session/active`、
   侧栏「电脑」区、整页远程列表、侧栏状态探测。
3. **会话详情 + SSE**：REST 基线、事件解码、增量合并、运行状态、阅读回执、断线重连。
4. **发送/插话/排队/停止**：prompt、delivery、inbox、interrupt、pending 气泡。
5. **权限/表单**：按目录读取、子代理归属、回复与取消、冲突处理。
6. **收口**：错误状态、空状态、无障碍、日志脱敏、测试补齐。
7. **阶段 2**：会话创建、重命名、删除、归档、fork、分享、导出。
8. **阶段 3**：模型/agent、MCP、文件浏览、shell 面板。
9. **阶段 4**：缓存、outbox、排队消息持久化。

v1 到第 6 步结束就应该能独立使用；第 7 步以后是新阶段，不阻塞 v1。

## 留给实现者的决定

- 远程消息行的具体视觉：尽量复用现有气泡/Markdown，但工具行和权限卡的排版可自行决定。
- 工具调用展示到什么粒度：v1 至少显示名称、状态、可展开的输出摘要。
- 侧栏「电脑」区放在历史会话上方还是下方：按现有视觉重心决定，默认上方。
- 是否把远程列表的“项目”显示成目录名还是 server 的项目名：v1 优先 server 返回的项目名，没有则目录名。
- 发送失败的 pending 气泡如何重试：按钮 + 保留原文即可，不要求自动重发。
- 阶段 2 的分享格式：Markdown 优先；导出文件直接转发。
- 阶段 3 的文件浏览入口放在会话页还是设置页：按现有导航决定。
- 阶段 4 的缓存保留时长和上限：默认每个 session 最近 100 条，最多 20 个 session。
