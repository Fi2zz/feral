# WebView 聊天流渲染设计

- 日期：2026-11-27
- 状态：待批准

## 意图

当前聊天流由 SwiftUI 自绘：`ChatTranscript` + `Bubble` + `MarkdownText`，Markdown 结构由 166 行的 `MarkdownParser` 主动裁剪到段落、标题、列表、代码块，注释里写明表格、引用、脚注不做。想补表格、引用、嵌套列表、代码高亮这类呈现时，原生侧每加一项都要改分块器、写渲染、补测试；Web 侧有 marked、highlight.js 这类现成组件。

所以把**输入框和工具栏以上的一切**交给一个 WKWebView 渲染：消息流、空会话提示、失败提示、搜索中提示都在 Web 里。SwiftUI 只负责输入框（`ChatComposer`）和工具栏（历史、新会话、设置）。

用户消息用气泡包裹：右侧、强调色底、宽度受限。助手（以及未来的系统）消息直接铺开渲染 Markdown，不加气泡。

## 目标

- 消息流、空会话提示、失败提示、搜索中提示由单个 `WKWebView` 渲染；SwiftUI 只负责输入框与工具栏。
- 失败提示可点掉；点掉的动作通过桥接回传 `ChatStore.dismissFailure()`。
- 搜索中提示与失败提示固定在 WebView 底部、紧贴输入框，不随消息滚动。
- 支持 GFM：表格、引用、嵌套列表、任务列表、删除线、围栏代码块与语法高亮。
- 用户消息右侧气泡；非用户消息全宽、无背景。
- 保留现有信息与行为：流式正文、思考过程折叠、搜索命中折叠、图片/文本附件、贴底自动滚动、空会话提示。
- 跟随系统深色模式与动态字体。
- 不引入 Node 构建步骤，Web 资源静态打进 App。

## 非目标

- 不做数学公式（KaTeX）和 mermaid，结构上留位置，后续可加。
- 不做消息虚拟化或分页；长会话先接受全量 DOM。
- 不改 `ChatStore`、`KimiChatMessage`、`ChatAttachment`、持久化与请求逻辑。
- 不把输入框、工具栏、设置面板搬进 WebView；除此之外的页面内容都在 Web 里。
- 不做 Web 侧持久化，JS 不存任何对话状态。

## 反目标

- 每条消息一个 WebView 拼接列表：内存、启动、高度测量和 LazyVStack 回收都会出问题。
- WebView 变成第二份状态源，需要和 SwiftData 双向同步。状态源仍然只有 SwiftData / `ChatStore`，Web 侧只做单向渲染。
- 从 CDN 加载脚本、样式或远程图片。

## 约束

- iOS 17、iPhone 竖屏（`TARGETED_DEVICE_FAMILY: 1`）、SwiftUI + SwiftData。
- XcodeGen 生成工程；`project.yml` 的 `sources: - path: Feral` 会把 `Feral/Resources/` 下的非 Swift 文件作为资源打进 bundle。
- 本机有 Node 23，但仓库目前没有 JS 构建链，本次也不加。
- 本地页面用 `loadFileURL(_:allowingReadAccessTo:)` 加载。`file://` 下 ES module 会被 CORS 拦，Web 侧只能用传统 `<script src>`，不能写 `type="module"`。
- 模型输出是不可信内容，按不可信 HTML 处理。

## 方案

### A. 单个 WebView 渲染整段对话（选定）

`ChatTranscript` 的主体换成一个包 `WKWebView` 的 `UIViewRepresentable`。Swift 把消息快照、流式正文、思考内容、主题推给 JS；JS 负责 DOM、Markdown、高亮、滚动与选择。WebView 填充输入框上方剩余空间，自己管滚动。

- 好处：滚动、长按选择、代码块复制、表格、公式（以后）、语法高亮都在 Web 侧解决；SwiftUI 页面结构基本不动。
- 代价：Web 侧有一份渲染副本；启动时有一次本地页面加载；无障碍、动态字体、系统「查找」需要逐项验证；流式更新必须节流。

### B. 每条消息一个 WebView，SwiftUI 继续管列表（弃）

