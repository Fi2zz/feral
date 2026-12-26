import CoreGraphics
import Testing

@testable import Feral

@Suite("远程会话工具栏布局")
struct RemoteToolbarLayoutTests {
    @Test("模型药丸宽度随屏幕宽度增长，尽量占满剩余空间")
    func growsWithScreen() {
        #expect(RemoteToolbarLayout.modelButtonMaxWidth(screenWidth: 375) == 157)
        #expect(RemoteToolbarLayout.modelButtonMaxWidth(screenWidth: 393) == 175)
        #expect(RemoteToolbarLayout.modelButtonMaxWidth(screenWidth: 402) == 184)
    }

    @Test("宽屏封顶，不再挤占右侧按钮的空间")
    func capsAtMaximum() {
        #expect(RemoteToolbarLayout.modelButtonMaxWidth(screenWidth: 1024) == 200)
    }

    @Test("极窄或宽度异常时保底可读")
    func keepsMinimumWidth() {
        #expect(RemoteToolbarLayout.modelButtonMaxWidth(screenWidth: 300) == 100)
        #expect(RemoteToolbarLayout.modelButtonMaxWidth(screenWidth: 320) == 102)
        #expect(RemoteToolbarLayout.modelButtonMaxWidth(screenWidth: 0) == 157)
    }
}
