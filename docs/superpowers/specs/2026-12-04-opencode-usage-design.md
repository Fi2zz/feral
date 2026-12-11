# OpenCode Go 用量信息设计

- 日期：2026-12-04
- 状态：待确认

## 意图

设置页增加一个「用量」区，显示当前 OpenCode Go 订阅的三档额度：5 小时滚动、本周、本月。
数据来自 `GET https://opencode.ai/zen/go/v1/usage`，凭据与对话相同：OAuth 登录后的 access
token，或手动保存的 API Key。打开设置时自动拉一次，失败可重试。

## 目标

- 三行用量：5 小时 / 本周 / 本月，每行显示已用百分比、进度条、重置时间。
- 登录用户复用 `OpenCodeAuth.validAccessToken()` 的刷新逻辑；手动 Key 直接读钥匙串。
- 覆盖加载中、未登录/没 Key、请求失败三种状态；失败可重试，不崩、不影响设置页其他区块。
- 请求和解码可脱离 SwiftUI 单测。

## 非目标

- 不显示美元金额：接口只返回百分比。
- 不做历史曲线、按模型细分、后台轮询、额度提醒。
- 不改聊天请求链路，不把用量写进消息或数据库。

## 约束

- iOS 26，SwiftUI + Swift Testing，沿用现有中文文案风格。
- 用量只在内存里，不落库。
- 请求必须带 `User-Agent: Feral/0.1.0`；该端点对默认客户端 UA 可能返回 403。
- 端点是未公开接口，响应结构可能变；解码要容错，失败给可读原因。
- 只读展示，不提供订阅、充值或跳转控制台的操作。

## 方案

| 方案 | 取舍 |
|---|---|
| A. 独立 `OpenCodeUsageClient` + `OpenCodeUsageSection`（选定） | 网络/解码可单测，设置页只负责展示；多两个小文件 |
| B. 全写在 `SettingSheet` | 少一个文件，但网络、解码、视图绑死，SettingSheet 变长且不好测 |
| C. 全局 `@Observable` 用量 store | 当前只有设置页用，过度设计 |

选定 A。

## 接口

```http
GET https://opencode.ai/zen/go/v1/usage
Authorization: Bearer <token>
Accept: application/json
User-Agent: Feral/0.1.0
```

成功响应：

```json
{"usage":{
  "rolling":{"status":"ok","percent":5,"resetsAt":"2026-09-10T22:28:25.778Z"},
  "weekly":{"status":"ok","percent":2,"resetsAt":"2026-09-14T00:00:00.778Z"},
  "monthly":{"status":"ok","percent":7,"resetsAt":"2026-09-30T23:29:32.778Z"}
}}
```

- `percent` 按 `Double` 解码，兼容整数写法。
- `resetsAt` 兼容带/不带毫秒的 ISO 8601。
- `monthly` 等窗口按可选处理；缺哪档就不显示哪行。
- `status` 原样保留；不是 `ok` 时在行尾显示为辅助文案。

## 结构

新增：

- `Feral/Core/Runtime/OpenCodeUsage.swift`
  - `OpenCodeUsage`：`rolling` / `weekly` / `monthly` 三个可选窗口。
  - `OpenCodeUsage.Window`：`status`、`percent`、`resetsAt`。
  - `OpenCodeUsageClient`：注入 `URLSession`，`fetch()` 负责取 token、发请求、解码。
  - `OpenCodeUsageError`：`notSignedIn`、`unauthorized`、`http(status)`、`invalidResponse`、`transport`。
- `Feral/Features/Chat/OpenCodeUsageSection.swift`
  - 独立的 Form `Section`，`.task` 时加载，带刷新按钮和三态展示。
- `FeralTests/OpenCodeUsageTests.swift`
  - `URLProtocol` 拦截请求，验证 URL、方法、鉴权头、UA，以及解码和错误映射。

修改：

- `Feral/Core/Runtime/ChatKeyStore.swift`
  - 增加 `savedKey(provider:) -> String?`，供用量客户端读取手动 Key。
- `Feral/Features/Chat/SettingSheet.swift`
  - 在账号 / API Key 切换区下面插入 `OpenCodeUsageSection()`。
- `Feral/Core/Support/DateFormat.swift`
  - 增加 `shortDateTimeText(_:)`，输出「9/30 23:29」。

## 取凭据

1. 先试 `OpenCodeAuth.shared.validAccessToken()`；已 OAuth 登录时它会按需刷新。
2. 返回 `nil` 再看 `ChatKeyStore.savedKey(provider: .openCodeGo)`（手动 Key）。
3. 两者都没有，抛 `notSignedIn`，界面显示引导文案。

401 / 403 映射为「凭据无效或已过期，请重新登录」；其他非 200 显示 HTTP 状态码。

## 界面

```text
用量                              刷新
5 小时   ▓▓░░░░░░░░   5%
         今天 22:28 重置
本周     ▓░░░░░░░░░   2%
         9/14 00:00 重置
本月     ▓░░░░░░░░░   7%
         9/30 23:29 重置
```

- 每行：标题、`ProgressView(value:)`、百分比；重置时间单独一行小字。
- 百分比裁剪到 `0...100`，进度条值用 `percent / 100`。
- 进度条颜色：`< 70%` 绿色，`70%...89%` 橙色，`>= 90%` 红色；`status != "ok"` 时用橙色提示。
- 加载中：`ProgressView` + 「正在读取用量…」。
- 未登录/没 Key：「登录或保存 API Key 后可查看用量。」
- 失败：原因 + 「重试」按钮，保留上一次成功数据时不覆盖。
- `.task` 在区块出现时拉取；「刷新」按钮再次拉取，拉取中禁用。

## 验证

单元测试：

- 解码完整响应：三档百分比和重置时间正确。
- 解码缺 `monthly`：只得到两档，不报错。
- 解码带/不带毫秒的 `resetsAt`。
- 请求使用 `GET`、正确 URL、`Bearer` 鉴权、`Feral/0.1.0` UA。
- 401 映射为 `unauthorized`；非 200 映射为 `http`；坏 JSON 映射为 `invalidResponse`。
- 百分比裁剪：负数按 0，超过 100 按 100。

编译 / 手动：

- `make build` 通过。
- 设置页出现「用量」区；已登录时能看到三档进度和重置时间。
- 未登录时显示引导；网络失败时显示原因，点「重试」会重新请求。
- 切换账号 / API Key 页签、关闭再打开设置，不影响其他区块。

## 已知限制

- 接口未公开，可能随时变动；当前只承诺百分比，不承诺美元换算。
- 重置时间按设备本地时区显示。
- 不缓存，每次打开设置都请求一次。
