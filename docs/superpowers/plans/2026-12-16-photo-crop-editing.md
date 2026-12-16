# 照片裁剪与旋转编辑 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 从相册选完照片后逐张进入 Mantis 编辑器裁剪/旋转/校正，完成后才加入输入条；输入条里已有的图片缩略图也能点按重新编辑。

**Architecture:** 新增 SPM 依赖 `Mantis-spm` 3.1.1 提供全屏裁剪界面。共用 `PhotoAttachmentPicker` 负责相册选择、已有缩略图编辑请求和挂载 `ImageAttachmentEditorFlowView`；后者用 `ImageEditorQueue` 逐张加载、编辑、压缩和推进，完成结果通过闭包追加或按 id 替换 `PendingAttachment`。`ChatComposerHost` 与 `RemoteSessionView` 只需接上 `editingAttachmentID` 和缩略图回调。

**Tech Stack:** iOS 26、SwiftUI、PhotosUI、Mantis（SPM）、Swift Testing、Xcode 27 / iOS 模拟器。

**Spec:** `docs/superpowers/specs/2026-12-16-photo-crop-editing-design.md`

## Global Constraints

- 新增依赖固定为 `Mantis-spm` `3.1.1`（产品 `Mantis`），写入 `project.yml`；不使用其他图片编辑库。
- 图片输出统一走 `ImageLoader.load(image:)`：长边 2048、JPEG 0.8。
- 相册图片最多 4 张；一次只加载一张原图进入编辑器，完成或跳过后再加载下一张。
- 编辑器使用 Mantis 自带工具栏与中文文案，启用异步裁剪和撤销/重做；支持自由裁剪、固定比例、90° 旋转、倾斜校正、翻转、重置。
- 相册选图：完成才追加；取消丢弃当前并继续下一张；加载/裁剪/压缩失败提示后继续下一张；队列结束关闭全屏。
- 已有图片附件：完成时保留原附件 id 与顺序替换，取消不改；文本附件不可编辑；编辑期间被移除的附件不能重新出现。
- 粘贴图片不自动弹出编辑器，但缩略图可点按编辑；不改远程协议、附件存储格式、已发送历史消息。

## Review Focus

- 已有 4 张图片时再从相册选图：不能弹出编辑器、不能超过 4 张，并提示 `最多只能带 4 张图片。`；由 `ImageLoader.remainingSlots` 测试钉住。
- 替换已有图片附件时 id、顺序、mime/data 正确，文本附件或找不到的 id 是 no-op（不能复活已移除附件）；由 `replaceImage` 测试钉住。
- 编辑队列在队列末尾或回调重复触发时不能重复推进或卡死；由 `ImageEditorQueue.advance` 多次调用测试钉住。
- 多选时取消当前、加载失败或裁剪失败后必须继续下一张并最终退出编辑器；由 Task 2 的队列推进/失败分支实现与 Task 4 模拟器验证钉住。
- 图片缩略图上的编辑按钮和删除按钮命中区域不能互相遮挡误触；由 Task 3 的独立 ZStack 按钮实现与模拟器验证钉住。

---

### Task 1: 接入 Mantis 依赖并补齐可测基础逻辑

**Files:**
- Modify: `project.yml`
- Modify: `Feral/Core/Attachments/PendingAttachment.swift`
- Modify: `Feral/Core/Attachments/ImageLoader.swift`
- Create: `Feral/Core/Attachments/ImageEditorQueue.swift`
- Test: `FeralTests/ImageAttachmentEditingTests.swift`

**Interfaces:**
- Consumes: `PendingAttachment`、`ImageLoader`。
- Produces:
  - `struct ImageEditorQueue<Element>`：`init(_ elements: [Element] = [])`、`private(set) var current: Element?`、`@discardableResult mutating func advance() -> Element?`。
  - `extension Array where Element == PendingAttachment { @discardableResult mutating func replaceImage(id: UUID, with replacement: PendingAttachment) -> Bool }`。
  - `ImageLoader.remainingSlots(existingImageCount: Int) -> Int`。

- [ ] **Step 1: 写失败的测试**

