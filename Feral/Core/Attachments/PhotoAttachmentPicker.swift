import PhotosUI
import SwiftUI
import UIKit

/// 相册选图 + 粘贴图片的统一入口：数量上限、压缩与错误文案只维护一份。
/// 本地聊天与远程会话的输入条共用。
struct PhotoAttachmentPicker: ViewModifier {
    @Binding var isPresented: Bool
    @Binding var attachments: [PendingAttachment]
    let onError: (String) -> Void

    @State private var selection: [PhotosPickerItem] = []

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
                let remaining = max(0, ImageLoader.maxImages - attachments.imageCount)
                let picked = Array(items.prefix(remaining))
                selection = []
                _Concurrency.Task { await addImages(picked) }
            }
    }

    @MainActor
    private func addImages(_ items: [PhotosPickerItem]) async {
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
            do {
                attachments.append(try ImageLoader.load(data: data))
            } catch {
                onError(error.localizedDescription)
            }
        }
    }
}

extension View {
    /// 挂上相册选择器；选中的图片按 `ImageLoader` 的压缩链路追加到 `attachments`。
    func photoAttachmentPicker(
        isPresented: Binding<Bool>,
        attachments: Binding<[PendingAttachment]>,
        onError: @escaping (String) -> Void
    ) -> some View {
        modifier(PhotoAttachmentPicker(
            isPresented: isPresented,
            attachments: attachments,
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
        let remaining = Swift.max(0, ImageLoader.maxImages - imageCount)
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
