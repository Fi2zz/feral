# 文件预览支持 Markdown 渲染 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 三个远程文本文件预览入口对 `.md` / `.markdown` 文件复用现有 MarkdownUI 主题正常渲染，其他文本保持等宽纯文本。

**Architecture:** 在 `RemoteFileTree` 增加纯路径判断函数；新增共享的 `RemoteFilePreviewSheet` 承载预览 UI 与 Markdown 渲染；`RemoteFileTreeView`、`RemoteSessionView`、`RemoteSubagentSheet` 三处现有 sheet 改为调用共享视图。不改远程 API、文件读取逻辑和数据模型。

**Tech Stack:** iOS 26、SwiftUI、MarkdownUI 2.4.1、Swift Testing、XcodeGen / xcodebuild。

**Spec:** `docs/superpowers/specs/2026-12-16-file-preview-markdown-design.md`

## Global Constraints

- 不新增依赖，复用 `FeralMarkdownTheme.theme`、`CodeBlockCard`、`MarkdownImagePreprocessor` 与现有图片 provider。
- 仅按扩展名 `.md` / `.markdown` 识别 Markdown，大小写不敏感；其他文件（含无扩展名文件）保持纯文本。
- Markdown 图片沿用聊天流策略：块级图片用 `TapToLoadImageProvider` 点按加载，行内图片经 `MarkdownImagePreprocessor.process` 处理；`http` / `https` 以外协议的链接丢弃。
- 预览标题仍为文件路径，关闭按钮仍为 `CloseButton`；`text == nil` 时显示 `读取中…`；非 Markdown 文本保持 `.system(.caption, design: .monospaced)` 与文本选择。
- 工作区已有与本次无关的未提交修改（`Feral/Core/Support/LinkDetector.swift`、`FeralTests/LinkDetectorTests.swift`），不得暂存或提交。

## Review Focus

- 大写/混合大小写扩展名与嵌套路径（如 `docs/README.MD`、`docs/guide.markdown`）应按 Markdown 渲染；由 Task 1 `classifiesMarkdown` 单测钉住。
- 普通文本、无扩展名文件以及目录名带 `.md` 的路径（如 `notes.md/README`）不能被误判为 Markdown；由 Task 1 `classifiesMarkdown` 单测钉住。
- 从会话工具文件或子代理入口打开时，sheet 先收到 `text == nil` 显示 `读取中…`，异步读取完成后必须自动切换为 Markdown 渲染结果；由 Task 2 模拟器验证钉住。
- Markdown 内的远程图片不能自动发起请求，块级图片显示点按加载卡片、行内图片转为链接；由 Task 2 重跑 `MarkdownImagePreprocessorTests` 与模拟器验证钉住。
- 读取失败、空内容、非 `http` / `https` 链接以及关闭 sheet 时行为应保持原样且不崩溃；由 Task 2 模拟器验证与现有构建测试钉住。

---

### Task 1: 增加 Markdown 路径判断

**Files:**
- Modify: `Feral/Core/Remote/RemoteFileTree.swift:72-83`
- Test: `FeralTests/RemoteFileTreeTests.swift:49-60`

**Interfaces:**
- Consumes: `RemoteFileTree`。
- Produces: `static func isMarkdown(path: String) -> Bool`，对 `.md` / `.markdown`（大小写不敏感）返回 `true`。

- [ ] **Step 1: 写失败的测试**

在 `RemoteFileTreeTests` 的 `classifiesText` 后新增：

```swift
@Test("Markdown 类型判断")
func classifiesMarkdown() {
    #expect(RemoteFileTree.isMarkdown(path: "README.md"))
    #expect(RemoteFileTree.isMarkdown(path: "docs/guide.markdown"))
    #expect(RemoteFileTree.isMarkdown(path: "NOTES.MD"))
    #expect(RemoteFileTree.isMarkdown(path: "docs/Guide.Markdown"))
    #expect(!RemoteFileTree.isMarkdown(path: "notes.txt"))
    #expect(!RemoteFileTree.isMarkdown(path: "src/main.swift"))
    #expect(!RemoteFileTree.isMarkdown(path: "Makefile"))
    #expect(!RemoteFileTree.isMarkdown(path: "notes.md/README"))
}
```

- [ ] **Step 2: 运行测试确认失败**

Run:

```bash
make generate && xcodebuild test \
  -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/RemoteFileTreeTests
```

Expected: 编译失败，提示 `RemoteFileTree` 没有成员 `isMarkdown(path:)`。

- [ ] **Step 3: 实现 `RemoteFileTree.isMarkdown(path:)`**

在 `RemoteFileTree.isText(path:)` 附近新增：

```swift
static func isMarkdown(path: String) -> Bool {
    let ext = (path as NSString).pathExtension.lowercased()
    return ext == "md" || ext == "markdown"
}
```

- [ ] **Step 4: 运行测试确认通过**

Run: 同 Step 2 的命令。

Expected: 编译无错误，`RemoteFileTreeTests` 全部通过。

- [ ] **Step 5: Commit**

```bash
git add Feral/Core/Remote/RemoteFileTree.swift FeralTests/RemoteFileTreeTests.swift
git commit -m "feat(remote): detect markdown files for preview"
```

---