创建 `FeralTests/ImageAttachmentEditingTests.swift`：

```swift
import Foundation
import Testing

@testable import Feral

@Suite("图片编辑队列")
struct ImageEditorQueueTests {
    @Test("按顺序给出当前项，每次推进只前进一步")
    func advancesInOrder() {
        var queue = ImageEditorQueue(["a", "b", "c"])
        #expect(queue.current == "a")
        #expect(queue.advance() == "b")
        #expect(queue.advance() == "c")
        #expect(queue.advance() == nil)
        #expect(queue.advance() == nil)
        #expect(queue.current == nil)
    }

    @Test("空队列直接结束")
    func emptyQueueIsFinished() {
        var queue = ImageEditorQueue<Int>()
        #expect(queue.current == nil)
        #expect(queue.advance() == nil)
    }
}

@Suite("替换图片附件")
struct PendingAttachmentReplacementTests {
    @Test("保留原附件 id 与顺序，更新图片数据和类型")
    func replacesPreservingIDAndOrder() {
        let first = PendingAttachment.image(data: Data([1]), mimeType: "image/jpeg")
        let second = PendingAttachment.image(data: Data([2]), mimeType: "image/jpeg")
        let replacement = PendingAttachment.image(data: Data([9, 8]), mimeType: "image/png")
        var items = [first, second]

        #expect(items.replaceImage(id: first.id, with: replacement))
        #expect(items.map(\.id) == [first.id, second.id])
        guard case .image(let id, let data, let mimeType) = items[0] else {
            Issue.record("应当还是图片附件")
            return
        }
        #expect(id == first.id)
        #expect(data == Data([9, 8]))
        #expect(mimeType == "image/png")
    }

    @Test("文本附件和找不到的 id 不改列表，也不会复活附件")
    func ignoresTextAndMissingIDs() {
        let image = PendingAttachment.image(data: Data([1]), mimeType: "image/jpeg")
        let text = PendingAttachment.textFile(name: "a.txt", text: "hi")
        let replacement = PendingAttachment.image(data: Data([2]), mimeType: "image/jpeg")
        var items = [image, text]

        #expect(!items.replaceImage(id: text.id, with: replacement))
        #expect(!items.replaceImage(id: UUID(), with: replacement))
        #expect(items == [image, text])
    }
}

@Suite("图片剩余名额")
struct ImageLoaderCapacityTests {
    @Test("按 4 张上限计算剩余名额并夹到 0")
    func remainingSlots() {
        #expect(ImageLoader.remainingSlots(existingImageCount: 0) == 4)
        #expect(ImageLoader.remainingSlots(existingImageCount: 3) == 1)
        #expect(ImageLoader.remainingSlots(existingImageCount: 4) == 0)
        #expect(ImageLoader.remainingSlots(existingImageCount: 6) == 0)
    }
}
```

- [ ] **Step 2: 运行测试确认失败**

Run: `make generate && xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath .build/DerivedData -only-testing:FeralTests/ImageAttachmentEditingTests`
Expected: 编译失败，提示 `ImageEditorQueue`、`replaceImage`、`remainingSlots` 不存在。

- [ ] **Step 3: 添加依赖并实现基础逻辑**

在 `project.yml` 的 `packages:` 增加：

```yaml
  Mantis:
    url: ssh://git@github.com/guoyingtao/Mantis-spm.git
    exactVersion: "3.1.1"
```

在 `Feral` target 的 `dependencies:` 增加：

```yaml
      - package: Mantis
        product: Mantis
```

创建 `Feral/Core/Attachments/ImageEditorQueue.swift`，实现上面的泛型队列：`current` 取首元素，其余放在私有 `upcoming`；`advance()` 取出 `upcoming` 的第一个作为新 `current`（空时为 nil），末尾或重复调用保持 nil。

在 `PendingAttachment.swift` 末尾增加 `Array where Element == PendingAttachment` 的 `replaceImage(id:with:)`：找到同 id 且原元素和新元素都是 `.image` 时，用 `self[index] = .image(id: id, data: data, mimeType: mimeType)` 原地替换并返回 true，否则返回 false。

