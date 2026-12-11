# 原生聊天流（MarkdownUI）设计

- 日期：2026-12-02
- 状态：待批准

## 意图

聊天流在 2026-11-27 改由 WKWebView 渲染（`ChatWebTranscript` + `web/` React 页面）。上线后实际用下来，滚动手感、渲染速度、观感都不如原生：Web 侧每个流式增量都要重走 Markdown + 高亮，旧原生实现则是每个 token 触发一次带动画的 `scrollTo`，用户上滑会被拽回底部。两者根因相同——没有节流、没有解析缓存、无条件贴底。

这次回到 SwiftUI 原生渲染，并用 MarkdownUI 承接 GFM（表格、引用、嵌套列表、任务列表、删除线、代码块），不再自研解析器。本次的重点不是「把旧实现接回来」，而是把**流式节流、解析缓存、贴底判定**做对，同时把视觉做到系统原生水准。

## 目标

- 消息流、空会话提示、生成中占位、失败提示回到 SwiftUI；`ChatComposer` 与工具栏不动。
- 支持 GFM：表格、引用、嵌套/任务列表、删除线、围栏代码块、代码语法高亮。
- 流式更新固定到 ≤ 10Hz（间隔约 80–100ms），已落库消息的 Markdown 只解析一次并缓存。
- 贴底行为：仅在用户位于底部附近时跟随；用户上滑立即脱离；显示「回到底部」按钮；流式跟随不带动画。
- 观感：系统字体、动态字号、深色模式、SF Symbols、系统材质；代码块、表格、引用有明确的卡片化样式。
- 删除 `web/` 整套（React 源码、构建产物、WKWebView 桥接、相关测试与 Makefile 目标），仓库只保留一套渲染实现。
- Swift 单元测试覆盖节流策略、贴底判定、解析缓存与资源清单。

## 非目标

- 不做消息虚拟化/分页；先依赖 `LazyVStack`，长会话卡顿再单独处理。
- 不改 `ChatStore` 的请求、流式协议与持久化语义（只增加 UI 侧的节流刷新）。
- 不做 KaTeX；Mermaid 图表后来补上了：`mermaid` 围栏用 Pele 在共享离屏 WKWebView 里渲染，
  聊天流和 Computer 页面共用（见 `Feral/Core/Mermaid/`）。
- 不自动加载模型输出里的远程图片：默认只显示占位，用户点按后才请求（见「图片」一节）。
- 不保留 WebView 的运行时回滚路径。删除前把当前 Web 实现切到备份分支 `backup/web-chat-transcript` 并推到 origin，需要找回时从该分支取。

## 反目标

- 每条消息一个 WKWebView 拼列表。
- 每次渲染重新解析全部历史消息。
- 流式时用带动画的 `scrollTo` 强制贴底。
- Web 与原生两套渲染同时存在、靠开关切换。

## 约束

- iOS 17.0+、iPhone 竖屏、Swift 5、XcodeGen 生成工程；`.xcodeproj` 不入库。
- SPM 依赖通过 SSH 拉取（全局 `insteadOf` 把 `https://github.com/` 改写为 `ssh://git@github.com/`）；传递依赖也走这条规则。
- `MarkdownUI` 固定 `2.4.1`：支持 iOS 15+，依赖 `swift-cmark`（cmark-gfm）与 `NetworkImage`；提供 `MarkdownContent`（预解析，`Equatable`）、可替换的 `Theme`、`ImageProvider`、`CodeSyntaxHighlighter` 与 `BlockStyle`。
- `Highlightr` 固定 `2.3.0`，基于 JavaScriptCore + 内置 highlight.js，支持多语言；作为可选的代码高亮实现。
- 模型输出是不可信文本；链接、图片、HTML 都要按不可信内容处理。
- `ChatStore` 目前每收到一个 delta 就改 `streamingText` / `streamingReasoning`（`@Observable`），视图每 token 刷新一次。

## 方案

### A. 原生自研分块器（弃）

恢复并扩展 `MarkdownParser` 到表格、引用、任务列表、嵌套列表，配合缓存与贴底改造。

- 好处：零新依赖，渲染完全可控，解析结果可精确缓存。
- 弃因：用户选择用成熟库；自研解析器的边界（表格对齐、嵌套列表、围栏变体）要长期靠测试兜，收益不如直接用 GFM 实现。

