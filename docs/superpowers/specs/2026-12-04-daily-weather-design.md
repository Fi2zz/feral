# 每日天气后台刷新设计

- 日期：2026-12-04
- 状态：待批准

## 意图

让 Feral 每天在用户设定的时间（默认 07:00）自动查一次天气：拉取当天预报，生成一段简体中文简报，
写进固定的「每日天气」会话，并发一条本地通知。用户点通知能直接落到那条会话里。

这是纯客户端能力，不搭服务端，也不在手机里跑常驻进程。定时依赖 iOS 的
`BGAppRefreshTask`：系统在约定时间之后找机会唤醒 App，给一个通常几十秒的后台窗口；
**不保证准点，也可能被系统跳过**，所以必须有进前台补跑的兜底。

## 目标

- 设置页新增「每日天气」：开关、城市、时间（默认 07:00）、通知权限状态、上次生成时间。
- 城市用输入 + Open-Meteo 地理编码解析，不使用定位权限；单城市。
- 到点后台执行：拉天气 → 调当前选中的对话模型生成简报 → 落库 → 发本地通知。
- 固定一个「每日天气」会话，不每天新建；每天追加一轮「今天的天气 → 助手回答」。
- 通知标题为 `今日天气 · <城市>`，正文用固定的天气摘要（不依赖模型输出），点按切到该会话。
- 模型调用 20 秒超时；超时、未配置 Key、模型报错时退回固定格式摘要，天气照常落库。
- App 回到前台时，如果今天已过设定时间且还没成功跑过，立刻补跑一次。
- App 已经在前台时，到点直接生成；不要求用户切后台再切回来。
- 设置页提供「立即生成」按钮；手动生成不受「每天一次」限制，方便测试和补看。
- 新消息落库后刷新会话列表；如果用户正停在「每日天气」，消息直接出现，不强行切会话。
- 所有失败都有可见状态：设置页显示原因，通知可提示获取失败，不静默消失。

## 非目标

- 不做服务端定时、APNs 推送、手机内常驻 HTTP 服务或后台守护进程。
- 不申请定位权限；不根据当前位置自动换城市。
- 不做多城市、按工作日区分、恶劣天气预警、小组件、Live Activity。
- 不改对话发送、搜索、附件、语音输入、历史会话排序等现有逻辑。
- 不做跨设备同步与去重。当前 `FeralSchema.makeContainer()` 使用本地 `ModelConfiguration`，
  没有 CloudKit 配置；天气消息只在本机生成和显示。README 里「CloudKit 同步」的说法现状不成立，
  不在本设计里修。
- 不保证 07:00 准点；不承诺系统一定会执行后台刷新。
- 不把天气消息做成只读或单独页面，仍然是一条普通会话消息。

## 约束

- iOS 26，SwiftUI + SwiftData；后台任务用 `BackgroundTasks` 框架。
- `BGAppRefreshTask` 的 `earliestBeginDate` 只是「不早于」，系统可能延迟数小时；
  用户手动划掉 App 后，后台任务不会执行，直到下次打开。
- 后台窗口通常只有几十秒，不能在里面做长链路搜索或多轮模型调用。
- 后台写入仍走 SwiftData；本设计按本地存储处理，不依赖 CloudKit 同步。
- 天气数据来自 Open-Meteo（免 Key）；模型仍走设置页当前选中的提供商与模型。
- 通知是本地通知，需要用户授权；不引入推送证书与 `aps-environment` entitlement。

## 方案

| 方案 | 取舍 |
|---|---|
| A. `BGAppRefreshTask` + 本地通知 + 后台直接调模型（选定） | 纯客户端、无需后端；能写完整会话；受系统调度影响，可能延迟 |
| B. `BGProcessingTask` | 窗口更长，但更依赖充电/网络，触发更不可控，天气短任务用不上 |
| C. 服务端定时 + APNs | 唯一能稳定准点的方案；需要服务器、证书和后端代码，超出本次范围 |
| D. 快捷指令个人自动化 + App Intent | 触发准点，但要用户自己配置，且会拉起 App；作为未来补充，不做主路径 |

选定 A。窗口内只做「一次天气请求 + 一次模型请求」，都设短超时；拿不到模型结果就落固定摘要，
不让后台窗口决定这条消息是否存在。