在 `ImageLoader` 增加 `static func remainingSlots(existingImageCount: Int) -> Int { max(0, maxImages - existingImageCount) }`。

- [ ] **Step 4: 运行测试确认通过**

Run: `make generate`，再运行 Step 2 的 `xcodebuild test ... -only-testing:FeralTests/ImageAttachmentEditingTests`
Expected: `Mantis-spm` 解析成功，新增测试全部通过。

- [ ] **Step 5: 提交**

```bash
git add project.yml Feral/Core/Attachments/PendingAttachment.swift Feral/Core/Attachments/ImageLoader.swift Feral/Core/Attachments/ImageEditorQueue.swift FeralTests/ImageAttachmentEditingTests.swift
git commit -m "feat(attachments): add Mantis dependency and editing helpers"
```

---

### Task 2: 全屏逐张编辑流程，相册选图先编辑再加入

**Files:**
- Create: `Feral/Core/Attachments/ImageAttachmentEditorFlowView.swift`
- Modify: `Feral/Core/Attachments/PhotoAttachmentPicker.swift`

**Interfaces:**
- Consumes: `ImageEditorQueue`、`ImageLoader.remainingSlots`、`ImageLoader.load(image:)`、`Array.replaceImage(id:with:)`。
- Produces:
  - `enum ImageAttachmentEditTarget: Equatable { case newPhoto, existing(UUID) }`
  - `struct ImageAttachmentEditorLaunch: Identifiable { enum Mode { case photos([PhotosPickerItem]), existing(id: UUID, image: UIImage) }; let id = UUID(); let mode: Mode }`
  - `struct ImageAttachmentEditorFlowView: View`，初始化器 `init(launch: ImageAttachmentEditorLaunch, onAppend: @escaping (PendingAttachment) -> Void, onReplace: @escaping (UUID, PendingAttachment) -> Void, onError: @escaping (String) -> Void)`。

- [ ] **Step 1: 创建编辑流程视图**

创建 `Feral/Core/Attachments/ImageAttachmentEditorFlowView.swift`：

- 定义 `ImageAttachmentEditTarget`、`ImageAttachmentEditorLaunch` 和 `ImageAttachmentEditorFlowView`。
- `ImageAttachmentEditorFlowView` 内部 `private struct EditorItem: Identifiable { let id = UUID(); let image: UIImage; let target: ImageAttachmentEditTarget }`。
- 状态：`@State private var queue: ImageEditorQueue<PhotosPickerItem>`、`@State private var current: EditorItem?`、`@State private var isLoading = false`；`@Environment(\.dismiss) private var dismiss`。
- `init` 按 `launch.mode` 初始化：`.photos(items)` 时 `queue = ImageEditorQueue(items)`、`current = nil`；`.existing(id, image)` 时 `queue = ImageEditorQueue([])`、`current = EditorItem(image: image, target: .existing(id))`。
- `body` 用 `ZStack`：`current` 存在时显示：
  ```swift
  ImageCropper(image: item.image)
      .id(item.id)
      .ignoresSafeArea()
      .configure {
          $0.cropMode = .async
          $0.enableUndoRedo = true
      }
      .onCrop { finish($0.croppedImage) }
      .onCancel { skipCurrent() }
      .onCropFailed { _ in
          onError("图片裁剪失败。")
          skipCurrent()
      }
  ```
  `current == nil` 且 `isLoading` 时显示黑底上的 `ProgressView("正在载入照片…")`（白色前景）；二者都不是时显示黑底与 `ProgressView`。黑底 `.ignoresSafeArea()`。
