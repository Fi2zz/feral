# 移除 Kimi 提供商实现计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 设置页只保留 DeepSeek 与 OpenCode Go 两家提供商，同时把本机假服务的联调通道从 `KIMI_*` 挪到 `DEEPSEEK_*`。

**Architecture:** 提供商是 `CoachProvider` 枚举 + `CoachProviderProfile` 静态表，设置页遍历 `allCases`，所以删掉 `.kimi` 一项即可。环境变量联调通道按 `environmentPrefix` 拼变量名，给 DeepSeek 加前缀后 Makefile 与联调测试只需换变量名。

**Tech Stack:** Swift 6 / SwiftUI / SwiftData / swift-testing / XcodeGen / Makefile / Python 标准库假服务

**Spec:** `docs/superpowers/specs/2026-11-30-remove-kimi-provider-design.md`

## Global Constraints

- 只删 Kimi 直连提供商，不碰 OpenCode Go 模型清单里的 `kimi-k3.1-pro`。
- 内部命名 `KimiChatMessage`、`KimiConversationStore`、`tools/mock-kimi/` 不改。
- 钥匙串里旧的 `com.fi2zz.feral.moonshot` / `KIMI_API_KEY` 不主动删除。
- 未存过提供商、或存了无法识别的值（含旧的 `"kimi"`）时，一律回退 `.deepseek`。
- 联调环境变量前缀：DeepSeek = `DEEPSEEK`，OpenCode Go = `OPENCODE_GO`。
- 界面文案不改措辞风格；README 与代码注释同步。

## Review Focus

- 旧安装里 `feral.coach.provider = "kimi"`：设置页不能崩，要显示 DeepSeek。
- 选了 OpenCode Go 时 `DEEPSEEK_*` 不能生效，反之亦然：mock 通道不能串到另一家。
- 钥匙串里已有 DeepSeek / OpenCode Go 的 Key：删 Kimi 后仍能读出并正常装配。
- 设置页只剩两项时 Picker 仍有合法选中值，不会空白。
- `make run-mock-device` 拼出的 `--environment-variables` JSON 必须合法。

---

### Task 1: 提供商表、默认值与联调前缀

**Files:**
- Modify: `Feral/Core/Runtime/CoachProvider.swift`
- Modify: `Feral/Core/Runtime/CoachLlmConfig.swift`
- Modify: `Feral/Core/Runtime/KeychainCredentials.swift`（仅注释）
- Test: `FeralTests/CoachProviderTests.swift`

**Interfaces:**
- Consumes: 无（底层表）
- Produces: `CoachProvider.allCases == [.deepseek, .openCodeGo]`；`CoachProvider.deepseek.environmentPrefix == "DEEPSEEK"`；`CoachProviderStore.selected` 回退 `.deepseek`。

- [ ] **Step 1: 改测试，先写出目标行为**

在 `FeralTests/CoachProviderTests.swift` 中：

```swift
@Test("提供商两家：DeepSeek 与 OpenCode Go")
func offersTwoProviders() {
    #expect(CoachProvider.allCases == [.deepseek, .openCodeGo])
}

@Test("没选过的时候用 DeepSeek")
func defaultsToDeepSeek() throws {
    #expect(CoachProviderStore.selected(in: try isolated()) == .deepseek)
}

@Test("选过提供商记得住，不认识的值退回 DeepSeek")
func remembersProvider() throws {
    let defaults = try isolated()
    CoachProviderStore.save(.openCodeGo, to: defaults)

    #expect(CoachProviderStore.selected(in: defaults) == .openCodeGo)
    #expect(CoachProviderStore.selected(in: try isolated()) == .deepseek, "另一个域不受影响")

    defaults.set("openai", forKey: CoachProviderStore.defaultsKey)
    #expect(CoachProviderStore.selected(in: defaults) == .deepseek)

    defaults.set("kimi", forKey: CoachProviderStore.defaultsKey)
    #expect(CoachProviderStore.selected(in: defaults) == .deepseek, "旧安装里的 kimi 选择回退")
}
```

`modelCatalog` 删掉 Kimi 行；`imageCapability` 删掉 Kimi 行；`sessionHeaders` 删掉 `.kimi` 行；`openCodeGoModelSelection` 的跨提供商断言改成 `.deepseek`；`modelSelectionPerProvider` 改成 DeepSeek 与 OpenCode Go 互不干扰；`fallsBackOnUnknownModel` 用 DeepSeek 键名与 `deepseek-flash`；删除 `legacyKimiModelKeyStillReads`。

环境变量用例全部改为 DeepSeek：

