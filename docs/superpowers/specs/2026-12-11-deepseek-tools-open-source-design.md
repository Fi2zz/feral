# DeepSeekTools 独立开源设计

日期：2026-12-11
状态：已批准（2026-12-11）

## 1. 背景与意图

`Packages/DeepSeekTools` 目前是 Feral 仓库里的本地 Swift Package：一个零外部依赖、Foundation-only 的客户端，封装 DeepSeek 的三项工具能力：

- ASR：`POST /v1/tools/asr`，整段 WAV 上传，返回文字。
- TTS：`wss://api.deepseek.com/v1/tools/tts`，文本进、PCM/WAV/Opus 帧出。
- 搜索：`POST /v1/tools/search`，一次请求返回摘要与可选正文。

包内已有 16 个基于 `URLProtocol` mock 的测试，本地 `swift test` 全绿；TTS 已实现，但 README 仍写着「占位」，已经过期。

目标是把这块能力抽成一个独立、公开、可长期维护的 Swift 库，同时满足两层需求：

1. 用户自己的其他项目（首先就是 Feral）可以像依赖任何第三方库一样，按版本依赖它。
2. 陌生开发者可以看懂、直接接入、跑起来，并愿意提 issue / PR。

成功的样子：一个外部开发者从 README 出发，10 分钟内完成「加依赖 → 配 Key → 跑通搜索或转写」；Feral 删除本地包后，改用远端 `1.0.0` 仍能编译并通过现有测试；仓库有许可证、CI、文档和发布记录。

## 2. 目标、非目标、反目标

### 目标

- 新建公开 GitHub 仓库 `Fi2zz/DeepSeekTools`，代码从 Feral 迁出，历史重新开始。
- 保持单一 library product `DeepSeekTools`，模块名不变，Feral 的 `import DeepSeekTools` 和调用代码不需要改。
- 公开 API 行为与现在一致；在 1.0.0 前补齐并发标注、文档注释和必要的公开接口说明。
- 英文源码注释、英文 DocC、英文主 README + 中文 README。
- MIT 许可证；语义化版本；首个正式版本 `1.0.0`。
- GitHub Actions 在 macOS runner 上跑 release build 和全部测试；示例 CLI 也参与构建。
- 提供可运行的 macOS CLI 示例，覆盖 search / transcribe / tts 三条路径。
- 补齐开源协作基本件：CONTRIBUTING、SECURITY、CODE_OF_CONDUCT、CHANGELOG、issue / PR 模板。
- Feral 改为依赖远端 tag，删除本地 `Packages/DeepSeekTools`，更新相关文档与 Makefile。

### 非目标

- 不做 DeepSeek 官方 SDK，也不代表 DeepSeek 官方立场。
- 不封装 Chat Completions、Embeddings、Files 等其它 DeepSeek 接口。
- 不包含录音器、音频播放引擎、麦克风权限、Keychain 管理；这些仍属于 App 侧。TTS 只交付音频帧。
- 1.0.0 不支持 Linux / Windows / tvOS / watchOS / visionOS；先聚焦 iOS 16+ 与 macOS 13+。
- 不做 CocoaPods / Carthage 分发，只用 Swift Package Manager。
- 不内置重试、退避、限流、计费统计；调用方自行决定策略。
- 不把 Feral 的 App 代码、UI 文案、Keychain service 名称或任何凭据带进新仓库。

### 反目标（技术上做成了也算失败）

- 仓库看起来像 DeepSeek 官方项目，或使用了 DeepSeek 的 logo / 品牌素材。
- 包只能在 Feral 里工作：依赖本地路径、隐藏的 App 模块、未公开的环境假设。
- 迁移过程中破坏 Feral 现有构建或测试。
- README 与实际行为再次不一致（例如继续写 TTS 是占位）。
- 仓库或 git 历史中出现任何 API Key、账号凭据、私有 App 代码。
- 对外承诺「服务端接口稳定」；实际上 `/v1/tools/*` 是未公开接口，随时可能变。

## 3. 约束

