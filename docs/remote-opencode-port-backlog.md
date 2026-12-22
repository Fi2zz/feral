# OpenCode Mobile iOS 可搬清单

> 补充（2026-12-22）：基于上游 10–12 月发版日志与 What’s New 的细化需求、最新 Feral 现状与实施方案见
> [opencode-release-insights-requirements.md](opencode-release-insights-requirements.md)。
> 本清单中的富权限、远程语音输入、媒体查看器、链接预览、compaction/revert、What’s New 等重叠条目已在该文档更新现状与优先级；本文「明确不做」边界继续有效。

- 日期：2026-12-06
- 来源：`opencode/opencode-mobile/ios`
- 范围：Feral 远程 monitor 后续可复用的功能
- 已排除：通知 / APNs / relay、Share extension、语音通话、Live Activity

## 已经搬过的

- 配对：`OpenCodePairingLink`、`/auth/connect`、token 存储
- 远程会话：列表、详情、流式 SSE、发送/插话/排队/停止
- 阅读回执、权限/表单（子代理请求归属根会话）
- 模型 / Agent / MCP 控制面
- 文件浏览 / Shell / 后台 job 取消
- 搜索 / 置顶 / 静音 / Catch Up
- 工具 diff / 文件 chip / 文件预览 / 链接卡片
- slash command / @ 文件提及
- 远程子代理卡片、运行数量条与只读子代理会话下钻（OpenCode）
- 本地缓存 / outbox

## 可搬，按优先级

### 1. 网络韧性 / 连接诊断

参考：

- `OpenCode/Server/NetworkRetry.swift`
- `OpenCode/Server/ConnectionDoctor.swift`
- `OpenCode/Server/ServerLink.swift`
- `OpenCode/Server/OpenCodeClient+Events.swift`（EventBatcher / stream watchdog）
- `docs/network-resilience.md`

价值：

- 多地址竞速更稳定，换网络后自动选到可用地址
- SSE 断流检测、重连、事件合批
- DNS / TCP / `/api/info` 分层诊断，失败时给具体原因

工作量大：中

### 2. Session header / 上下文用量

参考：`OpenCode/Session/` 里的 header、`OpenCodeContextUsage`

价值：

- 远程会话顶部显示模型、agent、token 用量、成本、compaction 状态
- 长会话能看出上下文压力

工作量：小中

### 3. 富权限 / 表单

参考：

- `OpenCode/Composer/FormModels.swift`
- `OpenCode/Server/OpenCodeClient+Requests.swift`

价值：

- 字段校验、条件字段、多选、数字/布尔
- 权限卡显示 diff 预览
- Always 保存规则
- 409 / 已在别处处理的冲突恢复

工作量：中

### 4. 远程语音输入

参考：`OpenCode/Composer` 的 dictation

价值：

- Feral 已有 DeepSeek ASR，只差把转写结果接进远程 composer
- 不涉及语音通话

工作量：小

### 5. 媒体查看器

参考：`OpenCode/Media/`

价值：

- 全屏图片、Session Media、图片标注
- Mermaid
- 远程消息里的图片/文件查看

工作量：中

### 6. 链接预览

参考：`OpenCode/Media/LinkPreviews/`

价值：

- 从 URL 卡片升级到 OG 标题 / 缩略图
- 需要抓取、缓存、失败降级

工作量：中

### 7. Compaction / revert

参考：`OpenCode/Server/OpenCodeClient+Sessions.swift`

价值：

- 手动压缩上下文
- 撤销到某条消息 / 恢复
- 远程会话的完整编辑能力

工作量：中

### 8. 远程子代理下钻（已完成）

参考：

- `OpenCode/Session/AgentActivity/`
- `OpenCode/Server/OpenCodeClient+Family.swift`

状态：OpenCode 已实现子代理卡片、运行数量条、只读子代理会话 sheet 与嵌套下钻；卡片运行中显示当前动作摘要。Kimi Code 后续已接入同 session 内子 `agent_id` 维度的多 agent WS 订阅、子代理卡片/当前动作与下钻/单 agent 停止（复用同一卡片与 sheet，非独立子会话树）。OpenCode 设计与验收见 `docs/superpowers/specs/2026-12-15-remote-subagent-progress-design.md`。

### 9. Server switcher

参考：`OpenCode/Drawer/ServerSwitcher.swift`

价值：

- 多台电脑快速切换
- 显示当前 server、失败原因、重试

工作量：小

### 10. Starter prompts

参考：`OpenCode/Session/StarterPrompts.swift`

价值：

- 新远程会话给几个可点的起始问题
- 对空会话体验提升明显

工作量：小

### 11. 设计系统

参考：

- `OpenCode/Core/Theme`
- `OpenCode/Core/Motion`
- `OpenCode/Core/Sounds`
- `OpenCode/Core/HapticsClient.swift`

价值：

- 统一颜色、字体、动效、触感
- 目前 Feral 的远程界面还比较基础

工作量：中，可渐进

### 12. Onboarding / What's New / Experiments

参考：

- `OpenCode/Settings/Onboarding`
- `OpenCode/Settings/WhatsNew`
- `OpenCode/Settings/Experimental`

价值：

- 新功能引导
- 实验开关
- 版本说明

工作量：小中，偏产品

### 13. Provider / MCP 图标

参考：`OpenCode/ProviderIcons.xcassets`

价值：

- 控制面、模型选择、MCP 列表的视觉识别
- 纯资源，搬起来便宜

工作量：小

### 14. Diagnostics / 日志 / 性能

参考：`OpenCode/Diagnostics/`

价值：

- 连接失败、SSE 断流、请求耗时的可观测性
- 排障比现在靠猜强

工作量：中

### 15. Tuning / Playgrounds

参考：`OpenCode/Tuning/`

价值：

- 动效、布局、会话回放的调试工具
- 偏开发工具，不影响用户功能

工作量：中，按需

## 明确不做

- `OpenCode/System/Notifications`、`relay/`：通知 / APNs
- `OpenCodeShare`：Share extension
- `OpenCode/Voice/`：语音通话
- `OpenCode/System/LiveActivity`：跟通知/后台一起排除
- `OpenCode/System/ClientTools`、Share Screen with Agents：依赖官方 client tools，独立大工程

## 实施顺序

1. 网络韧性 / 连接诊断
2. Session header / 上下文用量
3. 富权限 / 表单
4. 远程语音输入
5. 媒体查看器
6. 链接预览
7. Compaction / revert
8. ~~远程子代理下钻~~（OpenCode 已完成）
9. Server switcher
10. Starter prompts
11. 设计系统
12. Onboarding / What's New / Experiments
13. Provider / MCP 图标
14. Diagnostics
15. Tuning

第 1 项先做，后续每项独立验证、合回 master。
