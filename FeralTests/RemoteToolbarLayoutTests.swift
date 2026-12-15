import CoreGraphics
import Testing

@testable import Feral

@Suite("远程会话工具栏布局")
struct RemoteToolbarLayoutTests {
    @Test("模型药丸宽度随容器宽度增长")
    func growsWithContainer() {
        #expect(RemoteToolbarLayout.modelButtonMaxWidth(containerWidth: 375) == 140)
        #expect(RemoteToolbarLayout.modelButtonMaxWidth(containerWidth: 393) == 158)
        #expect(RemoteToolbarLayout.modelButtonMaxWidth(containerWidth: 402) == 167)
    }

    @Test("宽屏封顶，不再挤占右侧按钮的空间")
    func capsAtMaximum() {
        #expect(RemoteToolbarLayout.modelButtonMaxWidth(containerWidth: 1024) == 200)
    }

    @Test("极窄或还没量到宽度时保底可读")
    func keepsMinimumWidth() {
        #expect(RemoteToolbarLayout.modelButtonMaxWidth(containerWidth: 320) == 120)
        #expect(RemoteToolbarLayout.modelButtonMaxWidth(containerWidth: 0) == 140)
    }
}