改动看似局部，但多个 WebView 的内存与启动成本、流式时高度反复测量、LazyVStack 回收后重载，都会让体验比现在差。与「整块渲染」的初衷冲突。

### C. 不换 WebView，换成熟 SwiftUI Markdown 库（弃）

MarkdownUI 或 Apple swift-markdown 自渲染能补齐表格、引用、嵌套列表，成本最低。但它给不了「以后随手插 Web 组件」的自由度，代码高亮、公式、mermaid 仍要自己补，样式定制度也不如 CSS。用户明确选择了 Web 侧生态，故不选。

## 设计

### 组件边界

新增：

- `Feral/Features/Chat/ChatWebView.swift`：`UIViewRepresentable` + `ChatTranscriptBridge`（`WKScriptMessageHandler`、命令队列、节流）。
- `Feral/Features/Chat/TranscriptSnapshot.swift`：可编码的消息快照、附件快照、搜索命中快照，以及「全量重置 / 追加后缀」的 diff 逻辑。
- `Feral/Resources/ChatWeb/chat.html`、`chat.css`、`chat.js`。
- `Feral/Resources/ChatWeb/vendor/`：`marked.min.js`、`highlight.min.js`、`highlight-*.css`、`purify.min.js`，版本固定并记录在 README 或 `vendor/VERSIONS.md`。
- `FeralTests/TranscriptSnapshotTests.swift`。

改动：

- `Feral/Features/Chat/ChatTranscript.swift`：重写为只装 `ChatWebView` 的薄容器，删除 `Bubble`、`SearchNote`、`TypingIndicator`、`CollapsibleNote`、`bubbleBackground`；空会话提示、失败提示、搜索中提示全部移入 Web。
- `Feral/Features/Chat/ChatView.swift`：去掉 `ChatFailureBanner` 与「正在联网搜索…」的 HStack，页面只留 `ChatTranscript` + `ChatComposer` + 工具栏与 sheet。

删除（迁移完成后）：

- `Feral/Features/Chat/MarkdownText.swift`
- `Feral/Features/Chat/ChatFailureBanner.swift`
- `Feral/Core/Markdown/MarkdownParser.swift`
- `FeralTests/MarkdownParserTests.swift`
- README 中关于 `MarkdownParser` 的描述改为 Web 渲染说明。

### Swift 侧状态同步

`ChatStore` 的约束对设计很有利：

- `messages` 只在两处变化：`reload()` 整体替换（启动、切会话、删会话、开新会话），以及 `record()` 追加一条。已追加的消息之后不再修改。
- 流式正文和思考走独立的 `streamingText` / `streamingReasoning`，收完后才 `record()` 成一条完整助手消息。

因此 `updateUIView` 里做廉价的 diff，不做增量协议：

1. 取 `messages.map(\.id)`，与上次发送的 id 列表比较。
   - 完全相同：不发消息。
   - 旧列表是新列表的前缀：只编码并发送新增后缀（`append`）。
   - 否则：视为换会话，编码全量发送（`reset`）。
2. `streamingText` / `streamingReasoning` 变化：合并到下一帧发送（见节流），发完整文本而不是增量，避免丢包后状态错位。
3. `isSending` 变化：更新 `stream` 的 `active`；`isSearching` / `failure` 变化：发 `status`；`colorScheme` / 动态字体缩放变化：发 `theme`。

附件图片编码为 `data:image/...;base64,...` 放进快照。只在新增消息时编码一次，不会随流式更新反复编码。文本附件只传文件名与 kind，不传正文（现有界面也只显示文件名 chip）。

### 桥接协议

Swift → JS，统一入口 `window.feral.receive(command)`：

| 命令 | 负载 | 用途 |
| --- | --- | --- |
| `reset` | `{ messages: [Message], theme, fontScale }` | 启动、切会话、重载 |
| `append` | `{ messages: [Message] }` | 新消息落库 |
| `stream` | `{ text, reasoning, active }` | 流式正文与思考；`active: false` 表示清掉流式气泡 |
| `status` | `{ searching: Bool, failure: String? }` | 搜索中提示与失败提示 |
| `theme` | `{ theme, fontScale }` | 深色/浅色与动态字体变化 |