### B. 原生 + MarkdownUI（选定）

`Markdown(MarkdownContent(...))` 渲染助手消息；最终消息解析一次并缓存，流式消息按节流后的文本解析。滚动与状态条回到 SwiftUI。

- 好处：GFM 开箱即用，主题 API 能覆盖文字、标题、列表、表格、引用、代码块等元素；`MarkdownContent` 预解析就是天然的缓存单位；视觉仍由 SwiftUI 控制，能做到「原生观感」。
- 代价：引入 SPM 依赖；MarkdownUI 无内置文本选中与代码高亮，需要自己补；长消息的视图开销高于手写分块。

#### B1. 代码高亮：Highlightr（选定）

- `Highlightr` 支持多种语言，和 MarkdownUI 常见组合一致；自定义代码块视图异步高亮并缓存结果。
- 备选 `Splash` 只支持 Swift，覆盖不了对话里常见的 JSON/Python/JS/SQL，故不选。
- 备选「不做高亮」会丢掉 Web 已有能力，与「UI 精美」目标冲突，故不选。

### C. 原生 + swift-markdown 解析 + 自绘（弃）

用 Apple 的 `swift-markdown` 解析、自己把 AST 映射成 SwiftUI 视图。

- 好处：解析正确性有保障，渲染完全可控。
- 弃因：AST → View 的映射量与方案 B 的主题定制接近，却拿不到 MarkdownUI 现成的主题、表格样式与生态；用户已选 B。

## 设计

### 删除：WebView 渲染栈

删除前先确认备份分支 `backup/web-chat-transcript` 存在且已推送（基于切换 WebView 后的 master，含完整 `web/`、桥接代码与测试）。删除完成后工作区只保留原生实现。

删除以下文件与目录，不保留副本：

- `web/`（React + Vite 源码、测试、依赖锁文件）
- `Feral/Resources/ChatWeb/chat.html`
- `Feral/Features/Chat/ChatWebTranscript.swift`
- `Feral/Features/Chat/AttachmentSchemeHandler.swift`
- `Feral/Features/Chat/TranscriptSnapshot.swift`
- `Feral/Features/Chat/TranscriptCommandPump.swift`
- `Feral/Features/Chat/TranscriptSyncPlanner.swift`
- `FeralTests/ChatWebTranscriptResourceTests.swift`
- `FeralTests/AttachmentSchemeHandlerTests.swift`
- `FeralTests/TranscriptSnapshotTests.swift`
- `FeralTests/TranscriptCommandPumpTests.swift`
- `FeralTests/TranscriptSyncPlannerTests.swift`
- `FeralTests/TranscriptCommandEncodingTests.swift`
- `FeralTests/TranscriptProtocolFixtureTests.swift`
- `FeralTests/Fixtures/transcript-protocol.json`

同时清理：

- `Makefile`：`web`、`web-test`、`web-dev`、`web-check` 目标与 `WEB_DEPS`，以及 `build` / `test` / `install` 对 `web` 的依赖。
- `project.yml`：`Feral` target 里对旧渲染文件的 excludes 全部移除（文件本身也删）；`FeralTests` 对 `MarkdownParserTests.swift` 的 excludes 移除。
- `README.md`：删掉 Web 聊天页章节与构建说明，架构图改为原生渲染。
- 旧设计/计划文档保持原样（历史记录），不修改。

### 删除：被 MarkdownUI 取代的旧渲染

- `Feral/Core/Markdown/MarkdownParser.swift`
- `Feral/Features/Chat/MarkdownText.swift`
- `FeralTests/MarkdownParserTests.swift`

### 保留并改造

- `Feral/Features/Chat/ChatTranscript.swift`：保留 `CollapsibleNote`、`TypingIndicator`、搜索命中折叠与附件行的结构；消息行按新排版重写（见下）；滚动与空提示、状态条重做。
- `Feral/Features/Chat/ChatFailureBanner.swift`：恢复编译，放在滚动区与输入框之间。
- `ChatView.swift`：`ChatWebTranscript` 换回 `ChatTranscript`，补回 `ChatFailureBanner` 与「正在联网搜索…」状态行；其余逻辑不动。

### 渲染管线

