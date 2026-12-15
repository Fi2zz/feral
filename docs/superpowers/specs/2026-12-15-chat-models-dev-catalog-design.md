# Chat 模型目录从 models.dev 拉取设计

- 日期：2026-12-15
- 状态：已确认方案，待实现
- 范围：`Feral/Core/Runtime/ChatProvider.swift`、新增模型目录/缓存、`ChatLlmConfig`、Chat 视图与 `OpenCodeUsageSection`、单测/UI 测试

## 意图

本地 Chat 的模型清单目前硬编码在 `ChatProvider.swift` 的 `openCodeGo` 配置里（20 个），每次新增或下线模型都要发版；模型能力（视觉、思考档位、wire 形态）也只靠手工同步。改为从 models.dev 的 `opencode-go` provider 拉取模型目录，并在本地缓存，让模型清单和能力跟着 models.dev 更新。

## 目标

- 启动即可用缓存的模型目录，不阻塞界面；缓存过期后在后台刷新。
- 只展示非废弃且当前客户端能走的协议：Chat Completions 和 Responses。`@ai-sdk/openai` → Responses，其余 OpenAI 兼容 → Chat；`@ai-sdk/anthropic` / `@ai-sdk/google` 等不支持的协议不显示。
- `status == "deprecated"` 的模型不显示（包括现有内置兜底清单里的 `hy3`、`hy4-preview`）。
- 从 models.dev 映射模型能力：
  - `name` → `title`；`modalities.input` 含 `image`（缺失时退回 `attachment`）→ `acceptsImages`。
  - `reasoning_options` 中 `type == "effort"` 的 `values` 与现有 `low/high/max` 取交集 → `reasoningEfforts`，按低/高/最高顺序。
  - `provider.npm == "@ai-sdk/openai"` → `.responses`；其余兼容模型 → `.chat`。
- 默认模型仍是 `deepseek-v4.1-flash`，排序固定在第一位，其余按 id 排序。
- 已知模型保留现有中文备注；新模型按上下文长度和是否支持图片生成备注（如「1M 上下文，支持图片」）。
- 网络失败保留旧缓存；完全没有缓存时退回内置兜底清单（现有 20 个去掉废弃模型）。
- 已保存的模型被移除时回退默认；目录刷新导致当前生效模型定义变化时重启 runtime，让 wire 配置同步。

## 非目标

- 不接 Messages / Interactions / SystemOne 等新协议，不显示 Claude / Qwen / Gemini。
- 不改远程模型目录、模型选择面板布局、思考档位持久化 key。
- 不新增设置页的「刷新模型目录」入口。
- 不改变 `acceptsThinkingToggle` 的现有语义（模型仍默认 false）。

## 方案对比

| 方案 | 取舍 |
|---|---|
| A. 拉取 models.dev 目录 + 磁盘缓存 + 内置兜底（选定） | 新模型自动出现；离线可用；网络只在缓存过期时发生 |
| B. 保留硬编码清单，只从 models.dev 拉能力字段 | 模型上下线仍要发版，不符合诉求 |
| C. 每次打开模型面板都拉取，不缓存 | 实时但慢、耗流量，离线时无模型；已明确要求缓存 |

选定 A。

## 数据与缓存

- 请求 `https://models.dev/api.json`，只解析 `opencode-go` provider；带 `Accept: application/json`；超时保持合理（约 30 秒）。
- 解析/过滤/映射独立成可单测的纯函数或结构，解析失败/空目录视为失败，不覆盖旧缓存。
- 缓存文件放 Application Support（独立目录，测试可注入根目录），内容为：
  - `models: [ChatModel]`
  - `fetchedAt: Date`
  - `etag: String?`
- `ChatModel` 增加 Codable 支持（`LlmApiStyle` 按 rawValue 存，缺字段有默认值，兼容旧缓存）。
- 目录有效期 24 小时：
  - 启动先同步读缓存；无缓存用内置兜底。
  - 24 小时内直接复用，不发请求。
  - 过期后后台刷新；有 ETag 时带 `If-None-Match`，304 只更新 `fetchedAt` 并写回缓存。
  - 200 且映射出非空模型时原子写缓存并更新内存；失败静默保留旧目录，不向用户报错。
- 并发刷新合并为一次请求。

## 接线

- 新增 `@MainActor @Observable` 的模型目录对象持有当前 `[ChatModel]`、缓存和刷新逻辑；视图观察它更新模型面板。
- 提供线程安全的目录快照给同步读取方（`ChatProvider.models`、`ChatLlmConfig.selectedModel` / `currentModel`、`OpenCodeUsageSection` 的模型显示名），保证后台刷新与请求装配读写一致。
- `ChatRootView` 根据「已保存模型 id + 当前目录」解析选中的 `ChatModel`，不再缓存一份静态 `pickedModel`；目录变化时若模型不存在则退回默认。选择模型仍写 `ChatModelStore` 并重启 runtime。
- `HomeView` / `ChatRootView` 启动时触发 `refreshIfNeeded()`；刷新完成且生效模型定义变化时重启 runtime。
- 内置兜底清单保留在 `ChatProviderProfile` 中，作为无缓存离线启动的初始值。

## 验证

- 新增解析/映射测试：Chat/Responses 判定、过滤不支持协议、过滤 deprecated、图片能力、思考档位交集、备注生成、默认模型排序。
- 新增缓存测试：首次刷新写缓存；新实例命中未过期缓存不发请求；过期带 `If-None-Match`；304 更新时间；网络失败/坏响应保留旧目录；无缓存退回兜底。
- 更新 `ChatProviderTests` 中依赖完整硬编码清单的断言，确认废弃模型不在兜底目录里。
- `make build` 通过；相关单测通过；`ModelPickerUITests` 仍能找到 DeepSeek V4 Pro 并切换模型。
