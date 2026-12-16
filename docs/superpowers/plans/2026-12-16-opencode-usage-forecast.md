# OpenCode Go 预计期末用量 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在 OpenCode 订阅用量里增加一行与现有额度行同样式的「预计期末」，显示月度额度按当前速度外推的最终百分比。

**Architecture:** 在 `OpenCodeUsage` 里用纯函数推算月度预测（`resetsAt` 回退一个 UTC 自然月作为起点，线性外推）。通用
`SubscriptionUsageWindow` 增加可选的显示百分比覆盖值，`OpenCodeSubscriptionSource` 在「本月」后追加「预计期末」窗口，
现有 `SubscriptionUsageSection` 行视图保持不变。

**Tech Stack:** iOS 26 / SwiftUI / Swift Testing / Foundation `Calendar`

**Spec:** `docs/superpowers/specs/2026-12-16-opencode-usage-forecast-design.md`

## Global Constraints

- iOS 26，SwiftUI + Swift Testing，沿用现有中文文案风格。
- 只影响 OpenCode 订阅用量；5 小时 / 本周 / 本月以及 Kimi 用量行为和外观不变。
- 不新增网络请求，不改用量端点，不缓存、不后台轮询。
- 预测行复用现有额度行样式，不使用辅助小字；预计百分比可超过 100%，进度条裁剪到 `0...1`。
- 月度窗口起点按 UTC 自然月回退：`resetsAt` 减一个自然月，月末日期收敛（3/31 → 2/28，闰年 → 2/29）。
- 缺 `resetsAt`、重置时间已过、窗口未开始、已过时间不足 1 天时不产生预测行。
- 原始 `percent` 不先裁剪到 100 再预测；预测百分比四舍五入到整数。

## Review Focus

- 预计值超过 100% 时：文字必须显示实际百分比（如 `140%`），进度条 `usedFraction` 仍裁剪到 `1`。
- 接口缺 `resetsAt` 或格式坏掉：不追加预测行，原有其他额度行照常显示。
- 月末 / 闰年回退自然月：按实际 28–31 天窗口算比例，不能假设固定 30 天。
- 窗口刚开始不足 1 天、已过期或尚未开始：不显示预测行，避免除零和异常放大。
- 通用窗口改动不能改变 Kimi 或普通额度行的默认百分比推导；只有传入覆盖值的预测行使用超过 100 的显示值。

---

### Task 1: 月度预计期末纯推算逻辑

**Files:**
- Modify: `Feral/Core/Runtime/OpenCodeUsage.swift`
- Test: `FeralTests/OpenCodeUsageTests.swift`

**Interfaces:**
- Consumes: 现有 `OpenCodeUsage`、`OpenCodeUsage.Window`（`percent: Double`、`resetsAt: Date?`）。
- Produces:
  - `struct OpenCodeUsageForecast: Equatable, Sendable { let percent: Int; let fraction: Double; let resetsAt: Date }`
  - `OpenCodeUsage.monthlyForecast(at now: Date) -> OpenCodeUsageForecast?`
  - `static OpenCodeUsage.monthlyForecast(percent: Double, resetsAt: Date?, now: Date) -> OpenCodeUsageForecast?`

- [ ] **Step 1: 在 `FeralTests/OpenCodeUsageTests.swift` 加推算测试**

在测试文件工具区加日期辅助：

```swift
private func usageDate(_ raw: String) -> Date {
    OpenCodeUsage.date(from: raw)!
}
```

在 `OpenCodeUsageTests` 中加：