- 新增 `Feral/Features/Chat/MarkdownContentCache.swift`：按消息 `id` 缓存 `MarkdownContent`，只在消息首次出现时解析；`reload()`、切会话、删消息后按 id 自然失效（或显式清理）。
- 助手消息：**全宽、无气泡**，左右各留 16pt，`Markdown(cache.content(for: message))`；表格和代码块因此能用满可用宽度。
- 用户消息：右侧淡强调色气泡（最宽约 78%），纯文本，不跑 Markdown（与当前行为一致）。
- 流式气泡：全宽无气泡，用节流后的 `streamingText` 构造 `MarkdownContent`；思考内容仍用纯 `Text`，不做 Markdown 解析；`isSearching` 为真时不显示「正在生成…」。
- 单换行保留为真实换行：`.markdownSoftBreakMode(.lineBreak)`，与现在 Web 的 `breaks: true` 和旧原生行为一致。
- 空会话提示「尽管问」：居中显示。
- 消息容器开启 `.textSelection(.enabled)`；链接通过 `.environment(\.openURL, ...)` 只允许 `http` / `https`，其余忽略。
- 附件：沿用现有原生实现（`UIImage` 缩略图、文件名 chip），不进入 Markdown。

### 图片（点击后加载）

模型输出是不可信内容，不能因为渲染一条回复就替模型向任意地址发请求。策略是「默认不请求，点击才加载」，并按 MarkdownUI 的能力分两类处理：

- **块级图片**（`![]()` 独占一行）：自定义 `ImageProvider` 渲染占位卡片——photo 图标、目标域名、「轻点加载」；点按后才用 `URLSession` 请求并显示，结果按 URL 缓存在 `NSCache`。加载失败显示「加载失败 · 重试」，可点开原链接。只接受 `http` / `https`。
- **行内图片**（句子中间）：MarkdownUI 的 `InlineImageProvider` 由 `Text` 在出现时自动加载，没有点击回调，无法做到「点击才加载」。因此渲染前做一次预处理：跳过围栏代码块，把行内 `![说明](url)` 改写成 `[🖼 说明](url)` 链接，点按后用系统浏览器打开，应用本身仍不发请求。
- 不使用默认的 `DefaultImageProvider` / `DefaultInlineImageProvider`（两者都会直接走网络）。
- 预处理后的字符串与 `MarkdownContent` 一起进缓存；预处理是纯函数，单测覆盖行内/块级判定、代码块跳过、非 http(s) 处理。

### 视觉（对齐参考图）

- 全局强调色改为淡蓝；用户气泡用强调色 14% 底色、20pt 圆角、14×10 内边距，最宽 80%。
- 助手消息全宽无气泡，正文略放大（`.em(1.03)`）、行距与段间距放宽。
- 思考过程：灰色「已思考（用时 N 秒）」+ 右/下箭头，不用胶囊；展开为浅灰圆角面板。用时从收流开始算到第一个正文增量，存 `reasoningSeconds`。
- 输入区：iOS 26+ 使用 `glassEffect(.regular.tint(systemBackground.opacity(0.25)))`，低版本用 `.regularMaterial` 叠加 55% `systemBackground`；30pt 圆角，后方正文以模糊色块透出。键盘弹起时 composer 额外提供 24pt 不透明系统底色，键盘收起时不占高度。
- 免责声明由消息列表底部的 `ChatDisclaimerBar` 负责，不属于输入卡片；有内容且键盘收起时显示，使用 85% `systemBackground` 半透明背景，正文可以穿入下方。
- 「回到底部」：40pt 圆形材质按钮 + 向下箭头，浮在输入框右上方。
- 工具栏：左侧圆形描边菜单按钮；右侧一个描边胶囊装「新会话 + 设置」；标题显示当前会话名（第一条提问），空会话显示「对话」。

### 主题与组件

- 新增 `Feral/Features/Chat/FeralMarkdownTheme.swift`：基于 `Theme.basic` 派生，统一定义正文/标题字号与字重、段落间距、列表缩进、链接色、引用竖条、表格边框与表头底色、代码块字体与配色。
- 代码块：自定义 `BlockStyle<CodeBlockConfiguration>`，渲染为卡片——顶部语言标签 + 复制按钮，内容横向滚动、等宽字体。
  - 高亮只在消息落库后做：流式期间代码块只显示纯等宽文本，不在增量文本上启动高亮任务，避免缓存永不命中、JavaScriptCore 反复计算。
  - 高亮：`Highlightr` 异步执行，缓存 key 为「语言 + 代码内容 + 深浅色」；高亮结果去掉字体属性，字号交给主题的等宽字体跟随 Dynamic Type，颜色随深浅色切换。超长代码（阈值如 8KB）或高亮失败时退回纯等宽文本，不阻塞滚动。
  - 复制：`UIPasteboard.general.string` + 触感反馈（`UINotificationFeedbackGenerator`）。