天气结果有两种落法，也做了取舍：

| 方案 | 取舍 |
|---|---|
| 后台直接让模型写完整简报（选定） | 最贴近「到点就有完整回答」；偶尔降级成固定摘要 |
| 后台只写固定摘要，点开后再前台润色 | 最稳，但 AI 回答要等用户打开才出现 |
| 完全不调模型 | 最快最省，但没有生成式内容 |

## 后台执行

- 任务标识：`com.fi2zz.feral.weather-refresh`，同时写进 Info.plist 的
  `BGTaskSchedulerPermittedIdentifiers`。
- 注册：在 `AppDelegate.application(_:didFinishLaunchingWithOptions:)` 里注册，
  早于启动结束；用 `@UIApplicationDelegateAdaptor` 挂到 `FeralApp`。
- 排下一次：App 启动、退到后台、每次任务结束、设置变更时都重排。
  `earliestBeginDate` 取「下一个设定时间点」；如果今天时间已过、今天还没成功跑过、且自动重试没到上限，
  取现在 + 1 分钟；否则取明天设定时间。
- 任务处理：
  1. 先重排下一天，避免本次失败把明天的也弄丢。
  2. 起一个 `Task` 执行刷新，设置 `expirationHandler` 取消它。
  3. 完成后 `setTaskCompleted(success:)`；取消或超时记失败，但仍保留已拿到的那部分结果。
- 单飞：前台补跑、前台定时和后台任务可能同时发生，用一个 actor / 持久化的「正在运行」标记串行化；
  成功落库后写 `lastRunDay`，同一天不重复生成。
- 前台补跑：`scenePhase == .active` 时检查开关、城市、时间与 `lastRunDay`；满足条件就调用同一个刷新器。
- 前台定时：App 处于 `.active` 时挂一个睡到「下一次设定时间」的任务，到点直接跑；
  设置变更、跑完、退到后台都取消并重排。这样 07:00 时 App 正开着也会生成，不依赖 scenePhase 变化。
- 换城市成功：清 `lastRunDay`；如果今天设定时间已过，立即补跑一次。
  改时间：只重排下一次，不立刻补跑今天已经过去的旧时间。
- 系统后台刷新被关闭（`UIApplication.shared.backgroundRefreshStatus` 为 `.denied` / `.restricted`）时，
  设置页显示警告并提供「去系统设置」，不假装还能定时。

## 结构

新增 `Feral/Core/Weather/`：

- `WeatherSettings.swift`：UserDefaults 门面。开关、城市名、经纬度、时间、会话 id、
  上次成功日期/时间、上次状态。
- `WeatherModels.swift`：`WeatherSnapshot`、WMO 天气代码到中文描述、摘要与固定格式正文。
- `OpenMeteoClient.swift`：地理编码与当天预报请求、Codable 解码、天气代码映射、错误类型。
- `WeatherPrompt.swift`：给模型的 system / user 文案，限定只使用提供的数据、输出 80–150 字中文简报。
- `LlmRuntimeFactory.swift`：复用 `RuntimeStore` 的装配顺序（OpenCode 登录 token 刷新 → `FeralRuntime.bootstrap`
  → `updateApiKey`），供前台与后台共用；避免天气任务自己复制一套凭据逻辑。
- `WeatherRefreshCoordinator.swift`：注册、排期、单飞、执行、前台补跑/前台定时、重试上限、失败状态。
- `WeatherAnswerWriter.swift`：创建/复用「每日天气」会话，写用户与助手消息，设置自定义标题；
  写入后发 `.weatherDidUpdate` 通知。
- `WeatherNotificationCenter.swift`：权限请求、通知内容、通知标识、点击路由。

新增 `Feral/Features/Chat/WeatherSettingsSection.swift`，并修改：

- `FeralApp.swift`：挂 `AppDelegate`。
- `FeralAppDelegate.swift`（新增，或放在 App 目录）：注册后台任务、设置通知代理。
- `ChatView.swift`：前台补跑、消费通知点击路由、切到天气会话；收到 `.weatherDidUpdate` 时
  `store.reload()`，不自动切走当前会话。
- `SettingSheet.swift`：插入「每日天气」区。
- `project.yml`：`UIBackgroundModes: [fetch]` 与 `BGTaskSchedulerPermittedIdentifiers`。
- `README.md`：功能说明与限制。

