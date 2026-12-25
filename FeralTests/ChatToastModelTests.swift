@testable import FeralSharedCore
import Testing

@testable import Feral

@Suite("聊天 toast")
struct ChatToastModelTests {
    @Test("show 设置文案并弹出")
    func showPresents() {
        let toast = ChatToastModel()
        toast.show("连接失败")

        #expect(toast.message == "连接失败")
        #expect(toast.isPresenting)
    }

    @Test("dismiss 只收起，保留文案给退出动画")
    func dismissKeepsMessage() {
        let toast = ChatToastModel()
        toast.show("连接失败")
        toast.dismiss()

        #expect(!toast.isPresenting)
        #expect(toast.message == "连接失败")
    }
}
