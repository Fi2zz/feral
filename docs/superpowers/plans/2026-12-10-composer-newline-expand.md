# 输入框换行与全屏编辑实现计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 让共享聊天输入框支持回车换行，并增加可放大到全屏的编辑页。

**Architecture:** 在 `ComposerTextEditor` 里放开回车拦截、增加固定高度模式；在 `ChatComposer` 内新增放大按钮和 `.fullScreenCover`，全屏页复用同一份 `text` 绑定、附件条和发送控件。

**Tech Stack:** SwiftUI、UIKit（`UITextView` UIViewRepresentable）、XCTest/XCUITest。

**Spec:** `docs/superpowers/specs/2026-12-10-composer-newline-expand-design.md`

## Global Constraints

- 回车在所有输入框里都插入换行，不再发送；发送只走发送按钮。
- 底部输入框保持 6 行封顶，超过后内部滚动。
- 全屏编辑页不限行数，关闭保留草稿，发送成功后关闭。
- 全屏页与底部输入框共用同一份草稿和现有附件/发送/停止/插话/排队控件。
- 不改发送链路、附件模型和语音流程。
- 保持现有无障碍标识：`composer.input`、`composer.send`、`composer.stop`。

## Review Focus

- 中文输入法组词中按回车：应只提交候选词，不能插入换行或发送。
- 空草稿点开放大再关闭：不应留下一个看不见但仍聚焦的输入框或键盘。
- 只有附件没有文字时从全屏页发送：应正常发出附件。
- 全屏页在远程会话里弹出：键盘弹起后文本区应缩短，发送按钮不被键盘遮住。
- 动态字体调大后：底部输入框仍以 6 行为上限，全屏页仍能滚动。

---

### Task 1: 回车换行

**Files:**
- Modify: `Feral/Features/Chat/ComposerTextEditor.swift:26-31,91-99`
- Test: `FeralUITests/ComposerUITests.swift`

**Interfaces:**
- Consumes: 现有 `ComposerTextEditor(text:isFocused:allowsImages:onSend:onPasteImages:)`。
- Produces: 同一接口；回车不再触发 `onSend`。

- [ ] **Step 1: 写失败的 UI 测试**

在 `ComposerUITests` 增加：

```swift
func testReturnInsertsNewlineInsteadOfSending() {
    let app = XCUIApplication()
    app.launchArguments = ["-feral.home.mode", "chat"]
    app.launch()

    app.buttons["composer.input"].tap()
    let field = app.textViews.firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 3))

    field.typeText("line-one\nline-two")
    // 回车没有发送：仍停在列表页，发送按钮还在。
    XCTAssertTrue(app.buttons["composer.send"].waitForExistence(timeout: 2))
    XCTAssertFalse(app.buttons["chat.back"].exists)
    XCTAssertEqual(field.value as? String, "line-one\nline-two")
}
```

- [ ] **Step 2: 跑测试确认失败**

Run: `xcodebuild test -scheme Feral -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:FeralUITests/ComposerUITests/testReturnInsertsNewlineInsteadOfSending`
Expected: FAIL（回车直接发送，`chat.back` 出现 / 输入框消失）。

- [ ] **Step 3: 放开回车**

在 `ComposerTextEditor.makeUIView` 中：

```swift
view.returnKeyType = .default
view.enablesReturnKeyAutomatically = false
```

删除 `Coordinator.textView(_:shouldChangeTextIn:replacementText:)` 整个方法（包括 `guard text == "\n"` 的发送分支）。同时把文件头注释里“回车发送”改成“回车换行，发送走按钮”。

- [ ] **Step 4: 跑测试确认通过**

Run: 同上。
Expected: PASS。

- [ ] **Step 5: 跑现有输入框用例**

Run: `xcodebuild test -scheme Feral -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:FeralUITests/ComposerUITests`
Expected: 全部 PASS。

- [ ] **Step 6: 提交**

