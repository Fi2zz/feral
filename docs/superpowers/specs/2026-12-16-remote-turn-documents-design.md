# Computer 会话轮次文档卡片设计

日期：2026-12-16
状态：已确认

## 意图

Computer 会话详情页里，每轮 assistant 任务结束后，如果这一轮产生了文档类文件，用户在回答末尾能直接看到文件卡片并点击预览；也可以通过「全部文件」卡片打开当前项目的文件树 sheet，继续浏览、预览或下载其他文件。展示方式参考截图：整行卡片、左侧文件图标、中间标题与类型、右侧「预览」/「打开」按钮。

## 目标

- 只有最新一轮（消息流里最后一条 assistant 轮次，且后面没有新的用户消息）已结束且产出文档时才显示卡片；历史轮次不显示入口，未产出文档时不显示入口。
- 每张文档卡片显示：
  - 文档轮廓图标 + 按类型叠加的小图标（图片 / 演示 / 表格 / 文档）。
  - 标题为去掉扩展名的文件名（去扩展名为空时保留原名），副标题为大写扩展名（如 `PNG`、`PPTX`、`PDF`、`MD`）。
  - 右侧「预览」按钮；整张卡片可点，点击后直接预览。
- 卡片列表末尾固定一张「全部文件」卡片：标题「全部文件」，副标题「预览或者下载文件」，右侧「打开」；点击后弹出当前会话项目目录的现有 `RemoteFileTreeView`（browse 模式）sheet。
- 预览复用现有能力：
  - 文本 / Markdown 走 `RemoteFilePreviewSheet`（MarkdownUI 渲染）。
  - 图片、PDF、PPT、Office 等二进制文件走 QuickLook。
  - Kimi 补齐 `readFileData` 与 `supportsRawDownload`，确保 Kimi 也能预览和下载二进制文档。
- 文档识别：
  - OpenCode：本轮成功工具的 `metadata.files` 路径，加上 `/api/session/{sessionID}/diff?from={userMessageID}&context=0` 返回的本轮变更文件（过滤 `deleted`）。
  - Kimi：本轮成功工具中只取写/改/删除类工具路径（`diff` 或 `file_io` 的写操作），不把只读工具算作产出；Kimi 没有 turn diff，不发起请求。
  - 合并后按项目相对路径去重，保留首次出现顺序。
- 识别范围只包含文档类扩展名，排除源码、配置、隐藏文件、项目外路径和仅读取的文件。
- 支持文件类型：
  - 图片：`png`、`jpg`、`jpeg`、`webp`、`gif`、`heic`、`heif`、`bmp`、`tiff`、`tif`、`svg`、`avif`
  - 文档：`pdf`、`doc`、`docx`、`rtf`、`pages`、`txt`、`md`、`markdown`、`epub`、`odt`、`html`、`htm`、`tex`
  - 演示：`ppt`、`pptx`、`key`、`odp`
  - 表格：`xls`、`xlsx`、`csv`、`numbers`、`ods`

## 非目标

- 不新增或替换文件树页面，不改文件存储和远程写文件能力。
- 不实现编辑、保存或上传；不新增第三方依赖。
- 不在子代理 sheet 里显示轮次文档卡片（`RemoteTranscriptView` 默认不提供数据）。
- 不改变工具调用 sheet 现有的 `files` 展示。

## 约束

- iOS 26+ SwiftUI 工程；已有 SwiftUI、QuickLook、MarkdownUI、XcodeGen。
- 复用现有 `RemoteFilePreviewSheet`、`QuickLook` 和 `RemoteFileTreeView`；卡片配色适配浅色/深色，深色接近参考图。
- 对不支持 turn diff 的旧 OpenCode（404）或请求失败保持静默，仅使用工具路径兜底；不弹 toast、不反复请求。
- 工作区已有与本次无关的未提交修改，不得覆盖、暂存或提交。

## 方案

| 方案 | 取舍 |
|---|---|
| A. 轮次级文档模型 + OpenCode turn diff 补齐 + 共享卡片视图（选定） | 能覆盖命令行生成的文件；历史轮次也能按需加载；复用现有预览和文件树，改动集中 |
| B. 只读工具元数据里的 `files` | 简单，但命令行脚本生成的 PNG/PPTX 等不会被记录，漏掉真实产物 |
| C. 整轮结束后扫描项目全部文件按扩展名筛选 | 无法知道哪些文件属于本轮，会把项目原有文档全部列出来，且 Kimi 逐层遍历开销大 |

## 设计

- `RemoteTool` 新增 `changedFiles`，保留现有 `files` 含义；`RemoteTurn` 记录前置用户消息 ID `userMessageID`，供 turn diff 使用。
- `RemoteTurnDocuments` 纯函数负责：路径规范化（绝对路径落在项目目录内才转为相对路径，越界和隐藏路径丢弃）、扩展名分类、标题/类型标签生成、去重合并。
- `RemoteAPI` 增加 `supportsTurnDiff` 与 `sessionDiffFiles(server:sessionID:from:)`；`RemoteClient` 调用 OpenCode 的 session diff 接口并过滤删除项；`RemoteMonitorStore` 按 `sessionID + userMessageID` 缓存结果，404 后禁用后续 diff 请求，其他失败静默降级。
- `RemoteTranscriptView` 用 `RemoteTranscriptEntry.latestTurnID(in:)` 判断最新一轮（新的用户消息会让上一轮不再算最新），只有最新一轮已结束且有文档时，才在正文/复制按钮之后、模型信息行之前插入 `RemoteTurnDocumentsView`；也只有最新一轮结束时触发 diff 加载。
- `RemoteSessionView` 注入闭包：预览调用现有 `openFile`（Kimi 路径补全为项目内绝对路径），全部文件设置 `isBrowsingProjectFiles = true` 打开现有文件树 sheet。
- `RemoteTurnDocumentsView` 是独立 SwiftUI 文件，负责文档卡片和「全部文件」卡片的视觉与点击行为；图标用 SF Symbols 的 `doc` 叠加类型小图标，文件夹用 `folder`。