- 表格：交给 MarkdownUI 主题控制边框/间距；超宽表格在卡片内横向滚动（若 MarkdownUI 不提供横向滚动，则用 `ScrollView(.horizontal)` 包住单条消息的表格渲染，builder 可决定具体做法）。
- 深色/浅色随系统；字号全部跟随 Dynamic Type，不写死 `font(.system(size:))`。

### 流式节流

- 在 `ChatStore` 内增加 `StreamUpdateThrottle`：delta 先进入缓冲，最多每 80ms 把**最新完整文本**同步到 `streamingText` / `streamingReasoning`；流结束、取消、报错前强制 flush 一次。
- 阈值策略做成纯值类型（可注入当前时间），单测覆盖：首次刷新立即、间隔内合并、强制 flush、结束后清空。
- 视图层不再额外节流；`ChatStore` 仍是唯一状态源。
- `commitAnswer()` / `finishPartial()` 之前调用 flush，保证落库内容完整。

### 滚动

- `ChatTranscript` 使用 `ScrollView` + `LazyVStack`，底部放 0 高度的锚点视图。
- 聊天流通过 `safeAreaInset(edge: .bottom)` 装配输入区（失败横幅 + 输入框），由 SwiftUI 统一处理滚动内容 inset 与键盘。声明是消息列表的底部覆盖层，仅覆盖层忽略 `.container` 底部安全区。滚到头时最后一条停在输入框上方，滚动过程中消息从输入框和声明后面穿过。
- 跟随策略抽成纯类型 `ScrollFollowController`（可单测）：
  - 默认跟随底部；距底 ≤ 60pt 视为在底部。
  - 用户拖动导致距底 > 60pt 时脱离；回到底部 60pt 内自动重新跟随。
  - 跟随状态下新内容到达：直接 `scrollTo(anchor, anchor: .bottom)`，**不加动画**。
  - 非跟随状态下新内容到达：不滚动，显示「回到底部」浮动按钮；点按后恢复跟随并平滑滚到底。
  - 用户主动发送新消息：强制回到跟随并滚到底。
  - 切换会话 / `reload()` / 开新会话：重置为跟随状态，并直接跳到底部（无动画）；历史会话打开时不应该停在顶部或保留上一次的脱离状态。
- 距底检测：iOS 18+ 用 `.onScrollGeometryChange`；iOS 17 用底部锚点的 `GeometryReader` + `PreferenceKey`（仅在滚动时更新）作为兜底。两者都只驱动 `ScrollFollowController`，不直接改布局。
- `.scrollDismissesKeyboard(.interactively)`；键盘弹起时若处于跟随状态，保持贴底。
- 流式气泡高度变化导致的布局抖动：依靠不带动画的贴底与稳定 id 规避；若仍抖动，优先把流式气泡的解析频率降到 6–8Hz。

### 状态与提示

- 搜索阶段不单独显示状态行：用户消息已经上屏，输入框右侧的发送键位置显示 spinner（`ChatComposer` 现有行为），搜完再进入流式生成。
- 等待首个内容时只显示一个 spinner（不带「正在生成…」文字）；搜索期间不显示这个占位。一旦出现正文、思考或搜索结果，spinner 立即让位给真实内容。
- 失败：`ChatFailureBanner` 同上位置，点按调用 `store.dismissFailure()`。
- 锁屏 / 退到后台：取消在途请求并按「被中断」收尾，不弹网络错误、不落半截回答；回到前台自动重发同一轮（不重复用户消息，沿用历史）。只有前台的真实网络失败才显示失败提示。
- 空会话：仅当 `messages.isEmpty && !isSending` 时显示居中提示「尽管问」。

### 测试与验证

Swift 单元测试（`FeralTests`）：

