# KimiKit 抽取与 Kimi Code / 本地 Chat 增强实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 把 Kimi Code 协议/认证/客户端/状态逻辑抽成独立本地 SPM 包 `Packages/KimiKit`（不单独建 git 仓库、不 push），修掉所有已核实线上 bug，落地 KAP 原生高价值能力；同时在 Feral 本地 Chat 落地滚动压缩、链接抓取、技能胶囊等增强。

**Architecture:**
- 轨道 K（主 checkout `/Users/fitz/REPO/feral` 分支 `master`）：`Packages/KimiKit` 纯 Swift 包（iOS 17+/macOS 14+，零外部依赖，`swift test` 在 macOS 跑）+ Feral 侧薄桥接（`RemoteAPI` + `KimiFeatureAPI`）与 Remote UI。
- 轨道 C（独立 worktree `/Users/fitz/REPO/feral-worktrees/local-chat`，分支 `feat/local-chat-insights`，基于初始 `master e53e4fd`）：只改本地 Chat 相关目录，不碰任何 `Remote*`、`Packages/`、`project.yml`、`SettingSheet.swift`；轨道 C 完成后 merge 回 `master`（文件无交集，预期零冲突）。

**Tech Stack:** Swift 5.10（包）/ 5.0（App）、SwiftUI（iOS 26 SDK，Xcode 27）、SwiftData、swift-testing（包与 App 测试统一 `import Testing`）、XCTest（`StreamTTSCore` 保持原样）、Foundation/Security/CryptoKit、SPM + XcodeGen。

**Spec:** `docs/superpowers/specs/2026-12-23-kimi-kit-and-insights-design.md`（所有 wire 契约、版本门、relay 约束、字段映射规则以此为准）

## Global Constraints

- **绝不 `git push`**，不建任何远程仓库，不为 `Packages/KimiKit` 单独 `git init`。
- **主线 checkout 的所有 `git add` / `git commit` 只由主控（coordinator）执行**。轨道 K 子代理只写代码、跑测试、写报告到指定文件，不运行 git 写命令（不 `git add`/`git commit`/`git checkout`/`git reset`）。轨道 C 在独立 worktree 分支上可自行 `git add <具体路径>` / `git commit`（禁止 `git add -A`，禁止改 worktree 外的文件）。
- 不改 SwiftData 已有模型类名 `KimiChatMessage`、`ChatAttachment`（只可加可选字段带默认值，新模型注册进 `FeralSchema.models`）。
- Kimi 包内所有源码路由字符串出现 `::` 转义时，**实际 HTTP URL 一律单冒号 `:`**（`/api/v1/fs:browse`、`/api/v1/fs:mkdir`、`/api/v1/prompts:steer` 路径为 `/api/v1/sessions/{id}/prompts:steer`、`/api/v1/sessions:import` 等）。
- 所有 Kimi `KimiKit` 公开类型以 `Kimi` 前缀命名（包内枚举如 `KimiRegion` 等），值类型 `Sendable`，业务模型不依赖 SwiftUI/UIKit（允许 `#if canImport(UIKit)` 包裹个别设备信息调用或直接用 Foundation 替代）。
- 所有 KAP `meta.capabilities` 11 个 flag 用 `Bool?` 解码，`server_version` 用数值 `major.minor` 比较；业务错误 envelope HTTP 状态多为 200，**一律按 `code` 判断业务语义**。
- 遵守 Spec §1 的产品排除边界（无 APNs、无 Live Activity、无 Share Extension、无语音通话、无 Client Tools 屏幕共享、无外接键盘快捷键、无 i18n 工程、无 Kimi `parentID` 子会话树）。
- **TDD**：每个新模块/修复先写失败测试（`import Testing`，`#expect`/`#require`），运行确认 RED，再写实现到 GREEN，最后跑包全量/相关测试套件确保无回归。
- 包测试命令：`swift test --package-path Packages/KimiKit`（或带 `--filter`）。
- 主工程测试命令（轨道 K）：
  `cd /Users/fitz/REPO/feral && xcodegen generate && xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug -destination 'platform=iOS Simulator,id=D8846BAE-EB58-49A9-8449-FB90D6B83602' -derivedDataPath .build/DerivedData -only-testing:FeralTests [-only-testing:...]`
- 轨道 C 测试命令（worktree 内）：
  `cd /Users/fitz/REPO/feral-worktrees/local-chat && xcodegen generate && xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug -destination 'platform=iOS Simulator,id=F4BFA375-DDF0-406A-A88E-85F3842CF40F' -derivedDataPath .build/DerivedDataLC -only-testing:FeralTests`

## Review Focus

1. 把 `RemoteModels`/`RemoteEvent` 共享模型改坏导致 OpenCode 或 `FakeRemoteAPI` 编译/测试回归 → 所有扩展字段带默认值，`FakeRemoteAPI` 零改或仅加默认实现，跑 `Remote*Tests` 全量。
2. Keychain 凭证格式不兼容导致用户掉登录 → 保持 `service = "com.fi2zz.feral.kimi-code"`, `account = "credential"`, JSONEncoder 默认日期策略（Double 秒）一致，测试断言编码后字段格式。
3. WS 重连后漏订子代理/btw、订阅非 0 code 永久拉黑或死循环 → 测试覆盖重连恢复 desired `agent_ids`、永久码 `[40001,40401,40930]` 与临时码区分、`task.watch` `since_offset` 恢复。
4. 并发与回调泄漏（WS 重连时旧 continuation 挂起、timer 不取消、后台 Task 循环泄漏）→ 测试与 review 重点检查 continuation resume-once、`deinit`/`close` 清理。
5. 2.7 / 2.10.2 / 2.11 跨版本行为差异（PUT vs POST、`turn_id` 有无、`aborted`、queue 帧、capabilities 缺省）→ 每个门控在 reducer/client 测试里各有正反用例。

---

## Track C：本地 Chat（worktree `/Users/fitz/REPO/feral-worktrees/local-chat`，分支 `feat/local-chat-insights`）

轨道 C 子代理依次执行 C1 → C2 → C3 → C4 → C5，每个子任务完成后在 worktree 内 `git add <自己改动的具体路径>` 并 `git commit -m "feat(chat): ..."`（本地分支，不 push）。轨道 C **绝对禁止**修改：`Feral/Core/Remote/**`、`Feral/Features/Remote/**`、`Feral/Features/Setting/**`、`Packages/**`、`project.yml`、`Makefile`、`FeralTests/Remote*Tests.swift`、`FeralTests/Kimi*Tests.swift`、`FeralTests/FakeRemoteAPI.swift`、`FeralTests/MockRemoteServer.swift`、`README.md`。测试新增文件一律命名 `FeralTests/LocalChat*Tests.swift`。

### Task C1: 滚动上下文压缩 + 历史组装与停止标记修复 + reminder 注入

**Files:**
- Create: `Feral/Core/Models/ChatContextSummary.swift`、`Feral/Core/Chat/ContextCompactor.swift`、`Feral/Features/Chat/ContextSummaryCard.swift`
- Modify: `Feral/Core/Models/FeralSchema.swift`（models 数组加 `ChatContextSummary.self`）、`Feral/Core/Chat/KimiConversationStore.swift`（如模型在此文件定义则在此加模型文件亦可，注意 `KimiChatMessage` 类名不变，加 `var wasStopped: Bool = false` 可选默认字段）、`Feral/Core/Runtime/ChatProvider.swift`（`ChatModel` 加 `contextLimit: Int? = nil`）、`Feral/Core/Runtime/ChatModelsDev.swift`（把 `limit.context` 写进 `contextLimit`）、`Feral/Features/Chat/ChatStore.swift`（`recentTurns`/prompt 组装改走 `ContextCompactor`；溢出检测自动压缩重试最多 2 次；`finishPartial` 不拼 `（已停止）` 改设 `wasStopped = true`；手动 `compactContext(instruction:)` 与运行中预约）、`Feral/Features/Chat/ChatView.swift` 或 `ChatTranscript.swift`（摘要折叠卡与已停止灰标展示，不依赖正文里有没有「（已停止）」字符串——UI 用 `message.wasStopped || message.content.hasSuffix("\n\n（已停止）")` 兼容旧记录，展示时剥掉后缀）、`Feral/Features/Chat/ConversationActionMenu.swift`（加「整理上下文…」入口，可用 alert 输入侧重）
- Test: `FeralTests/LocalChatCompactionTests.swift`

