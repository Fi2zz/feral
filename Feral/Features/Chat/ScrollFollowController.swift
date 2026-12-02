import CoreGraphics

/// 聊天流是否跟着底部。
///
/// 只有用户停在底部附近时才跟随；一旦上滑离开就脱离，不让流式内容把人拽回去。
/// 判定逻辑放在这里，和布局、滚动视图无关，便于单测。
struct ScrollFollowController: Equatable {
    /// 距底多少点以内算「还在底部」。
    static let bottomThreshold: CGFloat = 60

    private(set) var isFollowing = true

    var showsJumpToBottom: Bool { !isFollowing }

    mutating func update(distanceToBottom: CGFloat) {
        let next = distanceToBottom <= Self.bottomThreshold
        guard next != isFollowing else { return }
        isFollowing = next
    }

    /// 内容增长时要不要滚到底。
    mutating func contentGrew() -> Bool {
        isFollowing
    }

    /// 用户自己发了消息：无论如何回到跟随。
    mutating func userDidSend() {
        isFollowing = true
    }

    /// 切会话 / 重载：新的一屏从底部开始。
    mutating func reset() {
        isFollowing = true
    }
}
