# 项目分组头操作设计：新建会话与浏览文件

- 日期：2026-12-06
- 状态：待确认
- 范围：远程电脑页的会话列表（`RemoteSessionListView`）与远程文件浏览

## 意图

项目分组已经在列表里，但想在这个项目里开新会话或看文件，还得先进会话或绕去别的入口。把两个动作放到分组标题上。

## 目标

- 每个已有会话的项目分组，标题右侧显示两个按钮：文件夹、`+`。
- `+`：在该项目目录创建根会话，成功后直接打开它。
- 文件夹：打开该项目目录的只读文件浏览，可进子目录、预览文件；不需要先打开会话。
- 创建中该分组的 `+` 换成进度指示并禁用，防止连点；未连接电脑时两个按钮都禁用。
- 移除会话列表顶部工具栏的「新建会话」按钮。
- 没有会话的项目不显示入口；空电脑页保持只读，不提供新建。
- 归档视图、搜索结果不显示这两个按钮。
- 失败沿用现有 `sessionActionError` / `controlError` 的提示方式。

## 非目标

- 不在手机上创建全新的项目（手填目录、目录浏览随顶部按钮一起失去入口）。
- 不改文件浏览为可编辑：仍然只列目录、读文件预览，不写、不传。
- 不改 `RemoteMonitorStore.createSession` 与 `/api/session` 调用。
- 不改本地会话功能。

## 方案

- `RemoteSessionProjectGroup` 增加 `directory`：优先取 `store.projects` 里对应项目的目录，找不到时退回该组第一条会话的目录。
- 分组标题从「整行一个折叠按钮」拆成「折叠按钮 + 文件夹按钮 + 新建按钮」三颗独立按钮，避免按钮嵌套。
- 新建成功后通过现有的 `onOpenSession` 打开新会话。
- 文件浏览与「当前选中会话」解耦：`RemoteMonitorStore.browseFiles` / `openFile` 显式接收目录；`RemoteFilesView` 接收根目录并逐层传递；电脑控制里的文件浏览仍传当前会话目录。
- 文件浏览以 sheet 打开（内含自己的 `NavigationStack`，与电脑控制面板一致），不影响会话导航栈。
- 空态文案去掉「点右上角新建」。
- `RemoteNewSessionView` 与 `RemoteDirectoryPicker` 已无入口，一并删除。

## 文件

- `Feral/Core/Remote/RemoteSessionGrouping.swift`：分组带目录。
- `Feral/Core/Remote/RemoteMonitorStore.swift`：文件浏览方法显式接收目录。
- `Feral/Features/Remote/RemoteSessionListView.swift`：分组头文件夹与 `+`、移除顶部按钮与弹窗。
- `Feral/Features/Remote/RemoteFilesView.swift`：接收根目录。
- `Feral/Features/Remote/RemoteControlView.swift`：文件浏览传当前会话目录。
- `Feral/Features/Remote/RemoteNewSessionView.swift`：删除。
- `FeralTests/RemoteSessionGroupingTests.swift`：补目录断言。
- `FeralTests/RemoteMonitorStoreTests.swift`：补无选中会话时按目录浏览/读文件的用例。
