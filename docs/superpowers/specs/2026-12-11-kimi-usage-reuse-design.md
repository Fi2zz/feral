# Kimi Code 用量复用设计

- 日期：2026-12-11
- 状态：待确认

## 意图

设置页增加 Kimi Code 的订阅额度展示，并复用 OpenCode Go 已有的「订阅用量」UI
和加载状态，而不是复制一套新的卡片。Kimi Code 的额度与 Kimi CLI 的 `/usage`
同源，App 已经保存了同一账号的 OAuth 凭据，只差读取 access token 和解析响应。

## 目标

- 在「账号」页的 Kimi Code 登录区下面增加「Kimi Code 用量」区。
- 复用 OpenCode 订阅用量的展示：百分比、进度条、重置时间、刷新按钮、加载/失败状态。
- 显示接口实际返回的窗口：5 小时、每周（老套餐）、本月总额度；缺哪个就不显示哪行。
- 未登录 Kimi 时显示登录提示；登录 / 退出后自动重新加载。
- 网络与解码可脱离 SwiftUI 单测。

## 非目标

- 不做按模型拆分的 token / 成本明细：Kimi 没有对应接口。
- 不展示加油包余额、会员等级、历史曲线、后台轮询或额度提醒。
- 不改聊天 / 远程电脑请求链路，不把用量写进消息或数据库。
- 不做国际站 `api.kimi.ai` 的区域切换；当前登录和 relay 都走 `.com`。

## 约束

- iOS 26，SwiftUI + Swift Testing，沿用现有中文文案风格。
- 用量只在内存里，不落库。
- 端点是 Kimi CLI 使用的未公开接口，响应可能漂移；每个窗口独立可选解码。
- access token 约 1 小时过期，refresh token 会轮换；必须复用
  `KimiAuthStore` 现有的刷新与并发合并逻辑。
- 只读展示，不提供订阅、充值或跳转控制台的操作。

## 方案

| 方案 | 取舍 |
|---|---|
| A. 抽出通用 `SubscriptionUsageSection`，OpenCode 和 Kimi 各写 adapter（选定） | 真正复用 UI 和加载状态；多一个通用组件和两个小 adapter |
| B. 把两家额度合并进同一个「订阅用量」区 | 视觉集中，但两个 provider 的加载/错误/未登录状态混在一起，刷新逻辑更复杂；Kimi 登录区在下面，位置割裂 |
| C. 复制一份 OpenCode 订阅用量给 Kimi | 最快，但用户明确要求复用，长期两套 UI 会漂移 |

选定 A。模型用量区仍留在 `OpenCodeUsageSection`，Kimi 不显示。

## 接口

```http
GET https://api.kimi.com/coding/v1/usages
Authorization: Bearer <access_token>
Accept: application/json
```

新版响应重点字段：

```json
{
  "usages": {
    "limit_5h": {"used_ratio": 0.42, "reset_time": "2026-12-11T15:00:00Z"},
    "limit_7d": {"used_ratio": "0.86", "reset_time": "2026-12-15T00:00:00Z"},
    "limit_month_total": {"used_ratio": 0.31, "reset_time": "2027-01-01T00:00:00Z"}
  }
}
```

- `used_ratio` 是 `0...1` 的比例，可能是数字或字符串；超过范围按边界裁剪。
- `limit_5h` / `limit_7d` / `limit_month_total` 都可选；新套餐可能没有 `limit_7d`。
- `reset_time` 按 ISO 8601 解析，带不带毫秒都兼容；坏掉只隐藏这一行的重置时间。
- `limit_month_code` 不展示；它只用于从总额度里拆分 Code 部分。

旧版 / API Key 响应兜底：

```json
{
  "usage": {"limit": "100", "used": "25", "remaining": "75", "resetTime": "..."},
  "limits": [{
    "window": {"duration": 300, "timeUnit": "TIME_UNIT_MINUTE"},
    "detail": {"limit": "100", "used": "40", "remaining": "60", "resetTime": "..."}
  }]
}
```

- `limits[]` 中 `window.duration=300` + `TIME_UNIT_MINUTE` 映射为 5 小时窗口。
- `usage` 映射为每周窗口。
- 数字兼容 Int / Double / String；`used` 缺失时用 `limit - remaining` 计算。
- 同一个窗口优先用新版 `usages.*`，缺失时再用旧版补齐。