```swift
@Test("周期过半时 16% 预计期末 32%")
func monthlyForecastProjectsMidCycle() {
    let resetsAt = usageDate("2026-05-01T00:00:00Z")
    let now = usageDate("2026-04-16T00:00:00Z")

    let forecast = OpenCodeUsage.monthlyForecast(percent: 16, resetsAt: resetsAt, now: now)

    #expect(forecast?.percent == 32)
    #expect(abs((forecast?.fraction ?? 0) - 0.32) < 0.0001)
    #expect(forecast?.resetsAt == resetsAt)
}

@Test("零用量预计期末为零")
func monthlyForecastProjectsZeroUsage() {
    let forecast = OpenCodeUsage.monthlyForecast(
        percent: 0,
        resetsAt: usageDate("2026-05-01T00:00:00Z"),
        now: usageDate("2026-04-16T00:00:00Z")
    )

    #expect(forecast?.percent == 0)
    #expect(forecast?.fraction == 0)
}

@Test("预计超过 100% 时保留实际值，进度比例裁剪到 1")
func monthlyForecastKeepsOverrunPercent() {
    let forecast = OpenCodeUsage.monthlyForecast(
        percent: 70,
        resetsAt: usageDate("2026-05-01T00:00:00Z"),
        now: usageDate("2026-04-16T00:00:00Z")
    )

    #expect(forecast?.percent == 140)
    #expect(forecast?.fraction == 1)
}

@Test("缺重置时间、已过期或未开始时不出预测")
func monthlyForecastRequiresActiveWindow() {
    let reset = usageDate("2026-05-01T00:00:00Z")

    #expect(OpenCodeUsage.monthlyForecast(percent: 16, resetsAt: nil, now: usageDate("2026-04-16T00:00:00Z")) == nil)
    #expect(OpenCodeUsage.monthlyForecast(percent: 16, resetsAt: reset, now: reset) == nil)
    #expect(OpenCodeUsage.monthlyForecast(percent: 16, resetsAt: reset, now: usageDate("2026-03-31T00:00:00Z")) == nil)
}

@Test("周期开始不足 1 天不出预测")
func monthlyForecastWaitsOneDay() {
    let reset = usageDate("2026-05-01T00:00:00Z")

    #expect(OpenCodeUsage.monthlyForecast(percent: 1, resetsAt: reset, now: usageDate("2026-04-01T23:59:59Z")) == nil)
    #expect(OpenCodeUsage.monthlyForecast(percent: 1, resetsAt: reset, now: usageDate("2026-04-02T00:00:00Z"))?.percent == 30)
}

@Test("月度起点按 UTC 自然月回退并收敛月末")
func monthlyForecastClampsMonthEnd() {
    let forecast2026 = OpenCodeUsage.monthlyForecast(
        percent: 16,
        resetsAt: usageDate("2026-03-31T00:00:00Z"),
        now: usageDate("2026-03-15T12:00:00Z")
    )
    #expect(forecast2026?.percent == 32)

    let forecast2024 = OpenCodeUsage.monthlyForecast(
        percent: 16,
        resetsAt: usageDate("2024-03-31T00:00:00Z"),
        now: usageDate("2024-03-15T12:00:00Z")
    )
    #expect(forecast2024?.percent == 32)
}

@Test("没有 monthly 时不出预测")
func monthlyForecastRequiresMonthlyWindow() throws {
    let usage = try decodeUsage(#"{"usage":{"rolling":{"status":"ok","percent":1}}}"#)

    #expect(usage.monthlyForecast(at: usageDate("2026-04-16T00:00:00Z")) == nil)
}
```

- [ ] **Step 2: 跑测试确认编译失败**

Run:

```bash
make generate
xcodebuild test -project Feral.xcodeproj -scheme Feral \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/OpenCodeUsageTests
```

Expected: 编译失败，提示 `OpenCodeUsageForecast` / `monthlyForecast` 不存在。

- [ ] **Step 3: 在 `OpenCodeUsage.swift` 实现预测**

新增结果结构：

```swift
struct OpenCodeUsageForecast: Equatable, Sendable {
    let percent: Int
    let fraction: Double
    let resetsAt: Date
}
```

在 `OpenCodeUsage` 里加一个私有 UTC Gregorian `Calendar`，并实现：