`Message` 快照字段：`id`、`role`（`user` / `assistant`）、`content`、`reasoning`、`createdAt`、`searchHits[]`、`attachments[]`。附件字段：`id`、`kind`（`image` / `textFile`）、`fileName`、`dataURL`（仅图片）。

JS → Swift，`window.webkit.messageHandlers.feral.postMessage(...)`：

| 消息 | 负载 | 用途 |
| --- | --- | --- |
| `ready` | `{}` | 页面加载完成，Swift 开始推送；在此之前命令排队 |
| `openLink` | `{ url }` | 用户点了 http/https 链接 |
| `copyCode` | `{ text }` | 复制代码块（`navigator.clipboard` 在 `file://` 下不可靠，走 `UIPasteboard`) |
| `dismissFailure` | `{}` | 用户点掉失败提示，Swift 调 `ChatStore.dismissFailure()` |

Swift 侧链接处理只接受 `http` / `https`，用 `UIApplication.shared.open` 打开，与现在 `Link` 的行为一致。非 http(s) 一律忽略。`WKNavigationDelegate` 再兜一层：取消任何非本地页面导航。

### 节流

- 流式更新 50ms 合并一次，保留最新值；`evaluateJavaScript` 未返回时继续积累，返回后整帧发送最新值，不排队积压。
- 发送失败（页面未就绪、JS 异常）只记录日志，不阻塞输入；最终一致性由下一条消息或 `reset` 修正。

### Web 侧渲染

文件与加载：

- `chat.html` 只含容器骨架和传统 `<script src>` 引用；`chat.css` 用 CSS 变量定义明暗主题与字号；`chat.js` 暴露 `window.feral.receive` 与内部渲染函数。
- 加载完成后 `postMessage({type: "ready"})`。

Markdown 管线：

1. `marked.parse(content, { gfm: true, breaks: true })`。`breaks: true` 是为了保持现有行为：中文回复里单换行就是换行。
2. `DOMPurify.sanitize`，白名单式配置：允许常规排版标签、表格、`pre/code`、`a`、`img` 不放行（模型输出里的图片一律丢弃，避免远程加载与追踪）；禁止 `script/style/iframe/object/embed` 与所有事件属性；链接只允许 http/https。
3. 插入前先清空目标节点再写 `innerHTML`，整个流程不评估任何模型提供的脚本。
4. 写入后对该气泡内的 `pre code` 调 `hljs.highlightElement`。流式气泡每次更新只重渲染最后一个气泡，已落库消息不重渲染。

消息呈现：

- 用户：右对齐，最大宽度约 78%，强调色淡底、圆角；附件在内容上方；气泡内纯文本按段落保留换行（不跑 Markdown 也可以，保持现有「用户原话直出」的行为）。
- 助手：全宽、无背景；有思考内容时上方渲染折叠块「思考过程」（流式时标题为「思考中…」且默认展开）；正文走 Markdown。
- 搜索命中挂在对应的用户消息下方（与现在一致），折叠块标题「搜索了 N 条结果」，展开显示标题、链接、摘要。
- 代码块：右上角复制按钮，语言标签，横向滚动。
- 流式且正文为空时显示「正在生成…」占位。

页面级状态（都在滚动区之外，固定在 WebView 底部）：

- 空会话：一行灰色提示，沿用现有文案「问点什么吧，比如「帮我写一段周报开头」。」。
- 搜索中：spinner + 「正在联网搜索…」，由 `status.searching` 控制显隐。
- 失败：警告图标 + 文案 + `×`，由 `status.failure` 控制；点整行或 `×` 发 `dismissFailure`。

布局上 WebView 是一个 flex 列：上方可滚动的消息区，下方固定的状态区；状态区没有内容时不占高度，保证紧贴 SwiftUI 输入框。

滚动：

- 新内容到达时，若用户距底部小于约 80px，自动贴底；否则保持不动并显示「回到底部」浮动按钮。
- 会话切换 / `reset` 后直接贴底。
- `prefers-reduced-motion` 时关闭平滑滚动。

主题与字体：

- Swift 传入 `theme`（`light` / `dark`）与 `fontScale`（以 `.body` 为基准的缩放系数，来自 `UIFontMetrics`）；CSS 变量控制字号与配色，代码字体不随正文字号放大。
- 监听 `UIContentSizeCategory.didChangeNotification` 与 `colorScheme` 变化，重新推送 `theme`。
- 正文字体用 `-apple-system`，代码用 `ui-monospace`，保持系统观感。

