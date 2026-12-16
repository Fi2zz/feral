import PhotosUI
import SwiftUI
import UIKit

/// 相册选图 + 粘贴图片的统一入口：数量上限、压缩与错误文案只维护一份。
/// 本地聊天与远程会话的输入条共用。
struct PhotoAttachmentPicker: ViewModifier {
    @Binding var isPresented: Bool
    @Binding var attachments: [PendingAttachment]
    @Binding var editingAttachmentID: UUID?
    let onError: (String) -> Void

    @State private var selection: [PhotosPickerItem] = []
    @State private var editorLaunch: ImageAttachmentEditorLaunch?

    func body(content: Content) -> some View {
        content
            .photosPicker(
                isPresented: $isPresented,
                selection: $selection,
                maxSelectionCount: ImageLoader.maxImages,
                matching: .images
            )
            .onChange(of: selection) { _, items in
                guard !items.isEmpty else { return }
                let remaining = ImageLoader.remainingSlots(existingImageCount: attachments.imageCount)
                let picked = Array(items.prefix(remaining))
                selection = []
                guard !picked.isEmpty else {
                    onError("最多只能带 \(ImageLoader.maxImages) 张图片。")
                    return
                }
                editorLaunch = ImageAttachmentEditorLaunch(mode: .photos(picked))
            }
            .onChange(of: editingAttachmentID) { _, id in
                guard let id else { return }
                editingAttachmentID = nil
                guard editorLaunch == nil,
                      let image = attachments.first(where: { $0.id == id })?.image
                else { return }
                editorLaunch = ImageAttachmentEditorLaunch(mode: .existing(id: id, image: image))
            }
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
    }
}

extension View {
    /// 挂上相册选择器；选中的图片按 `ImageLoader` 的压缩链路追加到 `attachments`。
    func photoAttachmentPicker(
        isPresented: Binding<Bool>,
        attachments: Binding<[PendingAttachment]>,
        editingAttachmentID: Binding<UUID?>,
        onError: @escaping (String) -> Void
    ) -> some View {
        modifier(PhotoAttachmentPicker(
            isPresented: isPresented,
            attachments: attachments,
            editingAttachmentID: editingAttachmentID,
            onError: onError
        ))
    }
}

extension Array where Element == PendingAttachment {
    var imageCount: Int {
        filter(\.isImage).count
    }

    /// 粘贴板里的图片；和相册选择共用数量上限与压缩链路。
    mutating func appendPastedImages(
        _ images: [UIImage],
        onError: (String) -> Void
    ) {
        let remaining = ImageLoader.remainingSlots(existingImageCount: imageCount)
        guard remaining > 0 else {
            onError("最多只能带 \(ImageLoader.maxImages) 张图片。")
            return
        }
        for image in images.prefix(remaining) {
            do {
                append(try ImageLoader.load(image: image))
            } catch {
                onError(error.localizedDescription)
            }
        }
    }
}