**Interfaces（Produces）:**
- `struct ContextBudget { static func estimateTokens(_ text: String) -> Int; static func limit(for model: ChatModel?) -> Int }`
- `enum ContextCompactor`：
  - `static func assembleHistory(messages: [KimiChatMessage], summary: ChatContextSummary?, contextLimit: Int) -> [LlmMessage]`（首条用户消息钉住 + 未覆盖尾部按 token 预算保留 + 纯图不发空 content + 去掉历史末尾 `（已停止）` 后缀 + 被停止轮后插 `<system-reminder>` 中断说明 + 当前请求前日期/时区 reminder 由 `ChatStore` 组装时附加，不落地）
  - `static func shouldCompact(messages: [KimiChatMessage], summary: ChatContextSummary?, contextLimit: Int) -> Bool`
  - `static func compactionRequest(messages: [KimiChatMessage], priorSummary: String?, customInstruction: String?) -> (system: String, prompt: String, throughDate: Date, tokensBefore: Int)`
  - `static func isContextOverflowError(_ error: Error) -> Bool`
  - 摘要调用用 `RuntimeStore` 现有轻量非流式请求（`lightRequestOptions`，不带 tools），summary 持久化到 `ModelContext`（`ChatContextSummary`）。
- Spec 依据：§7.1、§7.2。

- [ ] 写失败测试（预算估算、首条钉住+尾部预算、摘要拼接顺序、纯图消息不空 content、历史 `（已停止）` 后缀剥离、reminder 不落 SwiftData、`isContextOverflowError` 正反例、自定义 instruction 注入）
- [ ] 跑测试确认 RED → 实现 → 跑 `LocalChatCompactionTests` 与现有 `ChatStore*Tests`、`ConversationTests`、`ChatPromptTests`、`ChatIntegrationTests` 全绿
- [ ] worktree 内 commit（只 add 上述文件与改动文件）

### Task C2: `WebPageReader`（真 SSRF 防护）+ 链接自动预读 + `WebFetchTool`

**Files:**
- Create: `Feral/Core/Search/WebPageReader.swift`、`Feral/Core/Search/HTMLTextExtractor.swift`、`Feral/Core/Runtime/WebFetchTool.swift`
- Modify: `Feral/Features/Chat/ChatStore.swift`（发送前提取最多 2 个 http(s) URL 自动预读（排除图片扩展名直链），失败不阻塞发送，结果走现有 `Self.prompt(..., pages:)` `<page_contents>` 通道；暴露 `linkFetchStatus: [String]` 或进度摘要供 UI 显示）、`Feral/Features/Chat/ChatView.swift`（输入框附近链接正文已附带/读取中小胶囊，不改 `Feral/Core/Composer/ChatComposerHost.swift` 除非以带默认值的扩展参数传入——若改 `ChatComposerHost` 只加可选参数，保持其它调用点不破）、`Feral/Core/Runtime/AgentRunner.swift`（子代理 `childTools` 与主代理工具按 C4 协调注册 `WebFetchTool`）
- Test: `FeralTests/LocalChatWebReaderTests.swift`

**Interfaces（Produces）:**
- `struct FetchedWebPage: Equatable, Sendable { var url: String; var title: String?; var text: String; var isPassthrough: Bool; var truncated: Bool }`（或直接用现有 `FetchedPage` 类型做桥接，提供 `func asFetchedPage() -> FetchedPage`）
- `protocol WebPageFetching: Sendable { func fetch(url: String, maxCharacters: Int) async throws -> FetchedWebPage }`
- `final class WebPageReader: WebPageFetching`：`init(session: URLSession? = nil, resolver: (String) -> [String]? = ...)`（resolver 可注入用于测试私网判定不真发 DNS！）——静态方法 `static func isPrivateOrLoopbackIP(_ ip: String) -> Bool` 纯函数（覆盖 IPv4 全部私网/回环/链路本地/0/8 与 IPv6 `::1`/`fc00::/7`/`fe80::/10`/`::ffff:` 映射地址），重定向每跳调用。
- `HTMLTextExtractor.extract(html: String) -> (title: String?, text: String)`：零外部依赖纯 Swift 扫描器，去 script/style/noscript/svg/nav/footer/header/aside，优先 `<article>` → `<main>` → 最高 `<p>` 文本密度块，保留段落换行/标题/列表/代码块基本结构，HTML entity 解码（`&amp; &lt; &gt; &quot; &#39; &nbsp;` 与数值实体）。
- Spec 依据：§7.3。

- [ ] 写失败测试（私网 IP 表全测、IPv4-mapped IPv6、域名解析到私网 IP 时拒绝、重定向到内网被拒绝、text/markdown passthrough、HTML article 提取剔除 script/nav、截断标注、ChatStore 链接预读注入 `<page_contents>` 且失败不阻塞）
- [ ] RED → 实现 → GREEN + `SearchGateTests`/`ChatStoreIntegrationTests` 回归绿
- [ ] worktree 内 commit

### Task C3: 技能胶囊（内置改编模板 + 参数展开 + 管理页）

**Files:**
- Create: `Feral/Core/Chat/ChatSkill.swift`、`Feral/Core/Chat/BuiltInSkills.swift`、`Feral/Core/Chat/SkillExpander.swift`、`Feral/Features/Chat/SkillPickerBar.swift`、`Feral/Features/Chat/SkillManagementView.swift`
- Modify: `Feral/Core/Models/FeralSchema.swift`（注册 `ChatSkill.self`）、`Feral/Core/Chat/KimiConversationStore.swift`（给 `KimiChatMessage` 加 `var skillBadge: String? = nil` 可选字段用于气泡角标）、`Feral/Features/Chat/ChatStore.swift`（支持选中技能/带参数发送：`send` 路径接受可选 `skill: ChatSkill?` 或 `activeSkill` 状态，模型侧收到 `<skill-loaded name="...">展开正文</skill-loaded>`，用户消息落库 `text` 仍是原始输入、`skillBadge` 记录技能名）、`Feral/Features/Chat/ChatView.swift`（挂 `SkillPickerBar` 或工具按钮唤起 `SkillManagementView`/picker sheet）、`Feral/Features/Chat/ChatTranscript.swift`（用户气泡小角标显示 `skillBadge`）
- Test: `FeralTests/LocalChatSkillsTests.swift`

**Interfaces（Produces）:**
- `@Model final class ChatSkill`（字段全部有默认值或初始化参数齐全：`id: UUID`、`name: String`、`emoji: String`、`title: String`、`summary: String`、`bodyTemplate: String`、`argumentNames: [String]`、`isBuiltIn: Bool`、`enabled: Bool`、`sortOrder: Int`）
- `enum SkillExpander`：`static func expand(template: String, argumentNames: [String], args: String) -> String`（`$ARGUMENTS`、`$0`/`$1` 支持单双引号分词、`$<name>` 命名参数、无占位自动追加 `\n\nARGUMENTS: \(args)`、对参数做 XML 标签转义 `& < >`）
- `enum BuiltInSkills`：`static let seeds: [...]`（至少 9 个：改编 `write-goal`→「把需求说清楚」、`review-pr`→「代码/方案审查」、`translate-docs`→「技术翻译/润色」+ 自建 6 个：深度调研提纲、长文/论文精读、代码解释、SQL/正则生成、文案润色、头脑风暴）；`static func seedIfNeeded(in context: ModelContext) throws`（只在没有同名内置 id 时插入，不覆盖用户修改）
- Spec 依据：§7.4（不要改 `FeralSchema` 时漏加数组项；确保 schema 测试通过）。

- [ ] 写失败测试（各参数占位/引号分词/无占位追加/XML 转义、seed 幂等不覆盖用户编辑、发送带 skill 时模型收到 `<skill-loaded>` 而落库 `text` 是用户原文且有 `skillBadge`）
- [ ] RED → 实现 → GREEN + 本地 Chat 相关测试回归绿
- [ ] worktree 内 commit

### Task C4: 子代理并发/流式/思考档分离 + 搜索去重刹车

**Files:**
- Modify: `Feral/Core/Runtime/AgentRunner.swift`、`Feral/Core/Runtime/LocalSpawnAgentTool.swift`、`Feral/Core/Search/WebSearchTool.swift`、`Feral/Core/Runtime/RuntimeStore.swift`（仅在需要时暴露轻量 options）
- Create: `Feral/Core/Runtime/ToolDedupeMiddleware.swift`
- Test: `FeralTests/LocalChatSubagentTests.swift`、`FeralTests/LocalChatToolDedupeTests.swift`（现有 `AgentRunnerTests.swift`、`WebSearchToolTests.swift`、`SubAgentLiveTests.swift`、`ChatStoreAgentTests.swift` 可只读参考，若为适配新签名必须小改也可以改这 4 个测试文件——轨道 K 不碰它们）

