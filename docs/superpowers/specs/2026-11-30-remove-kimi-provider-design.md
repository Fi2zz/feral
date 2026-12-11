# 移除 Kimi 提供商设计

- 日期：2026-11-30
- 状态：已批准

## 意图

设置页只保留 DeepSeek 与 OpenCode Go 两家提供商，去掉 Kimi（月之暗面）。原因是维护两套 Key 入口、模型清单和联调通道的成本，而实际不再使用 Kimi 直连。

## 目标

- `CoachProvider` 只剩 `.deepseek` 与 `.openCodeGo`，设置页自然少一项。
- 未存过选择、或旧安装里存了 `kimi` 时回退到 DeepSeek。
- 本机假服务的联调通道继续可用：环境变量从 `KIMI_*` 挪到 `DEEPSEEK_*`，`make run-mock` / `make run-mock-device` / `make test-llm` 同步更新。
- 相关单元测试与联调测试更新并通过，README 同步。

## 非目标

- 不改 OpenCode Go 的模型清单；其中的 `kimi-k3.1-pro` 是 OpenCode Go 的模型，保留。
- 不改内部历史命名：`KimiChatMessage`、`KimiConversationStore`、`tools/mock-kimi/`。它们只是内部标识与假服务名，对界面不可见。
- 不删钥匙串里旧的 Kimi Key（`com.fi2zz.feral.moonshot` / `KIMI_API_KEY`）；界面上已无入口，无害。
- 不改对话、搜索、附件、持久化逻辑。

## 方案

一次直接的删减，没有其他合理路线：提供商元数据本来就是一张表，删掉一行比保留隐藏开关更简单，也避免「设置页看不到但代码还在」的半删除状态。

- `CoachProvider`：删除 `case kimi`、`.kimi` 分支与 `kimi` profile；`environmentPrefix` 给 `.deepseek` 返回 `"DEEPSEEK"`，`honorsEnvironmentOverride` 随之为真，`.openCodeGo` 保持 `"OPENCODE_GO"`。
- `CoachProviderStore.selected`：兜底改为 `.deepseek`。
- `CoachLlmConfig` / `KeychainCredentials` 的注释同步（联调通道现在覆盖 DeepSeek 与 OpenCode Go）。
- Makefile：`run-mock`、`run-mock-device` 的环境变量改为 `DEEPSEEK_BASE_URL`（假服务的模型名由 `DEEPSEEK_MODEL` 顶掉）。
- 测试：`CoachProviderTests` 删除 Kimi 专属用例，环境变量用例改用 DeepSeek；`MockKimiServer` 的钉提供商辅助改钉 DeepSeek，联调用例改 `DEEPSEEK_BASE_URL`；补一条「旧值 `kimi` 回退 DeepSeek」。
- README：提供商列表、Key 说明、模型表、联调环境变量段落同步。假服务目录名与说明保留。

## 验证

- `make test` 全部通过（含联调用例在假服务下的跳过逻辑）。
- `make test-llm` 跑通假服务联调。
- `make run` 重新装到已连接手机，确认设置页只剩 DeepSeek / OpenCode Go，且旧选择回退到 DeepSeek。