## 结构

新增通用层：

- `Feral/Features/Chat/Usage/UsageLoadState.swift`
  - 把现在的 `OpenCodeLoadState` 改名为 `UsageLoadState`，行为不变。
  - 保留 `OpenCodeUsageLoadState` / `OpenCodeModelUsageLoadState` typealias，避免现有测试大改。
- `Feral/Features/Chat/Usage/SubscriptionUsage.swift`
  - `SubscriptionUsageWindow`：`id`、`title`、`usedFraction`、`resetsAt`、`status`。
  - `SubscriptionUsageSnapshot`：`[SubscriptionUsageWindow]` + 可选说明行。
  - `SubscriptionUsageSource`：`load() async throws -> SubscriptionUsageAvailability`。
  - `SubscriptionUsageAvailability`：`.available(snapshot)` / `.unavailable`。
- `Feral/Features/Chat/Usage/SubscriptionUsageSection.swift`
  - 通用 Form Section：标题、footer、刷新按钮、加载/未登录/失败/成功四态。
  - 行样式沿用现在的 OpenCode 订阅用量：标题、百分比、`ProgressView`、重置时间。
  - 颜色阈值沿用 `<70%` 绿、`70%...89%` 橙、`>=90%` 红；`status != "ok"` 用橙色。
  - 复制现有「失败保留旧数据」行为。

新增 Kimi 层：

- `Feral/Core/Remote/Kimi/KimiUsage.swift`
  - `KimiCodeUsage`：5 小时 / 每周 / 本月三个可选窗口。
  - `KimiUsageClient`：注入 `URLSession`，解析新版 + 旧版响应。
  - `KimiUsageError`：`notLoggedIn`、`unauthorized`、`unsupported`、`http`、
    `invalidResponse`、`transport`。
  - `fetch()` 先取 access token；401 时强制刷新一次再重试。
- `Feral/Features/Chat/KimiUsageSection.swift`
  - 始终渲染通用订阅区；未登录时由 source 返回 `.unavailable` 并显示登录提示。
  - 渲染 `SubscriptionUsageSection`，数据源为 `KimiSubscriptionSource`。
- `OpenCodeSubscriptionSource`（放在 `OpenCodeUsageSection.swift` 或通用层旁边）
  - 把 `OpenCodeUsage.rolling/weekly/monthly` 映射成 `SubscriptionUsageSnapshot`。
  - 把 `OpenCodeUsageError.notSignedIn` 映射成 `.unavailable`。
- `KimiSubscriptionSource`
  - 把 `KimiCodeUsage` 映射成同一个 snapshot。
  - 把 `KimiUsageError.notLoggedIn` 映射成 `.unavailable`。

修改：

- `Feral/Core/Remote/Kimi/KimiAuthStore.swift`
  - 增加 `accessToken(forceRefresh:)`。
  - 内部 `refreshTask` 从 `Task<String, Error>` 改为 `Task<KimiCredential, Error>`；
    `bearerToken()` 和 `accessToken()` 共享同一次刷新。
- `Feral/Features/Chat/OpenCodeUsageSection.swift`
  - 删除内部的订阅状态和订阅行，改为组合 `SubscriptionUsageSection`。
  - 保留模型用量区和 OpenCode 专用文案。
- `Feral/Features/Chat/SettingSheet.swift`
  - `KimiLoginView(onChanged:)` 里额外递增 `kimiAuthEpoch`。
  - 登录区下面加 `KimiUsageSection(reloadToken: kimiAuthEpoch)`。

## 凭据与错误

1. `KimiUsageClient` 调 `KimiAuthStore.accessToken()`。
2. 未登录：抛 `notLoggedIn`，`KimiSubscriptionSource` 返回 `.unavailable`，区里显示「登录 Kimi 后可查看用量。」
3. access token 过期：`accessToken()` 用现有 refresh token 刷新并写回钥匙串。
4. 用量请求 401：强制刷新一次；仍失败则提示「Kimi 登录已失效，请重新登录。」
5. 404 / 空窗口：提示「当前账号没有可显示的 Kimi Code 额度。」
6. 403 且响应含 `access_terminated_error`：提示「本月额度已冻结。」
7. 其他非 200：显示 HTTP 状态码；网络错误保留可读原因。