**Interfaces & 要求:**
- `ToolDedupeMiddleware`：纯 struct/class 记录单次主 loop（及每个子 loop）内 `toolName + canonicalQuery` 调用历史，提供 `static func check(toolName: String, query: String, history: inout [String]) -> DedupeDecision`（`.proceed(String? extraReminder)` / `.cached(String resultText)` 或返回后缀提示文本供中间件拼接）；接入现有 `toolRegistry.use` 中间件。阈值：第 1 次缓存命中直接复用结果并注明；连续第 2 次追加提醒 1（先说明期望什么新信息）；连续第 3 次起追加强烈收束提示（手机轮次预算小）。
- 子代理 `options` 思考档改轻量（`.low` 或 `lightRequestOptions`），不跟主模型 `max`；子代理 system 拼当前日期+时区与四段简报输出要求（核心结论/关键数据/真实来源 URL/未证实点）。
- `parentTools` 增加 `web_search`（主代理可简单搜一次，prompt 写清委派 vs 自搜分工与「不重复子代理搜索、结果需转述附 URL」）。
- `LocalSpawnAgentTool` 支持向后兼容的批量参数（单任务原参数仍可用，另接受可选 `tasks` 数组 1–3 项，`withTaskGroup` 并发最多 3 个子 loop，每个独立 `childSession` 与取消控制；总并发封顶 3）。
- 主 `AgentLoop` 接入 `onStream` 把最终回复 textDelta 转发到 `ChatStore` 流式渲染（保持 `ChatStore` 现有流式缓冲与中断兼容）。
- Spec 依据：§7.5、§7.6。

- [ ] 写失败测试（去重决策序列、连续第 2/3 次提醒、子代理 options 为轻量思考、tasks 并发执行与上限 ≤3、流式回调触发）
- [ ] RED → 实现 → GREEN + 现有 `AgentRunnerTests`/`ChatStoreAgentTests`/`SubAgentLiveTests` 全绿
- [ ] worktree 内 commit

### Task C5: 语义自动标题 + Markdown 导出/复制 + 列表 limit + 追问建议 chips

**Files:**
- Modify: `Feral/Core/Chat/ConversationLog.swift`（标题 getter 优先手动 `titles` 再 `generatedTitles`，默认 limit 调大到 500）、`Feral/Core/Chat/ConversationMetadataStore.swift`（加 `generatedTitles` 存取，不影响手动 `titles`）、`Feral/Core/Chat/ConversationActionMenu.swift`（加「重新生成标题」「导出 Markdown」「复制为 Markdown」——菜单回调由 `ConversationListView`/`ChatView` 提供默认实现）、`Feral/Features/Chat/ConversationListView.swift`、`Feral/Features/Chat/ChatStore.swift`（首轮成功落库后异步生成标题，检查手动标题未存在才写；追问 chips 状态 `followUpSuggestions: [String]`、点击填入回调）、`Feral/Features/Chat/ChatView.swift`（输入框上方追问胶囊横条，点按把文字放进草稿——若 `ChatComposerHost` 暴露 draft 绑定或提供 `.onChange` 注入方式则走它，不要改坏现有发送逻辑；提供「填入」不自动发送）
- Create: `Feral/Core/Chat/ChatMarkdownExporter.swift`、`Feral/Core/Chat/ChatTitleGenerator.swift`、`Feral/Core/Chat/FollowUpSuggester.swift`
- Test: `FeralTests/LocalChatTitleExportTests.swift`

- 标题 prompt/清洗/手动不覆盖规则、导出模板（YAML frontmatter + `# 标题` + `## 用户`/`## 助手`、过滤 `.failure`、可选 `<details>` 思考、剥 `（已停止）`）、追问 chips prompt 约束与防竞态见 Spec §7.7–7.8。追问 chips 默认开（UserDefaults key `feral.chat.followup` 可关）。
- [ ] 写失败测试 → RED → 实现 → GREEN（含 `ConversationTests`、`ConversationSearchTests` 回归）
- [ ] worktree 内 commit，并在报告里列出分支 HEAD SHA

---

## Track K：KimiKit 包与远程接管（主线 checkout `/Users/fitz/REPO/feral`，git 提交由主控做）

### Task K0: 包骨架与工程接线（主控自己做）

- Create `Packages/KimiKit/Package.swift`（`swift-tools-version: 5.10`，`platforms: [.iOS(.v17), .macOS(.v14)]`，products `.library(name: "KimiKit")`，targets `.target(name: "KimiKit")` + `.testTarget(name: "KimiKitTests", dependencies: ["KimiKit"])`）、`Packages/KimiKit/README.md`、占位 `Sources/KimiKit/KimiKit.swift`（`public enum KimiKitInfo { public static let packageName = "KimiKit" }`）与 `Tests/KimiKitTests/SmokeTests.swift`。
- `project.yml`：`packages` 加 `KimiKit: path: Packages/KimiKit`；`Feral` 与 `FeralTests` `dependencies` 各加 `- package: KimiKit\n  product: KimiKit`。
- `Makefile`：`test-package` 增加 `@swift test --package-path Packages/KimiKit`。
- 跑 `swift test --package-path Packages/KimiKit` 与 `make generate` 验证通过，主控 commit（含 Spec 与 Plan 文档）。

### Task K1: `KimiKit` Models 与 Core（JSON/Error/Version/Gates/Region/Keychain/Date/SubagentKey）

**Files:** `Packages/KimiKit/Sources/KimiKit/Models/*.swift`、`Core/*.swift`；Test `Packages/KimiKit/Tests/KimiKitTests/ModelsCoreTests.swift`（可按域拆多个测试文件）
- 严格按 Spec §3.1（版本门、11 capabilities、`experimental_flags`）、§3.2（WS 帧字段）、§4（Session/Turn/Item/Origin/Display/Interaction/Profile）建模。
- `KimiVersion`：`init?(_ string: String)`（容忍 `v2.10.2` 或 `2.10.2` 前缀，解析 `major.minor.patch`，数值比较 `Comparable`）。
- `KimiCapabilities`（`public struct ... Codable, Equatable, Sendable`）：11 个 `Bool?` 属性（`websocket, fileUpload, feedback, fsQuery, mcp, tasks, interactionsList, sessionWait, agentClose, sessionContinue, promptSubmitAck`），CodingKeys 蛇形映射。加计算属性 `KimiGates`（`init(capabilities: KimiCapabilities?, serverVersion: String?, experimentalFlags: [String: Bool] = [:])`）暴露 `canUseContinue`, `canUseAgentClose`, `canUseServerQuery`, `canUseWorkspaceRoot`, `canUseContextSummary`, `canUseUIPreferences`, `canUseProfileRevision`, `canUseWorktree`, `canUsePutPrompt`, `canUseQueueFrames`, `canUseCompactionSchedule`, `canUsePromptBody8MiB`, `canUsePromptSubmitAck`, `canUseURLMetadata`, `canUseQuotaResetCards`, `canUseSessionImport`, `canUseSkills`, `supportsEffortSwitching`, `canPredictPrompt`, `endpointUnavailable` 缓存标记（简单 `Set<String>` 或字典记录键）等。
- `KimiRegion`：`enum KimiRegion: String, Codable, Sendable { case mainland, global }` —— `authOrigin`（`https://auth.kimi.com` / `https://auth.kimi.ai`）、`relayOrigin`（`https://code-rc.kimi.com` / `https://code-rc.kimi.ai`）、`usageAPIOrigin`（`https://api.kimi.com` / `https://api.kimi.ai`）、`isOfficialRelayHost(_:)` / `isOfficialAuthHost(_:)` 同时识别 `.com` 和 `.ai`。`KimiRelay` 兼容静态常量保留（默认 mainland）供旧代码迁移期引用或直接迁移调用点。
- `KimiError`：`public struct KimiError: Error, Equatable, Sendable`（`code: Int?`, `message: String`, `httpStatus: Int`, `semanticStatus: Int`（按 code 千位段推导 `Math.floor(code/100)` 合理映射：404xx→404, 409xx→409, 410xx→410, 413xx→413, 401xx→401, 400xx→400, 500xx→500，其余回退 httpStatus）, `detailsJSON: String?`, `kind: Kind`）。`Kind` 枚举：`.sessionBusy`, `.sessionOccupied`, `.sessionStale`, `.promptConflict`, `.interactionEnded`（**仅 code ∈ [40902, 40404, 41001, 41002]**）, `.approvalExpired`（41001）, `.questionExpired`（41002）, `.interactionNotFound`（40404）, `.attachmentExpired`（41003/40407，注意 40407 是 FILE_NOT_FOUND）, `.promptBodyTooLarge`（41307）, `.uploadTooLarge`（41301）, `.turnNotContinuable`（40940）, `.undoUnavailable`（40911）, `.agentNotClosable`（40939）, `.worktreeStateInvalid`（40943）, `.sessionNotFound`（40401）, `.authExpired`（40101 或 HTTP 401 且非 `40111`/`40112`）, `.modelAuthError`（40111/40112）, `.modelNotResolved`（40113）, `.endpointUnavailable`（HTTP 404/405 无 KAP code 信封且非 relay 离线 message `device tunnel is offline` 等）, `.tunnelTimeoutOrBusy`（HTTP 502/503 无信封空 body）, `.relayOffline`, `.titleUnavailable`（40923）, `.goalConflict`（40913–40920 细分或带 code 判断）, `.other`。
  - 提供 `static func map(httpStatus: Int, envelopeCode: Int?, msg: String?, data: Any?, detailsJSON: String?, isEnvelope: Bool, endpointHint: String?) -> KimiError` 静态纯函数（决策全部可单测！）。