- **上游接口是非官方、未公开文档化的。** 客户端代码可以开源，但 README 必须明确：非官方项目、接口可能变化、使用需要自己的 DeepSeek 账号并可能计费。
- **商标。** 保留 `DeepSeekTools` 作为模块名和仓库名，但 README 标题下必须写 "Unofficial Swift client..."，并附非关联声明。不使用 DeepSeek logo。
- **凭据。** 示例只从环境变量 `DEEPSEEK_API_KEY` 读取；日志、错误信息、测试夹具不得出现真实 Key；不在仓库里放 `.env`。
- **平台。** 现有 `Package.swift` 声明 iOS 16 / macOS 13；TTS 依赖 `URLSessionWebSocketTask`，因此 1.0.0 只支持 Apple 平台。
- **工具链。** `swift-tools-version: 6.0`，target 仍用 Swift 5 language mode；CI 需要 Xcode 16+（swift-testing）。
- **第三方代码。** `StreamTTSCore` 是 MIT 的 vendored 上游代码，不进入新仓库；新仓库只包含 Feral 自有代码。
- **本机网络。** agent 运行环境无法解析 `github.com`，SSH 也因进程 uid 无法解析本地用户而不可用；Feral 的 `project.yml` 对 GitHub 包统一用 SSH URL。新仓库 README 给外部用户用 HTTPS，Feral 内部用 SSH。
- **建仓与推送需要用户。** 本机没有 `gh`，agent 环境也无法访问 GitHub。仓库已由用户创建：SSH `git@github.com:Fi2zz/deepseek_tools.git`，HTTPS `https://github.com/Fi2zz/deepseek_tools.git`。agent 负责在本地 `/Users/fitz/REPO/deepseek_tools` 准备完整仓库、提交、tag 和交接命令。若用户能提供可用的远端与凭据，也可以由 agent 推送。

## 4. 方案选择（已定）

### 4.1 包的形状：A. 单包单模块

- **A（选定）**：一个 `DeepSeekTools` product，包内按 ASR / TTS / Search 分目录。接入一条 `.package(url:)`，版本统一，维护成本最低。三个功能总量很小，拆分收益不足以抵消复杂度。
- B. 拆成 Core / ASR / TTS / Search 多个 product：可按需依赖，但版本、文档、发布矩阵都变复杂。
- C. 按功能拆多个仓库：过度设计，采用者不知道该依赖哪个。

### 4.2 Feral 的消费方式：A. 直接依赖远端 tag

- **A（选定）**：删除本地包，`project.yml` 指向 `ssh://git@github.com/Fi2zz/deepseek_tools.git`，`exactVersion: "1.0.0"`。CI 和外部用户走同一条 SPM 路径，打包问题无法隐藏。
- B. Feral 保留本地包、开源仓库做镜像：两份代码会漂移，且测不到真实接入体验。
- C. git submodule：在 XcodeGen + SPM 下体验最差。

本地开发库时，用 Xcode 的「Use Local Package」把 `DeepSeekTools` 指到 `../deepseek_tools`（`make generate` 重生成工程后需要重选），或临时把 `project.yml` 改成 `path:` 再改回。已验证 `project.local.yml` 的 include 不会覆盖主 spec 里的 packages，所以不用它做覆盖。

### 4.3 发布成熟度：A. 直接 1.0.0 + SemVer

- **A（选定）**：公开 API 面很小，先把该公开的公开、该标注的标注，再打 `1.0.0`。1.x 只做兼容新增，破坏性变更留给 2.0。
- B. 先发 0.1.0：更自由，但会降低陌生采用者的信心。

### 4.4 其余已定调用

- 仓库名与模块名都保留 `DeepSeekTools`；不加 "official" 字样。
- 许可证用 MIT；版权行默认 `Copyright (c) 2026 Fi2zz`，用户可改。
- 英文 `README.md` 为主，`README.zh-CN.md` 为中文镜像。
- 源码注释、测试名称、DocC 全部翻成英文；错误信息保持英文。
- DocC catalog + 文章；不在 1.0.0 部署独立文档网站。
- macOS CLI 示例放在 `Examples/DeepSeekToolsCLI`，独立 Package，不污染主库 product。
- 仓库先私有，1.0.0 检查通过后转公开；用户可选择一开始就公开。