```bash
git add Feral/Features/Chat/ComposerTextEditor.swift FeralUITests/ComposerUITests.swift
git commit -m "feat(composer): insert newline on return instead of sending"
```

---

### Task 2: 全屏编辑页

**Files:**
- Modify: `Feral/Features/Chat/ComposerTextEditor.swift`
- Modify: `Feral/Features/Chat/ChatComposer.swift:4-189,329-378`
- Test: `FeralUITests/ComposerUITests.swift`

**Interfaces:**
- Consumes: Task 1 的 `ComposerTextEditor`；现有 `canSend`、`trailingControls`、`attachmentStrip`、`send()`。
- Produces:
  - `ComposerTextEditor` 新增 `var maxLines: Int? = 6`、`var fixedHeight: CGFloat? = nil`、`var avoidsTopTrailingControl = false`。
  - `ChatComposer` 新增私有 `trailingControlArea(send:stop:delivery:)`，全屏页与底部输入框共用（现有同名状态 `trailingControls` 保留）。
  - 新无障碍标识：`composer.expand`（放大）、`composer.expand.close`（关闭）。

- [ ] **Step 1: 写失败的 UI 测试**

在 `ComposerUITests` 增加：

```swift
func testExpandEditorKeepsDraftAndSends() {
    let app = XCUIApplication()
    app.launchArguments = ["-feral.home.mode", "chat"]
    app.launch()

    app.buttons["composer.input"].tap()
    let field = app.textViews.firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 3))
    field.typeText("expand-draft")

    let expand = app.buttons["composer.expand"]
    XCTAssertTrue(expand.waitForExistence(timeout: 3))
    expand.tap()

    let expandedField = app.textViews.firstMatch
    XCTAssertTrue(expandedField.waitForExistence(timeout: 3))
    XCTAssertEqual(expandedField.value as? String, "expand-draft")

    expandedField.typeText("-more")
    app.buttons["composer.expand.close"].tap()

    XCTAssertEqual(app.textViews.firstMatch.value as? String, "expand-draft-more")

    app.buttons["composer.expand"].tap()
    let send = app.buttons["composer.send"]
    XCTAssertTrue(send.waitForExistence(timeout: 3))
    send.tap()

    XCTAssertTrue(app.buttons["chat.back"].waitForExistence(timeout: 3))
    XCTAssertTrue(app.staticTexts["expand-draft-more"].waitForExistence(timeout: 3))
}
```

- [ ] **Step 2: 跑测试确认失败**

Run: `xcodebuild test -scheme Feral -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:FeralUITests/ComposerUITests/testExpandEditorKeepsDraftAndSends`
Expected: FAIL（找不到 `composer.expand`）。

- [ ] **Step 3: 让 `ComposerTextEditor` 支持固定高度与右上角让位**

```swift
var maxLines: Int? = 6
var fixedHeight: CGFloat? = nil
var avoidsTopTrailingControl = false
```

- `makeUIView`：`view.isScrollEnabled = fixedHeight != nil`，并把新增属性写到 `view`/coordinator（见下）。
- `updateUIView`：同步 `view.isScrollEnabled = fixedHeight != nil`、`view.avoidsTopTrailingControl = avoidsTopTrailingControl`。
- `sizeThatFits`：
  - `fixedHeight` 非空：返回 `CGSize(width: width, height: fixedHeight)`。
  - 否则保持现在的 `lineHeight * (maxLines ?? 6)` 逻辑；`maxLines == nil` 时不封顶。
- 在 `PasteInterceptingTextView` 增加 `var avoidsTopTrailingControl = false`，`layoutSubviews` 里设置：

```swift
if avoidsTopTrailingControl, bounds.width > 60 {
    let rect = CGRect(x: bounds.width - 34, y: 0, width: 34, height: 30)
    textContainer.exclusionPaths = [UIBezierPath(rect: rect)]
} else {
    textContainer.exclusionPaths = []
}
```

- [ ] **Step 4: 在 `ChatComposer` 加放大按钮与全屏 cover**

新增状态：

```swift
@State private var isExpandedEditorPresented = false
@State private var expandedFocused = false
```

