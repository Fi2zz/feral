import Mantis
import PhotosUI
import SwiftUI
import UIKit

enum ImageAttachmentEditTarget: Equatable {
    case newPhoto
    case existing(UUID)
}

struct ImageAttachmentEditorLaunch: Identifiable {
    enum Mode {
        case photos([PhotosPickerItem])
        case existing(id: UUID, image: UIImage)
    }

    let id = UUID()
    let mode: Mode
}

/// 全屏逐张编辑：相册选中的图片按队列加载并交给 Mantis；
/// 已有附件直接编辑当前图。完成前不写入 `attachments`。
struct ImageAttachmentEditorFlowView: View {
    let launch: ImageAttachmentEditorLaunch
    let onAppend: (PendingAttachment) -> Void
    let onReplace: (UUID, PendingAttachment) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var queue: ImageEditorQueue<PhotosPickerItem>
    @State private var current: EditorItem?
    @State private var isLoading = false
    @State private var notice: ImageEditorNotice

    private struct EditorItem: Identifiable {
        let id = UUID()
        let image: UIImage
        let target: ImageAttachmentEditTarget
    }

    init(
        launch: ImageAttachmentEditorLaunch,
        onAppend: @escaping (PendingAttachment) -> Void,
        onReplace: @escaping (UUID, PendingAttachment) -> Void,
        onError: @escaping (String) -> Void
    ) {
        self.launch = launch
        self.onAppend = onAppend
        self.onReplace = onReplace
        _notice = State(initialValue: ImageEditorNotice(onError: onError))
        switch launch.mode {
        case .photos(let items):
            _queue = State(initialValue: ImageEditorQueue(items))
            _current = State(initialValue: nil)
        case .existing(let id, let image):
            _queue = State(initialValue: ImageEditorQueue([]))
            _current = State(initialValue: EditorItem(image: image, target: .existing(id)))
        }
    }

    var body: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()

            if let current {
                ImageCropper(image: current.image)
                    .configure {
                        $0.cropMode = .async
                        $0.enableUndoRedo = true
                    }
                    .onCrop { finish($0.croppedImage) }
                    .onCancel { skipCurrent() }
                    .onCropFailed { _ in
                        notice.show("图片裁剪失败。")
                        skipCurrent()
                    }
                    .id(current.id)
                    .ignoresSafeArea()
            } else if isLoading {
                ProgressView("正在载入照片…")
                    .tint(.white)
                    .foregroundStyle(.white)
            } else {
                ProgressView()
                    .tint(.white)
            }
        }
        .overlay(alignment: .top) {
            if let message = notice.message {
                Text(message)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(.red.opacity(0.92), in: .capsule)
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .accessibilityIdentifier("imageEditor.error")
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.2), value: notice.message)
        .task(id: current?.id) {
            await loadCurrentPhotoIfNeeded()
        }
        .task(id: notice.message) {
            guard notice.message != nil else { return }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            notice.dismiss()
        }
    }

    @MainActor
    private func loadCurrentPhotoIfNeeded() async {
        guard current == nil, !isLoading else { return }
        while let item = queue.current {
            isLoading = true
            let data = try? await item.loadTransferable(type: Data.self)
            if Task.isCancelled {
                isLoading = false
                return
            }
            if let data, let image = UIImage(data: data) {
                isLoading = false
                current = EditorItem(image: image, target: .newPhoto)
                return
            }
            isLoading = false
            notice.show(ImageLoader.LoadError.invalidImage.localizedDescription)
            queue.advance()
        }
        dismiss()
    }

    @MainActor
    private func finish(_ cropped: UIImage) {
        guard let item = current else { return }
        current = nil
        do {
            let attachment = try ImageLoader.load(image: cropped)
            switch item.target {
            case .newPhoto:
                onAppend(attachment)
            case .existing(let id):
                onReplace(id, attachment)
            }
        } catch {
            notice.show(error.localizedDescription)
        }
        advanceOrDismiss()
    }

    @MainActor
    private func skipCurrent() {
        guard current != nil else { return }
        current = nil
        advanceOrDismiss()
    }

    @MainActor
    private func advanceOrDismiss() {
        if queue.advance() == nil {
            dismiss()
        }
    }
}