## 5. 目标仓库形态

仓库地址：`https://github.com/Fi2zz/deepseek_tools`

初始目录：

```
DeepSeekTools/
├── Package.swift
├── README.md
├── README.zh-CN.md
├── LICENSE
├── CHANGELOG.md
├── CONTRIBUTING.md
├── SECURITY.md
├── CODE_OF_CONDUCT.md
├── .gitignore
├── .spi.yml
├── .github/
│   ├── workflows/ci.yml
│   ├── workflows/consumer-check.yml
│   ├── ISSUE_TEMPLATE/bug_report.yml
│   ├── ISSUE_TEMPLATE/feature_request.yml
│   ├── ISSUE_TEMPLATE/config.yml
│   └── pull_request_template.md
├── Sources/DeepSeekTools/
│   ├── DeepSeekTools.swift              # 模块入口/DocC 可放这里或 catalog
│   ├── DeepSeekToolsClient.swift
│   ├── DeepSeekToolsError.swift
│   ├── ASR/DeepSeekAsr.swift
│   ├── TTS/DeepSeekTtsSession.swift
│   ├── TTS/DeepSeekTtsTransport.swift
│   ├── Search/DeepSeekSearch.swift
│   └── DeepSeekTools.docc/
│       ├── DeepSeekTools.md
│       ├── GettingStarted.md
│       ├── SpeechToText.md
│       ├── TextToSpeech.md
│       ├── WebSearch.md
│       └── ErrorHandling.md
├── Tests/DeepSeekToolsTests/
│   ├── DeepSeekAsrTests.swift
│   ├── DeepSeekTtsTests.swift
│   └── DeepSeekSearchTests.swift
└── Examples/DeepSeekToolsCLI/
    ├── Package.swift
    └── Sources/DeepSeekToolsCLI/main.swift
```

说明：

- 主包的 `Package.swift` 保持一个 library product、一个 target、一个 test target；不加运行时依赖。
- 示例 CLI 用 `.package(path: "../..")` 依赖主包；CI 里单独 `swift build --package-path Examples/DeepSeekToolsCLI`。
- `.spi.yml` 用于 Swift Package Index 识别 DocC target；提交到 SPI 是发布后的可选手动步骤。

## 6. 1.0.0 公开 API

1.0.0 的准则是**保持当前所有 public 符号 public、行为不变**，不为了「像框架」而扩张，也不在发布前做源码级降级。下面只列主要入口，不代替 public API 审计：

- `DeepSeekToolsClient`
  - `init(apiKey:session:baseURL:)`
  - `static let defaultBaseURL`
  - `transcribe(fileURL:) async throws -> String`
  - `search(_:count:needContent:) async throws -> [DeepSeekSearchResult]`
  - `makeTtsSession(voice:format:) -> DeepSeekTtsSession`
- `DeepSeekSearchResult`：现有字段与默认值不变。
- `DeepSeekTtsSession`
  - `sendText(_:) async throws`
  - `finishText() async throws`
  - `events() -> AsyncThrowingStream<DeepSeekTtsEvent, Error>`
  - `cancel()`
- `DeepSeekTtsEvent`：`.audio(Data)` / `.finished(code:message:)`
- `DeepSeekTtsVoice`：`.stella` / `.tide`
- `DeepSeekTtsFormat`：`.pcm` / `.wav` / `.opus`
- `DeepSeekToolsError`：`feature` / `kind` / `status` / `code` / `message` 不变。

当前 public 但未在上文展开的符号也保留：`DeepSeekToolsClient.apiKey`、`.session`、`.baseURL`（只读属性），`DeepSeekSearchResult.init`，`DeepSeekToolsError.init`。发布前用 `grep -R "public" Sources` 加 DocC 符号图做一次审计，确保每个 public 符号都有英文文档，且没有意外新增的公开面。

1.0.0 前必须处理的实现问题：