- `StreamUpdateThrottle`：首帧立即、窗口内合并、到点刷新、强制 flush、清空。
- `ScrollFollowController`：阈值判定、上滑脱离、回到底部恢复、非跟随时内容增长不滚动、发送消息强制跟随。
- `MarkdownContentCache`：命中不重复解析、同 id 内容不变、切会话后不串数据。
- 图片预处理：独占一行的图片保留给占位卡片、行内图片转链接、围栏代码块内不改写、非 http(s) 不可点。
- 图片加载状态：点击前不产生请求（用注入的 loader 断言调用次数）、成功后缓存命中、失败可重试。
- 高亮缓存：同语言/内容/主题/字号命中；换深浅色或字号档位后不命中；超长代码走降级分支。
- `ChatStoreIntegrationTests` 增补：流式结束后 `streamingText` 为空、落库内容与最后 flush 一致。
- 不再有 Web 资源/桥接测试。

手动清单：

- 长回复流式：不闪、不卡、贴底；上滑后不被拽回；「回到底部」可见、点按回底。
- 键盘弹起/收起、切换会话、新会话、杀进程重启。
- 表格、引用、嵌套列表、任务列表、删除线。
- 代码块高亮、横向滚动、复制、超长代码降级。
- 深色/浅色、动态字号最大档、VoiceOver 阅读顺序、长按选中复制。
- 链接在外部打开；非 http(s) 链接无效。
- 块级图片：加载前不产生请求（代理确认），点按后正常显示，失败可重试；行内图片显示为可点链接，点按跳浏览器。
- 失败提示的位置、出现与消失；生成中的 spinner 只在等待首个增量时出现。
- 图片/文本附件显示；停止生成保留已收到内容。

命令：`make test`（模拟器单测）、`make run`（真机手感与滚动验证）、Instruments 观察流式时的主线程占用。

## 实施顺序

1. 加 `MarkdownUI` / `Highlightr` 依赖并 `make generate`，确认 SPM 解析与编译通过（先失败早处理网络问题）。
2. 删除 WebView 栈与旧 Markdown 渲染文件，清理 `project.yml`、`Makefile`、README。
3. 恢复 `ChatView` → `ChatTranscript` 链路，先让纯文本与附件跑通。
4. 接 MarkdownUI 渲染 + `MarkdownContentCache` + 主题 + 代码块卡片。
5. 加 `StreamUpdateThrottle`，流式与落库测试。
6. 加 `ScrollFollowController` 与「回到底部」，按手动清单调节手感。
7. 补测试，跑 `make test` 与真机手动清单。

## 已知风险

- SPM 传递依赖（`swift-cmark`、`NetworkImage`）用 https 地址声明，依赖全局 `insteadOf` 改写；如果某台机器没有该配置会解析失败。失败时在 `project.yml` 中改用 SSH URL 不可行（传递依赖写死），需要在本机补 `insteadOf` 或 vendor 依赖。
- `Highlightr` 首次初始化要加载 highlight.js，可能需要 100–200ms；用后台任务 + 缓存 + 长代码降级规避，不能阻塞主线程。
- MarkdownUI 没有内置文本选中；`.textSelection` 在多个 `Text` 之间是分段选择，跨段复制体验不如 Web，需要手测确认可接受。
- 表格过宽时可能撑破气泡；用横向滚动兜底。
- `LazyVStack` + 动态高度在流式时可能出现位置跳动；若出现，降频或给流式气泡固定宽度/最大高度。
- 旧 `ChatTranscript` 的滚动逻辑（每次内容变化都 `scrollTo`）是问题根源之一，必须整体替换，不能只换 Markdown 渲染。
- 删除 Web 栈后没有运行时回滚路径；出问题可以 revert 本次提交，或从 `backup/web-chat-transcript` 分支取回整份 Web 实现。
- 点击后才加载只是把请求变成用户主动，点开之后对方仍看得到请求来源；占位卡片会显示目标域名，让用户先判断是否可信。
- 行内图片转链接的预处理只覆盖 `![说明](url)` 写法和围栏代码块；引用式图片（`![说明][ref]`）按普通文本处理，不请求也不显示图片。

## 留给 builder 的决定

- 主题的具体数值（字号、行距、圆角、间距、代码配色、表格样式）。
- 节流间隔（80ms 起步，按真机手感在 60–120ms 内调）。
- 超长代码的高亮阈值与降级表现。
- iOS 17 兜底的距底检测实现细节（PreferenceKey vs `UIScrollView` introspection）。
- 表格是否整体横向滚动，还是按单元格换行。
- 解析缓存的淘汰策略（按会话、按消息数或按内存警告）。