## 数据与存储

`WeatherSettings` 的键（UserDefaults，均带 `feral.weather.` 前缀）：

- `enabled`：默认 `false`。
- `cityName` / `latitude` / `longitude`：解析成功后保存；没有城市时不允许开启。
- `timeOfDayMinutes`：默认 `420`（07:00）。
- `conversationID`：首次启用/首次生成时创建，之后固定复用。
- `lastRunDay`：`yyyy-MM-dd`，按设备当前时区计算；用来防止同一天重复跑。
- `lastAttemptAt` / `attemptCount`：失败重试的退避与每日上限；成功或换城市/手动生成时清零。
- `lastRunAt` / `lastStatus`：设置页展示用，不参与调度。

时区口径：

- 调度时间、`lastRunDay`、通知标识里的日期都用**设备当前时区**。
- 天气预报用 Open-Meteo `timezone=auto`，即**城市当地时区**；消息标题里的日期也用城市当地日期。
- 城市与设备不在同一时区时，可能出现在「设备时间 07:00」生成「城市当地前一天/后一天」的预报；
  这是预期行为，设置页的城市行要显示城市时区。

天气消息仍然用 `KimiChatMessage`，不新增 SwiftData 模型，减少迁移面：

- 用户消息内容固定为「今天的天气」。
- 助手消息正文是模型简报或固定摘要，末尾附「数据来源：Open-Meteo」。
- 两条消息的 `conversationID` 都是 `WeatherSettings.conversationID`。
- 会话标题用 `ConversationMetadataStore.setTitle("每日天气", for:)` 固定；不自动置顶，
  它每天有活动，自然会排在「今天」分组前面。

## 交互细节

设置页「每日天气」区：

- 开关关闭时只显示一行说明，不请求通知权限。
- 打开开关：
  - 没有城市 → 不打开，提示先填城市。
  - 通知权限未决定 → 请求 `.alert` / `.sound`；被拒绝仍允许开启，但显示「通知已关闭」警告与「去设置」。
  - 保存设置并重排后台任务。
- 城市：输入框 + 「查询」按钮；调地理编码，成功后显示「北京市，中国 · Asia/Shanghai」并保存经纬度；
  失败显示原因。换城市成功时清掉 `lastRunDay`，若今天设定时间已过则立即补跑一次。
- 时间：`DatePicker` 只选时分，修改后重排；不补跑今天已经过去的旧时间。
- 「立即生成」按钮：不受 `lastRunDay` 限制，总是追加一轮并刷新会话；运行中显示进度并禁用，
  失败时在按钮下方显示原因。它不弹通知（用户就在前台看结果）。
- 状态行：
  - `上次生成：今天 07:03` / `上次失败：今天 07:02 · 网络超时（第 2/3 次）`
  - `下次尝试：明天 07:00`
  - 固定说明：「后台刷新由 iOS 调度，可能晚于设定时间；划掉 App 后需重新打开才能恢复。」
- 新消息落库后由写入器发 `.weatherDidUpdate`：`ChatView` 收到后调用 `store.reload()`。
  用户正停在「每日天气」时直接看到新消息；停在别的会话时只更新列表，不强行切走。
  后台任务没有 `ChatStore`，所以写入走独立的 `ModelContext`，刷新靠这条通知触发。

通知：

- 标识 `feral.weather.<yyyy-MM-dd>`，同一天重跑会替换而不是叠一条。
- 标题 `今日天气 · 北京`；正文取固定摘要，例如
  `北京今天 3~11°C，晴转多云，降水概率 10%`。
- `userInfo` 带 `conversationID`。
- App 在前台时由 `willPresent` 返回空选项，不弹横幅；写入后靠 `.weatherDidUpdate` 刷新会话列表。
- 点通知：`UNUserNotificationCenterDelegate` 取出会话 id，写入通知路由；
  `ChatView` 在 `prepare()` 后或监听到路由变化时 `store.switchTo(id)`。
- 冷启动时路由可能先于 `ChatView` 就绪，路由保留 pending，等页面准备好再消费。

会话里的样子：