- `DeepSeekTtsSession` 的 `Sendable` / 并发语义要明确。若保持 class，标注 `@unchecked Sendable` 并用锁或串行约束保证安全；若改 actor，不能改变外部调用方式。最终选择由实现计划决定，但必须在 1.0.0 前有测试覆盖。
- 所有 public 符号有英文 DocC 注释，包含参数、返回值、抛错条件、线程/取消语义。
- 不为 ASR 增加 `Data` 重载；不做录音、重采样、WAV 头写入（示例 CLI 自己写 WAV 头）。
- `transcribe(fileURL:)` 按扩展名决定 multipart 的 filename / Content-Type：`.wav` → `audio/wav`，`.ogg` / `.opus` → `audio/ogg`；无法识别时按 WAV 处理，并在 DocC 写明。

明确写进 README / DocC 的行为边界：

- ASR 上限 8 MiB，超限在本地抛 413 结构化错误；服务端还限制 120 秒与 WAV/Ogg Opus 格式。
- Search 响应超过 4 MiB 按 decoding 错误处理；query 会 trim 并截断到 128 字符；空 query 返回空数组。
- TTS `cancel()` 立即关闭连接并丢弃剩余音频；`events()` 被提前 break 时会取消连接。
- `events()` 只支持单消费者；`DeepSeekTtsSession` 是一条一次性会话，`finished` 或 `cancel` 后要新建会话。
- 库不重试、不限流、不缓存、不记录 Key；计费字符上限与换会话策略由调用方负责。

## 7. 文档与示例

### README.md（英文）

顺序：

1. 标题 + "Unofficial Swift client for DeepSeek ASR, TTS and Web Search"。
2. 非关联声明（不隶属于 DeepSeek；接口非公开、可能变化）。
3. Requirements：Xcode 16+、iOS 16+、macOS 13+。
4. Installation：SPM HTTPS URL，`from: "1.0.0"`。
5. Quick start：Key、client、search、ASR、TTS 流式示例。
6. Error handling：`DeepSeekToolsError` 字段与建议分类。
7. Platform support / limitations / privacy：音频与文本会发给 DeepSeek，可能计费；Key 由调用方保管。
8. Documentation / Example / Contributing / Security / License 链接。
9. CI、License、平台 badges。

`README.zh-CN.md` 是同一内容的完整中文镜像，不做「简版」。

### DocC

- 落地页写清项目定位、非官方声明、平台支持、安装方式。
- 文章覆盖 Getting Started、Speech to Text、Text to Speech、Web Search、Error Handling。
- 每个 public 符号的注释从中文翻成英文，并补充 DocC 参数/返回值/抛出说明。

### 示例 CLI

`Examples/DeepSeekToolsCLI` 不引入 ArgumentParser，手写子命令，保持零依赖：

```
DEEPSEEK_API_KEY=... swift run deepseek-tools search "Swift concurrency"
DEEPSEEK_API_KEY=... swift run deepseek-tools transcribe ./sample.wav
DEEPSEEK_API_KEY=... swift run deepseek-tools tts "Hello" --out hello.wav
```

- `search` 打印标题、URL、摘要。
- `transcribe` 打印整段文字。
- `tts` 收集 PCM 帧，写一个合法的 WAV 文件，供 `afplay` 播放；不做实时播放。
- 支持 `DEEPSEEK_BASE_URL` 覆盖端点，便于联调。
- CLI 只构建、不在 CI 里真连网。

## 8. 工程、协作与发布

### CI

`.github/workflows/ci.yml`：

- 触发：`push` / `pull_request` 到 `main`。
- Runner：`macos-15`（Xcode 16.x），如 runner 退役再升。
- 步骤：checkout → `swift --version` → `swift build -c release` → `swift test` → `swift build --package-path Examples/DeepSeekToolsCLI`。
- `permissions: contents: read`；不跑任何需要 Key 的网络测试。

### Consumer smoke check

`.github/workflows/consumer-check.yml`：

