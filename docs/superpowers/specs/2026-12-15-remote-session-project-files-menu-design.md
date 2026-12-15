# Computer 会话详情页菜单查看项目文件设计

- 日期：2026-12-15
- 状态：已确认
- 范围：远程会话详情页（`RemoteSessionView`）右上角 `…` 菜单

## 意图与目标

在 Computer 模式的会话详情页里，右上角 `…` 菜单目前只展示会话信息和「复制会话 ID」。用户希望不离开详情页就能查看当前会话所属项目的文件夹及文件。

- 在 `…` 菜单「会话」分组末尾新增按钮「查看项目文件」。
- 点击后以 large sheet 打开现有 `RemoteFileTreeView(store: store, directory: session.directory, mode: .browse)`，外层 `NavigationStack` 带标题栏关闭按钮，交互与列表页项目分组头的文件夹入口一致。
- 保留现有显示项目目录名的信息行不变。
- 未连接电脑时菜单项禁用，与列表页文件夹按钮行为一致。
- 树自身已有的加载、错误重试、文本预览、下载、下载全部、显示隐藏/忽略文件能力全部复用。

## 非目标

- 不新增本地文件浏览页，不重复实现文件树 UI。
- 不改远程 API、`RemoteMonitorStore` 数据模型和连接生命周期。
- 不改列表页项目分组头和控制面板的现有文件入口。

## 方案

| 方案 | 取舍 |
|---|---|
| A. 新增「查看项目文件」按钮 + 复用 `RemoteFileTreeView` browse sheet（选定） | 改动最小、交互与列表页一致；保留现有目录信息行 |
| B. 把目录信息行改成可点击入口 | 改变现有信息展示，且菜单中的信息标签不易表达可点击 |
| C. 新做一套本地文件浏览页 | 重复已有能力，维护成本高 |

## 改动文件

- `Feral/Features/Remote/RemoteSessionView.swift`：新增 `@State` 控制文件浏览 sheet、菜单按钮与 sheet 挂载。

## 测试

- 编译通过，现有 `RemoteFileTreeTests`、`RemoteFileTreeModelTests`、`RemoteFileTreeAPITests`、`RemoteNavigationLifecycleTests` 通过。
- 模拟器手工验证：打开 Computer 会话详情页 → `…` 菜单 → 「查看项目文件」→ 文件树加载、展开目录、预览文本、关闭返回；未连接时菜单项禁用。
