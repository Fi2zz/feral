import Foundation

/// 判断一次流式失败该不该当成「被中断」。
///
/// 锁屏或退到后台时系统会掐断请求，这不是模型或网络配置坏了：
/// 保留已经收到的内容，不要弹一条吓人的网络错误。
enum ChatInterruption {
    static func shouldKeepPartial(
        error: any Error,
        taskCancelled: Bool,
        interruptedForBackground: Bool
    ) -> Bool {
        if taskCancelled || interruptedForBackground { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        return false
    }

    /// 回到前台、没有在跑、且有一轮被后台中断的对话时，自动重发。
    static func shouldResume(
        isActive: Bool,
        isSending: Bool,
        hasPendingTurn: Bool
    ) -> Bool {
        isActive && !isSending && hasPendingTurn
    }
}