- 触发：`release: types: [published]`，以及带 `version` 输入的 `workflow_dispatch`。
- Runner：`macos-15`，干净环境，不配置本机那种 `insteadOf` 重写。
- 步骤：生成一个临时 Swift Package，依赖 `https://github.com/Fi2zz/deepseek_tools.git`、`from: <version>`，`import DeepSeekTools` 后 `swift build`。
- 作用：在 GitHub 侧真实走一遍 README 的 HTTPS 安装路径，验证 tag、Package.swift 和匿名解析；本机 agent 环境无法做这件事。
- 前提：仓库已转公开；如果 consumer 解析失败，发布检查不算完成。

### 许可证与版本

- `LICENSE`：MIT，`Copyright (c) 2026 Fi2zz`。
- `CHANGELOG.md`：Keep a Changelog 格式，首个条目 `## [1.0.0] - 2026-12-11`。
- Git tag `1.0.0`，GitHub Release 附变更摘要与安装片段。
- 版本承诺：库 API 遵循 SemVer；上游 `/v1/tools/*` 服务行为不在承诺范围内。

### 协作文件

- `CONTRIBUTING.md`：环境要求、`swift test`、示例构建、代码风格（Swift API Design Guidelines）、测试要求、英文注释、不要提交 Key、PR 流程。
- `SECURITY.md`：通过 GitHub Security Advisories 私下报告；不要公开贴 Key；说明支持版本。
- `CODE_OF_CONDUCT.md`：Contributor Covenant 2.1，执行联系方式默认 GitHub `@Fi2zz`。
- Issue 模板：bug report 要求版本、平台、最小复现、脱敏日志；feature request 要求使用场景与 API 草案。
- PR 模板：改了什么、为什么、如何测试、是否改公开 API。
- `.gitignore`：`.build/`、`.swiftpm/`、`DerivedData/`、`.DS_Store`、`*.xcuserstate`、`.env`、示例输出 `*.wav`（示例目录可单独保留测试素材）。

### 建仓与发布顺序（用户检查点）

agent 不接触 GitHub token；以下 GitHub 侧动作由用户执行，agent 提供逐条命令。

1. agent 在 `/Users/fitz/REPO/deepseek_tools` 准备完整仓库：代码、文件、首次提交、本地 tag `1.0.0`。
2. 用户创建空仓库 `Fi2zz/DeepSeekTools`（先私有；不勾选 README / license / gitignore）。
3. 用户添加 remote、推送 `main`；**检查点 1：等 CI 绿**。
4. 用户把仓库转公开。
5. 用户推送 `1.0.0` tag，创建 GitHub Release；consumer-check 自动运行。
6. **检查点 2：确认 consumer-check 绿**，并确认匿名 HTTPS clone / 全新 consumer 能解析 `1.0.0`。
7. 提交 Swift Package Index（可选，发布后）。

如果用户之后提供可用的 GitHub token 或让 agent 能访问 GitHub，可以把 3–6 步自动化，并额外处理 secret 注入与清理。

## 9. Feral 侧切换

改动：

- `project.yml`：
  - 删除 `DeepSeekTools: path: Packages/DeepSeekTools`。
  - 增加远端包：`url: ssh://git@github.com/Fi2zz/deepseek_tools.git`，`exactVersion: "1.0.0"`。
  - 两个 target 的 `package: DeepSeekTools` 依赖保持不变。
- 删除 `Packages/DeepSeekTools` 整个目录。
- `Makefile`：`test-package` 只跑 `Packages/StreamTTSCore`；帮助文案同步。
- `README.md`：
  - 「跑两个包的单测」改为只跑 StreamTTSCore，并指向新仓库的 CI。
  - 目录结构里删掉本地 DeepSeekTools，改为远端依赖说明。
  - 增加本地开发库的覆盖方法。
- 不改 `Feral/` 下任何 Swift 源码；这是验收条件之一。

验收：

- agent 侧能用本地 path 覆盖跑通 `make generate` 与相关测试；最终 remote 解析由用户在能访问 GitHub 的环境执行。
- `make test-package` 通过。
- Feral 现有单测通过（至少 `FeralTests` 中与 DeepSeek 相关的用例）。
- 全新克隆的 Feral 在配好 SSH 的机器上能解析依赖并构建（用户侧验证）。

