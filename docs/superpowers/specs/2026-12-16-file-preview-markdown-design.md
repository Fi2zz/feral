# 文件预览支持 Markdown 渲染设计

日期：2026-12-16
状态：已确认

## 意图

远程文件预览遇到 Markdown 文件时要按正常排版渲染，而不是把源码当纯文本展示。使用场景包括文件树查看项目文档、在会话里点开工具读到的文件，以及子代理会话里点开文件。

## 目标

- 三个现有文本预览入口统一支持 Markdown：`RemoteFileTreeView`、`RemoteSessionView`、`RemoteSubagentSheet`。
- 按扩展名识别 Markdown：`.md`、`.markdown`，大小写不敏感。
- Markdown 文件复用现有 `FeralMarkdownTheme.theme`，支持标题、列表、表格、引用、链接、任务列表、代码块高亮与 Mermaid。
- 其他文本文件保持现有等宽纯文本展示；读取中、错误提示和关闭方式不变。

## 非目标

- 不做编辑或保存。
- 不做源码/渲染视图切换。
- 不解析 Markdown 中指向远程电脑本地的相对图片。

## 约束

- iOS 26+ SwiftUI 工程；已有 `MarkdownUI 2.4.1`、`FeralMarkdownTheme`、`CodeBlockCard` 与 Mermaid 渲染，不新增依赖。
- 图片沿用聊天流的安全策略：块级远程图片通过 `TapToLoadImageProvider` 点按后加载，行内图片预处理为链接。
- 三个预览入口的标题栏、关闭按钮和异步读取状态保持一致。

## 方案

- **选：共享预览视图**。抽出共用的文件预览 sheet/view，三处入口只保留各自的内容状态与打开逻辑。改动集中、不会三处漂移，观感和聊天消息一致。
- 不选：三处分别写 Markdown 分支。重复维护主题、图片策略与后续修复。
- 不选：Markdown 文件交给 QuickLook。行为不可控，无法复用现有主题、代码高亮和图片加载策略。

## 设计

- 在 `RemoteFileTree` 增加 Markdown 路径判断（例如 `isMarkdown(path:)`），供预览视图和测试共用。
- 新增共享的远程文件预览视图：接收路径和可选的已读取文本；文本为空时显示「读取中…」，读取完成后：
  - Markdown：用 `Markdown(MarkdownImagePreprocessor.process(text))` 配合 `FeralMarkdownTheme.theme`、`TapToLoadImageProvider`、`PlaceholderInlineImageProvider` 和 `.markdownSoftBreakMode(.lineBreak)` 渲染；`http`/`https` 链接交给系统打开，其他协议丢弃。
  - 非 Markdown：保持 `ScrollView` 中等宽字体的 `Text`。
  - 两种内容都支持文本选择，并保留 `NavigationStack`、路径标题和关闭按钮。
- 三个调用点改用共享视图，行为不变。
- 为 `isMarkdown(path:)` 补单测：`.md`、`.markdown`、大小写、非 Markdown 文本、无扩展名文件；编译并运行相关测试。

## 留给实现者的决定

- 共享视图放在 `Feral/Features/Remote/`，命名与现有远程视图风格一致。
- 具体布局内边距沿用当前预览的 `padding()` 与聊天 Markdown 的文本选择体验。
