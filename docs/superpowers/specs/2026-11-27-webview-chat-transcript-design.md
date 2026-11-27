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
- Web 侧有类型约束和自动化测试，渲染规则与桥接协议都能在没有 App 的情况下验证。
- 旧 SwiftUI 渲染实现原样保留，但退出编译与测试；本次不删除，方便回滚。

## 非目标

- 不做数学公式（KaTeX）和 mermaid，结构上留位置，后续可加。
- 不做消息虚拟化或分页；长会话先接受全量 DOM。
- 不改 `ChatStore`、`KimiChatMessage`、`ChatAttachment`、持久化与请求逻辑。
- 不把输入框、工具栏、设置面板搬进 WebView；除此之外的页面内容都在 Web 里。
- 不做 Web 侧持久化，JS 不存任何对话状态。
- 不做多页面、路由、SSR。
- 不删除 `ChatTranscript`、`ChatFailureBanner`、`MarkdownText`、`MarkdownParser` 及其测试；它们只是退出引用链、编译与测试。

## 反目标

- 每条消息一个 WebView 拼接列表：内存、启动、高度测量和 LazyVStack 回收都会出问题。
- WebView 变成第二份状态源，需要和 SwiftData 双向同步。状态源仍然只有 SwiftData / `ChatStore`，Web 侧只做单向渲染。
- 从 CDN 加载脚本、样式或远程图片。

## 约束

- iOS 17、iPhone 竖屏（`TARGETED_DEVICE_FAMILY: 1`）、SwiftUI + SwiftData。
- XcodeGen 生成工程；`project.yml` 的 `sources: - path: Feral` 会把 `Feral/Resources/` 下的非 Swift 文件作为资源打进 bundle。
- 本机有 Node 23 / npm 10；Web 侧可以有自己的构建链，但只在 `web/` 内，不影响 Swift 侧依赖。
- 构建产物是**单个 HTML 文件**，运行时仍然用 `loadFileURL(_:allowingReadAccessTo:)` 加载，页面不联网。
- `file://` 下外部 ES module 会被 CORS 拦；用 `vite-plugin-singlefile` 把所有 JS/CSS 内联进产物，运行时没有外部模块请求。禁止动态 `import()` 与代码分割。
- 模型输出是不可信内容，按不可信 HTML 处理。

## 方案

### A. 单个 WebView 渲染整段对话（选定）

新增一个包 `WKWebView` 的 `UIViewRepresentable`，替换 `ChatView` 里对 `ChatTranscript` 的引用。Swift 把消息快照、流式正文、思考内容、主题推给 JS；Web 侧负责 DOM、Markdown、高亮、滚动与选择。WebView 填充输入框上方剩余空间，自己管滚动。旧的 `ChatTranscript` 原样留在仓库里，只是不再被引用、不参与编译。

- 好处：滚动、长按选择、代码块复制、表格、公式（以后）、语法高亮都在 Web 侧解决；SwiftUI 页面结构基本不动。
- 代价：Web 侧有一份渲染副本；启动时有一次本地页面加载；无障碍、动态字体、系统「查找」需要逐项验证；流式更新必须节流。

### B. 每条消息一个 WebView，SwiftUI 继续管列表（弃）

改动看似局部，但多个 WebView 的内存与启动成本、流式时高度反复测量、LazyVStack 回收后重载，都会让体验比现在差。与「整块渲染」的初衷冲突。

### C. 不换 WebView，换成熟 SwiftUI Markdown 库（弃）

MarkdownUI 或 Apple swift-markdown 自渲染能补齐表格、引用、嵌套列表，成本最低。但它给不了「以后随手插 Web 组件」的自由度，代码高亮、公式、mermaid 仍要自己补，样式定制度也不如 CSS。用户明确选择了 Web 侧生态，故不选。

### A 内的实现方式

#### A1. React + TypeScript + Vite（选定）

- 组件模型直接对应消息、气泡、折叠块、代码块、状态条。
- 测试栈最标准：Vitest + React Testing Library + jsdom，桥接和渲染都能脱离 App 验证。
- 生态最大，后续接 KaTeX、mermaid、其他 Web 组件时选择最多。
- 代价：运行时体积比 Svelte/Preact 大；产物内联后预计几百 KB，本地加载可以接受。

#### A2. Vue 3 + Vite（弃）

同样好写、测试也成熟（Vitest 同团队），但仓库里没有既有 Vue 经验或组件需要复用；相对 React 的优势不明显，故不选。