```swift
@Test("环境变量优先于点选（仅 DeepSeek 联调通道）")
func environmentWinsOverPick() throws {
    let restore = pinProvider(.deepseek)
    defer { restore() }
    setenv("DEEPSEEK_MODEL", "deepseek-mock", 1)
    defer { unsetenv("DEEPSEEK_MODEL") }

    #expect(CoachLlmConfig.model == "deepseek-mock")
    #expect(CoachLlmConfig.isModelOverridden)
}

@Test("选了 OpenCode Go 之后 DEEPSEEK_MODEL 不生效，免得 mock 通道串到真服务")
func environmentIgnoredForOtherProviders() throws {
    let restore = pinProvider(.openCodeGo)
    defer { restore() }
    setenv("DEEPSEEK_MODEL", "deepseek-mock", 1)
    defer { unsetenv("DEEPSEEK_MODEL") }

    #expect(CoachLlmConfig.model == "deepseek-v4.1-flash")
    #expect(CoachLlmConfig.isModelOverridden == false)
}
```

`emptyOverrideIgnored`、`effortOverride`、`environmentEffortWinsOverStored` 同样把 `KIMI_*` 换成 `DEEPSEEK_*`、`pinProvider(.kimi)` 换成 `pinProvider(.deepseek)`、`unsetenv` 同步。`requestOptionsPerModel` 改为只断言 DeepSeek（`thinking` 开关 + `reasoning_effort=high`），再加一个 OpenCode Go 的 `glm-5.3` 断言「既不 thinking 也不发 effort」。`defaultEffortIsHigh` 的 `unsetenv` 改成 `DEEPSEEK_REASONING_EFFORT`。

- [ ] **Step 2: 跑测试确认失败（编译失败也算）**

Run: `make test`
Expected: 编译失败，提示 `.kimi` 不存在 / 默认值断言失败。

- [ ] **Step 3: 改实现**

`Feral/Core/Runtime/CoachProvider.swift`：

- 枚举删掉 `case kimi`，`profile` switch 删掉 `.kimi` 分支。
- `environmentPrefix` 改为：

```swift
var environmentPrefix: String? {
    switch self {
    case .deepseek: "DEEPSEEK"
    case .openCodeGo: "OPENCODE_GO"
    }
}
```

- 删除 `extension CoachProviderProfile` 里的 `static let kimi = ...` 整块。
- `CoachProviderStore.selected` 兜底改 `return .deepseek`。
- 更新 `keychainService` / `modelDefaultsKey` 的注释，不再提「kimi 沿用旧名」。

`Feral/Core/Runtime/CoachLlmConfig.swift`：

- 头部注释改为「环境变量覆盖是 DeepSeek 与 OpenCode Go 的联调通道」。
- `model` 注释去掉「kimi」。
- `overridden` 注释里的 `KIMI_BASE_URL` 改 `DEEPSEEK_BASE_URL`，键名前缀说明改成 DeepSeek 与 OpenCode Go。
- `ReasoningEffort` 文档注释去掉 Kimi 品牌名，改为「DeepSeek 与 OpenCode Go 上认这个参数的模型」。

`Feral/Core/Runtime/KeychainCredentials.swift`：`refresh()` 注释「环境变量覆盖只对 Kimi 开放」改为「对 DeepSeek 与 OpenCode Go 开放」。

- [ ] **Step 4: 跑测试确认通过**

Run: `make test`
Expected: 全部通过（联调用例在假服务没起时自动跳过）。

- [ ] **Step 5: 提交**

```bash
git add Feral/Core/Runtime/CoachProvider.swift Feral/Core/Runtime/CoachLlmConfig.swift Feral/Core/Runtime/KeychainCredentials.swift FeralTests/CoachProviderTests.swift docs/superpowers/specs/2026-11-30-remove-kimi-provider-design.md
git commit -m "refactor(provider): 移除 Kimi 直连提供商，默认改用 DeepSeek"
```

---

### Task 2: 联调假服务的测试辅助与集成用例

**Files:**
- Modify: `FeralTests/MockKimiServer.swift`
- Modify: `FeralTests/ChatStoreIntegrationTests.swift`
- Modify: `FeralTests/CoachIntegrationTests.swift`

**Interfaces:**
- Consumes: Task 1 的 `.deepseek` 与 `DEEPSEEK_*` 前缀。
- Produces: `MockKimiServer.pinDeepSeekProvider() -> () -> Void`；`MockKimiServer.stashKey(provider: CoachProvider = .deepseek)`。

- [ ] **Step 1: 改测试辅助**

`FeralTests/MockKimiServer.swift`：`stashKey` 默认提供商改 `.deepseek`；`pinKimiProvider()` 重命名为 `pinDeepSeekProvider()`，实现改为 `pinProvider(.deepseek)`。

- [ ] **Step 2: 改集成用例**

`FeralTests/ChatStoreIntegrationTests.swift`（9 处）：

- `setenv("KIMI_BASE_URL", ...)` → `setenv("DEEPSEEK_BASE_URL", ...)`
- 对应 `defer { unsetenv("KIMI_BASE_URL") }` 同步
- `MockKimiServer.pinKimiProvider()` → `MockKimiServer.pinDeepSeekProvider()`
- `try CoachKeyStore.save("sk-mock", provider: .kimi)` → `provider: .deepseek`