- `KimiKeychain`：自包含 `enum KimiKeychain`（`read/write/delete(service:account:)`，`kSecAttrAccessibleAfterFirstUnlock`，UTF-8 数据，与 Feral `KeychainStore` 格式字节级一致）；`KimiCredentialStore` 协议与 `KeychainKimiCredentialStore`（默认 `service: "com.fi2zz.feral.kimi-code"`, `account: "credential"`），`KimiCredential` 字段与 CodingKeys 跟现有 `Feral` 一致（`refreshToken, accessToken, expiresAt, tokenType`，JSONEncoder 默认 date 编码）。
- `KimiDate`：`parse(_ s: String?) -> Date?`（ISO8601 支持 fractionalSeconds 与普通格式两种 formatter）、`string(_ d: Date) -> String`。
- `KimiSubagentKey`：`enum KimiSubagentKey`：`scopeKey(sessionID: String, agentID: String?) -> String`（agentID nil 或 `"main"` 返回 sessionID，否则 `"\(sessionID)::\(agentID)"`）、`parse(_ key: String) -> (sessionID: String, agentID: String)?`（按最后一个或第一个 `::` 拆——sessionID 本身不含 `::`，按 range of "::" 拆分，返回非 main 的 `(sessionID, agentID)`，nil 或 main 或不含 `::` 返回 nil——核对现有 `Feral` 的 `KimiSubagentKey.swift` 行为保持一致，先读它再实现并迁移它的测试！）。
- `KimiModelInfo` / `KimiModelDTO` 包含 `provider, model（完整 alias）, display_name?, max_context_size, capabilities?: [String]?, support_efforts?: [String]?, default_effort?: String?`。
- 所有 DTO 非必需字段一律 `var x: T? = nil`（解码 `decodeIfPresent`），防止 2.7–2.10 老响应缺字段整体解码失败（包括 `KimiSessionDTO` 的 `workspace_root` optional、`cwd` 非空但容错空串默认；`Session` 计算属性 `directory: String { cwd ?? workspaceRoot ?? "" }` 注意是 **`cwd` 优先**）。

### Task K2: `KimiKit` Auth + HTTP/WS Transport + HTTPClient

**Files:** `Auth/KimiAuthStore.swift`、`Transport/*.swift`、`Net/KimiHTTPClient.swift`；Test `AuthTransportTests.swift`
- 先读现有 `Feral/Core/Remote/Kimi/KimiAuthStore.swift`、`KimiTransport.swift` 迁移其行为与测试（`KimiAuthTests.swift`）：
  - OAuth `authOrigin`（跟随 `KimiRegion`，默认 `.mainland`）、公开 `client_id = 17e5f671-d194-4dfb-9706-5516cb48c098`、device-code 申请 + 轮询、`refresh_token` grant、token 响应字段（核对现有代码 `access_token/refresh_token/expires_in/token_type` 与 scope 解析），refresh 轮换后**立即写回 Keychain**。
  - actor `KimiAuthStore`（或 `final class @unchecked Sendable` 加内部串行锁/actor 隔离——优先 `public actor KimiAuthStore`，`public static let shared` 注意初始化跨隔离问题，用 `nonisolated static let shared`），并发 refresh 合并（in-flight Task 共享），`bearerToken(forceRefresh: Bool)` 返回 **refreshToken**（relay 用，与现有行为一致），`accessToken()`（供 `/auth/exchange` 或直连需要），`isLoggedIn: Bool`，`logout()` 清凭证。
  - `/auth/exchange` 支持：输入 region/authOrigin，POST `{access_token, refresh_token, expires_in}` 取响应 `Set-Cookie` 拼 Cookie header（供 `KimiDeviceService` 调 `/v1/remote/devices`；401 时只重新 exchange Cookie，不强刷 OAuth refresh token）。
  - 请求头：`X-Msh-*` 6 个头与现有逻辑对齐（`UIDevice` 部分用 `#if canImport(UIKit)` 包裹，macOS 用 `Host.current().localizedName ?? "Mac"` 或 Darwin `ProcessInfo`，保证 macOS `swift test` 可编译）。`X-Msh-Platform` 在 iOS 上保持现有 `"ios"` 或官方兼容值（核对现有代码用什么并保持测试通过）。
- `KimiHTTPTransport` 协议（`func perform(_ request: KimiHTTPRequest) async throws -> KimiHTTPResponse`）：
  - `KimiHTTPRequest`：`url: URL`, `method: String = "GET"`, `headers: [String: String] = [:]`, `body: Data? = nil`, `fileURL: URL? = nil`（上传用，优先于 body）, `timeout: TimeInterval = 35`, `uploadProgress: (@Sendable (Int64, Int64) -> Void)? = nil`。
  - `URLSessionKimiHTTPTransport`：用自定义 `URLSessionTaskDelegate` 处理 `didSendBodyData` 回调上传进度、非 200 不抛错（返回 status/headers/data），支持 `fileURL` 上传（`session.upload(for:fromFile:)` + delegate progress）。
- `KimiWSTransport` 协议（参考现有 `KimiTransport.swift` 以便移植 `FakeKimiTransport`）：
  - 设计为 `protocol KimiWSTransport: Sendable { func open(url: URL, headers: [String: String]) async throws -> any KimiWSChannel }`，`protocol KimiWSChannel: Sendable { func send(text: String) async throws; func receive() async throws -> String; func close() async }`；`URLSessionKimiWSTransport` 用 `URLSessionWebSocketDelegate`：`didOpenWithProtocol` 回调才 resolve `open` continuation，`didCompleteWithError` 在握手前到达则抛错（**拿到握手 HTTP 401 statusCode** 从 error `URLError.failingURL...` 或直接检查 delegate 无法直接拿 401 response body——可用 `URLSessionTaskDelegate` 的 `didReceive response` 记录 HTTPURLResponse.statusCode！在 `urlSession(_:task:didReceive response:completionHandler:)` 里捕获 response 状态码存起来，握手失败时抛 `KimiWSError.handshakeFailed(status: Int)` 让上层精准识别 401 刷新 token！）。
- `KimiHTTPClient`：构造 base URL（relay `https://code-rc.<region>/devices/<deviceID>` 白名单校验 host 属于 `.kimi.com`/`.kimi.ai` 官方 relay host，direct 用 normalized origin 允许 http/https 自定义 origin + 可选 `#token=` 或独立 token 鉴权头），`send`/`envelope`（解析 `{code, msg, data, details}`，`code != 0` 时**即使 data 缺失或结构不匹配也先抛 `KimiError`**；`code == 0` 才解码 `data`，`data` 为 `null` 且目标为非可选时视接口而定）、`performRaw`（允许 `200/206/304`，支持自定义 `Range`/`If-None-Match` 请求头返回完整 `KimiHTTPResponse` 含 headers）、`X-Request-Id`（UUID hex）与 `x-kimi-client-name/version/ui-mode` 头；401 时回调注入的 `onUnauthorized` 刷新一次重试一次（直连 bearer token 模式 401 走 token 刷新回调）。

### Task K3: `KimiKit` 纯逻辑 Helpers（Diff/危险命令/审批/Plan/Goal/提问/Prompt/Skill/Cron/QR/DirectLink/Swarm）

