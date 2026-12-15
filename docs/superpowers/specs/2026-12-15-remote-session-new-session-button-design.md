# Computer 会话详情页新建会话按钮设计

- 日期：2026-12-15
- 状态：待确认
- 范围：远程会话详情页（`RemoteSessionView`）顶栏、项目选择弹窗、新建后的导航

## 意图与目标

在 Computer 模式的会话详情页里想开新会话，目前必须返回列表，再找项目分组头的 `+`。把入口放到详情页顶栏：点一下弹出这台电脑的项目列表，让用户自己选项目，选完直接得到该目录下的新会话。

- 顶栏右侧、`…` 左侧加 `square.and.pencil` 新会话按钮，样式与 Chat 详情页一致；无障碍标签「新会话」，UI 标识 `remote.newSession`。
- 点击打开 sheet：列出 `store.projects`，每行显示项目名和目录；置顶项目排在前面。
- 点一个项目：在它的目录创建会话（复用 `store.createSession(directory:)`）；创建中该行显示进度，其余行禁用，防止连点；失败留在弹窗里提示，成功后关闭弹窗并打开新会话。
- 未连接电脑时按钮禁用。
- 项目列表打开时刷新一次；刷新中保留已加载的项目，空列表时显示加载中；没有项目时显示空态，加载失败可重试。
- 新会话打开后**原地替换**当前会话路由：留在详情页，返回一次回 Computer 列表，旧会话留在列表里。
- 顶栏多一个按钮后，相应收紧模型药丸可用宽度（`RemoteToolbarLayout` 常量与测试同步更新）。

## 非目标

- 不改 Computer 列表页（保留项目分组头的 `+` 和文件夹按钮）。
- 不提供新建项目、手填目录或目录浏览。
- 不改远程 API、`RemoteMonitorStore` 的数据模型和连接生命周期。

## 约束

- 导航栈由 `ComputerRootView` 持有（`@Binding path: [RemoteSession]`），`RemoteSessionView` 不直接改路径，通过回调让父级替换当前路由项。
- 原地替换后 `session` 入参会变化：详情页的加载任务要按 `session.id` 重新执行，并清空草稿、附件、上传任务、预览、语音/朗读等上一个会话的临时状态；滚动由现有 `resetID` 处理。
- 新会话沿用 `store.createSession` 的既有行为：插入列表、沿用上次模型、错误写入 `sessionActionError`。

## 方案

| 方案 | 取舍 |
|---|---|
| A. 原地替换当前会话路由（选定） | 和 Chat 详情页新会话一致；返回一次回列表；需要处理 `session.id` 变化时的状态重置与重新加载 |
| B. 压入新会话 | 返回先回旧会话，连续开会堆栈；不需要额外处理原地切换 |

项目选择用 sheet 而不是工具栏菜单：项目可能较多，需要显示目录、加载中、空态和失败提示。

## 改动文件

- `Feral/Features/Remote/RemoteSessionView.swift`：顶栏新会话按钮、sheet 挂载、创建回调、`task(id: session.id)` 与状态重置、模型宽度常量。
- `Feral/Features/Remote/RemoteProjectPickerSheet.swift`（新）：项目列表、刷新/空态/错误、选中创建与进度。排序逻辑抽成可测的纯函数。
- `Feral/Features/Remote/ComputerRootView.swift`：给 `RemoteSessionView` 传回调，原地替换 `path` 中当前会话。
- `FeralTests/RemoteToolbarLayoutTests.swift`：更新宽度预期。
- 新增纯函数单元测试：项目排序（置顶在前、保持相对顺序）；路由替换（替换当前 id、找不到时兜底）。

## 测试

- 单元：项目排序、当前路由替换、`RemoteToolbarLayout` 新宽度。
- 编译与现有 `RemoteSessionManagementTests`、`RemoteNavigationLifecycleTests`、`RemoteToolbarLayoutTests` 通过。
- 手工/模拟器验证：详情页点新会话 → 弹项目列表 → 选项目 → 新会话打开、旧输入不残留、返回一次回列表。
