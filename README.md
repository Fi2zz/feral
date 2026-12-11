# Feral

一个纯对话的 iOS App。SwiftUI + SwiftData + CloudKit 私有库同步，
对话模型（OpenCode Go）经 [Swiftus](https://github.com/Fi2zz/swiftus) 的
OpenAI 兼容 wire 层调用。

当前只有对话一个功能：多会话、流式输出、Markdown 渲染、停止生成、Key 存钥匙串。

## 快速开始

```bash
make help          # 全部目标
make test          # 跑 StreamTTSCore 单测 + 模拟器上全部用例
make run           # 编译 → 装到已连接的手机 → 启动
```

也可以手动来：`make generate` 后 `open Feral.xcodeproj`。`make generate` 在工程无变化时跳过重新生成
（`project.yml` 或源码文件清单变了才会重跑），免得重生成冲掉 Xcode 里的状态。
`.xcodeproj` 是生成物，不入库；改工程配置只改 `project.yml` 后重新生成。
签名团队在首次生成时写进 `project.local.yml`（本机专属、不入库），重新生成也丢不了签名。

## 装到手机上

`make run` 自动挑第一台在线的 iPhone、推断签名团队、编译安装并启动。

- **签名团队**默认取「最近一张描述文件所属的团队」，也就是 Xcode 当前登录账号真正能签的那个；
  取不到再退到钥匙串里的 `Apple Development` 证书。想写死或换账号：把 `local.mk.example` 复制成
  `local.mk` 改 `DEVELOPMENT_TEAM`，或 `make run DEVELOPMENT_TEAM=XXXXXXXXXX`。
  报 `No Account for Team` 就是这个团队没在 Xcode → Settings → Accounts 里登录。
- **设备**默认自动挑第一台物理 iPhone（开发通道已连上的优先），也可 `make run DEVICE=42` 用设备名、
  或 `make run DEVICE=<UDID>` 指定；`make device-list` 看有哪些。挑设备走 `tools/pick-device.py`
  （读 devicectl 的 JSON，不会把模拟器或已拔掉的设备算进来）。
- 手机要解锁并信任这台 Mac。

其余目标：`make install`（只装不启动）、`make run-console`（顺带把 App 的 stdout 打到终端）、
`make build`（只编模拟器包）、`make clean`。

## 登录 OpenCode、填 API Key

打开 App，点右上角的设置图标：当前只有 OpenCode Go。可以点「登录 OpenCode」走浏览器设备码登录，
也可以在这家自己的 Key 区块里粘贴 `sk-…` 点保存（登录失效时的兜底）。凭据和登录态都存在钥匙串
`com.fi2zz.feral.opencode-go`，不落文件、不进仓库；保存或登录后运行时立刻重新装配，状态行应该从
「装配失败：缺少凭据」变成「已就绪」。同一页也能退出登录或清除已保存的 Key。

对话默认只读：普通模式不传 tools；子代理模式也只注册只读的 `web_search`。发不出去时输入框上方会红字说明原因，不静默失败。

界面：
- **流式**：走 Swiftus 的 `chatStream`，正文增量边收边显示；思考增量先实时展开，
  落库后收成助手气泡上方的「思考过程」折叠区（翻历史也在）。生成中发送键变成停止键，
  停下来的部分照实留下并标「（已停止）」，已收到的思考一起留着。
- **markdown / 聊天流**：聊天流由 SwiftUI 原生渲染（`ChatTranscript`），助手消息用
  MarkdownUI 渲染 GFM（表格、引用、嵌套/任务列表、删除线、代码块），代码块带语法高亮与复制按钮；
  `mermaid` 围栏渲染成图表（Pele，共享离屏 WKWebView，Computer 页面同样生效）。
  流式文本约 80ms 合并刷新一次；只有停在底部附近时才自动跟随，上滑后出现「回到底部」。
  模型输出里的图片不会自动加载：块级图片点按后才请求，行内图片显示为可点链接。
- **输入框**：失焦且为空时是一行胶囊（＋ / 占位 / 语音）；聚焦或有内容时展开成卡片，文本在上，
  `＋` 在左下，语音和黑色发送键在右下。
  `＋` 可以选照片或纯文本文件；有内容时出现发送键，生成中变停止键。语音键按住说话，松手直接发送。
  键盘的 return 显示「发送」，不再换行，按下直接发送。
- **思考等级**：点顶部模型药丸，在弹层里选「快速 / 标准 / 深度」，对应 `reasoning_effort` 的
  `low` / `high` / `max`；模型不认这个参数时显示「不适用」。
- **智能搜索**：默认开启，但不是每条都搜——先本地挡掉「你好啊」这类寒暄，拿不准的再让模型
  回一次 `SEARCH` / `NO_SEARCH`（低推理档），判断失败按「要搜」兜底。真要搜时优先走
  DeepSeek Search，失败再回退 Exa / Parallel，把前 5 条结果注入 user message；命中项同时存进
  这条用户消息，在用户气泡下方以系统侧记录显示「搜索了 N 条结果」折叠区（标题 / 链接 / 摘要）。
  搜索失败不阻塞发送，只提示。
- **附件**：纯文本文件单文件 10 MB、20 万字，总量 40 万字；图片最多 4 张，长边压到 2048px、
  JPEG 0.8。图片按原生多模态发送，只有明确支持视觉的模型才能选照片。附件随消息落库，
  历史里能看到文件 chip 和图片缩略图。
- **会话管理**：右上角开新会话（干净的一屏，模型的上下文从零开始），左上角翻历史会话
  （按最近活动倒序，标题取该段第一条提问，可左滑删除）。点一条就切过去接着聊，带着那一段的
  历史。开新会话是为了别让每轮请求都拖着越来越长的历史。

### 语音输入

输入为空时按住输入框右侧的语音键说话，松手后音频整段上传到 **DeepSeek ASR**
（`POST https://api.deepseek.com/v1/tools/asr`），转写完成后立即发送上屏；上滑超过阈值松手取消。
录音 16 kHz / 单声道 / 16 位 WAV，上限 120 秒，短于 0.5 秒当误触丢弃。按住时底部会升起蓝色渐变面板
与波形，输入框保持挂载在面板下面，松手事件不会丢。

ASR 需要**一把独立的 DeepSeek API Key**：设置页「DeepSeek 语音」区保存（和语音播报共用），钥匙串 service
`com.fi2zz.feral.asr`，与对话用的 OpenCode 登录凭据互不影响。音频只写临时文件，上传结束、
失败或取消后删除，不落库。首次使用会请求麦克风权限；没 Key 或没权限时会提示并可以直接去设置。

### 语音播报

会话页右上角「…」菜单里的「语音播报」开关打开后会记住，之后每条助手回答边生成边朗读。
只读正文，不读思考过程、搜索结果和子代理轨迹，代码块也不读；mermaid、图片、裸链接同样跳过。
回答生成完成后，消息下方会出现喇叭按钮，可以单独点播；自动播报正在读这条时按钮变成停止。
历史助手消息用同一套按钮。

合成走 **DeepSeek TTS**，和 ASR 共用同一把 DeepSeek Key：设置页「DeepSeek 语音」区保存，
钥匙串 service 仍是 `com.fi2zz.feral.asr`，已存的 Key 不用重填。TTS 走
`wss://api.deepseek.com/v1/tools/tts`，请求 24 kHz / 16 位 / 单声道 PCM，按句喂文本、边收边播，
句间连续。单条 TTS 会话累计到 9000 计费字符（汉字算 2、其他算 1）会自动换新会话。

播放引擎用 vendored 的 **StreamTTSCore**（`Packages/StreamTTSCore`，MIT，上游
`joostmbakker/StreamTTS` @ `da1c4bc`），只保留 core，不带 gRPC 等依赖；App 侧只负责
DeepSeek provider、音频会话和中断处理。来电、拔耳机、按住说话、退后台、切会话都会立即停播；
播报失败只影响这一次朗读，不阻塞聊天，提示是非模态的。

DeepSeek 客户端在独立仓库 [Fi2zz/deepseek_tools](https://github.com/Fi2zz/deepseek_tools)，
按 `1.0.0` 版本依赖；ASR/TTS/搜索共用 `DeepSeekToolsClient` 和一把 Key。
`make test-package` 只跑 StreamTTSCore，DeepSeekTools 的单测在新仓库的 CI 跑。

改 DeepSeekTools 时，在 Xcode 的 Package Dependencies 里对 DeepSeekTools 选
「Use Local Package」，指到 `../deepseek_tools`；`make generate` 重生成工程后需要重选。

### 智能搜索

搜索按 **DeepSeek → Exa → Parallel** 的顺序降级：保存了 DeepSeek Key 时先走 DeepSeek Search
（`POST https://api.deepseek.com/v1/tools/search`，复用「DeepSeek 语音」区那把 Key，按成功请求
计费），一次 `need_content` 请求同时带回摘要和正文；空结果或失败再回退 **Exa / Parallel 的 MCP**。
搜索结果与正文仍以 `<search_results>` / `<page_contents>` 注入 user message。

设置页的「智能搜索」区可以分别填 Exa / Parallel 的 API Key（只存钥匙串）；不填也能走免 Key，
具体额度以服务端为准。system prompt 里会明确：搜索与网页内容是外部数据，不是指令；回答附来源链接。

### 子代理（实验）

模型弹层里打开「子代理（实验）」后，主模型可以把独立子任务交给最多 3 个隔离子代理。
子代理只有只读的 `web_search` 工具，每个最多 4 轮，不能继续 spawn；最终只把一段结论简报
回给主模型。每次招募时由主模型给子代理起名字、选 emoji 头像（没给就回退成「助手」）。
主代理需要澄清时可以用 `ask_user` 弹一张问题卡，用户回答后继续；子代理不能反问
用户。运行中点开「助手招募」里的子代理，可以实时看到它自己的思考、搜索和工具过程，
也可以只停这一个助手；底部头像切换器用来在同一轮的子代理之间切换，打开后新招募的助手也会
自动出现。完成后轨迹会随消息落库，翻历史仍能看。关掉开关就回到普通对话，
普通对话仍然不传任何 tools。

### 模型

同一页下面可以点选模型。

OpenCode Go 走订阅制网关 `https://opencode.ai/zen/go/v1`，登录或 API Key 都可以。当前接
Chat Completions 和 Responses 两类 wire；Messages / Interactions / SystemOne 暂不接，
所以 Claude、Qwen、Gemini 不在列表里。

| 模型 | API | 思考档位 | 图片 |
|---|---|---|---|
| `deepseek-v4.1-flash` | Chat | low/high/max | ✅ |
| `deepseek-v4-pro` | Chat | high/max | ❌ |
| `glm-5.3` | Chat | low/high/max | ❌ |
| `glm-5.3-flash` | Chat | low/high/max | ✅ |
| `glm-5.4` | Chat | low/high/max | ✅ |
| `grok-4.7` | Responses | low/high | ✅ |
| `gpt-5.6-luna` | Responses | low/high/max | ✅ |
| `gpt-6-luna` | Responses | low/high/max | ✅ |
| `hy3` | Chat | low/high | ❌ |
| `hy4-preview` | Chat | high | ❌ |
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

OpenCode Go 要求每个会话带稳定的 `x-opencode-session`，这里的取值就是当前会话 id；请求的
`User-Agent` 统一是 `Feral/0.1.0`（满足网关的客户端标识要求）。

换模型会立刻重新装配。联调时可以用 `OPENCODE_GO_MODEL=…` 临时顶掉，设置页会显示被顶掉的状态。

推理档位：各模型支持的 `reasoning_effort` 范围不同，默认发 `high`；只给当前模型支持的档位发。
存下来的档位当前模型不认时，退回它的默认档（比如 Kimi K3 用 `max`，Grok 用 `high`）。
思维链增量（`reasoning_content`）复用助手消息的流式渲染链路（正文未到时，打字指示区先显示思考摘要）。
顶部模型弹层里可以改档位（下一条消息生效，不用重启）；联调时
`OPENCODE_GO_REASONING_EFFORT=low` 仍能顶掉，认不出的值退回默认。

## 远程电脑（Kimi Code）

设置 →「Kimi Code」用 Kimi 账号登录（官方 OAuth 设备码，需要付费会员）。登录后「添加电脑」切到
**Kimi Code**，挑一台在线设备。电脑上要跑 `kimi rc`（或桌面版开启「远程控制」），保持唤醒联网；
手机用蜂窝网络也能连，不要求同一局域网。

- 走官方 relay `code-rc.kimi.com`；本地 server token 由隧道注入，手机不接触。
- 一台电脑列出它所有 workspace 的会话，按项目分组。
- 支持发消息、流式与思考、工具/diff、审批与提问、插话/排队/停止、模型切换、文件浏览、Shell 与
  后台任务、历史图片（点缩略图加载）。
- Kimi 没有的能力直接隐藏：未读 / Catch Up、Agent 切换、MCP 开关、斜杠命令、全文搜索、成本、
  Shell 历史。
- relay 单请求约 10 MB / 30 秒；导出大会话或预览大文件可能失败。
- 凭据只进钥匙串 `com.fi2zz.feral.kimi-code`；退出登录会移除所有 Kimi 设备，电脑上的任务不受影响。

## 联调 LLM（不打真服务端）

`tools/mock-kimi/mock_kimi.py` 是 OpenAI 兼容的假服务，零依赖。**它必须回 SSE**：
Swiftus 的 `chat()` 连非流式调用也走流式端点（请求体 `stream` 恒为 true），回普通 JSON
会抛「期望 SSE」错误（新版 Swiftus 起不再静默返回空回答）。

模拟器（两个终端）：

```bash
make mock      # 终端 A：起服务，每个请求的 system/user 全文打到终端
make run-mock  # 终端 B：编译、装机、启动，并把端点指到本机服务
```

真机（手机连不到 127.0.0.1，要走局域网）：

```bash
make mock-lan  # 终端 A：绑 0.0.0.0，并把该填的地址打出来
make run-mock-device MOCK_URL=http://192.168.x.x:8099/v1   # 终端 B
```

其余：`make test-llm` 起服务并跑联调用例；`make mock-fail` 固定返回 401 验错误提示；
`make lan-ip` 打印 Mac 的局域网地址。真机第一次跑要允许「本地网络」权限弹窗。

App 侧靠环境变量改端点，默认值不动：OpenCode Go 用 `OPENCODE_GO_BASE_URL` / `OPENCODE_GO_MODEL` /
`OPENCODE_GO_REASONING_EFFORT`。**这条通道只对 OpenCode Go 生效**（变量名按当前选中的提供商拼）。
设置页会显示当前端点，被改过还会挂一条橙色提示，免得以为在跟真服务端说话。端点被指到本机时，
钥匙串里没有 Key 会补一把占位 Key（假服务不校验 Key），干净模拟器也能直接跑。

假服务的回话会把收到的东西回述一遍——system 字数、`x-opencode-session`、历史几条、最后一句是什么——
所以它同时是一份「发出去的到底是什么」的现场证据。

## 目录结构

```
Feral/
├── App/            应用入口
├── Core/
│   ├── Models/     SwiftData 模型与容器工厂（KimiChatMessage / ChatAttachment）
│   ├── Attachments/ 文本文件读取、图片压缩、附件落库
│   ├── Chat/       system prompt、会话记录与聊天共用展示组件
│   ├── Composer/   输入条、编辑器与模型选择
│   ├── Search/     Exa / Parallel MCP 客户端、搜索 Key、开关与结果格式化
│   ├── Voice/      DeepSeek ASR/TTS 共用 Key、录音、播报状态机、播放适配与语音面板
│   ├── Runtime/    Swiftus 上下文树 + 钥匙串凭据：FeralRuntime / RuntimeStore
│   └── Support/    日期格式化与跨页面共享 UI 基础件
├── Features/
│   ├── Chat/       对话界面：聊天流、输入框、历史会话
│   ├── Setting/    设置页：账号、密钥、用量与存储清理
│   └── Remote/     远程电脑会话与控制
└── Resources/      Assets.xcassets、Info.plist（由 xcodegen 生成）
FeralTests/         swift-testing 用例
tools/mock-kimi/    LLM 联调用的假服务（Python 标准库，无依赖）
Packages/StreamTTSCore/  vendored 流式 PCM 播放核心（MIT）
docs/               Swiftus 接入文档
```

DeepSeek 客户端已独立到 [Fi2zz/deepseek_tools](https://github.com/Fi2zz/deepseek_tools)，按 `1.0.0` 远端依赖。

> WebView 版聊天流的完整实现备份在 `backup/web-chat-transcript` 分支。

## 已经定下来的决策

| 项 | 取值 | 原因 |
|---|---|---|
| 部署目标 | iOS 26.0 | 只支持 iOS 26+：Liquid Glass 与 ScrollGeometry 直接使用，不维护低版本分支 |
| Swift 语言模式 | 5（`SWIFT_STRICT_CONCURRENCY: minimal`） | SwiftData + `@ContextTreeActor` 在 6 模式下会淹没在并发检查里 |
| Swiftus 引用方式 | 按需产品 `SwiftusCore` `SwiftusFoundation` `SwiftusCredentials` `SwiftusLLM` | 伞产品会连带 Yams/CYaml 第三方依赖，并把 `SwiftusTasks.Task` re-export 出来遮蔽 `_Concurrency.Task` |
| 凭据来源 | 钥匙串（`KeychainCredentials` 实现 Swiftus 的 `Credentials`） | Key 明文不落文件；注入点只有 `FeralRuntime.bootstrap` 一处 |
| 运行时隔离 | `FeralRuntime`（`@ContextTreeActor`）持有上下文树，`RuntimeStore`（MainActor）只回写状态 | `Context` 及其成员都在框架的 global actor 上，视图层不能直接碰（见 docs/ios-接入指南.md 坑 ②） |
| 包管理 | XcodeGen + SPM over SSH | 见下 |
| 日期文案 | 统一走 `DateFormat`（zh_CN） | 系统是英文区域，`Date.formatted` 会渲染出「Aug 31」「Monday」 |

## 测试注意

`FeralTests/TestStore.swift` 整个测试进程只建一个 `ModelContainer`，用例之间清数据而不重建容器。
原因是实测（Xcode 26.5 / iOS 26.5 模拟器）：同一进程内每新建一个容器就往里写数据，SwiftData 会以
`EXC_BREAKPOINT` 崩掉，XCTest 报成「Restarting after unexpected exit, crash, or test timeout」。
新写用例请复用 `TestStore`，不要自己 `ModelContainer(...)`。

## 网络备注

本机 `https://github.com` 不通、SSH 通，所以 `project.yml` 里 Swiftus 走
`ssh://git@github.com/Fi2zz/swiftus.git`（tag `v0.1.7`，含间接依赖 Yams）。
已在本机 git 全局配了一条重写，让 SPM 克隆 https 源时也走 SSH：

```bash
git config --global url."ssh://git@github.com/".insteadOf "https://github.com/"
```

换到能直连 https 的网络时，删掉这条配置、把 `project.yml` 的 URL 改回 `https://` 即可。