**Files:** `Logic/*.swift`；Test 多个测试文件（把 `FeralTests` 里对应的纯逻辑测试如 `KimiRemoteQRTests`、`KimiSwarmCommandTests`、`KimiPromptTests` 的 builder 部分、`KimiInteractionTests` 的 body 部分迁进来并扩充）
- 全部契约按 Spec §4.2、§4.3、§4.4、§5：
  - `KimiDiff`：LCS 行级 diff（`struct KimiDiffLine { kind: .context/.add/.delete, text: String, oldLine: Int?, newLine: Int? }`），提供 `lines(before: String, after: String) -> [KimiDiffLine]` 与 `unifiedString(before:after:) -> String`（`-`/`+`/` ` 前缀，供审批与展示）。对长文件用标准 LCS 动态规划带大小保护（如总行数 >4000 退化为公共前后缀 trim 后做局部 LCS，防止 O(n*m) 爆内存）。
  - `KimiShellDanger`：先读 Kimi `packages/app-core/src/lib/shellDanger.ts`（若在本地路径存在；不存在则按已知 10 类：`rm -rf /` 或递归强制删、`sudo`、`mkfs`、磁盘覆写 `dd of=/dev`、`curl ... | sh` / `wget ... | sh`、`chmod 777`/`chmod -R 777`、`chown -R` 根目录、fork bomb `:(){`、`git reset --hard`、`git push --force`、关机等）实现正则/规则列表，输出匹配原因标签数组，附单测。
  - `KimiApprovalLogic`：构造审批回复 body 字典（普通批准/始终 `scope:"session"`/拒绝带 feedback/允许带 feedback/`cancelled`），Plan 专用五动作（`KimiPlanReviewAction` enum: `approve, approveOption(String), revise(String), rejectAndExit, dismiss` → 精确 JSON 字典，断言无 `scope`）；`goal_start` 动作（当前模式/Ask When Needed `"yolo"`/Never Ask `"auto"`/拒绝）；`cardModel` 构造（把 `KimiInteraction` 转成含完整 command、writeContent、LCS diff、cwd、risk、reason、expiresAt、sourceAgentID、scopedKey 的视图模型）。
  - `KimiQuestionLogic`：把 `KimiQuestion` 映射成表单视图字段（保留 option description、body、other_label）；把表单答案字典转成 KAP `answers`（未作答/空多选 → `{kind:"skipped"}`，`multi` 非空 `option_ids`，有 other 文本用 `other` / `multi_with_other`，单选有 other 用 `other`），校验 1..4 题。
  - `KimiPromptBuilder`：构造 content blocks（`text`、`image`（base64 `source:{kind:"base64",media_type,data}` 或 `file_id` `source:{kind:"file",file_id}`）、`video`、`file`（`file_id` 分支 name/media_type/size 必填，否则 `path` 分支）），`skills` 数组与 body `agent_id` 支持；**`prompt_id` 合规校验 `^[A-Za-z0-9_-]{1,128}$`**（`msg_<UUID>` 合规）；无 data 的 image 若有 `file_id` 则用 `source:{kind:"session_media", file_id}`（或 `kind:"file"`——以源码 schema `message.ts` 的 source kind 枚举为准，读源码确认！）绝不能静默 `continue` 丢图。回执解析 `KimiPromptReceipt`：`accepted_as`（`turn|steer|queue`）、`status`、**`submitted == false || aborted == true` → `wasAborted = true`**；legacy `POST` 返回 `PromptItem`（`status` 无 `accepted_as`）兼容。
  - `KimiSkillExpander`（与本地 Chat `SkillExpander` 相互独立、包内自包含）：`$ARGUMENTS`、`$0/$1`（引号分词）、命名参数、无占位追加、XML 转义。
  - `KimiCronParser`：解析 `CronCreate`/`CronList` 输出 `key: value` + `---` 分隔块 → `[KimiCronJobInfo(id, cron, humanSchedule, recurring, nextFireAt, prompt, stale)]`。
  - `KimiQRParser`：支持 `https://code-rc.kimi.com/devices/<id>[/sessions/<sid>]` 与 `https://code-rc.kimi.ai/devices/<id>...`，返回 `deviceID` 与可选 `sessionID`；拒绝内嵌 user/password/port/fragment、拒绝其它 host。保持对现有 `KimiRemoteQRTests` 用例兼容并补 `.ai` 测试。
  - `KimiDirectLinkParser`：移植 `KimiDirectLink.swift` 与 `KimiSwarmCommand.swift` 及对应测试到包内。

### Task K4: `KimiKit` `KimiRESTClient` 全端点与版本门

**Files:** `Net/KimiRESTClient.swift` 及 `Net/KimiRESTClient+*.swift`；Test `RESTClient*Tests.swift`（用 Fake `KimiHTTPTransport` 记录请求并返回预置 envelope JSON，断言 method、path 单冒号、query、headers、JSON body 与解码结果）
- 实现 Spec §3.1、§4、§5 列出的所有 REST 端点方法（方法签名清晰，返回 `KimiKit` 强类型模型）：
  - meta / models / models efforts 解析 / `profile`（封装 model/thinking/permissionMode/planMode/swarmMode/towerMode/goalObjective/goalControl，绝不带 `metadata`，返回 `(KimiSession, KimiAgentState)`）
  - sessions：`list`（`archived`、`query` 仅 `canUseServerQuery` 时传服务端否则本地按 title/lastPrompt 过滤、分页游标 `next_page_token` 全量翻页）、`create`（`<2.8` 用 `cwd`/`workspace_id`；`>=2.8` 传 `workspace_id` + `workspace_root` 并优先选最近前缀 managed workspace；worktree 参数）、`rename`/`setArchived`（单个 + 批量 `:archive`/`:restore` 解析 `succeeded`/`failed` 计数）/`delete`/`restore`/`fork`（`title` 可选，谨慎 `turn_index`）/`generateTitle`（`40923` 静默）/`reload`/`importableSessions`/`importSessions`（2.10+）/turns 分页（`agents/{aid}/turns?before_ordinal=&page_size=`，返回 `(turns, hasMore)`）
  - prompts：`prompt`（`canUsePutPrompt` 为 true 走 `PUT /prompts/{id}` body `{content, delivery?, skills?, agent_id?}`，**false 直接走 legacy POST `/steer` 或 `/prompts`**；支持持久/会话内 route 负缓存；PUT 非 `endpointUnavailable` 不盲目跨路由重发；返回 `KimiPromptReceipt` 含 `wasAborted`）、`queuedPrompts`（只返回 queued，不含 active！同时单独暴露 `activePrompt` 给需要的调用方）、`moveQueueItem`（`canUseQueueFrames` 门）、`steerQueuedPrompts`（`POST .../prompts:steer` 单冒号，`canUseQueueFrames` 门）、`abortQueueItem`（queue `:abort` 与 `/prompts/{id}:abort` 两法，`40402` 幂等返回成功）、`cancel`（`agent_id?` 与 **`include_background: Bool` 参数，主会话停止默认 `include_background: true` 或明确参数控制**）、`continueSession`（`canUseContinue` 门）、`compact`（返回 `{acceptedAs, promptID}`，`canUseCompactionSchedule` 门，老版本可尝试发 `{}` 并按返回兼容）、`undo`（`turn_id`，`40911` 错误带 `detailsJSON`/`data` reason 透出）、`btw`（返回 `agent_id`）、`closeAgent`（`canUseAgentClose` 门，`40939`/`40401` 幂等）、`takeover`、`wait`（`canUseSessionWait` 门，`timeout_ms` 钳制 `10000...15000`）、`predictPrompt`/`cancelPromptPrediction`（`canPredictPrompt` 门，20–25s 超时，每轮一次逻辑留给调用层或内部记录 attemptedTurnIDs）。
  - interactions：`listInteractions`、`replyApproval`（decision/scope/feedback/selectedLabel）、`replyQuestion`（answers 或 dismissed，method `"click"`）。
  - skills：`listSkills(sessionID:workspaceID:)`（session 40401 回退 workspace）、`activateSkill`（path/args/prompt_id/attachments，支持 `held` 与 `40943`）。
  - files/fs：全部走**会话级** `sessions/{sid}/fs:*`（`list` 带 `include_git_status` 与 `is_directory`/`truncated`、`read` 带 offset/length、`search` 与 `suggest` 强制 `follow_gitignore: true` 且 `stream: false`、`grep`、`diff`、`git_status`）；无会话 `browseDirectories`（**`/api/v1/fs:browse` 单冒号**）与 `createDirectory`（**`/api/v1/fs:mkdir` 单冒号**）；`/api/v1/fs:content` GET/PUT（SHA-256 revision 用 `CryptoKit` 计算）与 `AGENTS.md` 便捷方法（结合 meta `home_dir`）；`media`、`downloadWorkspaceFile`（`Range` 分段循环每段 ≤2MB 拼 Data 或返回流式 AsyncBytes/分段回调，防内存暴涨）、`uploadPromptAttachment`（`fileURL` 流式上传 + 真实进度 + 返回 `KimiUploadedFile` 含 `id, name, mediaType, size, expiresAt`）与 `deleteUploadedFile`（`DELETE /files/{id}` 尽力而为）。
  - context（`summary`、`items` 2.8+ 门）、url-metadata（2.11+ 门）、ui-preferences（`get`/`patch`/`import` 2.9+ 门，提供 `setPinnedSession`/`setPinnedWorkspace` 便捷 op 构造，只碰 `sidebar.pinned_sessions` 和 `sidebar.pinned_workspaces`）、worktree（`branches`、`retry/cancel/use_local/recreate` 单冒号 `worktree:retry` 等 2.9+ 门）、MCP（`servers` 配置状态修正为 enabled/disabled 而非 connected，`entries:set-enabled` 2.10.1+ 门，`servers:inspect`/`auth-statuses` 可选）、capabilities 状态（`GET /capabilities` 列 `kimi-cu`/`kimi-webbridge` 安装状态，可选读取）。
  - auth 状态：`GET /api/v1/auth`（models_ready 诊断）。