#### A3. Svelte 5 + Vite（弃）

产物最小、写起来最轻，但组件生态和测试资料不如 React；这次的主要收益是「组件生态 + 测试方便」，Svelte 反而削弱了前者。

#### A4. 纯 HTML + 原生 JS（弃）

零构建，但用户明确指出要框架来方便测试；手写 DOM diff 和状态管理会把复杂度转回代码里。

## 设计

### 组件边界

新增：

- `Feral/Features/Chat/ChatWebTranscript.swift`：`UIViewRepresentable` + `ChatTranscriptBridge`（`WKScriptMessageHandler`、命令队列、节流、重同步）。
- `Feral/Features/Chat/AttachmentSchemeHandler.swift`：`WKURLSchemeHandler`，按附件 id 提供缩略图并缓存。
- `Feral/Features/Chat/TranscriptSnapshot.swift`：可编码的消息快照、附件快照、搜索命中快照，以及「全量重置 / 追加后缀」的 diff 逻辑。
- `FeralTests/TranscriptSnapshotTests.swift`。
- `web/`：独立的 Web 工程（见下）。
- `Feral/Resources/ChatWeb/chat.html`：构建产物，提交入库，XcodeGen 作为资源带入。

`web/` 结构：

```
web/
  package.json           # React、Vite、Vitest、marked、DOMPurify、highlight.js
  package-lock.json
  vite.config.ts         # singlefile 输出到 Feral/Resources/ChatWeb/
  tsconfig.json
  index.html             # Vite 入口
  src/
    main.tsx             # 挂载、安装 window.feral.receive
    bridge.ts            # 进出桥接 + 可注入的 post 传输
    store.ts             # 纯 reducer：命令 -> 状态
    types.ts             # Message / Command / NativeEvent
    markdown.ts          # marked + DOMPurify 配置、纯函数
    scroll.ts            # 贴底判定等纯函数
    components/
      Transcript.tsx
      MessageRow.tsx
      UserBubble.tsx
      AssistantMessage.tsx
      ReasoningNote.tsx
      SearchNote.tsx
      CodeBlock.tsx
      StatusBar.tsx
      EmptyHint.tsx
      StreamingMessage.tsx
    styles.css           # CSS 变量、明暗主题、字号
  test/
    fixtures.ts
    *.test.tsx
```

改动：

- `Feral/Features/Chat/ChatView.swift`：把 `ChatTranscript` 换成 `ChatWebTranscript`，去掉 `ChatFailureBanner` 与「正在联网搜索…」的 HStack；页面只留 `ChatWebTranscript` + `ChatComposer` + 工具栏与 sheet。
- `Makefile`：新增 `web`、`web-test`、`web-dev`、`web-check`；`build` / `test` / `install` 先构建 Web 产物。
- `project.yml`：在 `Feral` target 的 `sources` 里 `excludes` 旧渲染文件，在 `FeralTests` target 里 `excludes` `MarkdownParserTests.swift`。文件留在磁盘上，但不进工程、不参与编译与测试。
- `README`：当前架构描述从原生 Markdown 渲染改为 WebView 渲染，并注明旧实现保留、未编译、未引用，以及回滚要 revert 哪两个提交。

保留文件但不参与编译（本次不改这些文件的内容）：

- `Feral/Features/Chat/ChatTranscript.swift`（含 `Bubble`、`SearchNote`、`TypingIndicator`、`CollapsibleNote`、`bubbleBackground`）
- `Feral/Features/Chat/ChatFailureBanner.swift`
- `Feral/Features/Chat/MarkdownText.swift`
- `Feral/Core/Markdown/MarkdownParser.swift`
- `FeralTests/MarkdownParserTests.swift`

这些文件留在原路径，通过 `project.yml` 的 `excludes` 排除：不参与编译、不运行测试，也不出现在 Xcode 工程里。清理留到后续单独一次改动。

### 回滚与加载失败

- 回滚方式：`git revert` 两个提交——切换 `ChatView` 的那次，以及 `project.yml` 加排除的那次。引用、失败横幅、搜索行和编译配置一起回来；旧文件内容从未动过。
- 不做运行时降级到旧渲染器，否则就重新引用了它，违背本次「只是不引用」的约束。
- `chat.html` 本地加载失败（文件缺失或损坏）时，显示一个最小的 SwiftUI 错误页 + 「重试」按钮；重试即重建 WebView，不退回旧渲染。
- 旧实现的删除是后续独立改动，本次不设时间点。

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

