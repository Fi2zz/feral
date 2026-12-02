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

    @Test("用户上滑离底后不跟随，也不要求滚动")
    func detachesWhenScrolledAway() {
        var controller = ScrollFollowController()
        controller.update(distanceToBottom: 120, trigger: .userScroll)

        let scrolls = controller.contentGrew()
        #expect(!controller.isFollowing)
        #expect(!scrolls)
        #expect(controller.showsJumpToBottom)
    }

    @Test("回到底部阈值内重新跟随")
    func reattachesNearBottom() {
        var controller = ScrollFollowController()
        controller.update(distanceToBottom: 120, trigger: .userScroll)
        controller.update(distanceToBottom: 30, trigger: .userScroll)

        let scrolls = controller.contentGrew()
        #expect(controller.isFollowing)
        #expect(scrolls)
    }

    @Test("阈值边界算在底部")
    func thresholdIsInclusive() {
        var controller = ScrollFollowController()
        controller.update(
            distanceToBottom: ScrollFollowController.bottomThreshold,
            trigger: .userScroll
        )

        #expect(controller.isFollowing)
    }

    @Test("布局变化（键盘、字号）不改变跟随状态")
    func layoutChangesDoNotDetach() {
        var controller = ScrollFollowController()
        controller.update(distanceToBottom: 400, trigger: .layoutChange)

        let scrolls = controller.contentGrew()
        #expect(controller.isFollowing)
        #expect(scrolls)
    }

    @Test("已经脱离时，布局变化也不会重新跟随")
    func layoutChangesDoNotReattach() {
        var controller = ScrollFollowController()
        controller.update(distanceToBottom: 400, trigger: .userScroll)
        controller.update(distanceToBottom: 0, trigger: .layoutChange)

        #expect(!controller.isFollowing)
    }

    @Test("发送新消息强制回到跟随")
    func sendingForcesFollow() {
        var controller = ScrollFollowController()
        controller.update(distanceToBottom: 400, trigger: .userScroll)
        controller.userDidSend()

        let scrolls = controller.contentGrew()
        #expect(controller.isFollowing)
        #expect(scrolls)
    }

    @Test("切会话重置为跟随")
    func resetForConversation() {
        var controller = ScrollFollowController()
        controller.update(distanceToBottom: 400, trigger: .userScroll)
        controller.reset()

        #expect(controller.isFollowing)
    }
}