## 界面

Kimi 登录后，Kimi Code 区下方出现：

```text
Kimi Code 用量                      刷新
5 小时   ▓▓▓▓░░░░░░   42%
         12/11 23:00 重置
本周     ▓▓▓▓▓▓▓▓▓░   86%
         12/15 08:00 重置
本月     ▓▓▓░░░░░░░   31%
         1/1 08:00 重置
数据来自服务端。
```

OpenCode 的订阅用量外观不变，只是内部换成同一个 `SubscriptionUsageSection`。

- 加载中：「正在读取 Kimi 用量…」
- 未登录：显示「登录 Kimi 后可查看用量。」
- 失败：原因 + 「重试」；已有旧数据时保留旧数据并显示错误行。
- 刷新按钮只刷新 Kimi 用量，不影响 OpenCode 的用量和模型区。

## 验证

单元测试：

- 通用 `UsageLoadState` 的加载、刷新、失败保留旧数据、未登录清空行为不变。
- OpenCode 订阅映射仍产出三档，现有 `OpenCodeUsageTests` 通过。
- Kimi 新版响应：数字 / 字符串 `used_ratio`、带 / 不带毫秒的 `reset_time`、缺窗口。
- Kimi 旧版响应：`limits[]` 5 小时 + `usage` 每周、字符串数字、`used` 缺失回退。
- 新版优先、旧版补缺；坏掉的单个窗口只丢这一行。
- `KimiUsageClient` 请求 URL、GET、Bearer、Accept 正确。
- 401 强制刷新一次并重试；刷新失败映射为未登录 / 未授权。
- 403 冻结、404、坏 JSON、网络错误各自映射。
- `KimiAuthStore`：有效 access token 不刷新；过期刷新；并发 `bearerToken` +
  `accessToken` 只刷新一次；轮换后写回新 access token。

编译 / 手动：

- `make build` 通过，现有测试通过。
- 设置页已登录 Kimi 时出现「Kimi Code 用量」，OpenCode 用量保持原样。
- 退出 Kimi 后显示登录提示；重新登录后自动加载额度。
- 断网 / 401 时显示可读错误和重试按钮。

## 已知限制

- 接口未公开，可能随时变动；只保证窗口可显示，不保证字段长期稳定。
- 只支持国内站 `api.kimi.com`；国际站需要另一套区域选择。
- 不显示按模型 token / 成本，Kimi 没有对应接口。
- 不缓存、不后台刷新；每次打开设置或登录状态变化时请求一次。

## 后续：月度额度（2026-12-11）

Kimi Code 的 `/coding/v1/usages` 不返回月窗口。改用 Kimi 桌面端同源的会员接口：

```http
POST https://www.kimi.com/apiv2/kimi.gateway.membership.v2.MembershipService/GetSubscriptionStats
Content-Type: application/json
Connect-Protocol-Version: 1
Authorization: Bearer <access_token>
x-msh-platform: ios
x-msh-version: <app version>
R-Timezone: <IANA timezone>
X-Language: zh-CN
```

请求体：`{"mute_notice":false}`（400 时回退 `{"muteNotice":false}`）。

响应重点字段：

```json
{
  "ratelimit5h": {"enabled": true, "ratio": 0.42, "resetTime": "..."},
  "ratelimit7d": {"enabled": true, "ratio": 0.86, "resetTime": "..."},
  "subscriptionBalance": {"amountUsedRatio": 0.5511, "expireTime": "..."}
}
```

- `subscriptionBalance.amountUsedRatio` 就是月额度。
- `KimiSubscriptionSource` 优先调用会员接口；失败（404/401/网络/解码）时回退到 coding `/usages`，至少保留 5 小时 / 每周窗口。
- 会员接口属于 Kimi 网页/桌面端会话，可能要求 `aud: kimi.com` 的 web token；App 当前的 OAuth access token 是 `aud: kimi-cli`。真机若会员接口 401，会回退到 coding 接口，此时没有本月，需要另接 Kimi 网页登录。