附件图片不进入 JSON：快照只带 `attachmentId`，Web 侧用 `<img src="feral-attachment://<id>">`，由 `WKURLSchemeHandler` 从已发送的附件字节里取图。首次请求时降到长边 720px、JPEG 0.7，按附件 id 缓存（`NSCache`），避免把 2048px 原图塞进 180pt 的显示位，也避免 `reset` 携带几 MB 的 base64。未知 id 返回 404，不暴露文件路径。文本附件只传文件名与 kind，不传正文（现有界面也只显示文件名 chip）。

这样 `reset` 的体积只跟消息条数有关，与图片大小无关；图片由 WebKit 按可见性懒加载，滚动到才解码。

### 重同步与失败恢复

- `ready` 不是一次性握手，而是重同步信号：桥接丢掉 `lastSentIDs`，重发 `reset`（完整 messages、theme、fontScale），再补 `stream` 与 `status`。首次加载的空会话也走同一条路径。
- `evaluateJavaScript` 抛错时置 `needsFullReset = true`，下一次成功发送前先 `reset`，避免 id 列表还对得上、页面却已经空了。
- 实现 `webViewWebContentProcessDidTerminate`：重新 `loadFileURL`；加载后的 `ready` 自然触发上面的重同步。
- 不缓存整份快照：`updateUIView` 随时能拿到当前状态，重发当前值比维护一份可能过期的镜像更稳。

### 桥接协议

Swift → JS，统一入口 `window.feral.receive(command)`：

| 命令 | 负载 | 用途 |
| --- | --- | --- |
| `reset` | `{ messages: [Message], theme, fontScale }` | 启动、切会话、重载 |
| `append` | `{ messages: [Message] }` | 新消息落库 |
| `stream` | `{ text, reasoning, active }` | 流式正文与思考；`active: false` 表示清掉流式气泡 |
| `status` | `{ searching: Bool, failure: String? }` | 搜索中提示与失败提示 |
| `theme` | `{ theme, fontScale }` | 深色/浅色与动态字体变化 |

`Message` 快照字段：`id`、`role`（`user` / `assistant`）、`content`、`reasoning`、`createdAt`、`searchHits[]`、`attachments[]`。附件字段：`id`、`kind`（`image` / `textFile`）、`fileName`、`url`（仅图片，形如 `feral-attachment://<id>`）。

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
- 发送失败（页面未就绪、JS 异常）只记录日志，不阻塞输入；置 `needsFullReset`，由下一次 `ready` 或下一次成功发送触发全量重同步。

### Web 侧渲染

#### 状态与桥接

- `bridge.ts` 提供 `createBridge({ post })`：App 里 `post` 走 `window.webkit.messageHandlers.feral`；测试里注入 spy。`window.feral.receive` 只是桥接实例的入口。
- `store.ts` 是纯 reducer（`applyCommand(state, command)`），React 只订阅状态。命令回放因此可以直接单测，不需要渲染。
- 组件无副作用；`CodeBlock`、`StatusBar`、链接点击只调用桥接的 `post`。

#### Markdown 管线

1. `marked.parse(content, { gfm: true, breaks: true })`。`breaks: true` 是为了保持现有行为：中文回复里单换行就是换行。
2. `DOMPurify.sanitize`，白名单式配置：允许常规排版标签、表格、`pre/code`、`a`；`img` 不放行（模型输出里的图片一律丢弃，避免远程加载与追踪）；禁止 `script/style/iframe/object/embed` 与所有事件属性；链接只允许 http/https。
3. 经 `dangerouslySetInnerHTML` 写入，写入前已 sanitize；React 不会执行模型提供的脚本。
4. 写入后对该气泡内的 `pre code` 调 `hljs.highlightElement`。流式气泡每次更新只重渲染最后一个气泡，已落库消息不重渲染。

#### 消息呈现

- 用户：右对齐，最大宽度约 78%，强调色淡底、圆角；附件在内容上方；气泡内纯文本按段落保留换行（不跑 Markdown，保持现有「用户原话直出」的行为）。
- 助手：全宽、无背景；有思考内容时上方渲染折叠块「思考过程」（流式时标题为「思考中…」且默认展开）；正文走 Markdown。
- 搜索命中挂在对应的用户消息下方（与现在一致），折叠块标题「搜索了 N 条结果」，展开显示标题、链接、摘要。
- 代码块：右上角复制按钮，语言标签，横向滚动。
- 流式且正文为空时显示「正在生成…」占位。