## 10. 风险与缓解

| 风险                                   | 影响                     | 缓解                                                                                                                                        |
| -------------------------------------- | ------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------- |
| `/v1/tools/*` 是非公开接口，随时可能变 | 库可能失效               | README/DocC 明确非官方；错误结构化，便于上层降级；不承诺服务端稳定                                                                          |
| 名称含 DeepSeek 商标                   | 观感/法律风险            | 标题与 README 首屏写 Unofficial、非关联；不用官方素材                                                                                       |
| 1.0.0 过早锁 API                       | 后续改动束手束脚         | 发布前集中审查 public 面；1.x 只做兼容新增                                                                                                  |
| TTS 并发语义不清                       | Swift 6 采用者踩坑       | 1.0.0 前明确 Sendable/actor 方案并补测试                                                                                                    |
| 中文注释翻译引入偏差                   | 文档误导                 | 翻译后逐文件对照行为与测试；DocC 与 README 互相校验                                                                                         |
| 建仓/推送依赖用户手动操作              | 阻塞发布                 | agent 先在本地准备完整仓库与 tag；实现到推送步骤时明确叫用户建仓并交接命令                                                                  |
| agent 环境无法访问 GitHub              | 无法本地验证 remote 解析 | 用本地 path 覆盖完成代码与测试验证；remote 解析、CI、发布由用户在可联网环境确认；`consumer-check` workflow 在发布 tag 上补上 HTTPS 消费验证 |
| 示例 CLI 需要真实 Key                  | CI 无法端到端            | CI 只构建；README 说明手动跑法与计费                                                                                                        |

## 11. 验收标准

- 新仓库公开可访问，`https://github.com/Fi2zz/deepseek_tools.git` 可被匿名克隆（用户推送后验证）。
- `swift build -c release`、`swift test`、示例 CLI 构建在 agent 本地通过；CI 在用户推送后通过。
- `consumer-check` workflow 在发布的 tag 上跑绿：从零 consumer 用 `.package(url: "https://github.com/Fi2zz/deepseek_tools", from: "1.0.0")` 能解析并编译。
- 用户确认 tag、Release、公开可见性和匿名 HTTPS clone 状态。
- 仓库包含 LICENSE、双语 README、DocC、CHANGELOG、CONTRIBUTING、SECURITY、CODE_OF_CONDUCT、issue/PR 模板。
- 仓库无真实 Key、无 Feral App 代码、无 `StreamTTSCore` 上游代码。
- Feral 删除本地包后，`Feral/` 源码零改动，构建与测试通过。
- Feral README / Makefile 不再引用已删除的本地包路径。

## 12. 留给实现计划的细节

- TTS 会话并发实现的具体方案（class + 锁 vs actor）与测试。
- DocC 每篇文章的具体措辞与符号链接。
- CLI 参数解析与 WAV 头写入的具体实现。
- CI runner 与 Xcode 版本的最终锁定。
- 本地覆盖 `project.local.yml` 的 XcodeGen 写法验证。
- Swift Package Index 提交时机与 `.spi.yml` 内容。

## 13. 需要用户参与/确认的点

- **建仓与推送**：实现推进到发布时，会叫用户创建 `Fi2zz/DeepSeekTools` 并执行推送；agent 提供完整本地仓库与交接命令。默认先私有，发布 1.0.0 时转公开。
- **发布检查点**：用户需要确认（1）首次推送后 CI 绿；（2）转公开、推 tag、创建 Release 后 consumer-check 绿，且匿名 HTTPS clone / 全新 consumer 能解析。agent 不接触 GitHub token；如果愿意提供 token，可以再讨论自动化。
- **版权署名**：LICENSE 默认写 `Copyright (c) 2026 Fi2zz`；要真实姓名或别的署名，发布前告知。
- **行为准则联系方式**：默认 GitHub `@Fi2zz`；有专门邮箱可替换。
