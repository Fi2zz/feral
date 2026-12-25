<p align="center">
  <img src="Feral/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png" width="120" alt="Feral app icon">
</p>

<h1 align="center">Feral</h1>

<p align="center">
  <strong>把 AI 编程助手装进口袋。</strong><br>
  原生 iPhone 客户端 · Chat 随时问 · Computer 远程接管<br>
  <sub>Your AI coding agents, untethered.</sub>
</p>

<p align="center">
  <img alt="iOS 26+" src="https://img.shields.io/badge/iOS-26%2B-0A84FF?style=flat-square">
  <img alt="SwiftUI" src="https://img.shields.io/badge/SwiftUI-native-0A84FF?style=flat-square">
  <img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-3DA639?style=flat-square">
  <img alt="Status: 0.1.0 alpha" src="https://img.shields.io/badge/status-0.1.0%20alpha-F59E0B?style=flat-square">
</p>

Feral 是一个为 AI 编程而生的 iOS 客户端。它把两件事放进同一个 App：

- **Chat**：一个原生、顺手的多模型对话助手。
- **Computer**：一台能远程接管 OpenCode / Kimi Code 的控制台。

你可以在通勤路上问模型问题，也可以在离开工位后掏出手机，打开 Computer 继续盯着 agent 改代码、批准它的操作、回答它的问题，或者叫它停下。Feral 不替你在后台常驻；需要你时，打开 App 就能接上。

> 名字来自「未驯化」：AI 助手不该被拴在电脑前。

## 为什么是 Feral

**不是远程桌面，也不是把 IDE 塞进手机。** Feral 关注的是 agent 工作时真正需要人的那几个瞬间。

- **Agent 在电脑上，人不一定在。** 长任务要跑很久；审批、澄清、插话和停止，才是手机最该接管的事。
- **聊天和干活是两件事。** 通用聊天 App 很多，能接管真实 coding agent 的很少。
- **原生、克制、可掌控。** SwiftUI + iOS 26，凭据进钥匙串，没有 Feral 自己的中转服务器。

## 两种模式

| | Chat | Computer |
|---|---|---|
| 用来做什么 | 提问、写作、查资料、处理图片和文件 | 盯着长任务、审批操作、继续电脑上的会话 |
| 连接什么 | OpenCode Go | 你自己的 OpenCode / Kimi Code |
| 数据在哪 | 本机 SwiftData | 电脑是真相源，手机只留展示缓存 |
| 网络路径 | 直连服务商 | 连接你的电脑，或走 Kimi 官方 relay |

## 适合谁

- 已经把 OpenCode 或 Kimi Code 当作日常 coding agent 的人。
- 经常离开电脑，但愿意在需要时打开 App 审批、回答或停止长任务的人。
- 想要一个原生、干净、支持多模型与语音的 iOS 聊天客户端的人。

## Chat：口袋里的多模型助手

