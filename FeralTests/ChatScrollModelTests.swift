@testable import FeralSharedUI
import CoreGraphics
import Foundation
import Testing

@testable import Feral

@Suite("聊天滚动模型")
struct ChatScrollModelTests {
    @Test("默认跟随")
    func startsFollowing() {
        let model = ChatScrollModel()

        #expect(model.isFollowing)
        #expect(model.shouldFollowContentGrowth())
        #expect(!model.showsJumpToBottom)
    }

    @Test("用户按住时暂停自动跟随")
    func userInteractionPausesAutoFollow() {
        var model = ChatScrollModel()
        model.beginUserInteraction(contentOffsetY: 1_000)

        #expect(model.isUserInteracting)
        #expect(!model.shouldFollowContentGrowth())
    }

    @Test("上滑离底后脱离，内容增长不再要求滚动")
    func detachesOnUserScroll() {
        var model = ChatScrollModel()
        model.beginUserInteraction(contentOffsetY: 1_000)
        model.endUserInteraction(distanceToBottom: 200, contentOffsetY: 800)

        #expect(!model.isFollowing)
        #expect(!model.shouldFollowContentGrowth())
        #expect(model.showsJumpToBottom)
    }

    @Test("回到底部附近松手恢复跟随")
    func reattachesNearBottom() {
        var model = ChatScrollModel()
        model.beginUserInteraction(contentOffsetY: 1_000)
        model.endUserInteraction(distanceToBottom: 200, contentOffsetY: 800)
        model.beginUserInteraction(contentOffsetY: 800)
        model.endUserInteraction(distanceToBottom: 4, contentOffsetY: 804)

        #expect(model.isFollowing)
        #expect(model.shouldFollowContentGrowth())
    }

    @Test("发送消息强制回到跟随")
    func userDidSendRefollows() {
        var model = ChatScrollModel()
        model.beginUserInteraction(contentOffsetY: 1_000)
        model.endUserInteraction(distanceToBottom: 400, contentOffsetY: 600)
        model.userDidSend()

        #expect(model.isFollowing)
        #expect(!model.isUserInteracting)
        #expect(!model.showsJumpToBottom)
    }

    @Test("切会话重置跟随")
    func resetRefollows() {
        var model = ChatScrollModel()
        model.beginUserInteraction(contentOffsetY: 1_000)
        model.endUserInteraction(distanceToBottom: 400, contentOffsetY: 600)
        model.reset()

        #expect(model.isFollowing)
        #expect(!model.isUserInteracting)
    }

    @Test("发送后产生一次强制跟随请求")
    func userDidSendBumpsGeneration() {
        var model = ChatScrollModel()
        let before = model.followGeneration
        model.userDidSend()

        #expect(model.followGeneration == before + 1)
    }

    @Test("可以把新消息钉在顶部，并停止贴底")
    func pinsMessageToTop() {
        var model = ChatScrollModel()
        let id = UUID()
        model.pinToTop(id)

        #expect(model.pinnedID == AnyHashable(id))
        #expect(!model.isFollowing)
        #expect(!model.shouldFollowContentGrowth())
    }

    @Test("用户一碰就解除钉住")
    func userInteractionUnpins() {
        var model = ChatScrollModel()
        model.pinToTop(UUID())
        model.beginUserInteraction(contentOffsetY: 1_000)

        #expect(model.pinnedID == nil)
    }

    @Test("切会话清除钉住")
    func resetClearsPin() {
        var model = ChatScrollModel()
        model.pinToTop(UUID())
        model.reset()

        #expect(model.pinnedID == nil)
    }
}
