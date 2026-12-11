# 输入框换行与全屏编辑设计

- 日期：2026-12-10
- 状态：已确认方案，待实现
- 范围：共享输入组件 `ChatComposer` / `ComposerTextEditor`（聊天、列表、Coach、远程会话）

## 意图

输入框现在把回车直接当成发送，写不了多行；内容一长只能在 6 行里滚动。用户希望能正常换行，并且像参考图那样点右上角把输入区放大到整屏编辑。

## 目标

- 回车插入换行，不再发送；发送只走右下角箭头按钮。
- 展开卡片的文本区右上角增加「放大」按钮。
- 点「放大」进入全屏编辑页：左上角关闭、右上角发送，自动聚焦，草稿与底部输入框共用。
- 全屏编辑页不限行数；底部输入框仍是 6 行封顶、之后内部滚动。
- 关闭全屏页保留草稿；发送成功后关闭；发送后底部输入框保持聚焦状态，方便继续输入。
- 全屏页同样支持粘贴图片、附件条、停止/插话/排队等现有控件。

## 非目标

- 不改发送链路、附件模型、语音流程。
- 不改远程文件选择与上传逻辑。
- 不为硬件键盘新增额外快捷键（回车统一换行）。
- 不把全屏编辑页做成可下滑关闭的 sheet。

## 方案

| 方案 | 取舍 |
|---|---|
| A. 回车换行 + 输入框内全屏 cover（选定） | 与 iOS 上主流聊天 App 一致；多行粘贴/书写都自然；放大入口就在文本区 |
| B. 回车仍发送，只在全屏页换行 | 底部输入框无法直接换行，和「支持换行」的诉求冲突 |
| C. 底部输入框点开后就整屏 | 交互过重，失去快捷发送的一行胶囊形态 |

选定 A。发送动作没有消失，只是从回车移到发送按钮；全屏页复用同一份草稿和同一套控件状态，不新建发送逻辑。

## 结构

修改 `Feral/Features/Chat/ComposerTextEditor.swift`：

- 删除 `shouldChangeTextIn` 里把 `\n` 转成 `onSend()` 的逻辑。
- `returnKeyType` 改为 `.default`，`enablesReturnKeyAutomatically = false`。
- 新增 `maxLines: Int? = 6` 与 `fixedHeight: CGFloat? = nil`：
  - 默认仍按 6 行封顶，超出后内部滚动。
  - 传入 `fixedHeight`（全屏页）时占满给到的高度并始终可滚动。
- 新增 `avoidsTopTrailingControl`：为真时用 `textContainer.exclusionPaths` 在右上角让出一块，避免文字压在放大按钮下面。

修改 `Feral/Features/Chat/ChatComposer.swift`：

- 新增 `@State isExpandedEditorPresented`、`@State expandedFocused`。
- 展开卡片的 `editingField` 右上角覆盖放大按钮（SF Symbol `arrow.up.left.and.arrow.down.right`），标识 `composer.expand`。
- 新增 `.fullScreenCover` 全屏编辑页：
  - 顶部行：关闭圆按钮（标识 `composer.expand.close`）+ `Spacer` + 现有 `trailingControl` 逻辑。
  - 有附件时显示现有 `attachmentStrip`。
  - 文本区用 `GeometryReader` 把可用高度交给 `ComposerTextEditor(fixedHeight:)`，空文本时显示同一占位文案。
  - 关闭：`expandedFocused = false` 后 dismiss；发送：dismiss 后把底部输入框置为编辑态并聚焦。
- 把现有 `trailingControl` 抽成参数化的 `trailingControls(send:stop:delivery:)`，底部输入框与全屏页共用；全屏页的发送/插话/排队先 dismiss 再执行。

## 界面

```
底部输入框（展开）                     全屏编辑（cover）
┌──────────────────────────────┐      ┌──────────────────────────────┐
│ 哈哈哈哈哈哈……            ⤢  │      │ ✕                        ↑   │
│ 哈哈哈哈哈哈……               │      │ 哈哈哈哈哈哈哈哈…………      │
│ ＋               🎙          ↑ │      │ 哈哈哈哈哈哈哈哈…………      │
└──────────────────────────────┘      │                              │
                                      └──────────────────────────────┘
```

- `⤢` 位于文本区右上角，24–28pt 点击区，浅灰底，不抢发送按钮的视觉重量。
- 全屏页沿用聊天背景色，关闭和发送按钮为 36pt 圆形，与现有控件尺寸一致。
- 全屏页文本使用与底部输入框相同的字号、行高和占位色。

## 验证

- `make build` 通过。
- 新增/更新 `FeralUITests/ComposerUITests.swift`：
  - 输入 `第一行`，回车，再输入 `第二行`：输入框仍在、发送按钮仍在、没有发出消息。
  - 点放大按钮进入全屏页，关闭后草稿仍在；再次进入并点发送，消息发出且回到会话。
- 现有 `ConversationListUITests`、`ModelPickerUITests`、远程会话用例不回归。

## 已知限制

- 全屏页不做下滑关闭，只提供左上角关闭。
- 回车行为对所有使用共享输入组件的页面统一生效（含远程控制台）。