#### 页面级状态（都在滚动区之外，固定在 WebView 底部）

- 空会话：一行灰色提示，沿用现有文案「问点什么吧，比如「帮我写一段周报开头」。」。
- 搜索中：spinner + 「正在联网搜索…」，由 `status.searching` 控制显隐。
- 失败：警告图标 + 文案 + `×`，由 `status.failure` 控制；点整行或 `×` 发 `dismissFailure`。

布局上 WebView 是一个 flex 列：上方可滚动的消息区，下方固定的状态区；状态区没有内容时不占高度，保证紧贴 SwiftUI 输入框。

#### 滚动

- 新内容到达时，若用户距底部小于约 80px，自动贴底；否则保持不动并显示「回到底部」浮动按钮。
- 视口变化（键盘弹出/收起、状态区出现或消失）也要处理：用 `ResizeObserver` 观察滚动容器与内容，若之前处于贴底状态，在下一帧重新贴底，否则保持当前位置。
- 会话切换 / `reset` 后直接贴底。
- `prefers-reduced-motion` 时关闭平滑滚动。
- 贴底判定做成 `scroll.ts` 里的纯函数，单测覆盖，不依赖真实布局。

#### 主题与字体

- Swift 传入 `theme`（`light` / `dark`）与 `fontScale`（以 `.body` 为基准的缩放系数，来自 `UIFontMetrics`）；CSS 变量控制字号与配色，代码字体不随正文字号放大。
- 监听 `UIContentSizeCategory.didChangeNotification` 与 `colorScheme` 变化，重新推送 `theme`。
- 正文字体用 `-apple-system`，代码用 `ui-monospace`，保持系统观感。

#### 可访问性

- 用语义标签（`article` / `section` / `h1..h6` / `ul` / `ol` / `blockquote` / `table`）；气泡不是 `button`，不拦截 VoiceOver。
- 复制按钮、回到底部按钮加 `aria-label`。
- 文本可选中：`-webkit-user-select: text`。

### 构建与资源打包

- `web/` 是唯一构建入口：`npm run build` 调 Vite，`vite-plugin-singlefile` 把 React、markdown、高亮、样式全部内联成一个 `Feral/Resources/ChatWeb/chat.html`。
- 产物**提交入库**，这样只用 Xcode 构建、不开 Node 也能跑；改了 `web/` 之后必须重新构建并一起提交。
- `Makefile`：
  - `make web`：安装依赖（用戳文件跳过重复 `npm ci`）并构建产物。
  - `make web-test`：`npm test`（Vitest）。
  - `make web-dev`：起 Vite dev server，用内置假数据调样式与交互。
  - `make web-check`：重新构建后 `git diff --exit-code -- Feral/Resources/ChatWeb/chat.html`，防止产物过期。
  - `build` / `test` / `install` 依赖 `web`。
- XcodeGen 仍然只认 `Feral/Resources/ChatWeb/chat.html` 一个文件，不需要改 `project.yml` 的资源规则。
- Swift 用 `Bundle.main.url(forResource: "chat", withExtension: "html")` 找页面，再 `loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())`。XcodeGen 默认把资源文件平铺进 bundle 根，不保留 `ChatWeb/` 子目录；若实际保留了子目录，再加一次 `subdirectory: "ChatWeb"` 的兜底查找。产物是单文件，不需要额外读取权限。
- 配置：`isOpaque = false`、`backgroundColor = .clear`、`scrollView.contentInsetAdjustmentBehavior = .never`，避免白闪与双重安全区；Debug 下 `isInspectable = true`。

### 测试与验证

Swift 单元测试：

- `TranscriptSnapshot` 编码：角色映射、搜索命中、图片只带 `feral-attachment://<id>`、文本附件只带文件名。
- diff：前缀追加、全量替换、id 相同不发。
- `AttachmentSchemeHandler`：合法 id 返回图片、未知 id 返回 404、缩略图缓存命中不重复解码。
- 保留现有 `ChatStoreIntegrationTests` 等，不触碰。

Web 测试（Vitest + jsdom + Testing Library）：

