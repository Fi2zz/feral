import CoreGraphics

/// 聊天流是否跟着底部。
///
/// 只有用户的滚动意图能改变跟随状态；键盘、动态字号、横幅这些布局变化
/// 让可视区变矮时不能把跟随关掉，否则流式内容会突然停在半路。
/// 判定逻辑放在这里，和布局、滚动视图无关，便于单测。
struct ScrollFollowController: Equatable {
    /// 用户上滑超过这个距离，松手后不再跟随。
    static let detachThreshold: CGFloat = 24
    /// 用户回到底部这个距离内，松手后恢复跟随。
    static let reattachThreshold: CGFloat = 8

    private(set) var isFollowing = true
    /// 手指拖动或惯性滚动期间为 true；这期间绝不自动贴底。
    private(set) var isUserInteracting = false
    /// 手势开始时的 contentOffset.y，用来区分「用户上滑」和「内容变长」。
    private var interactionStartOffsetY: CGFloat = 0

    var showsJumpToBottom: Bool { !isFollowing }

    /// 手指按下 / 开始拖动。重复调用不会覆盖起始位置。
    mutating func beginUserInteraction(contentOffsetY: CGFloat) {
        guard !isUserInteracting else { return }
        isUserInteracting = true
        interactionStartOffsetY = contentOffsetY
    }

    /// 手指离开且惯性滚动结束。只有用户真的往上滑了才脱离；
    /// 如果只是内容变长把底推远，松手后继续跟随。
    mutating func endUserInteraction(
        distanceToBottom: CGFloat,
        contentOffsetY: CGFloat
    ) {
        guard isUserInteracting else { return }
        isUserInteracting = false

        let movedUp = interactionStartOffsetY - contentOffsetY
        if movedUp > Self.detachThreshold {
            isFollowing = false
        } else if distanceToBottom <= Self.reattachThreshold {
            isFollowing = true
        }
    }

    /// 内容增长时要不要滚到底。用户正在操作时一律不抢滚动。
    func shouldFollowContentGrowth() -> Bool {
        isFollowing && !isUserInteracting
    }

    /// 用户自己发了消息：先回到跟随；如果随后要钉住新消息，再调用 `detach()`。
    mutating func userDidSend() {
        isFollowing = true
        isUserInteracting = false
    }

    /// 进入「钉住某条消息」模式：不再自动贴底。
    mutating func detach() {
        isFollowing = false
    }

    /// 切会话 / 重载：新的一屏从底部开始。
    mutating func reset() {
        isFollowing = true
        isUserInteracting = false
    }
}