### Task K5: `KimiKit` `KimiFrameDecoder` 与 `KimiLiveClient`

**Files:** `Live/KimiInboundFrame.swift`、`Live/KimiFrameDecoder.swift`、`Live/KimiLiveClient.swift`、`Live/KimiLiveStatus.swift`；Test `FrameDecoderTests.swift`、`KimiLiveClientTests.swift`（迁移 `FeralTests/KimiLiveTests.swift` 有价值的用例并大幅扩充）
- `KimiInboundFrame` 强类型枚举覆盖 Spec §3.2 全部下行帧（`response(requestID, code, msg, task)`、`ping`、`turns`、`turnStarted`、`turnEnded`、`turnUpdated`、`itemStarted`、`itemUpdated`、`itemEnded`、`itemDelta`、`itemRemoved`、`turnsRemoved`（字段 `turn_ids`！）、`turnsFailed`、`notice`、`agent`、`context`、`goal`、`todo`、`queue`、`taskList`、`task`、`taskOutput`、`interaction`、`session(change, session)`、`workspace`、`config`、`invalidated(kind)`、`uiPreferences`、`capabilityChanged`、`hostChanged`、`unknown(type)`），公共字段 `sessionID`、`agentID` 从顶层提取。
- `KimiLiveClient`（`actor`）：
  - 初始化依赖注入：`KimiWSTransport`、token provider（`() async throws -> String`）、401/鉴权失败刷新回调（`() async throws -> String`）、时钟/看门狗间隔参数（默认 stale 阈值 25s、检查间隔 5s，测试可传小值或手动 `checkWatchdog(now:)`）。
  - `open` 等待 transport 握手确认后才返回；`connect()` 成功后发首次 `subscribe`（`agent_ids` = 当前 `desiredAgentIDs`，初始 `["main"]`），收到订阅 ack 前状态为 connecting，**但可设 pending 操作在订阅 ack 后 flush**（对齐现有 Feral 测试行为）。
  - 25s 无帧看门狗：任何入站帧更新 `lastFrameAt`；定时器检查超时主动 `close` transport 并触发重连回调/结束当前事件流让外层重连（外层重连策略指数退避 1→2→…→30s 加 0–250ms 随机抖动，但用 async stream 生命周期让上层 `KimiBridgeLive` 驱动或内部重连循环均可——建议 `KimiLiveClient.events` 保持长流并在内部做断线自动重连，发 `.disconnected` / `.connected` 事件通知 UI，测试更简单）。401 握手失败时先调刷新回调拿新 token 再重试。
  - `setFocus(sessionID: String?)`、`addAgents(_ agentIDs: Set<String>, sessionID: String)`、`removeAgents(...)`：维护 `desiredAgentIDs`；`subscribe` 增量发新增 `agent_ids`，**重连后重置为未订阅并一次性订阅全部 `desiredAgentIDs`（含子代理和 btw！）**。订阅 `response` 非 0：`[40001, 40401, 40930]` 发 `.subscriptionRejected(code, msg)` 不重试；其它 code 按 `[0.25, 0.5, 1, 2, 4]`s 后 30s 退避重试该批新增 agent（**不永久加入 skippedAgentIDs**）。`sendSubscribe` 抛错时清理 `pendingSubscribes[requestID]`；所有 `response` 等待设 5s 超时并清理 pending 表。重复 `subscribe` 不重发已有 agent 所以无需手动清快照。
  - `task.watch` / `task.unwatch` / `task.stop` / `task.background`：带 `request_id`、真实 `agent_id`（从任务记录查所属 agentID，不硬编码 main！）；`task.watch` 管理活跃 watch 集合，**重连后自动对所有 watch 集合发 `task.watch` 并带 `since_offset`（本地已消费 UTF-8 字节偏移）**，收到 `task.output` 校验 `offset` 连续性（不连续则发出带 `isResync` 标记的事件或重建缓冲事件），持续累加字节偏移。
  - `pong` 不带多余 required 字段；`ping` 立即回 `pong` 且不触发其他处理。
  - `statusSnapshot()` 返回 `KimiLiveStatus`（对齐现有诊断页需要的字段：`connected`/`opened`/`subscriptionAcknowledged`/`focused`/`lastFrameAt`/`lastError`/`subscribedAgentCount`/`subscriptionPending` 等，先读现有 `KimiDiagnosticsSupport.swift` 保持一致字段方便 UI 直接复用）。

### Task K6: `KimiKit` `KimiSessionReducer` + `KimiTranscriptMapper` + `KimiToolPresenter` + Diagnostics 模型

**Files:** `State/*.swift`、`Services/KimiDiagnostics.swift`（纯数据模型与 `KimiLayerBuilder` 迁移自 `Feral/Core/Remote/Kimi/KimiDiagnosticsSupport.swift`）；Test `ReducerTests.swift`、`TranscriptMapperTests.swift`、`ToolPresenterTests.swift`
- 按 Spec §3.2、§4、§6 全部规则实现纯值类型 `KimiSessionReducer`（`struct`，`Sendable`）：
  - 内部按 `KimiTurn` 存有序 turns 字典与 ordinal 列表（避免把消息 id 拼接弄混），对外输出 `messages`（由 `KimiTranscriptMapper.map(turns:)` 生成 `[KimiMessage]`，`KimiMessage` 是 `KimiKit` 自带的展示模型：`id, role("user"|"assistant"|"reasoning"|"system"|"error"), text, reasoningText?, modelName?, tokensUsage?, createdAt?, turnID, turnNumber?, ordinal, itemIDs: [String], badge?, severity?, previewText?, summaryMarkdown?, toolCalls: [KimiToolViewModel], attachments/media..., subagentRefs, compactionState?, notification...` —— 设计干净一套 `KimiKit` 自己的 transcript 视图模型，Feral 桥接器一次性转成 `RemoteMessage`）。
  - 快照 `turns` 到达：替换本地 `ordinal >= firstPageOrdinal` 的所有轮（`turns` 空页且 `has_more == false` 时清空全部），保留 `ordinal < firstPageOrdinal` 的更早轮；**绝不保留尾部非快照项**。`turn.started`/`item.started`/`item.ended`/`item.delta`/`item.updated` 增量更新对应 turn/items（找不到 turn 时创建占位或触发一次防抖拉取请求标记 `needsTurnsFetch`）；`item.removed`/`turns.removed` 立即删对应 item/turn；`turn.ended` 更新 turn header（outcome/error/continuation/end_reason），若后续需要全量补齐 items 设 `needsRefresh` 标记（由桥接层防抖触发轻量 `turns` 最新页拉取，不要整页 sessions 风暴）。
  - `agent` 帧更新（按 `profile_revision` 比较，`>=` 才应用 model/thinking/permission_mode/plan_mode/swarm_mode/tower_mode；`model` 缺失且 `missing_model` 非空时清 model 并记录 `missingModel`；`compacting`/`pending_compaction`/`status` 总是最新应用；提供 `resetRevisionOnDisconnect()` 方法清空已存 revision）。非 main `agent` `status == "ended"` 产出状态标记（供 btw 浮层自动关闭判断）。
  - `context` 帧存 `contextTokens` 与 `maxContextTokens`；`queue` 帧存 `queueItems`（`inputs` 映射，绝不混 active）并处理 `canceledPromptIDs`（发出取消通知给桥接层清理乐观项）；`todo` 帧按 `agentID` 存；`goal` 帧更新 main goal；`task`/`task.list` 按 `agentID -> [taskID: KimiTask]` 分桶维护（`task` upsert 单条，`task.list` 替换该 `agentID` 的列表；保留近期 ended 任务有限条数如最近 20 条带 outcome/resultSummary），对外输出聚合的 shell/jobs/task 列表（`shell` = kind == "shell"，其余归 job/subagent，保留 ended 状态供详情查看）。
  - `interaction` 帧：`status == "pending"` upsert（key = `interaction_id`），`status == "ended"` 立即按 `interaction_id` 删除；REST `listInteractions` 结果整体替换 pending 集合。每个 `KimiInteraction` 保留顶层 `sourceAgentID`。
  - `notice` 追加到最近 notices（容量上限如 20 条，供 UI toast/横幅），`turn.updated` 更新 retry（`retry` 键缺失时清除该 turn retry——注意 JSON 解码 `retry` 字段缺省即清）。
- `KimiTranscriptMapper` + `KimiToolPresenter`：严格实现 Spec §4.1、§4.2 的每一种 origin、system kind、notification、compaction、tool display 13 种 kind、Write content/Edit LCS diff/Grep pattern/Agent `input.description` 短标题/Skill `skill_name`/TodoList `items`/NotifyUser `input.title+message`（output 为固定英文回执时输出进展条目）/PlanReview `plan`+`options`+`review`/`goal_start`/Cron 工具卡解析/`media` 媒体数组/`note`/`fields`（MCP OAuth URL 提取）/`error` 红色分离/`interrupted` 非成功/`awaiting_approval` 状态/`input_text` 初始化与 `debug.model` 显示。