- `markdown.ts`：GFM 表格/引用/嵌套列表/任务列表、`breaks` 行为、XSS 用例（`<script>`、事件属性、`javascript:` 链接、`img` 一律被清掉）。
- `store.ts`：`reset` / `append` / `stream` / `status` / `theme` 的命令回放，顺序与幂等。
- 组件：用户消息有气泡、助手消息无气泡；思考折叠；搜索命中折叠；流式占位；空会话；失败提示点击发 `dismissFailure`；代码复制发 `copyCode`；链接点击发 `openLink`；非 http(s) 不发。
- `scroll.ts`：贴底阈值、「用户已上滚」判定，以及视口变化时是否重新贴底。
- 协议共用一份 fixture：`FeralTests/Fixtures/transcript-protocol.json`。Swift 测试用生产编码器（`.sortedKeys`、日期用 epoch 毫秒）编码同一份样例并与之逐字节比较；Vitest 读同一个文件回放到 reducer 并断言渲染。任一侧改了字段名都会在另一侧失败。
- 假数据页：`npm run dev` / `test/fixtures.ts` 共用一套 fixture，既能浏览器里看，也能测试用。

手动检查清单：

- 浅色/深色切换、动态字体最大档。
- 表格、引用、嵌套列表、任务列表、删除线。
- 代码块高亮、横向滚动、复制。
- 长回复流式：不闪、不卡、贴底；上滚后不被拽回。
- 思考过程折叠；搜索命中折叠。
- 失败提示出现、点掉后消失；搜索中提示随阶段出现与消失。
- 用户气泡与助手全宽样式；图片与文本附件。
- 图片经 `feral-attachment://` 加载：首次出现、滚动回收再出现、切会话后重启都正常；未知 id 不崩。
- 切会话、开新会话、删会话、杀进程重启。
- 链接在外部打开；非 http(s) 链接无效。
- VoiceOver 阅读顺序；长按选择复制。
- 空会话提示由 Web 正确显示，且不触发 WebView 反复加载。

## 实施顺序

1. 搭 `web/` 工程（React + TS + Vite + Vitest），用 fixture 在浏览器里先跑通消息、气泡、Markdown、状态条。
2. 加 `TranscriptSnapshot` 与 diff，补 Swift 单元测试（纯 Swift，不动界面）。
3. 配 `vite-plugin-singlefile` 与 Makefile 目标，把产物落到 `Feral/Resources/ChatWeb/chat.html`。
4. 加桥接骨架与附件 scheme handler，在模拟器里跑通加载、`ready`、`reset`、图片。
5. 把 `ChatView` 对 `ChatTranscript` 的引用换成 `ChatWebTranscript`，并把空会话提示、失败提示、搜索中提示一并移入 Web。
6. 接流式与主题/字体推送，调节流与滚动。
7. 确认旧实现已退出引用链、编译与测试（文件保留），更新 README。
8. 跑 `make web-test`、`make test` 与完整手动清单。

## 已知风险

- WebView 首次加载有可见延迟；用透明背景与提前创建缓解，但不保证完全无闪。
- 超长会话全量 DOM 可能变慢；先不虚拟化，若出现卡顿再按窗口化处理。
- 动态字体、VoiceOver、系统查找在 WebView 内需要逐项验证，不能假设与原生一致。
- 产物入库会带来一次性的构建产物 diff；`make web-check` 用来防止源码与产物不一致。
- 内联产物预计几百 KB；本地加载没问题，但会增大 App 包体。
- 两套工具链（Swift + TS）意味着测试要分两条命令跑；README 与 Makefile 必须写清楚。
- 新旧两套渲染代码并存；旧实现不参与编译、旧测试不跑，代码会随时间失效。回滚时要确认它仍能对着当时的模型编译。README 要标明 legacy，避免后来者误改错的那份。
- `feral-attachment://` 自定义 scheme 需要尽早验证；若 WebKit 拒绝在 `file://` 页面里加载自定义 scheme，退回「缩略图 data URL + 单条会话图片总量上限」的方案，而不是退回原图 base64。
- `marked` / `highlight.js` / `vite-plugin-singlefile` 版本升级可能改变输出；用 lockfile 固定，并在 README 记录升级方式。
- 流式节流间隔需要实测调整；50ms 是起点。

## 留给 builder 的决定

- React 版本与 Vite / Vitest 具体版本，以及是否用 Preact 进一步压体积。
- 具体 CSS 视觉细节（间距、圆角、气泡最大宽度、代码块配色）。
- 节流间隔与滚动阈值。
- 是否在 App 启动时预创建 WebView。
- 是否需要 Playwright WebKit 冒烟测试（真 WebKit 布局/滚动）。
- 是否需要为超长会话引入窗口化。
