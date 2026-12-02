import CoreGraphics

/// 聊天流是否跟着底部。
///
/// 只有用户的滚动意图能改变跟随状态；键盘、动态字号、横幅这些布局变化
/// 让可视区变矮时不能把跟随关掉，否则流式内容会突然停在半路。
/// 判定逻辑放在这里，和布局、滚动视图无关，便于单测。
struct ScrollFollowController: Equatable {
    /// 距底多少点以内算「还在底部」。
    static let bottomThreshold: CGFloat = 60

    enum Trigger: Equatable {
        /// 用户拖动或惯性滚动带来的位置变化。
        case userScroll
        /// 键盘、字号、状态条等布局变化带来的位置变化。
        case layoutChange
    }

    private(set) var isFollowing = true

    var showsJumpToBottom: Bool { !isFollowing }

    mutating func update(distanceToBottom: CGFloat, trigger: Trigger) {
        guard trigger == .userScroll else { return }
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