`editingField` 的 `ZStack` 改为 `.overlay(alignment: .topTrailing)` 放放大按钮：

```swift
Button {
    // 先让出第一响应者，否则底部输入框会在 cover 里把焦点抢回去。
    focused = false
    isExpandedEditorPresented = true
} label: {
    Image(systemName: "arrow.up.left.and.arrow.down.right")
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(.secondary)
        .frame(width: 28, height: 28)
        .background(.secondary.opacity(0.08), in: .rect(cornerRadius: 8))
}
.buttonStyle(.plain)
.accessibilityLabel("放大编辑")
.accessibilityIdentifier("composer.expand")
```

给 `ComposerTextEditor` 传 `avoidsTopTrailingControl: true`。`ChatComposer` 外层加：

```swift
.fullScreenCover(isPresented: $isExpandedEditorPresented) {
    expandedEditor
}
```

`expandedEditor` 结构：

```swift
VStack(spacing: 0) {
    HStack {
        Button { closeExpandedEditor() } label: {
            Image(systemName: "xmark")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: Self.controlSize, height: Self.controlSize)
                .background(FeralTheme.composerControl, in: .circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("关闭放大编辑")
        .accessibilityIdentifier("composer.expand.close")

        Spacer()

        trailingControlArea(
            send: { sendFromExpandedEditor() },
            stop: onStop,
            delivery: onSendDelivery.map { action in
                { delivery in
                    closeExpandedEditor()
                    action(delivery)
                }
            }
        )
    }
    .padding(.horizontal, 20)
    .padding(.top, 8)

    if !attachments.isEmpty || !remoteFiles.isEmpty {
        attachmentStrip.padding(.horizontal, 20)
    }

    GeometryReader { proxy in
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(placeholder)
                    .font(.body)
                    .foregroundStyle(Color(uiColor: .placeholderText))
                    .allowsHitTesting(false)
            }
            ComposerTextEditor(
                text: $text,
                isFocused: $expandedFocused,
                allowsImages: imagesAllowed,
                onSend: {},
                onPasteImages: onPasteImages,
                maxLines: nil,
                fixedHeight: proxy.size.height
            )
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }
}
.background(FeralTheme.chatBackground.ignoresSafeArea())
.onAppear { expandedFocused = true }
```

- [ ] **Step 5: 抽出共用发送控件并处理关闭/发送**

把现有 `trailingControl` 改成参数化：

```swift
private func trailingControls(
    send: @escaping () -> Void,
    stop: @escaping () -> Void,
    delivery: ((RemoteDelivery) -> Void)?
) -> some View
```

内部逻辑与当前一致，只把 `onStop`、`send`、`onSendDelivery` 换成参数。底部输入框调用处传 `send: send`、`stop: onStop`、`delivery: onSendDelivery`。

新增：

```swift
private func closeExpandedEditor() {
    expandedFocused = false
    isExpandedEditorPresented = false
}

private func sendFromExpandedEditor() {
    closeExpandedEditor()
    isEditingText = true
    send()
}
```

`ChatComposer` 顶部 `.onChange(of: isExpandedEditorPresented)` 不需要额外处理；关闭后草稿由绑定保留。

- [ ] **Step 6: 跑新测试确认通过**

Run: `xcodebuild test -scheme Feral -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:FeralUITests/ComposerUITests/testExpandEditorKeepsDraftAndSends`
Expected: PASS。

- [ ] **Step 7: 回归现有输入框用例**

Run: `xcodebuild test -scheme Feral -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:FeralUITests/ComposerUITests`
Expected: 全部 PASS。

- [ ] **Step 8: 全量构建与测试**

Run: `make test`
Expected: 通过。

- [ ] **Step 9: 提交**

```bash
git add Feral/Features/Chat/ComposerTextEditor.swift Feral/Features/Chat/ChatComposer.swift FeralUITests/ComposerUITests.swift
git commit -m "feat(composer): add full-screen multiline editor"
```