### Task K7: `KimiKit` `KimiDeviceService` 与 `KimiUsageService`

**Files:** `Services/KimiDeviceService.swift`、`Services/KimiUsageService.swift`；Test `DeviceServiceTests.swift`、`UsageServiceTests.swift`（迁移 `KimiDeviceTests`、`KimiUsageTests` 相关用例并补新接口）
- `KimiDeviceService`：`devices()`（先 `/auth/exchange` 拿 Cookie 调 `GET {relayOrigin}/v1/remote/devices`，401 重 exchange Cookie 一次，若 exchange 接口不可用则回退现有 Bearer refreshToken 直连 `/v1/remote/devices`——两路径均可测）；KAP 本机管理 `listManagedDevices` / `renameDevice(id, alias)`（trim 1–50 字校验）/ `deactivateDevice(id)` / `deleteDevice(id)`（`KAP /api/v1/remote-control/devices*`）；`KimiDevice` 模型带 `id/alias/status/platform/clientVersion/isOnline` 与 Codable。
- `KimiUsageService`：统一用量视图模型 `KimiUsageSnapshot`（`windows: [KimiUsageWindow]`，window 包含 `id`（`5h`/`7d`/`monthTotal`/`monthCode`）、`title`、`usedRatio: Double?`、`resetAt: Date?`；`extraUsage: KimiExtraUsage?`（balance/total/月限额/已用/币种格式化属性）），三源获取：
  1. 优先从所选电脑走 KAP `GET /api/v1/oauth/usage`（camelCase DTO，`data.kind == "error"` 抛错并看 `status`），自动获得对应电脑区服与第三方 provider 支持（失败/未门控回退直连）。
  2. 直连 `https://api.kimi.com`（或 `KimiRegion.global` → `https://api.kimi.ai`）`/coding/v1/usages`（Bearer **access token** 来自 `KimiAuthStore.accessToken()`，修正现有直连用 refresh token 的可能——读现有 `KimiUsage.swift` 看现在用的什么 token 并核对官方 `managed-usage` 用的 access token），同时解 `limit_month_code` 与 `boosterWallet`。
  3. 配额重置卡（2.11+ 门 `canUseQuotaResetCards`）：`listQuotaResetCards` / `quotaResetCardEligibility`（把 `reason` 8 个枚举映射成中文说明）/ `useQuotaResetCard`（路径 `.../{card_id}/use` 无冒号），兼容 `data.errorCode`（camelCase）与 `data.error_code`（snake_case）。

---

## Track K 第二阶段：Feral 桥接与 Remote UI（K8–K15）

> 前置：K1–K7 完成，`swift test --package-path Packages/KimiKit` 全绿。以下每步完成后主控负责 `xcodegen generate` + 编译 + 跑受影响测试并 commit。迁移旧测试原则：`FeralTests` 里测纯协议/wire/auth/live/router/prompt content 的用例若已在 `KimiKitTests` 覆盖则删除旧的重复测试文件，若尚未覆盖则先把核心场景补进 `KimiKitTests` 再删旧文件；`FeralTests` 保留测试桥接、`RemoteMonitorStore` 状态与 `KimiFeatureAPI` fake 的集成测试（全部改绿）。

### Task K8: 共享模型扩展、`KimiFeatureAPI` 与 `KimiBridgeClient`/`KimiBridgeLive`

**Files:**
- Modify: `Feral/Core/Remote/RemoteModels.swift`、`RemoteEvent.swift`、`RemoteClient.swift`（`RemoteAPIFactory` 改为 `KimiBridgeClient(server: server)`）、`RemoteMonitorStore.swift`（先最小适配让编译过：类型引用改为 `KimiBridgeClient`/`KimiKit` 类型，旧 `KimiClient` 逻辑引用替换）
- Create: `Feral/Core/Remote/KimiFeatureAPI.swift`、`Feral/Core/Remote/Kimi/KimiBridgeClient.swift`、`Feral/Core/Remote/Kimi/KimiBridgeLive.swift`
- Delete（内容已全部迁入 `KimiKit`）：`Feral/Core/Remote/Kimi/` 下除 bridge 外的旧文件（`KimiAuthStore.swift`、`KimiClient*.swift`、`KimiLive.swift`、`KimiTransport.swift`、`KimiFrameRouter.swift`、`KimiMapping.swift`、`KimiWire.swift`、`KimiError.swift`、`KimiCapabilities.swift`、`KimiPromptContentBuilder.swift`、`KimiMultipartForm.swift`、`KimiSubagentSupport.swift` 等——其中仍被 UI 直接引用的纯模型如 `KimiDevice`、`KimiSubagentKey` 改为在桥接文件里 `typealias` 或改调用点 `import KimiKit`；`KimiUpload.swift`/`KimiUsage.swift`/`KimiDiagnosticsSupport.swift`/`KimiQRConnection.swift`/`KimiDeviceClient.swift`/`KimiDeviceStore.swift` 的逻辑迁入包或改为包服务的薄封装，`@MainActor` 的 `KimiDeviceStore` 属于 UI 状态可留在 app 但改为调用 `KimiKit.KimiDeviceService`）。
- 映射要求：
  - `RemoteSession.directory` 从 `KimiSession.directory`（`cwd` 优先）取；`activeSessionIDs` 把 `activity == "turn"`（以及是否含 background 由 store 区分）算对，避免每次并发重复拉全量 `sessions`（`KimiBridgeClient.activeSessionIDs` 直接复用刚拉到的 sessions 缓存或一次请求派生）。
  - `RemoteModelInfo`：`explicitID = model.model`（完整 alias），`modelID = model.model`，`providerID = model.provider`，`variants = model.supportEfforts ?? []`，`contextLimit = model.maxContextSize`；`switchModel` 用 `profile` 带 `model` 与 `thinking`（variant 非空时；若未指定 variant 且当前 effort 不在新模型 `support_efforts` 内则带 `default_effort`），更新 `profile_revision`，本地 `sessions[i].model` 写 alias。
  - `KimiBridgeClient` 同时实现 `KimiFeatureAPI` 全部方法；`KimiBridgeLive` 驱动 `KimiLiveClient` + 各作用域 `KimiSessionReducer`（main 与已订阅子代理/btw agent），把 reducer 的增量/状态变化翻译成 `RemoteEvent`（含 §6 列出的新 case）发给 `RemoteMonitorStore`；`messagesPage` 游标为 `before_ordinal` 数字游标保持 `cursorIsNumericOrdinal = true`。
- 测试：修复受影响的 `FeralTests`，保证 `xcodebuild build-for-testing` 成功且 `RemoteMonitorStoreTests`、`Kimi*`（迁移后剩余）通过。

### Task K9: `RemoteMonitorStore` 共享 bug 修复与新事件状态接入

- 修：`mergeMessages` 去 `trailing` 幽灵保留（outbox 乐观项由 `applyOutboxToMessages` 补回）；`touch` 用 `sessionOrder(pinned:)` 保置顶；`refresh` 合并防抖（0.3s 内多次触发合并为一次）+ 非选中会话的全局 `session` 更新不触发全量 `refresh()`；HTTP 刷新 baseline 防覆盖窗口内 WS 新事件（拉取期间收到 `turn`/title 更新的 session 用本地较新字段）；`expiredInteraction` 严格认 `[40902,40404,41001,41002]`（code 非空时绝不按裸 409 判过期）；`cancelInbox` 遇 `code == 40402` 幂等成功；outbox 对账失败（网络错误 nil）保持 `.pending` 继续按退避预算重试而不是立即 `.uncertain` 终态，`kimiHasPrompt` 只查 active/queued 与最新一页 `prompt_ids`；`PUT` 遇 `aborted` 回执标已撤回/移除 outbox 不标 sent；inbox 不塞 active prompt；`contextLimit` 优先用 `context` 帧 `maxTokens` 并修 `nil == nil` 匹配；`agentState`/`sessionProfileUpdated` 接收 `thinking`/`permissionMode` 不再丢弃（供 UI 显示当前权限模式/思考档）。
- 在 store 增加发布属性供 UI 绑定：`todoItems`（main agent 实时 todo）、`goalState: KimiGoal?`、`compacting: Bool`、`pendingCompactionPromptID: String?`、`planMode: Bool`、`permissionMode: String?`、`thinkingEffort: String?`、`turnRetryText: String?`、`lastNotice: KimiNotice?`、`turnOutcomes` / 失败卡数据、`backgroundRunning: Bool`、`tasks` 保留近期 ended 任务列表。`FakeRemoteAPI` 不受影响（新状态有默认值）。

### Task K10–K15（UI 与功能接入，每个任务独立 TDD + 可独立验收）

