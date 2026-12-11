# 远程 OpenCode Monitor 阶段 2 实现计划（会话管理）

**Goal:** 在远程 monitor 里新建、重命名、删除、归档/取消归档、fork、分享和导出电脑上的 session。

**Architecture:** 复用阶段 1 的 `RemoteAPI` / `RemoteMonitorStore`。新增项目列表与会话管理调用，所有写操作以 server 返回/REST 刷新为准；本地聊天与 SwiftData 不动。

**Spec:** `docs/superpowers/specs/2026-12-05-remote-opencode-monitor-design.md`（阶段 2）

## Task 1: API + 模型

- `RemoteProject`（id/name/directory）
- `RemoteAPI` 新增：`projects`、`createSession`、`renameSession`、`deleteSession`、`setArchived`、`forkSession`、`exportSession`
- `RemoteClient` 实现；`FakeRemoteAPI` 补 handler
- 测试：`RemoteClientTests` 覆盖请求方法/路径/body 与解析

## Task 2: Store

- `projects`、`archivedSessions`、`showsArchived`
- `loadProjects()`、`createSession(directory:)`、`renameSession`、`deleteSession`、`archiveSession`、`forkSession`、`exportSession`、`shareMarkdown(for:)`
- 写操作失败设置 `sessionActionError`；成功刷新列表
- 测试：新建插入、重命名更新、删除移除、归档移出、fork 打开、失败保留原状态

## Task 3: UI

- 列表工具栏「新建会话」→ 项目选择/目录输入
- 行上下文菜单：重命名、归档/取消归档、Fork、分享、导出、删除
- 归档筛选入口
- 分享/导出用系统 share sheet
- 测试：构建 + 现有 UI 测试通过

## Task 4: 验证

- 单元测试全绿
- UI 测试全绿
- 构建通过
