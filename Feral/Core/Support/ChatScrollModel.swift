import CoreGraphics

/// 聊天滚动面的状态。判定仍由 `ScrollFollowController` 负责。
struct ChatScrollModel: Equatable {
    private var controller = ScrollFollowController()

    /// 每次「发送后强制跟随」自增。滚动面监听它，保证消息追加的同一轮就贴底，
    /// 不依赖父视图与子视图 onChange 的先后顺序。
    private(set) var followGeneration = 0

    var isFollowing: Bool { controller.isFollowing }
    var showsJumpToBottom: Bool { controller.showsJumpToBottom }

    mutating func update(distanceToBottom: CGFloat, fromUser: Bool) {
        controller.update(
            distanceToBottom: distanceToBottom,
            trigger: fromUser ? .userScroll : .layoutChange
        )
    }

    mutating func contentGrew() -> Bool { controller.contentGrew() }

    mutating func userDidSend() {
        controller.userDidSend()
        followGeneration += 1
    }

    mutating func reset() { controller.reset() }
}
