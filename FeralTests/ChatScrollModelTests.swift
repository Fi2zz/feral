import CoreGraphics
import Testing

@testable import Feral

@Suite("聊天滚动模型")
struct ChatScrollModelTests {
    @Test("默认跟随")
    func startsFollowing() {
        let model = ChatScrollModel()

        #expect(model.isFollowing)
        #expect(!model.showsJumpToBottom)
    }

    @Test("用户滚动离底后脱离，内容增长不再要求滚动")
    func detachesOnUserScroll() {
        var model = ChatScrollModel()
        model.update(distanceToBottom: 200, fromUser: true)

        let scrolls = model.contentGrew()
        #expect(!model.isFollowing)
        #expect(!scrolls)
        #expect(model.showsJumpToBottom)
    }

    @Test("布局变化不改变跟随状态")
    func layoutChangeKeepsFollowing() {
        var model = ChatScrollModel()
        model.update(distanceToBottom: 400, fromUser: false)

        let scrolls = model.contentGrew()
        #expect(model.isFollowing)
        #expect(scrolls)
    }

    @Test("发送消息强制回到跟随")
    func userDidSendRefollows() {
        var model = ChatScrollModel()
        model.update(distanceToBottom: 400, fromUser: true)
        model.userDidSend()

        let scrolls = model.contentGrew()
        #expect(scrolls)
        #expect(!model.showsJumpToBottom)
    }

    @Test("切会话重置跟随")
    func resetRefollows() {
        var model = ChatScrollModel()
        model.update(distanceToBottom: 400, fromUser: true)
        model.reset()

        #expect(model.isFollowing)
    }

    @Test("发送后产生一次强制跟随请求")
    func userDidSendBumpsGeneration() {
        var model = ChatScrollModel()
        let before = model.followGeneration
        model.userDidSend()

        #expect(model.followGeneration == before + 1)
    }
}