```
每日天气
你：今天的天气
Feral：北京今天 3~11°C，晴转多云，降水概率 10%。早晚偏冷，建议穿外套……
      数据来源：Open-Meteo
```

## 失败与降级

- 地理编码失败：设置页报错，不排任务，不写会话。
- 天气请求失败：单次运行内重试一次（间隔 2 秒）；仍失败则记录 `lastStatus`，不发正常天气通知；
  如果通知可用，发一条「今天天气没取到，点开重试」；点开触发前台补跑。
- 一天内的自动重试上限 3 次，间隔至少 30 分钟；用 `attemptCount` / `lastAttemptAt` 控制。
  达到上限后只保留「立即生成」按钮，不再自动重试，避免每次切前台都打请求和弹失败通知。
  失败通知一天最多一条（同一标识会被替换）。
- 模型未配置 Key / 装配失败 / 20 秒超时 / 报错：写固定格式摘要，通知照发；
  助手消息末尾加「（模型暂时不可用，以上为原始数据）」。
- 后台任务过期：取消模型请求；已拿到天气就写固定摘要，没拿到就按请求失败处理。
- 同一天重复触发：`lastRunDay` 挡住自动流程；只有用户换城市或点「立即生成」才允许当天再跑。
- 通知权限被拒：天气照常写会话，只是不弹通知；设置页持续显示警告。

## 配置

```yaml
    info:
      properties:
        UIBackgroundModes:
          - fetch
        BGTaskSchedulerPermittedIdentifiers:
          - com.fi2zz.feral.weather-refresh
```

不需要 entitlement，不需要 `aps-environment`，不需要定位用途文案。

## 安全与隐私

- 城市与经纬度只存本机 UserDefaults，不进钥匙串、不上传除 Open-Meteo 之外的服务。
- 发给模型的只有城市、日期和天气数据，不带聊天历史、附件或其他会话内容。
- 不使用定位、不读取通讯录、不上传日志。
- Open-Meteo 免 Key；如果未来换成需要 Key 的服务，Key 必须进钥匙串。

## 验证

单元测试（复用 `TestStore`，不新建 `ModelContainer`）：

- `WeatherSettings` 读写、默认值、换城市清 `lastRunDay` 与重试计数。
- 地理编码与预报 JSON 解码、WMO 代码映射、摘要格式。
- 下一次触发时间：设定时间前/后、跨天、设备/城市时区不一致。
- 同一天只跑一次；前台补跑条件；前台定时到点触发；改时间只重排、换城市立即补跑。
- 失败重试：30 分钟间隔、每天 3 次上限、达到上限后不再自动重试；失败后不写 `lastRunDay`。
- 「立即生成」绕过 `lastRunDay`；手动生成不弹通知。
- 模型超时/报错时落固定摘要；正常时落模型文本。
- 会话 id 固定、标题为「每日天气」、每天追加一对消息、通知标识与正文正确。
- 写入后 `.weatherDidUpdate` 触发 `ChatStore.reload()`；当前会话是天气会话时消息出现，否则列表更新。
- 通知点击路由能切到正确会话。

手工验证（真机）：

- `make test` 全绿。
- 设置城市与 2 分钟后的时间，退到后台，确认后台唤醒后通知与会话都出现。
- 通知点按落到「每日天气」，返回后能继续聊。
- 关掉通知权限、断网、删掉模型 Key 各跑一次，确认降级文案与设置页状态。
- 用 Xcode 调试器模拟后台任务：
  `e -l objc -- (void)[[BGTaskScheduler sharedScheduler] _simulateLaunchForTaskWithIdentifier:@"com.fi2zz.feral.weather-refresh"]`
  （仅 Debug，私有调试入口，不写进产品代码）。
- 划掉 App 后再打开，确认前台补跑能把当天漏掉的一次补上。

## 已知限制

- 不能保证 07:00 准点；系统可能延迟到几小时后，甚至当天不跑。
- 用户划掉 App、关闭后台 App 刷新、低电量模式都可能让任务停摆。
- 同一天只自动生成一次；换城市或点「立即生成」会追加，但不会补历史日期。
- 通知正文是固定摘要，不是模型生成的完整简报；完整内容在会话里。
- 单城市、单时间；不支持多城市或工作日/周末不同时间。
- 天气会话只在本机；换设备不会同步，也不会跨设备去重。
