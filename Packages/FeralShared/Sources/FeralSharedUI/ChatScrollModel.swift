import ConversationKit
import CoreGraphics

/// 聊天滚动面的状态。贴底跟随由 `ScrollFollowController` 负责，
/// 「发送后把新消息钉在顶部」由 fork 进来的 `ConversationScrollPin` 负责。
public struct ChatScrollModel: Equatable {
    private var controller = ScrollFollowController()
    private var pin = ConversationScrollPin()

    public init() {}

    /// 每次「发送后强制跟随」自增。滚动面监听它，保证消息追加的同一轮就贴底，
    /// 不依赖父视图与子视图 onChange 的先后顺序。
    private(set) var followGeneration = 0

    public var isFollowing: Bool { controller.isFollowing }
    public var isUserInteracting: Bool { controller.isUserInteracting }
    public var pinnedID: AnyHashable? { pin.pinnedID }
    public var showsJumpToBottom: Bool { controller.showsJumpToBottom || pin.isPinned }

    public mutating func beginUserInteraction(contentOffsetY: CGFloat) {
        // ConversationKit 的 Push and Pin：用户一拖就解除钉住。
        pin.unpin()
        controller.beginUserInteraction(contentOffsetY: contentOffsetY)
    }

    public mutating func endUserInteraction(
        distanceToBottom: CGFloat,
        contentOffsetY: CGFloat
    ) {
        controller.endUserInteraction(
            distanceToBottom: distanceToBottom,
            contentOffsetY: contentOffsetY
        )
    }

    public func shouldFollowContentGrowth() -> Bool {
        controller.shouldFollowContentGrowth()
    }

    public mutating func pinToTop(_ id: AnyHashable) {
        pin.pin(to: id)
        controller.detach()
    }

    public mutating func unpin() {
        pin.unpin()
    }

    public mutating func userDidSend() {
        controller.userDidSend()
        followGeneration += 1
    }

    public mutating func reset() {
        pin.reset()
        controller.reset()
    }
}
