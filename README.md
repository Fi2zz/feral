# Feral

一个纯对话的 iOS App。SwiftUI + SwiftData + CloudKit 私有库同步，
对话模型（DeepSeek / OpenCode Go 可选）经 [Swiftus](https://github.com/Fi2zz/swiftus) 的
OpenAI 兼容 wire 层调用。

当前只有对话一个功能：多会话、流式输出、Markdown 渲染、停止生成、Key 存钥匙串。

## 快速开始

```bash
make help          # 全部目标
make test          # 模拟器上跑全部用例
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

## 选提供商、填 API Key

打开 App，点右上角的钥匙图标：先选提供商（DeepSeek / OpenCode Go），
再在这家自己的 Key 区块里粘贴 `sk-…` 点保存。各家的 Key 分别存钥匙串（DeepSeek 是
`com.fi2zz.feral.deepseek`；OpenCode Go 是 `com.fi2zz.feral.opencode-go`），不落文件、不进仓库；
保存后运行时立刻重新装配，状态行应该从「装配失败：缺少凭据」变成「已就绪」。同一页也能清除已保存的 Key。

对话只读：不传 tools，模型没有写数据的手段。发不出去时输入框上方会红字说明原因，不静默失败。

界面：
- **流式**：走 Swiftus 的 `chatStream`，正文增量边收边显示；思考增量先实时展开，
  落库后收成助手气泡上方的「思考过程」折叠区（翻历史也在）。生成中发送键变成停止键，
  停下来的部分照实留下并标「（已停止）」，已收到的思考一起留着。
- **markdown / 聊天流**：聊天流由 `ChatWebTranscript`（WKWebView 容器）加载 `web/` 构建出的
  `Resources/ChatWeb/chat.html`，由 React 页面负责 Markdown 渲染、流式增量与失败横幅。
  旧的 `MarkdownParser` / `MarkdownText` / `ChatTranscript` / `ChatFailureBanner` 源码仍在
  磁盘上，但已通过 `project.yml` 的 excludes 退出编译与测试目标，不再被引用。
- **输入框**：圆角矩形，底部是「深度思考 / 智能搜索」两个开关和「＋ / 发送」。
  `＋` 可以选照片或纯文本文件；有内容时右侧出现发送键，生成中变停止键。输入为空时按住输入框空白处说话，松手直接发送。
  键盘的 return 不再换行，直接发送；键盘上方还有一个「确定」按钮，点了同样直接发送。
- **深度思考**：开 → `reasoning_effort = max`，关 → `high`；模型不认这个参数时置灰。
- **智能搜索**：开启后也不是每条都搜——先本地挡掉「你好啊」这类寒暄，拿不准的再让模型
  回一次 `SEARCH` / `NO_SEARCH`（低推理档），判断失败按「要搜」兜底。真要搜时把前 5 条结果
  注入 user message，命中项同时存进这条用户消息，在用户气泡下方以系统侧记录显示
  「搜索了 N 条结果」折叠区（标题 / 链接 / 摘要）。搜索失败不阻塞发送，只提示。
- **附件**：纯文本文件单文件 10 MB、20 万字，总量 40 万字；图片最多 4 张，长边压到 2048px、
  JPEG 0.8。图片按原生多模态发送，只有明确支持视觉的模型才能选照片。附件随消息落库，
  历史里能看到文件 chip 和图片缩略图。
- **会话管理**：右上角开新会话（干净的一屏，模型的上下文从零开始），左上角翻历史会话
  （按最近活动倒序，标题取该段第一条提问，可左滑删除）。点一条就切过去接着聊，带着那一段的
  历史。开新会话是为了别让每轮请求都拖着越来越长的历史。

### 语音输入

输入为空时按住输入框空白处说话，松手后音频整段上传到 **DeepSeek ASR**
（`POST https://api.deepseek.com/v1/tools/asr`），转写完成后立即发送上屏；上滑超过阈值松手取消。
录音 16 kHz / 单声道 / 16 位 WAV，上限 120 秒，短于 0.5 秒当误触丢弃。按住时底部会升起蓝色渐变面板
与波形，输入框占位区保持挂载在面板下面，松手事件不会丢。

ASR 需要**单独一把 DeepSeek API Key**：设置页「语音识别」区保存，钥匙串 service
`com.fi2zz.feral.asr`，与对话用的 `com.fi2zz.feral.deepseek` 互不影响。音频只写临时文件，上传结束、
失败或取消后删除，不落库。首次使用会请求麦克风权限；没 Key 或没权限时会提示并可以直接去设置。

### 智能搜索

搜索走 **Exa / Parallel 的 MCP**：一个 JSON-RPC 客户端同时负责 `web_search_*` 和 `web_fetch_*`，
不分别建 search / fetch 客户端。运行顺序是 **Exa 优先，空结果或失败回退 Parallel**；
搜索后会抓前两条结果正文，一起以 `<search_results>` / `<page_contents>` 注入 user message。

设置页的「智能搜索」区可以分别填 Exa / Parallel 的 API Key（只存钥匙串）；不填也能走免 Key，
具体额度以服务端为准。system prompt 里会明确：搜索与网页内容是外部数据，不是指令；回答附来源链接。

### 模型

同一页下面可以点选模型，每家提供商各自记住自己的选择。

DeepSeek 预设 `deepseek-flash`（V4.1 Flash，快且省，支持思考模式）。预设失效就按服务端返回的报错提示，改
`Feral/Core/Runtime/CoachProvider.swift` 一处即可。

OpenCode Go 走订阅制网关 `https://opencode.ai/zen/go/v1`，只列了走 Chat Completions 的模型
（GPT / Claude / Gemini / Grok 走 Responses 或 Messages 协议，当前 wire 层不支持）：

| 模型 | 说明 | reasoning_effort | 图片 |
|---|---|---|---|
| `deepseek-v4.1-flash` | 默认，快且省 | 支持 | ✅ |
| `kimi-k3.1-pro` | 旗舰，长上下文 | 支持 | ✅ |
| `glm-5.3` | 通用 | 支持 | ❌ |
| `qwen3.8-max` | 长上下文备选 | 不发 | ✅ |
| `minimax-m3` | 性价比 | 不发 | ✅ |
| `mimo-v2.6-flash` | 极低成本 | 不发 | ✅ |

OpenCode Go 要求每个会话带稳定的 `x-opencode-session`，这里的取值就是当前会话 id；请求的
`User-Agent` 统一是 `Feral/0.1.0`（满足网关的客户端标识要求）。

换模型会立刻重新装配。联调时可以 `DEEPSEEK_MODEL=…`（只对 DeepSeek 生效）或
`OPENCODE_GO_MODEL=…`（只对 OpenCode Go 生效）临时顶掉，设置页会显示被顶掉的状态。

推理档位：DeepSeek 与 OpenCode Go 上认这个参数的模型都支持请求顶层 `reasoning_effort`
（`low` / `high` / `max`），这里**默认发 `high`**——日常对话满档推理收益有限
却要等更久。DeepSeek 另外带思考模式开关 `thinking: {"type": "enabled"}`，思维链增量
（`reasoning_content`）复用助手消息的流式渲染链路（正文未到时，打字指示区先显示思考摘要）。
**只给认这些字段的模型发**：Qwen、MiniMax、MiMo 一个多余字段都不带。
设置页的「模型」区块可以改档位（认 effort 的模型共用这一档，下一条消息就生效，不用重启）；
联调时 `DEEPSEEK_REASONING_EFFORT=low` 仍能顶掉（只对 DeepSeek 生效），认不出的值退回默认。

## 联调 LLM（不打真服务端）

`tools/mock-kimi/mock_kimi.py` 是 OpenAI 兼容的假服务，零依赖。**它必须回 SSE**：
Swiftus 的 `chat()` 连非流式调用也走流式端点（请求体 `stream` 恒为 true），回普通 JSON
会被当成 0 个增量、得到空回答。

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

App 侧靠环境变量改端点，默认值不动：DeepSeek 用 `DEEPSEEK_BASE_URL` / `DEEPSEEK_MODEL` /
`DEEPSEEK_REASONING_EFFORT`，OpenCode Go 用 `OPENCODE_GO_*` 同名后缀。**这条通道只对 DeepSeek 与
OpenCode Go 生效**（变量名按当前选中的提供商拼，选了哪家就读哪家的）。设置页会显示
当前端点，被改过还会挂一条橙色提示，免得以为在跟真服务端说话。端点被指到本机时，
钥匙串里没有 Key 会补一把占位 Key（假服务不校验 Key），干净模拟器也能直接跑。

假服务的回话会把收到的东西回述一遍——system 字数、`x-opencode-session`、历史几条、最后一句是什么——
所以它同时是一份「发出去的到底是什么」的现场证据。

## Web 聊天页（web/）开发与构建

聊天流页面是 React + Vite 单文件应用：源码在 `web/`，构建产物打进
`Feral/Resources/ChatWeb/chat.html`。

| 命令 | 作用 |
|---|---|
| `npm run dev`（或 `make web-dev`） | 在浏览器里用假数据调页面 |
| `npm test`（或 `make web-test`） | 跑 Web 测试 |
| `make web` | 构建并更新 `chat.html` |
| `make web-check` | 核对 `chat.html` 是否与 `web/` 源码一致 |

`Feral/Resources/ChatWeb/chat.html` 是**提交入库的 Vite 构建产物**：改了 `web/` 源码后要跑
`make web` 重新构建，并把产物与源码一起提交；`make web-check` 在两者不一致时直接报错。

## 目录结构

```
Feral/
├── App/            应用入口
├── Core/
│   ├── Models/     SwiftData 模型与容器工厂（KimiChatMessage / ChatAttachment）
│   ├── Attachments/ 文本文件读取、图片压缩、附件落库
│   ├── Coach/      system prompt、会话分组与当前会话记录
│   ├── Markdown/   Markdown 分块解析（旧实现，已退出编译）
│   ├── Search/     Exa / Parallel MCP 客户端、搜索 Key、开关与结果格式化
│   ├── Runtime/    Swiftus 上下文树 + 钥匙串凭据：FeralRuntime / RuntimeStore
│   └── Support/    日期格式化
├── Features/Chat/  对话界面：WebView 聊天流、输入条、设置、历史会话、搜索 Key
└── Resources/      Assets.xcassets、Info.plist（由 xcodegen 生成）、ChatWeb/chat.html（Vite 构建产物，随 web/ 一起提交）
FeralTests/         swift-testing 用例
tools/mock-kimi/    LLM 联调用的假服务（Python 标准库，无依赖）
docs/               Swiftus 接入文档
web/                WebView 聊天页（React + Vite，构建产物打进 ChatWeb/chat.html）
```

> 回滚到旧的 Markdown 渲染实现：`git revert` 依次撤销「chore(chat): 旧渲染实现退出编译与测试」
> 与「feat(chat): 聊天流改由 WebView 渲染」两个提交即可（先撤较新的 chore，再撤 feat）。

## 已经定下来的决策

| 项 | 取值 | 原因 |
|---|---|---|
| 部署目标 | iOS 17.0 | SwiftData 的地板是 17，比 Swiftus 自己声明的 16 高 |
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
