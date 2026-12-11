import Observation

/// 页面级 toast 的共享状态。页面持有它，body 层级的错误回调也能直接调用。
@Observable
final class ChatToastModel {
    var message: String?
    var isPresenting = false

    func show(_ message: String) {
        self.message = message
        isPresenting = true
    }

    func dismiss() {
        isPresenting = false
    }
}
