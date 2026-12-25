@testable import FeralSharedUI
import Testing

@testable import Feral

@Suite("贴底跟随")
struct ScrollFollowControllerTests {
    @Test("默认跟随，内容增长时要求贴底")
    func startsFollowing() {
        let controller = ScrollFollowController()

        #expect(controller.isFollowing)
        #expect(controller.shouldFollowContentGrowth())
        #expect(controller.showsJumpToBottom == false)
    }

    @Test("用户按住时暂停自动跟随")
    func userInteractionPausesAutoFollow() {
        var controller = ScrollFollowController()
        controller.beginUserInteraction(contentOffsetY: 1_000)

        #expect(controller.isUserInteracting)
        #expect(controller.isFollowing)
        #expect(!controller.shouldFollowContentGrowth())
    }

    @Test("上滑超过阈值后松手脱离")
    func detachesAfterScrollingUp() {
        var controller = ScrollFollowController()
        controller.beginUserInteraction(contentOffsetY: 1_000)
        controller.endUserInteraction(
            distanceToBottom: 120,
            contentOffsetY: 900
        )

        #expect(!controller.isFollowing)
        #expect(controller.showsJumpToBottom)
        #expect(!controller.shouldFollowContentGrowth())
    }

    @Test("回到底部附近松手恢复跟随")
    func reattachesNearBottom() {
        var controller = ScrollFollowController()
        controller.beginUserInteraction(contentOffsetY: 1_000)
        controller.endUserInteraction(
            distanceToBottom: 120,
            contentOffsetY: 900
        )

        controller.beginUserInteraction(contentOffsetY: 900)
        controller.endUserInteraction(
            distanceToBottom: 4,
            contentOffsetY: 904
        )

        #expect(controller.isFollowing)
        #expect(controller.shouldFollowContentGrowth())
        #expect(!controller.showsJumpToBottom)
    }

    @Test("上滑一点点不脱离")
    func smallScrollKeepsFollowing() {
        var controller = ScrollFollowController()
        controller.beginUserInteraction(contentOffsetY: 1_000)
        controller.endUserInteraction(
            distanceToBottom: 10,
            contentOffsetY: 990
        )

        #expect(controller.isFollowing)
        #expect(controller.shouldFollowContentGrowth())
    }

    @Test("内容增长不把用户拽回底部")
    func contentGrowthDuringInteractionDoesNotFollow() {
        var controller = ScrollFollowController()
        controller.beginUserInteraction(contentOffsetY: 1_000)

        // 手指按住期间内容变长：位置没动，但离底变远。
        #expect(!controller.shouldFollowContentGrowth())

        controller.endUserInteraction(
            distanceToBottom: 300,
            contentOffsetY: 1_000
        )

        // 用户没有主动上滑，松手后仍保持跟随。
        #expect(controller.isFollowing)
    }

    @Test("已经脱离时，下滑但没到底仍保持脱离")
    func staysDetachedUntilNearBottom() {
        var controller = ScrollFollowController()
        controller.beginUserInteraction(contentOffsetY: 1_000)
        controller.endUserInteraction(
            distanceToBottom: 300,
            contentOffsetY: 700
        )

        controller.beginUserInteraction(contentOffsetY: 700)
        controller.endUserInteraction(
            distanceToBottom: 100,
            contentOffsetY: 800
        )

        #expect(!controller.isFollowing)
        #expect(!controller.shouldFollowContentGrowth())
    }

    @Test("发送新消息强制回到跟随")
    func sendingForcesFollow() {
        var controller = ScrollFollowController()
        controller.beginUserInteraction(contentOffsetY: 1_000)
        controller.endUserInteraction(
            distanceToBottom: 400,
            contentOffsetY: 600
        )

        controller.userDidSend()

        #expect(controller.isFollowing)
        #expect(!controller.isUserInteracting)
        #expect(controller.shouldFollowContentGrowth())
    }

    @Test("切会话重置为跟随")
    func resetForConversation() {
        var controller = ScrollFollowController()
        controller.beginUserInteraction(contentOffsetY: 1_000)
        controller.endUserInteraction(
            distanceToBottom: 400,
            contentOffsetY: 600
        )

        controller.reset()

        #expect(controller.isFollowing)
        #expect(!controller.isUserInteracting)
        #expect(controller.shouldFollowContentGrowth())
    }
}
