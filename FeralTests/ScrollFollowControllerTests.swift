import Testing

@testable import Feral

@Suite("贴底跟随")
struct ScrollFollowControllerTests {
    @Test("默认跟随，内容增长时要求贴底")
    func startsFollowing() {
        let controller = ScrollFollowController()

        #expect(controller.isFollowing)
        #expect(controller.showsJumpToBottom == false)
    }

    @Test("上滑离底后不跟随，也不要求滚动")
    func detachesWhenScrolledAway() {
        var controller = ScrollFollowController()
        controller.update(distanceToBottom: 120)

        let scrolls = controller.contentGrew()
        #expect(!controller.isFollowing)
        #expect(!scrolls)
        #expect(controller.showsJumpToBottom)
    }

    @Test("回到底部阈值内重新跟随")
    func reattachesNearBottom() {
        var controller = ScrollFollowController()
        controller.update(distanceToBottom: 120)
        controller.update(distanceToBottom: 30)

        let scrolls = controller.contentGrew()
        #expect(controller.isFollowing)
        #expect(scrolls)
    }

    @Test("阈值边界算在底部")
    func thresholdIsInclusive() {
        var controller = ScrollFollowController()
        controller.update(distanceToBottom: ScrollFollowController.bottomThreshold)

        #expect(controller.isFollowing)
    }

    @Test("发送新消息强制回到跟随")
    func sendingForcesFollow() {
        var controller = ScrollFollowController()
        controller.update(distanceToBottom: 400)
        controller.userDidSend()

        let scrolls = controller.contentGrew()
        #expect(controller.isFollowing)
        #expect(scrolls)
    }

    @Test("切会话重置为跟随")
    func resetForConversation() {
        var controller = ScrollFollowController()
        controller.update(distanceToBottom: 400)
        controller.reset()

        #expect(controller.isFollowing)
    }
}