可访问性：

- 用语义标签（`article` / `section` / `h1..h6` / `ul` / `ol` / `blockquote` / `table`）；气泡不是 `button`，不拦截 VoiceOver。
- 复制按钮、回到底部按钮加 `aria-label`。
- 文本可选中：`-webkit-user-select: text`。

### 资源打包与加载

- `chat.html`、`chat.css`、`chat.js`、`vendor/` 放进 `Feral/Resources/ChatWeb/`，XcodeGen 作为资源自动带入。
- Swift 用 `Bundle.main.url(forResource: "chat", withExtension: "html", subdirectory: "ChatWeb")`，再 `loadFileURL(url, allowingReadAccessTo: ChatWeb 目录)`。
- 传统脚本与样式表用相对路径引用；不使用 `type="module"`、`fetch`、`import`。
- 配置：`isOpaque = false`、`backgroundColor = .clear`、`scrollView.contentInsetAdjustmentBehavior = .never`，避免白闪与双重安全区；Debug 下 `isInspectable = true`。

### 安全

- 模型输出按不可信 HTML 处理，DOMPurify 是主防线；不使用模型输出拼接任何 JS。
- 不放行 markdown 图片与 `data:` 链接；用户附件图片由 Swift 以 data URL 主动注入。
- 链接协议白名单 + 导航代理兜底。
- 页面不发起网络请求；资源全部本地。

### 测试与验证

Swift 单元测试：

- `TranscriptSnapshot` 编码：角色映射、搜索命中、图片 data URL、文本附件只带文件名。
- diff：前缀追加、全量替换、id 相同不发。
- 保留现有 `ChatStoreIntegrationTests` 等，不触碰。

JS：本次不引入 JS 测试框架。把「文本 → HTML」收敛成纯函数，便于以后加 Node 测试；本次靠模拟器手动验证。

手动检查清单：

- 浅色/深色切换、动态字体最大档。
- 表格、引用、嵌套列表、任务列表、删除线。
- 代码块高亮、横向滚动、复制。
- 长回复流式：不闪、不卡、贴底；上滚后不被拽回。
- 思考过程折叠；搜索命中折叠。
- 失败提示出现、点掉后消失；搜索中提示随阶段出现与消失。
- 用户气泡与助手全宽样式；图片与文本附件。
- 切会话、开新会话、删会话、杀进程重启。
- 链接在外部打开；非 http(s) 链接无效。
- VoiceOver 阅读顺序；长按选择复制。
- 空会话提示由 Web 正确显示，且不触发 WebView 反复加载。

## 实施顺序

1. 加 `TranscriptSnapshot` 与 diff，补单元测试（纯 Swift，不动界面）。
2. 加 `ChatWeb/` 静态资源与桥接骨架；用一个假数据页面在模拟器里跑通加载、`ready`、`reset`。
3. 用 `ChatWebView` 替换 `ChatTranscript` 主体，并把空会话提示、失败提示、搜索中提示一并移入 Web。
4. 接流式与主题/字体推送，调节流与滚动。
5. 删除原生 Markdown 渲染与旧测试，更新 README。
6. 跑完整手动清单与单元测试。

## 已知风险

- WebView 首次加载有可见延迟；用透明背景与提前创建缓解，但不保证完全无闪。
- 超长会话全量 DOM 可能变慢；先不虚拟化，若出现卡顿再按窗口化处理。
- 动态字体、VoiceOver、系统查找在 WebView 内需要逐项验证，不能假设与原生一致。
- `marked` 与 `highlight.js` 版本升级可能改变输出；固定版本并在 `vendor` 内记录来源与许可证。
- 流式节流间隔需要实测调整；50ms 是起点。

## 留给 builder 的决定

- 具体 CSS 视觉细节（间距、圆角、气泡最大宽度、代码块配色）。
- 节流间隔与滚动阈值。
- 是否在 App 启动时预创建 WebView。
- vendor 文件是分文件还是内联进 `chat.html`。
- 是否需要为超长会话引入窗口化。
