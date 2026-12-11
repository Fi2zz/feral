import ConversationKit
import CoreGraphics

/// 聊天滚动面的状态。贴底跟随由 `ScrollFollowController` 负责，
/// 「发送后把新消息钉在顶部」由 fork 进来的 `ConversationScrollPin` 负责。
struct ChatScrollModel: Equatable {
    private var controller = ScrollFollowController()
    private var pin = ConversationScrollPin()

    /// 每次「发送后强制跟随」自增。滚动面监听它，保证消息追加的同一轮就贴底，
    /// 不依赖父视图与子视图 onChange 的先后顺序。
    private(set) var followGeneration = 0

    var isFollowing: Bool { controller.isFollowing }
    var isUserInteracting: Bool { controller.isUserInteracting }
    var pinnedID: AnyHashable? { pin.pinnedID }
    var showsJumpToBottom: Bool { controller.showsJumpToBottom || pin.isPinned }

    mutating func beginUserInteraction(contentOffsetY: CGFloat) {
        // ConversationKit 的 Push and Pin：用户一拖就解除钉住。
        pin.unpin()
        controller.beginUserInteraction(contentOffsetY: contentOffsetY)
    }

    mutating func endUserInteraction(
        distanceToBottom: CGFloat,
        contentOffsetY: CGFloat
    ) {
        controller.endUserInteraction(
            distanceToBottom: distanceToBottom,
            contentOffsetY: contentOffsetY
        )
    }

    func shouldFollowContentGrowth() -> Bool {
        controller.shouldFollowContentGrowth()
    }

    mutating func pinToTop(_ id: AnyHashable) {
        pin.pin(to: id)
        controller.detach()
    }

    mutating func unpin() {
        pin.unpin()
    }

    mutating func userDidSend() {
        controller.userDidSend()
        followGeneration += 1
    }

    mutating func reset() {
        pin.reset()
        controller.reset()
    }
}
