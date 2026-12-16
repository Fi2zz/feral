import Observation

/// 编辑器全屏时宿主 toast 被盖住，失败提示需要同时显示在编辑器内部。
@Observable
final class ImageEditorNotice {
    private(set) var message: String?
    private let forward: (String) -> Void

    init(onError: @escaping (String) -> Void = { _ in }) {
        forward = onError
    }

    func show(_ message: String) {
        self.message = message
        forward(message)
    }

    func dismiss() {
        message = nil
    }
}
