import Observation

/// 页面级 toast 的共享状态。页面持有它，body 层级的错误回调也能直接调用。
@Observable
public final class ChatToastModel {
    public var message: String?
    public var isPresenting = false

    public init() {}

    public func show(_ message: String) {
        self.message = message
        isPresenting = true
    }

    public func dismiss() {
        isPresenting = false
    }
}