按顺序执行（或经主控评估依赖后合并相邻小任务，但每个任务必须测试通过并单独 commit）：
- **Task K10 审批与提问卡片**：Plan 审阅专用卡（Markdown 正文、options 单选、按所选批准/默认批准、Revise 输入意见、Reject and Exit destructive 二次确认、稍后决定 `cancelled`）、`goal_start` 专用四选项卡、普通审批（Write `content` 代码块或 diff、Edit 红绿 LCS diff、Bash 完整命令展开 + cwd + `KimiShellDanger` 红色警示 + `approval_detail` 风险胶囊与 reason + `expiresAt` 倒计时 + 允许附言 + 稍后决定 `cancelled`）、子代理来源胶囊与 `RemoteSubagentSheet`/「等待你的输入」正确显示 `scopedSessionKey`（回复 URL 仍用根 `sessionID`）、提问卡显示 option `description`（单选改为带副标题的行按钮/列表选择而非裸 label Picker）、`body` Markdown、`otherLabel`、每题跳过 `skipped` 与必填校验、空多选保护。
- **Task K11 Composer、模型模式与队列**：思考档下拉（`support_efforts` + `default_effort` 回退）、权限模式三档菜单（中文说明 + `auto` 二次确认）、Plan 开关胶囊（`plan_mode` 与 Swarm/Tower 互斥处理）、`/skills` 接入 `commands`（`ChatComposer` 已有 `commands` 参数！点开执行或展开参数输入，走 `:activate` 或 prompt `skills` 字段）、`@` 接 `findFiles` 走 `fs:search`（`follow_gitignore: true`，`supportsFileFind` 返回 true，`supportsRawDownload` 保持 true）、实时队列 UI（`queue` 帧驱动 `store.inbox`、上移/下移 `:move`、立即插话 `prompts:steer`、撤回 `40402` 静默，2.10.1+ 门控，旧版只显示队列与撤回）、失败/中断轮「继续执行」`:continue` 按钮、手动压缩菜单与取消预约条、会话占用 `40931`「接管并重发」卡（`:takeover` 后原 prompt_id 原 body 重发）。
- **Task K12 实时状态部件与转录增强**：Todo 进度胶囊 + checklist sheet（`in_progress` 显示标题与完成 x/y）；Goal 目标条（status 色点、objective、轮数/tokens/时长格式化，暂停/继续/取消/编辑 + 新建目标 sheet + 错误码中文提示）；`turnRetryText` 重试横幅；`notice` 横幅（`model.not_configured` 给「切换模型」按钮）；compaction 状态与成败摘要卡；`notification` 富通知卡（severity 颜色、`output.preview`、可展开看完整预览/`file` 下载/答案）；`NotifyUser` 进展卡；origin 徽章（skill/plugin_command/cron/hook/steer）；`fork_boundary` 分隔线；空失败轮错误卡；工具卡展示 `media` 截图/视频缩略、`error` 红色、Edit 红绿 LCS diff 与 Write content、`TodoList` checklist、`Skill` 名、`Agent` 短标题、轮次底部 `debug.model` 模型名与 token 用量；`turns.failed` 错误提示与重试按钮。
- **Task K13 子代理追问、`:btw` 速问浮层、撤销/分叉/轮次 diff**：子代理下钻页可发补充指令（`PUT` body `agent_id`，发送前拆 scoped key，40401 提示子代理已结束）；`BtwChatSheet`（`:btw` 创建 → 浮层内消息流 + 输入框 + 停止（`:cancel` `agent_id`）+ 结束旁路（`:close`，`40939`/`40401` 幂等）→ `UserDefaults` 按 `(serverID, sessionID)` 存未关闭 btw agent IDs 重进恢复订阅、非 main `agent.status == "ended"` 自动清理；拦截 `/btw <问题>` 本地命令）；`RemoteSessionListView`/`RemoteSessionView` 用户消息菜单加「回退到此处…」（`:undo` 传 `turn_id`，确认框提示「不还原代码改动」，成功后文本放回草稿且处理 `turns.removed`）与「从此轮分叉」（`turn_index` 在测试确认映射无误前只传整会话 fork 或传已确认 turn_index）；每轮文件变更（`file-history/changes?turn_number=` + `content` start/end 用 `KimiDiff` 算 diff，`supportsTurnDiff` 对 Kimi 开放并按 `turn_number` 查，`recorded == false` 回退 `fs:diff`）。
- **Task K14 文件、Git 与媒体**：文件树切会话级 `fs:list`（git 状态角标、`is_directory` symlink 目录可点、`truncated` 提示）、`fs:read` 预览（语言高亮 `language_id` 与 `truncated`「加载更多」）、`fs:grep` 工作区代码内容搜索页（输入 pattern、正则开关、结果显示文件+行号+上下文行，点击跳到文件对应行或预览）、Git/PR 面板（`fs:git_status` 分支/ahead/behind/`+additions/-deletions`/关联 PR 链接徽章/文件状态列表 + 点文件看 `fs:diff` unified diff，会话头部或菜单 PR 胶囊）；大文件与视频用 `Range` 分段下载/预览；用户附件 `file_id` 可点击下载并用 QuickLook 打开（带 `40407`/`41003` 过期提示）；Kimi 会话「导出」改为本地拼 Markdown（`store.shareMarkdown` 同源）存 `.md` 分享，另加次级「导出诊断包 (.zip)」（若保留 `/export`）明示含电脑运行日志并处理 ZIP 魔数 `.zip` 后缀与超时提示。
- **Task K15 账号/设备/用量/可见性/设置收尾**：登录支持区域选择（中国大陆 / Global 国际区，存 region 到 `KimiAuthStore` 并同步 auth/relay/usage base URL 与白名单，`KimiQRParser` 支持 `.ai`）；设备列表页支持重命名（`PATCH`）、移除/停用（`DELETE`/`deactivate` 经 KAP `/remote-control/devices`）并提示 3 台配额与当前连接设备下线警告；用量页接入 `KimiUsageService`（KAP 优先 + 直连兜底、`monthCode` 月 code 额度、`extraUsage` 加油包余额条）+ 2.11 配额重置卡入口与使用确认（`eligibility.reason` 中文说明）；连接诊断新增「电脑模型账号就绪」层（`GET /api/v1/auth` `models_ready`）+ MCP 状态文案改「已启用（配置）/已停用」；设置页加「Kimi 全局指令（AGENTS.md）」编辑页（`GET`/`PUT /fs:content` SHA-256 revision 乐观锁，412 提示重载）；`/ui-preferences` 置顶双向同步（2.9+，只同步 `sidebar.pinned_sessions`/`sidebar.pinned_workspaces`，`client_id` 防回显，`revision` 防乱序，失败保留本地 pin）；会话列表提供「显示其他客户端会话」入口（2.10+ `sessions:importable` → 列表勾选/一键 `sessions:import`，解决桌面 RC 看不到终端会话）；会话长按/菜单加「AI 生成标题」（40923 轻提示）与「重载配置与插件」、多选批量归档/恢复（2.7+ baseline 端点按版本尝试与部分失败提示）；链接标题卡接 `/url-metadata`（2.11+ 门，内存缓存 title/site_name）；新建会话支持「新 Worktree」选项（2.9+：选分支 `workspaces/{id}/git/branches`、是否带本地改动，传 `worktree` body + 匹配 managed `workspace_id`），会话顶部在 `worktree.setup.status` 为 `running`/`failed` 时显示进度/失败原因与「重试 / 在原目录继续 / 取消」按钮（`worktree:retry` / `worktree:use_local` / `worktree:cancel`），`40943` 错误提示「已有一条指令等待 worktree 就绪」；`WS` 多次连接失败时启用 HTTP `:wait` 降级横幅轮询（`session_wait` 门，`timeout_ms <= 15000`）。
- **Task K16 文档、README、全量回归与最终 review**：
  - 更新 `README.md`（Kimi Code 新能力说明、版本门要求、包结构说明）与 `Packages/KimiKit/README.md`。
  - 合并 `feat/local-chat-insights` 回 `master`（解决可能存在的极小冲突如 `FeralSchema` 若 K 未动则零冲突），跑 `xcodegen generate`。
  - 全量验证：`swift test --package-path Packages/StreamTTSCore`、`swift test --package-path Packages/KimiKit`、`xcodebuild test ... -only-testing:FeralTests`（在专用模拟器 `D8846BAE-...` 上，若失败用例是既有的与用户默认值相关的注明并核实干净模拟器是否通过）、`xcodebuild build-for-testing`（含 `FeralUITests` 编译）。
  - 派全分支 reviewer 子代理做最终整体 review（Spec 合规 + 并发安全 + 遗漏 bug），修掉 Critical/Important，清理临时 worktree，确认 `git status` 干净、所有提交都在本地 `master`（**无任何 push**）。