```swift
func monthlyForecast(at now: Date) -> OpenCodeUsageForecast? {
    guard let monthly else { return nil }
    return Self.monthlyForecast(percent: monthly.percent, resetsAt: monthly.resetsAt, now: now)
}

static func monthlyForecast(
    percent: Double,
    resetsAt: Date?,
    now: Date
) -> OpenCodeUsageForecast?
```

实现口径：`guard let resetsAt`，用 UTC 日历 `date(byAdding: .month, value: -1, to: resetsAt)` 得到 `start`；
`total = resetsAt.timeIntervalSince(start)`，`elapsed = now.timeIntervalSince(start)`；仅当 `total > 0`、
`elapsed >= 86_400`、`elapsed < total` 时继续。`projected = max(0, percent) / (elapsed / total)`，要求 `projected.isFinite`；
返回 `percent: Int(projected.rounded())`、`fraction: min(max(projected / 100, 0), 1)`、`resetsAt`。

- [ ] **Step 4: 跑测试确认通过**

Run:

```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/OpenCodeUsageTests
```

Expected: `OpenCodeUsageTests` 全部通过。

- [ ] **Step 5: Commit**

```bash
git add Feral/Core/Runtime/OpenCodeUsage.swift FeralTests/OpenCodeUsageTests.swift
git commit -m "feat(usage): project OpenCode monthly final usage"
```

---

### Task 2: 映射成「预计期末」窗口并接到用量区

**Files:**
- Modify: `Feral/Features/Setting/SubscriptionUsage.swift`
- Modify: `Feral/Features/Setting/OpenCodeSubscriptionSource.swift`
- Modify: `Feral/Features/Setting/OpenCodeUsageSection.swift`
- Test: `FeralTests/OpenCodeUsageTests.swift`

**Interfaces:**
- Consumes: `OpenCodeUsageForecast` 与 `OpenCodeUsage.monthlyForecast(at:)`（Task 1）。
- Produces:
  - `SubscriptionUsageWindow.init(id:title:usedFraction:resetsAt:status:displayPercent:)`，`displayPercent` 默认 `nil`。
  - `SubscriptionUsageWindow.percent`：有覆盖值用覆盖值，否则仍为 `Int((usedFraction * 100).rounded())`。
  - `OpenCodeSubscriptionSource(client:now:)`，`now: @Sendable () -> Date` 默认 `{ Date() }`。
  - 月度预测可算时快照追加 `id: "monthly-forecast"`、`title: "预计期末"` 的窗口。

- [ ] **Step 1: 在 `FeralTests/OpenCodeUsageTests.swift` 加映射与覆盖值测试**

先更新现有 `subscriptionSourceMapsWindows` 的构造，注入固定时间让「重置已过、无预测行」不依赖当前日期：

```swift
let source = OpenCodeSubscriptionSource(
    client: OpenCodeUsageClient(
        session: mockUsageSession(),
        credential: { "sk-test" }
    ),
    now: { usageDate("2026-10-16T00:00:00Z") }
)
```

再加：