- `.task(id: current?.id)` 调用 `loadCurrentPhotoIfNeeded()`。
- `loadCurrentPhotoIfNeeded()`（`@MainActor`）：`guard current == nil, !isLoading else { return }`；循环 `while let item = queue.current`：置 `isLoading = true`，`try? await item.loadTransferable(type: Data.self)`，若任务取消则复位并返回；成功解出 `UIImage` 时置 `isLoading = false`、`current = EditorItem(image: image, target: .newPhoto)` 并返回；否则 `isLoading = false`、`onError(ImageLoader.LoadError.invalidImage.localizedDescription)`、`queue.advance()`，继续下一张。循环结束（没有待处理图片）调用 `dismiss()`。
- `finish(_ cropped: UIImage)`（`@MainActor`）：`guard let item = current else { return }`，先把 `current = nil` 防重复回调；`do { let attachment = try ImageLoader.load(image: cropped); switch item.target { case .newPhoto: onAppend(attachment); case .existing(let id): onReplace(id, attachment) } } catch { onError(error.localizedDescription) }`；最后 `advanceOrDismiss()`。
- `skipCurrent()`：`guard current != nil else { return }`，`current = nil` 后 `advanceOrDismiss()`。
- `advanceOrDismiss()`：`if queue.advance() == nil { dismiss() }`；有下一项时由 `.task(id: current?.id)` 在 `current` 变为 nil 后重新触发加载。

- [ ] **Step 2: 改相册选择入口先进入编辑**

在 `PhotoAttachmentPicker.swift`：
- 新增 `@State private var editorLaunch: ImageAttachmentEditorLaunch?`。
- `onChange(of: selection)` 中计算 `remaining = ImageLoader.remainingSlots(existingImageCount: attachments.imageCount)`、`picked = Array(items.prefix(remaining))`，先清空 `selection = []`；`picked` 为空时 `onError("最多只能带 \(ImageLoader.maxImages) 张图片。")` 并返回；否则 `editorLaunch = ImageAttachmentEditorLaunch(mode: .photos(picked))`，不再直接调用 `addImages`。删除原 `addImages(_:)`。
- `appendPastedImages` 改用 `ImageLoader.remainingSlots(existingImageCount: imageCount)`。
- 在 modifier 链上挂：
  ```swift
  .fullScreenCover(item: $editorLaunch) { launch in
      ImageAttachmentEditorFlowView(
          launch: launch,
          onAppend: { attachments.append($0) },
          onReplace: { id, attachment in
              attachments.replaceImage(id: id, with: attachment)
          },
          onError: onError
      )
  }
  ```

- [ ] **Step 3: 重新生成工程并编译**

Run: `make generate && make build`
Expected: 工程解析到 `Mantis`，编译通过。

- [ ] **Step 4: 跑已有附件测试确认无回归**

Run: `xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath .build/DerivedData -only-testing:FeralTests/AttachmentTests -only-testing:FeralTests/ImageAttachmentEditingTests`
Expected: 全部通过。

- [ ] **Step 5: 提交**

```bash
git add Feral/Core/Attachments/ImageAttachmentEditorFlowView.swift Feral/Core/Attachments/PhotoAttachmentPicker.swift
git commit -m "feat(attachments): edit selected photos before adding"
```

---

### Task 3: 输入条图片缩略图可点按重新编辑

**Files:**
- Modify: `Feral/Core/Attachments/PhotoAttachmentPicker.swift`
- Modify: `Feral/Core/Composer/ChatComposer.swift`
- Modify: `Feral/Core/Composer/ChatComposerHost.swift`
- Modify: `Feral/Features/Remote/RemoteSessionView.swift`

**Interfaces:**
- Consumes: `ImageAttachmentEditorLaunch(mode: .existing(id:image:))`、`ImageAttachmentEditorFlowView`。
- Produces:
  - `photoAttachmentPicker(isPresented:attachments:editingAttachmentID:onError:)`（新增 `editingAttachmentID: Binding<UUID?>`）。
  - `ChatComposer.onEditAttachment: (UUID) -> Void`（默认空实现）。

- [ ] **Step 1: 相册选择 modifier 支持已有附件编辑请求**

在 `PhotoAttachmentPicker` 增加 `@Binding var editingAttachmentID: UUID?`，构造器与 `photoAttachmentPicker(...)` 扩展参数同步加上 `editingAttachmentID`（放在 `attachments` 后）。在 modifier 链上增加：