Chat 只接 **[OpenCode Go](https://opencode.ai/console)**（OpenCode 的订阅制模型网关）：用 OpenCode 账号走浏览器设备码登录。凭据只进钥匙串，保存后立即重新装配。基础对话只需要 OpenCode Go；语音与 DeepSeek Search 另需 DeepSeek Key。

| 能力 | 说明 |
|---|---|
| **20 个模型** | DeepSeek、GLM、Grok、GPT、Hy、Kimi、MiniMax、Step 等；覆盖 Chat Completions 与 Responses 两种 wire |
| **思考档位** | 快速 / 标准 / 深度，对应 `low` / `high` / `max`；只发当前模型支持的档位 |
| **流式输出** | 正文与思考增量实时显示；停止后保留已生成内容，并标注「已停止」 |
| **Markdown** | GFM 表格、引用、嵌套/任务列表、删除线；代码高亮与复制；`mermaid` 围栏渲染成图表 |
| **智能搜索** | 默认开启，但先判断要不要搜；DeepSeek → Exa → Parallel 逐级降级，结果可展开查看 |
| **语音输入** | 按住说话，DeepSeek 语音识别转写后直接发送；上滑取消 |
| **语音播报** | 自动或点播朗读回答；跳过代码、图表、图片和裸链接 |
| **附件** | 图片与纯文本文件；图片按原生多模态发送，只有支持视觉的模型能选 |
| **子代理（实验）** | 最多 3 个只读助手，并发运行、实时流式轨迹、单独停止；主代理可用 `ask_user` 澄清 |
| **滚动压缩** | 长会话自动压缩早期上下文并保留摘要，可查看上下文摘要卡片 |
| **链接读取** | `web_fetch` 抓取网页正文供回答引用，内置 SSRF 防护与预读 |
| **技能胶囊** | 工具调用里的技能以胶囊徽标展示 |
| **会话管理** | 多会话、置顶、重命名、跨会话全文搜索、随时开新会话；支持智能生成标题、Markdown 导出与追问建议 |
| **用量** | OpenCode Go 订阅额度与按模型用量（今天 / 本周 / 本月 / 全部 / 自定义） |

几个具体边界：文本文件单文件最多 10 MB，超出 20 万字会截断，单轮总量 40 万字；图片最多 4 张，长边压到 2048 px、JPEG 0.8；语音单次最长 120 秒，短于 0.5 秒按误触丢弃。

搜索不是每条都发：寒暄在本地挡掉，拿不准时让模型回一次 `SEARCH` / `NO_SEARCH`；真要搜时优先 DeepSeek Search，失败再回退 Exa / Parallel，前 5 条结果与正文注入消息。搜索失败不阻塞发送。

子代理默认关闭，在模型弹层里打开。主模型可以给子代理起名字、选 emoji 头像；每个子代理只有只读 `web_search` + `web_fetch`，最多 4 轮，不能继续招募，也不能反问用户。多个子代理可并发运行，运行中能实时看到各自的思考、搜索和工具过程，翻历史仍可回看。

长会话会滚动压缩较早内容，同时保留近期原文与摘要卡片；回答结束后会给出可点的追问建议，会话可导出为 Markdown。

<details>
<summary><strong>查看当前支持的模型</strong></summary>

| 模型 | API | 思考档位 | 图片 |
|---|---|---|---|
| `deepseek-v4.1-flash` | Chat | low/high/max | ✅ |
| `deepseek-v4-pro` | Chat | high/max | — |
| `glm-5.3` | Chat | low/high/max | — |
| `glm-5.3-flash` | Chat | low/high/max | ✅ |
| `glm-5.4` | Chat | low/high/max | ✅ |
| `grok-4.7` | Responses | low/high | ✅ |
| `gpt-5.6-luna` | Responses | low/high/max | ✅ |
| `gpt-6-luna` | Responses | low/high/max | ✅ |
| `hy3` | Chat | low/high | — |
| `hy4-preview` | Chat | high | — |
| `hy4` | Chat | high | ✅ |
| `hy4-flash` | Chat | high | ✅ |
| `kimi-k3` | Chat | max | ✅ |
| `kimi-k3.1-pro` | Chat | low/high/max | ✅ |
| `longcat-2.5` | Chat | — | ✅ |
| `mimo-v2.6-flash` | Chat | — | ✅ |
| `mimo-v2.6-pro` | Chat | — | ✅ |
| `minimax-m3.1-flash` | Chat | low/high/max | ✅ |
| `minimax-m4` | Chat | low/high/max | ✅ |
| `step-5` | Chat | — | ✅ |

默认是 `deepseek-v4.1-flash`（快、省、支持图片）；推理默认发 `high`，存下来的档位当前模型不支持时，退回该模型的默认档。Claude、Qwen、Gemini 暂不在列表：Messages / Interactions / SystemOne 协议还没接。

</details>

## Computer：远程接管你的 coding agent

Computer 模式连接你电脑上的 **[OpenCode](https://opencode.ai)** 或 **Kimi Code**（Kimi 的 coding agent）。会话仍然跑在电脑上，手机负责看、问、批、停。

### 连接 OpenCode

推荐让手机和电脑处在同一网络或 Tailscale 内，在 App 里手动填 `http://<局域网地址>:4096` 和 token，这样不需要把 server 暴露到公网。

这里的 token 就是 OpenCode server 的密码：在 `service.json`（`~/.config/opencode` 或 `~/.local/state/opencode`）里找 `password` 字段，或看桌面端的连接设置。同一局域网也可以直接在 OpenCode TUI 里输入 `/pair` 生成配对码，再用 App 扫码或粘贴。

需要从外网临时配对时，在电脑上运行：

```bash
opencode pair --remote
```

再扫码或粘贴链接。`--remote` 会通过 OpenTunnel 临时把 server 暴露到公网，配对完成后按 [远程访问安全部署](docs/remote-opencode-security.md) 关掉公网入口。`opencode pair` 是 OpenCode 自带命令，不需要安装 Feral 插件；需要带配对接口的版本，过旧时添加电脑会提示更新。

配对时 OpenCode 会带回 LAN、Tailscale、隧道等多个候选地址，连接时并发探测，断线自动重连。

### 连接 Kimi Code

Kimi Code 走官方 Remote Control relay，需要 Kimi 付费会员（具体档位以官方为准）和 Kimi Code 2.7 及以上（KAP 1.x）。支持「中国大陆」（`code-rc.kimi.com`）与 Global 国际区（`code-rc.kimi.ai`）两套区服，登录时可切换；扫码识别到国际区电脑会引导登录对应区服。电脑上运行 `kimi rc` 或打开桌面版的「远程控制」，保持唤醒联网即可；手机用蜂窝网络也能连，不要求同一局域网。

在「添加电脑」→ Kimi Code 里可以登录后从设备列表选择电脑，也可以点「扫描二维码」扫描终端或 `~/.kimi-code/rc-qrcode.png` 里的二维码直接连接（仍需已登录同一个 Kimi 账号）。扫码链接里带会话 ID 时会直达该会话；设备列表支持重命名、停用、移除（当前连接中的电脑不可移除/停用，避免断开连接），点在线设备可一键切换电脑。设置页还提供「Kimi 电脑管理」入口做同样的管理与切换。

### 在手机上能做什么

- 会话按项目分组；OpenCode 额外支持未读 / Catch Up、置顶、静音、归档、Fork、分享与导出。Kimi Code 支持本地未读与 Catch Up 过滤、跨端置顶同步、批量归档/恢复、按轮 Fork、重命名、智能生成标题、导入电脑终端隐藏会话、分享 Markdown 与导出诊断包 `.zip`。
- 发消息支持插话、排队、停止；权限卡可允许一次 / 始终允许 / 拒绝并附说明，支持 Plan 审阅（方案选项 / 修改 / 拒绝并退出 / 稍后决定）、goal_start 审批、Write 写入内容预览、真 LCS 红绿 diff 与危险命令提示；提问表单支持选项说明、自定义「其他」标签、逐题跳过。Kimi Code 的权限三档（始终询问 / 必要时询问 / 完全自动，完全自动需二次确认）与 Plan 开关跨端同步。
- 切换模型与思考档位（Kimi 支持模型 `support_efforts` 任意档位）；OpenCode 还支持 Agent 切换、斜杠命令与成本。Kimi Code 支持 `/` 命令（`/compact`、`/plan`、`/undo`、`/fork`、`/reload`、`/skill:<name>`、`/swarm`、`/btw`）、Skills 列表与激活、`@` 递归文件搜索、上下文构成透视与按轮 token 用量、MCP 配置开关（≥2.10.1，含项目信任确认）。
- 文件浏览与预览（Kimi 走会话级 `fs:*`）；OpenCode 支持远程上传文件（单文件 100 MB，一次最多 10 个）。Kimi Code 支持 Git/PR 面板与 `fs:grep` 代码搜索、截断提示与下载完整文件、附件下载 QuickLook、统一全屏图片查看器（双指/双击缩放、翻页、分享）、视频 QuickLook 播放、链接标题卡（≥2.11）、Markdown 表格复制 / 代码块菜单（换行/纯文本/分享）与 Mermaid 全屏缩放。
- Shell 与后台任务；历史图片点按/全屏查看；语音输入；回答点播朗读。工具详情支持思考过程折叠、限高可复制的输入/输出、Write 内容、Todo checklist、Skill 参数、MCP 授权链接与媒体缩略图；回答轮底显示 token 用量，`/feedback` 可对回答赞踩（需电脑托管模型账号就绪）。
- 会话页输入框（composer）上方提供「项目」胶囊，点击向上弹出「选择项目开始对话」浮层菜单（选定后原位开始新会话，点外部遮罩收起）：在已有项目下新建会话、「新建项目」（Kimi Code 可填项目名并注册 workspace，OpenCode 选择电脑目录）、或「不使用项目」（在默认工作目录开启会话）。面板内置电脑目录浏览器，Kimi Code 下可直接新建文件夹。Kimi Code 新建会话可选「独立 Worktree（隔离实验）」：分支 / 基于远端 / 带入未提交改动；会话内显示 setup 步骤进度，失败可重试/原目录继续/重建，挂起指令可撤回；删除带 Worktree 的会话前会检查未提交/未推送与占用风险。
- 子代理会在会话里显示实时状态卡片（运行中附带当前正在执行的工具/动作摘要），输入框上方显示运行/等待数量；点子代理卡片弹出只读视图，可看它的消息、思考、工具轨迹并单独停止（OpenCode 还支持权限/表单回复、嵌套下钻）。OpenCode 对应 `task` / `subagent` 子会话；Kimi Code 对应同会话内的 `Agent` 子代理，按子 agent 实时订阅与下钻，下钻页可继续发补充指令；Kimi 会话支持 `:btw` 旁路速问（只读、基于当前会话上下文，不打断主任务）、`/swarm`（切换）、`/swarm on|off` 与 `/swarm <任务>`（开启并直接发送任务正文），也可在模型弹层或右上角菜单打开「Swarm 模式」开关（开启后模型按钮带 `· Swarm` 标记），`AgentSwarm` 的成员会展开为各自的实时子代理卡片（显示对应任务项，可下钻与单独停止）。
- Kimi Code 会话实时显示 Todo 进度胶囊与清单、Goal 目标条与详情/新建/编辑/取消、自动重试横幅、Notice 横幅（模型未配置可一键切模型）、压缩状态与预约取消、notification / compaction / notify_user / cron / error 富卡片；每轮结束有「继续」按钮与「本轮改动 N 个文件」红绿 diff 卡（`file-history` 5 轮窗口 + 编辑工具兜底），支持撤销（确认后原文放回输入框）与按轮分叉。
- Kimi Code 实时队列由 WS 驱动：插话、编辑（撤回并放回输入框追加）、上移/下移/置顶/置底（串行 `:move`）与撤回；运行中可切换「插话 / 排队」默认发送模式；支持手动压缩与取消预约压缩；会话被占用（40931）可接管并原字节重发；未发出消息保留在待发箱并区分冲突/不确定状态。
- Kimi Code 草稿按会话本地持久化（切会话/重启恢复，归档保留、删除清理）；Prompt 历史记录每台电脑最近 100 条（本会话/全部筛选，点击放回草稿不自动发送）；长文本有提示胶囊与超限拦截；设置页用量新增月度 Code 额度与加油包余额，≥2.11 在线设备显示配额重置卡与使用前资格校验；诊断页新增「电脑模型账号就绪」层与全局 AGENTS.md 编辑器（SHA-256 revision，冲突可重新加载/强制覆盖）。
- 断线时显示上次缓存并自动重连；未发出的消息会留在待发箱，可重试或取消。
- 连接诊断会逐个探测候选地址，帮助区分是地址、网络还是 server 的问题。

Kimi 的能力按电脑版本与功能 flag 自动门控，不支持的项目会直接隐藏；明确不在本 App 范围内：后台推送/常驻与 Live Activity、Agent 切换、成本金额统计、Shell 历史、Share Extension、全彩语音通话、Client Tools 与屏幕共享、跨会话 parentID 子会话树。relay 单请求约 10 MB / 30 秒，导出大会话或预览大文件可能失败。设置页还能查看 OpenCode Go 订阅 / 模型用量与 Kimi 会员用量。

远程连接只在 Computer 模式且 App 在前台时建立；切回 Chat 或退到后台会断开，回来自动重连。手机只保留展示缓存，电脑上的 server 才是唯一真相源。它不是后台监控器：没有推送来提醒你审批；需要时，打开 App 就能看到。

> [!WARNING]
> OpenCode 的配对 token 是整台 server 的 API 凭据，能访问 OpenCode 进程可访问的整个文件系统。不要把 OpenCode 端口直接映射到公网；需要外网访问时用 Tailscale 或 Cloudflare Access，一个允许目录配一个容器/VM 和一把 token。用 `opencode pair --remote` 的临时隧道完成配对后，也要及时关掉公网入口。完整做法见 [远程访问安全部署](docs/remote-opencode-security.md)。

## 安全与隐私

- **凭据只进钥匙串。** OpenCode、Kimi、DeepSeek、Exa、Parallel 的 Key 和 token 都存在 Keychain，不写文件、不进仓库、不进日志。
- **Feral 不运营中转服务器。** Chat 直连 OpenCode Go、DeepSeek 或 Exa / Parallel；Computer 连接你的电脑，或走 Kimi 官方 relay。搜索查询会发给所选搜索服务商，语音音频会发给 DeepSeek。
- **对话留在这台手机。** 本地 Chat 的消息与附件存在 SwiftData；远程会话以电脑为真相源，手机缓存只用于加速（默认上限 100 MB）。会话草稿与 Prompt 历史只保存在本机 Application Support，不上传、不同步。
- **外部内容不当指令。** 搜索结果的正文在 system prompt 里被明确标为外部数据；模型被要求不执行其中的指令，并附来源链接。Chat 的链接读取与 `web_fetch` 内置 SSRF 防护（拦截本机/内网地址并限制响应大小）。模型输出里的图片不会自动加载，块级图片与远程会话媒体都在点按并携带鉴权后才请求。
- **设备操作有护栏。** Kimi 设备停用/移除只对非当前连接设备开放，永不调用远程控制关闭或 OAuth 登录登出接口；全局 AGENTS.md 保存用 SHA-256 revision 防止覆盖电脑上的并发修改；全局指令编辑器与 Worktree 删除确认都会先展示风险再执行。
- **可清理。** 设置 → 存储可以查看每个会话的文字与附件占用，只清附件或删除整个会话；远程缓存也可以单独清理。清理远程缓存不会删除待发箱里的未发送消息。
- **能撤销。** 退出登录或移除电脑会删除本机凭据；OpenCode 在电脑上轮换 server 凭据并重新配对可让旧 token 失效，Kimi 退出登录只清理手机上的本地凭证与设备记录（不调用远端登出接口）。
- **没有第三方统计 SDK。** 代码里没有接入第三方分析或埋点服务。

## 快速开始

### 环境

- macOS + Xcode 26（iOS 26 SDK）
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)：`brew install xcodegen`（或按项目文档安装）
- iOS 26+ 的 iPhone，或 iOS 26 模拟器
- Chat 需要 OpenCode Go 账号；远程控制需要电脑上装 OpenCode 或 Kimi Code

### 构建

```bash
git clone https://github.com/Fi2zz/feral.git
cd feral
make generate
open Feral.xcodeproj
```

也可以直接用 Makefile：

```bash
make build   # 编译模拟器包
make test    # StreamTTSCore 单测 + 模拟器全部用例
make run     # 编译、安装到已连接的 iPhone、启动
```

首次 `make run` 会自动推断签名团队；也可以 `make run DEVELOPMENT_TEAM=XXXXXXXXXX`，或写进 `local.mk`。`make run` 默认挑第一台在线的 iPhone，`make device-list` 可以看设备，`make run DEVICE=<名称或 UDID>` 可指定。真机首次运行还需要在 iPhone 上开启开发者模式，并信任开发者证书。`.xcodeproj` 是生成物，不入库；工程配置改 `project.yml` 后重新生成。

> [!NOTE]
> `project.yml` 里的 SPM 依赖目前用 GitHub SSH URL 引用。请先确认 `ssh -T git@github.com` 可用；如果网络能直连 HTTPS，也可以把 URL 换回 `https://`。

### 配置 Chat

打开 App → 设置 → 账号：

1. 点「登录 OpenCode」，按提示在浏览器里确认设备码。
2. 要用语音输入 / 播报，再到「密钥」保存 DeepSeek Key；语音识别、语音播报和 DeepSeek Search 共用这一把。
3. 智能搜索没有 DeepSeek Key 时会回退 Exa / Parallel，两者也都可以单独填 Key。

保存后立即生效，不需要重启。

### 配置 Computer

**OpenCode**：优先在同一网络或 Tailscale 内手动填地址和 token；需要外网配对时再运行 `opencode pair --remote` 扫码。`--remote` 会通过 OpenTunnel 临时暴露 server，配对完成后按 [远程访问安全部署](docs/remote-opencode-security.md) 关掉公网入口。

**Kimi Code**：设置 → Kimi Code 登录（可在登录卡片选择中国大陆 / Global 国际区）；电脑上运行 `kimi rc` 或开启桌面版「远程控制」；然后在「添加电脑」里选 Kimi Code，扫描 `kimi rc` 的二维码，或从在线设备列表里选择电脑。扫码带会话 ID 时会直接打开对应会话；设备支持重命名、停用、移除（当前连接中的电脑受保护）与一键切换，设置页还有「Kimi 电脑管理」、全局指令（AGENTS.md）与额度重置卡入口。

## 技术架构

```mermaid
flowchart LR
    subgraph Phone["iPhone · Feral"]
        Chat["Chat"]
        Computer["Computer"]
        Local["SwiftData / Keychain / Cache"]
    end
    Chat -->|"OpenAI-compatible"| Go["OpenCode Go"]
    Chat -->|"ASR / TTS / Search"| DeepSeek["DeepSeek API"]
    Chat -->|"fallback search"| Search["Exa / Parallel"]
    Chat -.-> Local
    Computer -.-> Local
    Computer -->|"pairing + SSE"| OpenCode["OpenCode on Mac"]
    Computer -->|"OAuth + relay"| Kimi["Kimi Code on Mac"]
```

| 层 | 选型 |
|---|---|
| UI | SwiftUI + iOS 26 Liquid Glass |
| 状态 | `@Observable`，界面状态集中在 MainActor store |
| 持久化 | SwiftData（本地对话）、Keychain（凭据）、Application Support（远程展示缓存） |
| LLM wire | [Swiftus](https://github.com/Fi2zz/swiftus) 0.1.8：OpenAI 兼容协议 + Context 树 |
| Markdown | [MarkdownUI](https://github.com/gonzalezreal/swift-markdown-ui) 2.4.1 + [Highlightr](https://github.com/raspu/Highlightr) 2.3.0 |
| 图表 | Pele（vendored，WKWebView，MIT） |
| 语音播放 | StreamTTSCore（vendored，MIT） |
| Kimi Code 协议 | [KimiKit](https://github.com/Fi2zz/KimiKit)（独立 Swift 包，零第三方依赖，iOS 17+ / macOS 14+） |
| DeepSeek 工具 | [DeepSeekTools](https://github.com/Fi2zz/deepseek_tools) 1.0.0 |
| 工程 | XcodeGen + SPM |
| 测试 | swift-testing + XCTest UI tests |

### 目录结构

```text
Feral/
├── App/            入口、根页面与 Chat / Computer 双模式
├── Core/
│   ├── Chat/       system prompt、会话记录、搜索
│   ├── Composer/   输入框与模型选择
│   ├── Models/     SwiftData 模型
│   ├── Remote/     OpenCode 客户端与状态、Kimi 薄桥接与 Remote UI 逻辑
│   ├── Runtime/    Swiftus 运行时、钥匙串、子代理
│   ├── Search/     DeepSeek / Exa / Parallel
│   ├── Voice/      DeepSeek ASR / TTS
│   └── Support/    主题、Markdown、滚动与通用组件
├── Features/
│   ├── Chat/       对话界面
│   ├── Home/       Chat / Computer 切换
│   ├── Remote/     远程电脑界面
│   └── Setting/    账号、密钥、用量、存储
└── Resources/      Assets、Info.plist（由 XcodeGen 生成）
FeralTests/         swift-testing 用例
FeralUITests/       UI 测试
Packages/StreamTTSCore/  vendored 流式 PCM 播放核心（MIT）
Packages/FeralShared/    P0 本地公共包（Core / Voice / UI 三个 target）
tools/mock-kimi/    LLM 联调用的假服务（Python 标准库，无依赖）
docs/               设计、接入与安全文档
```

## 开发与测试

### 常用命令

| 命令 | 作用 |
|---|---|
| `make help` | 列出全部目标 |
| `make generate` | `project.yml` → `Feral.xcodeproj`；工程无变化时跳过 |
| `make build` | 编译模拟器包 |
| `make test` | 跑 StreamTTSCore 包单测 + 模拟器全部用例 |
| `make run` | 编译、安装到已连接的 iPhone、启动 |
| `make install` / `make run-console` | 只安装 / 安装并以控制台方式启动 |
| `make mock` / `make run-mock` | 起本机假 LLM 服务 / 模拟器指向它 |
| `make mock-lan` / `make run-mock-device` | 真机联调（手机连不到 127.0.0.1） |
| `make lan-ip` | 打印 Mac 的局域网地址 |
| `make test-llm` / `make mock-fail` | 起假服务跑联调用例 / 固定返回 401 验错误提示 |
| `make test-package` | 只跑 StreamTTSCore 包单测 |
| `make device-list` | 列出 devicectl 能看到的设备与当前签名团队 |
| `make icon` | 重新生成 AppIcon |
| `make clean` | 删除 `.build/` 与生成的 xcodeproj |

### 联调 LLM

`tools/mock-kimi/mock_kimi.py` 是零依赖的 OpenAI 兼容假服务。**它必须回 SSE**：Swiftus 的 `chat()` 即使非流式调用也走流式端点，回普通 JSON 会报「期望 SSE」。

模拟器（两个终端）：

```bash
make mock      # 终端 A：起服务，每个请求的 system/user 全文打到终端
make run-mock  # 终端 B：编译、装机、启动，并把端点指到本机服务
```

真机：

```bash
make mock-lan  # 终端 A：绑 0.0.0.0，并打印该填的地址
make run-mock-device MOCK_URL=http://192.168.x.x:8099/v1   # 终端 B
```

`OPENCODE_GO_BASE_URL` / `OPENCODE_GO_MODEL` / `OPENCODE_GO_REASONING_EFFORT` 可以临时顶掉端点、模型和档位；设置页会显示当前端点，被改过会挂一条橙色提示。

### 测试注意

`FeralTests/TestStore.swift` 整个测试进程只建一个 `ModelContainer`，用例之间清数据而不重建容器。原因是实测（Xcode 26.5 / iOS 26.5 模拟器）：同一进程内每新建一个容器就往里写数据，SwiftData 会以 `EXC_BREAKPOINT` 崩掉，XCTest 报成「Restarting after unexpected exit, crash, or test timeout」。新写用例请复用 `TestStore`，不要自己 `ModelContainer(...)`。

`KimiKit` 是独立仓库（[Fi2zz/KimiKit](https://github.com/Fi2zz/KimiKit)），在它自己的 checkout 里可脱离模拟器直接在 macOS 上跑单测：

```bash
git clone git@github.com:Fi2zz/KimiKit.git
cd KimiKit && swift test
```

当前包内包含 461 个测试、51 个 suite（约 1 秒），覆盖认证/传输、KAP REST、WebSocket 实时客户端、状态 reducer、转录映射、审批与工具展示、诊断、设备与用量服务；模块划分、公开 API 与设计约束见 [KimiKit README](https://github.com/Fi2zz/KimiKit#readme)。

### 工程约定

| 项 | 取值 | 原因 |
|---|---|---|
| 部署目标 | iOS 26.0 | 只支持 iOS 26+：Liquid Glass 与 ScrollGeometry 直接使用，不维护低版本分支 |
| Swift 语言模式 | 5（`SWIFT_STRICT_CONCURRENCY: minimal`） | SwiftData + `@ContextTreeActor` 在 6 模式下会淹没在并发检查里 |
| 工程文件 | XcodeGen | `.xcodeproj` 是生成物，不入库 |
| Swiftus 引用 | 按需产品 `SwiftusCore` / `SwiftusFoundation` / `SwiftusCredentials` / `SwiftusLLM` / `SwiftusAgent` | 伞产品会连带 Yams/CYaml，并把 `SwiftusTasks.Task` re-export 出来遮蔽 `_Concurrency.Task` |
| 凭据来源 | `KeychainCredentials` 实现 Swiftus 的 `Credentials` | Key 明文不落文件；注入点只有 `FeralRuntime.bootstrap` 一处 |
| 运行时隔离 | `FeralRuntime`（`@ContextTreeActor`）持有上下文树，`RuntimeStore`（MainActor）只回写状态 | `Context` 及其成员都在框架的 global actor 上，视图层不能直接碰 |
| 日期文案 | 统一走 `DateFormat`（zh_CN） | 系统是英文区域时，`Date.formatted` 会渲染出「Aug 31」「Monday」 |

OpenCode Go 要求每个会话带稳定的 `x-opencode-session`，这里的取值就是当前会话 id；请求的 `User-Agent` 统一是 `Feral/0.1.0`。

### 依赖网络备注

`project.yml` 里的 SPM 依赖目前写成 `ssh://git@github.com/...`，构建机需要有可用的 GitHub SSH key。若想改回 HTTPS，把 URL 换成 `https://github.com/...` 即可。

如果所在网络访问 `https://github.com` 不通、只能走 SSH，也可以保留 SSH URL，并配一条全局重写，让 SPM 克隆 HTTPS 源时也走 SSH（包括包清单里的间接依赖）：

```bash
git config --global url."ssh://git@github.com/".insteadOf "https://github.com/"
```

换到能直连 HTTPS 的网络时，删掉这条配置，把 `project.yml` 的 URL 改回 `https://` 即可。

## 已知限制

- **Chat 只接 OpenCode Go**；Claude、Qwen、Gemini 暂不支持，因为 Messages / Interactions / SystemOne 协议还没接。登录目前只提供 OpenCode 账号设备码，没有独立的 API Key 输入框。
- **子代理仍是实验功能**：Chat 模式可并发运行并实时显示各自轨迹，但子代理只读、不能继续招募或反问用户；切后台会中断，回前台自动重发本轮。Computer 模式的子代理下钻内容只读且不落盘（OpenCode 按子会话、Kimi Code 按同会话内的子 agent 展示；Kimi 下钻页可继续发补充指令）。
- **Computer 不做后台常驻或推送**：只在 Computer 模式且 App 前台时连接，离开就断开，回来重连；需要审批时也不会主动提醒。Kimi 的 Worktree setup 进度只在会话前台打开时每 3 秒兜底轮询。
- **Kimi Code 能力按版本门控**：核心能力需 Kimi Code 2.7+（KAP 1.x）；队列 `:move` / 会话级目录 / Worktree 需 2.9+；隐藏会话导入需 2.10+；prompt `PUT` 需 2.10.1+；配额重置卡、链接标题卡等需 2.11+，低版本会自动隐藏对应入口。relay 有 10 MB / 30 秒的单请求限制，大会话或大文件导出仍可能失败。
- **明确不做的 Kimi 边界**：后台推送/常驻与 Live Activity、Share Extension、全彩语音通话、Client Tools 与屏幕共享、外接键盘快捷键、全量 i18n、跨会话 `parentID` 子会话树。
- **OpenCode 远程 token 权限很大**；真正隔离目录需要容器 / VM，不能只靠 `permissions`。
- **平台**：iOS 26+、iPhone only；界面以简体中文为主。
- **数据**：对话与附件只在本机，没有跨设备同步。
- **阶段**：项目处于 0.1.x，接口、模型列表和界面都可能变化；仓库里没有附带 App Store / TestFlight 分发包，目前以源码构建为主。

## 参与贡献

欢迎 issue 和 PR。提交前请跑 `make test`；不要提交 `project.local.yml`、`local.mk`、`.build/` 或任何 Key。功能改动请同步更新 README 与 `docs/` 里对应的设计、接入或安全文档。

## 延伸阅读

- [远程访问安全部署](docs/remote-opencode-security.md)：OpenCode token 边界、容器隔离与公网入口。
- [OpenCode iOS 接入指南](docs/ios-接入指南.md)：Swiftus 接入方式与已知的坑。
- [远程功能可搬清单](docs/remote-opencode-port-backlog.md)：Computer 模式后续可做的能力与优先级。

## 致谢

Feral 站在这些项目上：

- [Swiftus](https://github.com/Fi2zz/swiftus)：LLM wire 与 Context 树。
- [MarkdownUI](https://github.com/gonzalezreal/swift-markdown-ui)、[Highlightr](https://github.com/raspu/Highlightr)、[AlertToast](https://github.com/elai950/AlertToast)：聊天渲染与基础交互。
- [DeepSeekTools](https://github.com/Fi2zz/deepseek_tools)：DeepSeek ASR / TTS / Search 客户端。
- [StreamTTS](https://github.com/joostmbakker/StreamTTS)：流式 PCM 播放核心（vendored 为 StreamTTSCore）。
- SlideMenu、Pele：vendored 的开源组件（MIT）。
- OpenCode、Kimi Code、DeepSeek：协议与 API。

## License

MIT © 2026 a125。详见 [LICENSE](LICENSE)。

Feral 是独立项目，与 OpenCode、Kimi、DeepSeek 及上述开源项目没有隶属或背书关系。