```swift
@Test("通用窗口支持超过 100 的显示百分比，默认仍由比例推导")
func subscriptionWindowSupportsDisplayPercentOverride() {
    let normal = SubscriptionUsageWindow(id: "normal", title: "本月", usedFraction: 0.07)
    #expect(normal.percent == 7)

    let forecast = SubscriptionUsageWindow(
        id: "monthly-forecast",
        title: "预计期末",
        usedFraction: 1,
        resetsAt: nil,
        displayPercent: 140
    )
    #expect(forecast.percent == 140)
    #expect(forecast.usedFraction == 1)
}

@Test("OpenCode 订阅额度在月度后映射预计期末行")
func subscriptionSourceMapsForecastWindow() async throws {
    let body = #"{"usage":{"rolling":{"status":"ok","percent":5,"resetsAt":"2026-04-10T00:00:00Z"},"weekly":{"status":"ok","percent":2,"resetsAt":"2026-04-13T00:00:00Z"},"monthly":{"status":"ok","percent":16,"resetsAt":"2026-05-01T00:00:00Z"}}}"#
    MockUsageURLProtocol.respond(status: 200, body: body)
    let source = OpenCodeSubscriptionSource(
        client: OpenCodeUsageClient(
            session: mockUsageSession(),
            credential: { "sk-test" }
        ),
        now: { usageDate("2026-04-16T00:00:00Z") }
    )

    let availability = try await source.loadSubscriptionUsage()

    guard case .available(let snapshot) = availability else {
        Issue.record("应当有额度")
        return
    }
    #expect(snapshot.windows.map(\.title) == ["5 小时", "本周", "本月", "预计期末"])
    let forecast = try #require(snapshot.windows.last)
    #expect(forecast.id == "monthly-forecast")
    #expect(forecast.percent == 32)
    #expect(abs(forecast.usedFraction - 0.32) < 0.0001)
    #expect(forecast.resetsAt == usageDate("2026-05-01T00:00:00Z"))
    #expect(forecast.status == nil)
}

@Test("月度缺重置时间时不追加预计期末行")
func subscriptionSourceOmitsForecastWithoutReset() async throws {
    MockUsageURLProtocol.respond(
        status: 200,
        body: #"{"usage":{"rolling":{"status":"ok","percent":5,"resetsAt":"2026-04-10T00:00:00Z"},"monthly":{"status":"ok","percent":16}}}"#
    )
    let source = OpenCodeSubscriptionSource(
        client: OpenCodeUsageClient(
            session: mockUsageSession(),
            credential: { "sk-test" }
        ),
        now: { usageDate("2026-04-16T00:00:00Z") }
    )

    let availability = try await source.loadSubscriptionUsage()

    guard case .available(let snapshot) = availability else {
        Issue.record("应当有额度")
        return
    }
    #expect(snapshot.windows.map(\.id) == ["rolling", "monthly"])
}
```

- [ ] **Step 2: 跑测试确认编译失败**

Run:

```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/OpenCodeUsageTests
```

Expected: 编译失败，提示 `displayPercent` / `now` 参数不存在。

- [ ] **Step 3: 实现通用窗口覆盖值与 OpenCode 映射**

`SubscriptionUsage.swift`：`SubscriptionUsageWindow` 增加 `let displayPercent: Int?`，init 增加 `displayPercent: Int? = nil`
存进去；`var percent: Int { displayPercent ?? Int((usedFraction * 100).rounded()) }`。`usedFraction` 仍裁剪到 `0...1`。

`OpenCodeSubscriptionSource.swift`：增加 `var now: @Sendable () -> Date = { Date() }`。先把原三档 `compactMap` 成可变数组；
若 `usage.monthlyForecast(at: now())` 有值，追加：

```swift
SubscriptionUsageWindow(
    id: "monthly-forecast",
    title: "预计期末",
    usedFraction: forecast.fraction,
    resetsAt: forecast.resetsAt,
    displayPercent: forecast.percent
)
```

`OpenCodeUsageSection.swift`：OpenCode 订阅区 footer 改为
`"OpenCode Go 订阅额度，数据来自服务端；预计期末按当前速度推算。"`。

- [ ] **Step 4: 跑测试确认通过并跑相关回归**

Run:

```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/OpenCodeUsageTests \
  -only-testing:FeralTests/KimiUsageTests
make build
```

Expected: `OpenCodeUsageTests`、`KimiUsageTests` 全部通过，`make build` 成功。

- [ ] **Step 5: Commit**

```bash
git add Feral/Features/Setting/SubscriptionUsage.swift \
  Feral/Features/Setting/OpenCodeSubscriptionSource.swift \
  Feral/Features/Setting/OpenCodeUsageSection.swift \
  FeralTests/OpenCodeUsageTests.swift
git commit -m "feat(usage): show projected final OpenCode usage row"
```
