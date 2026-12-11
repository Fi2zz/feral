import Testing

@testable import Feral

@Suite("远程连接时机")
struct RemoteConnectionPolicyTests {
    @Test("Chat 模式不连接")
    func chatNeverConnects() {
        #expect(!RemoteConnectionPolicy.isVisible(mode: .chat, sceneActive: true))
        #expect(!RemoteConnectionPolicy.isVisible(mode: .chat, sceneActive: false))
    }

    @Test("Computer 模式且前台才连接")
    func computerForegroundConnects() {
        #expect(RemoteConnectionPolicy.isVisible(mode: .computer, sceneActive: true))
    }

    @Test("Computer 模式进后台挂起")
    func computerBackgroundSuspends() {
        #expect(!RemoteConnectionPolicy.isVisible(mode: .computer, sceneActive: false))
    }
}