### Task 2: 抽出共享预览视图并接入三个入口

**Files:**
- Create: `Feral/Features/Remote/RemoteFilePreviewSheet.swift`
- Modify: `Feral/Features/Remote/RemoteFileTreeView.swift:153-170`
- Modify: `Feral/Features/Remote/RemoteSessionView.swift:188-208`
- Modify: `Feral/Features/Remote/RemoteSubagentSheet.swift:52-69`
- Modify: `docs/superpowers/plans/2026-12-16-file-preview-markdown.md`（本文件）

**Interfaces:**
- Consumes: `RemoteFileTree.isMarkdown(path:)`（Task 1）、`FeralMarkdownTheme.theme`、`MarkdownImagePreprocessor.process(_:)`、`TapToLoadImageProvider`、`PlaceholderInlineImageProvider`、`CloseButton`。
- Produces: `struct RemoteFilePreviewSheet: View`，`init(path: String, text: String?, onClose: @escaping () -> Void)`。

- [ ] **Step 1: 创建共享预览视图**

创建 `Feral/Features/Remote/RemoteFilePreviewSheet.swift`，导入 `MarkdownUI`、`SwiftUI`，定义：

```swift
struct RemoteFilePreviewSheet: View {
    let path: String
    let text: String?
    let onClose: () -> Void
}
```

视图 body 按以下结构实现：

- 外层是 `NavigationStack`，内部是 `ScrollView`；设置 `.navigationTitle(path)`、`.navigationBarTitleDisplayMode(.inline)`，工具栏 `cancellationAction` 放 `CloseButton { onClose() }`。
- `ScrollView` 内容用 `Group` 分支：
  - `text` 非 `nil` 且 `RemoteFileTree.isMarkdown(path: path)` 为真：渲染 `Markdown(MarkdownContent(MarkdownImagePreprocessor.process(text)))`，依次应用 `.markdownTheme(FeralMarkdownTheme.theme)`、`.markdownImageProvider(TapToLoadImageProvider())`、`.markdownInlineImageProvider(PlaceholderInlineImageProvider())`、`.markdownSoftBreakMode(.lineBreak)`。
  - `text` 非 `nil` 且不是 Markdown：`Text(text)`，字体 `.system(.caption, design: .monospaced)`。
  - `text` 为 `nil`：`Text("读取中…")`，字体同样为 `.system(.caption, design: .monospaced)`。
- `Group` 统一加 `.frame(maxWidth: .infinity, alignment: .leading)` 和 `.padding()`。
- `ScrollView` 加 `.textSelection(.enabled)`；并用 `OpenURLAction` 设置 `openURL` 环境：仅 `http` / `https` scheme 返回 `.systemAction`，其他返回 `.discarded`。

- [ ] **Step 2: 三个入口改用共享视图**

`RemoteFileTreeView.swift` 的 `.sheet(item: $preview)` 改为：

```swift
.sheet(item: $preview) { item in
    RemoteFilePreviewSheet(path: item.path, text: item.text) {
        preview = nil
    }
}
```

`RemoteSessionView.swift` 的 `.sheet(item: Binding(...))` 改为：

```swift
.sheet(item: Binding(
    get: { previewFile.map(PreviewFile.init) },
    set: { if $0 == nil { previewFile = nil } }
)) { item in
    RemoteFilePreviewSheet(path: item.path, text: previewText) {
        previewFile = nil
    }
}
```

`RemoteSubagentSheet.swift` 的 `.sheet(item: $previewFile)` 改为：

```swift
.sheet(item: $previewFile) { item in
    RemoteFilePreviewSheet(path: item.path, text: previewText) {
        previewFile = nil
    }
}
```

- [ ] **Step 3: 编译并运行相关测试**

Run:

```bash
make generate && xcodebuild test \
  -project Feral.xcodeproj -scheme Feral -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData \
  -only-testing:FeralTests/RemoteFileTreeTests \
  -only-testing:FeralTests/RemoteFileTreeModelTests \
  -only-testing:FeralTests/MarkdownImagePreprocessorTests
```

Expected: 编译无错误，上述测试全部通过。

- [ ] **Step 4: 模拟器验证预览行为**

启动模拟器 App 并连接有 `.md` 文件的电脑，依次验证：

1. 从文件树、会话工具文件、子代理会话打开 `.md` 文件：标题、列表、表格、引用、代码块按聊天消息同样样式渲染；打开时先显示 `读取中…` 的入口在读取完成后自动变为渲染结果。
2. `.txt`、`.swift`、`Makefile` 等仍为等宽纯文本，可长按选择文本。
3. Markdown 中以独占一行写的远程图片显示点按加载卡片，不自动请求；点按后才加载；行内图片显示为链接文字。
4. 关闭按钮能关闭 sheet；链接仅 `http` / `https` 可打开。

- [ ] **Step 5: Commit**

```bash
git add Feral/Features/Remote/RemoteFilePreviewSheet.swift \
  Feral/Features/Remote/RemoteFileTreeView.swift \
  Feral/Features/Remote/RemoteSessionView.swift \
  Feral/Features/Remote/RemoteSubagentSheet.swift \
  docs/superpowers/plans/2026-12-16-file-preview-markdown.md
git commit -m "feat(remote): render markdown in file previews"
```
