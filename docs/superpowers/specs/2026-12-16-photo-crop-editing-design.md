# 照片选择后的裁剪与旋转编辑设计

- 日期：2026-12-16
- 状态：已确认
- 范围：本地聊天与远程会话共用的照片附件入口、输入条图片缩略图、图片编辑库接入

## 意图与目标

用户从相册选择照片后，不再只能直接发送整张原图，而是可以先裁剪、旋转、校正和调整比例，再作为附件发送；已经添加到输入条的图片也可以点按缩略图重新进入编辑。本地聊天（`ChatComposerHost`）与远程会话（`RemoteSessionView`）行为一致。

- 新增 SPM 依赖 `Mantis-spm` 3.1.1（产品 `Mantis`），裁剪、旋转、倾斜校正、翻转、撤销/重置的交互界面由 Mantis 提供，不自写裁剪手势和遮罩。
- 从相册选完 1～4 张后，逐张进入全屏编辑器；点「完成」才压缩并加入输入条。恰空白处取消当前图片，继续处理下一张；全部处理完回到输入条。
- 编辑页使用 Mantis 自带工具栏和简体中文文案，支持自由裁剪、固定比例、90° 旋转、倾斜校正、翻转和撤销/重置。
- 点输入条里的图片缩略图进入同一个编辑器；完成后替换原附件并保留附件 id 和在列表中的顺序，取消则不变。文本附件不可编辑。
- 粘贴的图片不自动弹出编辑页，但同样可以点缩略图编辑。
- 输出仍走 `ImageLoader` 的统一压缩链路：长边不超过 2048、JPEG 0.8。
- 相册选择仍受最多 4 张图片限制，只处理剩余名额内的前 N 张。

## 非目标

- 不新增滤镜、涂鸦、文字、马赛克、贴纸等标注能力。
- 不新增相机入口或相机权限。
- 不支持重新编辑已发送消息里的历史图片。
- 不改文本附件、远程文件上传、图片消息传输协议或附件存储格式。

## 约束

- 项目最低 iOS 26，使用 SwiftUI、XcodeGen 和 Swift Package Manager；依赖写入 `project.yml` 并重新生成 `Feral.xcodeproj`。
- `PhotosPickerItem` 读取是异步的，原图可能很大：一次只加载一张进入编辑器，完成并压缩后再加载下一张，避免同时把 4 张原图解码进内存。
- 编辑器较大图片时使用 Mantis 的异步裁剪模式，避免点「完成」时卡住主线程。
- 图片加载失败、压缩失败要继续处理队列里的下一张，并通过现有 `onError` 提示，不能卡在编辑流程里。
- 编辑已有附件时，如果该附件在编辑期间已被移除（例如页面重置），完成后不能把它重新加回来。
- 取消/完成回调只触发一次；连续选择、重新编辑和退出全屏都要正确结束当前编辑会话。

## 方案

| 方案 | 取舍 |
|---|---|
| A. Mantis（`Mantis-spm` 3.1.1，选定） | 纯 Swift、SPM、SwiftUI `ImageCropper`；自带中文工具栏，覆盖裁剪/比例/旋转/倾斜校正/翻转/撤销重置；只增加一个轻量依赖 |
| B. TOCropViewController 3.3.0 | 老牌、已适配 iOS 26 Liquid Glass，但为 Objective-C/UIKit，需要自行桥接 SwiftUI，且不支持倾斜校正和翻转 |
| C. 系统 `UIImagePickerController(allowsEditing: true)` | 仅单选、固定方形裁剪，不支持多选/自由裁剪/旋转，不满足需求 |

## 设计

### 编辑流程

- `PhotoAttachmentPicker` 作为统一入口，在现有相册选择逻辑旁管理一个全屏编辑会话。
- 新选照片：取剩余名额内的 `PhotosPickerItem`，逐个异步读取成 `UIImage` 后交给 Mantis 编辑；完成后用 `ImageLoader.load(image:)` 生成附件追加到 `attachments`；取消则跳过；接着读取下一张，直到队列为空后关闭编辑器。加载失败提示后继续下一张。
- 已有附件：由输入条图片缩略图触发，用当前附件解码出的 `UIImage` 进入同一编辑器；完成时用新压缩结果替换同 id 的图片附件，取消则保留原附件。
- 编辑器使用同一个全屏队列视图：当前图片变化时用 `.id` 重建 Mantis `ImageCropper`，保证新图片从干净状态开始编辑；`onCrop` / `onCancel` 只推进队列一次。
- 粘贴图片：不进入自动编辑队列；用户点缩略图时走已有附件编辑路径。

### 共享接口

- `PhotoAttachmentPicker` 增加 `editingAttachmentID: Binding<UUID?>`，监听非空值并启动已有附件编辑；`ChatComposer` 增加 `onEditAttachment: (UUID) -> Void`，图片缩略图作为按钮触发它，删除按钮保持独立可点。
- `ChatComposerHost` 与 `RemoteSessionView` 各持有一个 `editingAttachmentID` 状态并接到同一个 `photoAttachmentPicker`，两个场景共享全部编辑逻辑。
- `PendingAttachment` 增加保留 id 替换图片数据的辅助方法，替换逻辑可单测且不改持久化模型。

## 改动文件

- `project.yml`：新增 `Mantis-spm` 3.1.1 依赖与 `Mantis` 产品。
- `Feral/Core/Attachments/ImageAttachmentEditorView.swift`（新）：全屏逐张编辑队列、Mantis `ImageCropper` 包装、加载/完成/取消推进。
- `Feral/Core/Attachments/PhotoAttachmentPicker.swift`：选图后进入编辑队列、监听已有附件编辑请求、生成编辑会话。
- `Feral/Core/Attachments/PendingAttachment.swift` / `ImageLoader.swift`：按需要补齐图片替换和压缩辅助接口。
- `Feral/Core/Composer/ChatComposer.swift`：图片缩略图点按编辑回调。
- `Feral/Core/Composer/ChatComposerHost.swift`、`Feral/Features/Remote/RemoteSessionView.swift`：接线 `editingAttachmentID` 与 `onEditAttachment`。
- `FeralTests/AttachmentTests.swift` 或新的附件编辑逻辑测试文件：覆盖替换保留 id/顺序、文本附件不可编辑、缺失附件不复活、队列推进/取消/失败跳过等纯逻辑。

## 测试

- 单元：已有图片附件替换后 id 和顺序不变；文本附件替换为 no-op；已移除附件不重新出现；编辑队列在完成、取消、加载失败时都只推进一次并最终结束。
- 编译：`Mantis-spm` 解析成功，`make generate` 后模拟器构建通过。
- 回归：现有 `AttachmentTests` 等附件相关测试通过。
- 手工/模拟器验证：相册多选逐张编辑、取消当前继续下一张、完成返回输入条、点缩略图重新编辑、取消不改原图、粘贴图片可点按编辑；本地聊天与远程会话两个入口一致。