```swift
.onChange(of: editingAttachmentID) { _, id in
    guard let id else { return }
    editingAttachmentID = nil
    guard editorLaunch == nil,
          let image = attachments.first(where: { $0.id == id })?.image
    else { return }
    editorLaunch = ImageAttachmentEditorLaunch(mode: .existing(id: id, image: image))
}
```

截图缩略图/文本附件没有 `image` 时忽略。

- [ ] **Step 2: 输入条图片缩略图变成编辑按钮，删除按钮保持独立**

在 `ChatComposer` 增加 `var onEditAttachment: (UUID) -> Void = { _ in }`（放在 `onRemoveAttachment` 后）。把 `attachmentChip` 的图片分支改成 `ZStack(alignment: .topTrailing)`：
- 主按钮 label 是原有 58×58 图片（`resizable/scaledToFill/frame/clipShape`，再加 `.contentShape(.rect(cornerRadius: 10))`），`buttonStyle(.plain)`，action 调用 `onEditAttachment(item.id)`，无障碍标签 `编辑图片`、提示 `裁剪或旋转图片`、标识 `composer.editImageAttachment`。
- `removeBadge(item.id)` 作为 ZStack 的另一个子视图，不包在主按钮里。
- 文本附件分支不变。

- [ ] **Step 3: 两个宿主接线**

`ChatComposerHost`：
- 增加 `@State private var editingAttachmentID: UUID?`。
- `ChatComposer` 的 `onEditAttachment: { editingAttachmentID = $0 }`。
- `photoAttachmentPicker` 调用加入 `editingAttachmentID: $editingAttachmentID`。

`RemoteSessionView`：
- 增加 `@State private var editingAttachmentID: UUID?`。
- `ChatComposer` 的 `onEditAttachment: { editingAttachmentID = $0 }`。
- `photoAttachmentPicker` 调用加入 `editingAttachmentID: $editingAttachmentID`。
- `resetForSessionChange()` 里把 `editingAttachmentID = nil`（与 `attachments = []` 一起）。

- [ ] **Step 4: 编译并跑附件相关测试**

Run: `make build`，再运行：
`xcodebuild test -project Feral.xcodeproj -scheme Feral -configuration Debug -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath .build/DerivedData -only-testing:FeralTests/AttachmentTests -only-testing:FeralTests/ImageAttachmentEditingTests -only-testing:FeralTests/ComposerTrailingControlsTests`
Expected: 编译与测试全部通过。

- [ ] **Step 5: 提交**

```bash
git add Feral/Core/Attachments/PhotoAttachmentPicker.swift Feral/Core/Composer/ChatComposer.swift Feral/Core/Composer/ChatComposerHost.swift Feral/Features/Remote/RemoteSessionView.swift
git commit -m "feat(composer): re-edit image attachments from thumbnails"
```

---

### Task 4: 全量验证与模拟器冒烟

**Files:**
- 不新增文件；如验证发现问题，修复后补到对应文件的提交。

- [ ] **Step 1: 跑完整单元测试**

Run: `make test`
Expected: 输出中 `Test run with ... tests` 通过，没有 `error:` / `✘`；注意保留工作区里原有的 `LinkDetector` 未提交改动，不覆盖、不提交它们。

- [ ] **Step 2: 模拟器冒烟检查**

在 iPhone 17 模拟器安装 Debug 构建，向模拟器相册加入一张测试图，启动后进入 Chat：
- 点加号 → 照片，选 1 张：出现 Mantis 编辑器，工具栏为中文；裁剪、旋转、选比例后点完成，输入条出现裁剪后的缩略图。
- 再选 2 张：逐张编辑；第一张点取消，第二张完成，最终只加入第二张且编辑器正常关闭。
- 点输入条缩略图：重新进入编辑器；取消后缩略图不变；再次编辑并完成，缩略图原地更新且顺序不变。
- 粘贴一张图片（或验证已有粘贴附件）：不自动弹编辑器，点缩略图可编辑；点缩略图右上角删除能移除附件。
- 已有 4 张时再选图：提示最多 4 张且不弹编辑器。
- 若模拟器无法自动化系统相册，至少验证 Debug 构建可启动、进入聊天并确认无崩溃，并在交付说明中写明未自动覆盖的手工步骤。