`FeralTests/CoachIntegrationTests.swift`：

- `bootstrapAgainstMock` 同样换 `DEEPSEEK_BASE_URL`、`pinDeepSeekProvider()`、`.deepseek`。
- 删除 `carriesEffortForK3` 与 `omitsEffortForK26`，替换为：

```swift
@Test("DeepSeek 的请求真的带上了 reasoning_effort=high")
func carriesEffortForDeepSeek() async throws {
    let runtime = try await bootstrapAgainstMock()

    let answer = try await runtime.ask(system: "s", conversation: [], question: "在吗")

    #expect(answer.contains("reasoning_effort：high"))
}
```

- `streamsDeltas` 不动（它验的是思考增量链路，DeepSeek 同链路）。

- [ ] **Step 3: 起假服务跑联调用例**

Run: `make test-llm`
Expected: `reasoning_effort：high` 用例与全部联调用例通过；末尾打印假服务收到的请求。

- [ ] **Step 4: 再跑一次普通测试**

Run: `make test`
Expected: 通过，联调用例在假服务已停时跳过。

- [ ] **Step 5: 提交**

```bash
git add FeralTests/MockKimiServer.swift FeralTests/ChatStoreIntegrationTests.swift FeralTests/CoachIntegrationTests.swift
git commit -m "test(mock): 联调通道改用 DeepSeek 环境变量"
```

---

### Task 3: Makefile 与 README

**Files:**
- Modify: `Makefile`
- Modify: `README.md`

**Interfaces:**
- Consumes: `DEEPSEEK_BASE_URL` 前缀（Task 1）。
- Produces: `make run-mock` / `make run-mock-device` 把 App 指到假服务的 DeepSeek 通道。

- [ ] **Step 1: 改 Makefile 两个目标**

`run-mock`：`SIMCTL_CHILD_KIMI_BASE_URL` → `SIMCTL_CHILD_DEEPSEEK_BASE_URL`。
`run-mock-device`：`--environment-variables` JSON 里的 `KIMI_BASE_URL` → `DEEPSEEK_BASE_URL`。
顶部「联调用的假 Kimi 服务」注释改为「联调用的假 OpenAI 兼容服务（改名沿用）」。

- [ ] **Step 2: 改 README**

- 首段提供商列表改为「DeepSeek / OpenCode Go 可选」。
- 「选提供商、填 API Key」：列表改为 DeepSeek / OpenCode Go，删掉 Kimi 的钥匙串 service 说明。
- 「模型」：删掉 Kimi 那一节与表格，DeepSeek 段保留；OpenCode Go 表格里的 `kimi-k3.1-pro` 行保留。
- 联调段：`KIMI_MODEL` → `DEEPSEEK_MODEL`、`KIMI_REASONING_EFFORT` → `DEEPSEEK_REASONING_EFFORT`，把「只对 Kimi 生效」改为「只对 DeepSeek 生效」。
- 「App 侧靠环境变量改端点」段改为：DeepSeek 用 `DEEPSEEK_*`，OpenCode Go 用 `OPENCODE_GO_*`；这条通道对两家生效。
- 推理档位段删掉 Kimi 品牌名，`K2.6` 改成「不认这个参数的模型」。
- 目录结构里 `KimiChatMessage` 与 `tools/mock-kimi/` 属内部命名，保留不改。

- [ ] **Step 3: 检查文档与 make 变量一致性**

Run: `grep -rn "KIMI_BASE_URL\|KIMI_MODEL\|KIMI_REASONING_EFFORT\|Kimi / DeepSeek" README.md Makefile Feral FeralTests`
Expected: 无输出（`KimiChatMessage`、`KimiConversationStore`、`tools/mock-kimi`、`kimi-k3.1-pro` 除外）。

- [ ] **Step 4: 提交**

```bash
git add Makefile README.md
git commit -m "docs(mock): 联调说明与 Makefile 切到 DeepSeek 通道"
```

---

### Task 4: 整机验证并装到手机

**Files:** 无新增；仅运行验证命令。

**Interfaces:**
- Consumes: 前三个任务的全部改动。
- Produces: 手机上的 App 只剩两家提供商，旧选择回退 DeepSeek。

- [ ] **Step 1: 全量测试**

Run: `make test`
Expected: 全部通过。

- [ ] **Step 2: 假服务联调**

Run: `make test-llm`
Expected: 联调用例通过。

- [ ] **Step 3: 编译安装并启动到已连接手机**

Run: `make run`
Expected: `BUILD SUCCEEDED`，`App installed`，`Launched application`。

- [ ] **Step 4: 人工确认**

手机上打开右上角钥匙图标：
- 「提供商」只有 DeepSeek 与 OpenCode Go 两项（旧安装若之前选的是 Kimi，应显示 DeepSeek）。
- 两个 Key 区块 / 模型选择仍可用。
- 状态行能正常显示。

- [ ] **Step 5: 提交（如有验证中产生的零散改动）**

```bash
git status --short
# 有改动才提交
```
