# Computer 面板重组设计

- 日期：2026-12-06
- 状态：已确认
- 范围：抽屉的 Computer 段与设置页的电脑管理

## 意图

抽屉里的 `Computer` 段现在放的是「已配对电脑」列表，点一台电脑再整页打开它的会话。
电脑与会话分在两处，想看某台电脑的会话要多点一层；电脑管理却占着抽屉的主位置。

改成：

- `Computer` 段直接显示当前电脑的会话列表；多台电脑在面板顶部切换。
- 已配对电脑的添加、移除、切换收进设置页，抽屉不再管理电脑。

本地 `Chat` 段、远程会话详情页、`RemoteMonitorStore` 的数据边界都不变。

## 目标

- `Computer` 段顶部是一枚电脑切换器：名称、在线状态、运行中数量，点开可切换电脑或去设置管理。
- 切换器下面是当前电脑的会话列表，按最近活动倒序，按「今天 / 昨天 / 更早」分组。
- 每行显示标题、目录名、运行中 / 未读状态；点一行关闭抽屉并直接打开该会话。
- 连接在会话页内发起，不插入「正在连接电脑」的中间页；连接状态显示在会话页顶部。
- 连接失败时，会话页右上角出现刷新按钮，点击后重新探测地址并连接。
- 没有电脑时给引导按钮，跳到设置添加电脑。
- 当前电脑离线时显示离线状态和重试，不清空成「没有会话」。
- 设置页新增「电脑」分组：切换当前电脑、移除电脑、添加电脑；当前电脑有勾选。
- 当前电脑记在 `UserDefaults`，App 重启后保持。

## 非目标

- 不把本地会话和远程会话混排。
- 不在抽屉里建立常驻 SSE；沿用打开抽屉时的状态快照。
- 不在抽屉里新建、重命名、删除远程会话。
- 不新增远程搜索；Computer 段底部的搜索入口保持不显示。
- 不改 `RemoteMonitorStore`、`ChatStore`、SwiftData schema。

## 方案

沿用现有 `RemoteComputerStatusStore` 的快照模型，只把它的快照补全为「全部会话」：

- `Status` 增加 `sessions: [RemoteSession]`，保留 `runningSessions`。
- 抽屉打开或切到 `Computer` 段时并行刷新所有电脑；切电脑不额外发请求。
- 点会话仍用现有 `RemoteComputerView(server:initialSessionID:)` 打开，连接、SSE、详情都复用。

电脑管理的状态留在 `ChatView`：`currentComputerID` + `RemoteServerStore`。设置页只拿值和回调，
不自己读 Keychain。

## 文件

- `Feral/Core/Remote/RemoteComputerStatusStore.swift`：状态快照增加全部会话。
- `Feral/Features/Remote/RemoteComputerPanel.swift`：新建，Computer 段的切换器 + 会话分组列表。
- `Feral/Features/Remote/RemoteComputersSettingsSection.swift`：新建，设置页的电脑分组。
- `Feral/Features/Remote/RemoteSessionListView.swift`：把会话行改为可复用。
- `Feral/Features/Chat/ConversationListDrawer.swift`：Computer 段改用新面板，回调收窄。
- `Feral/Features/Chat/ChatView.swift`：当前电脑选择、设置页参数、配对入口移到设置。
- `Feral/Features/Chat/SettingSheet.swift`：加入电脑分组与添加电脑入口。
- 删除 `Feral/Features/Remote/RemoteComputerSection.swift`（抽屉旧电脑列表，已无调用）。
- 测试：`FeralTests/RemoteComputerStatusStoreTests.swift`、`FeralUITests/RemoteMonitorUITests.swift`。

## 交互细节

- 电脑切换器用 `Menu`：列出所有电脑（在线 / 离线），末尾「管理电脑…」打开设置。
- 当前电脑的选择在 `ChatView` 里落盘；移除当前电脑后自动回退到第一台，没有电脑则为空。
- 设置页的电脑行点一下切换；右侧省略号菜单提供「移除电脑」；当前电脑不可移除。
- 设置页的添加电脑打开现有 `RemotePairingView`；配对成功后设为当前电脑并刷新状态。
