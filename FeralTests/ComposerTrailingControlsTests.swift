import Testing

@testable import Feral

@Suite("输入框右侧控件")
struct ComposerTrailingControlsTests {
    @Test("空闲时只有普通发送，不出现插话/排队")
    func idleShowsPlainSend() {
        let controls = ComposerTrailingControls.resolve(
            isSending: false, canSend: true, hasDeliveryChoice: true
        )

        #expect(controls.showsSend)
        #expect(!controls.showsDeliveryMenu)
        #expect(!controls.showsStop)
    }

    @Test("working 且有内容时出现插话/排队，并保留停止")
    func workingShowsDeliveryAndStop() {
        let controls = ComposerTrailingControls.resolve(
            isSending: true, canSend: true, hasDeliveryChoice: true
        )

        #expect(controls.showsStop)
        #expect(controls.showsDeliveryMenu)
        #expect(!controls.showsSend)
    }

    @Test("working 且没有内容时只显示停止")
    func workingWithoutTextShowsStopOnly() {
        let controls = ComposerTrailingControls.resolve(
            isSending: true, canSend: false, hasDeliveryChoice: true
        )

        #expect(controls.showsStop)
        #expect(!controls.showsDeliveryMenu)
        #expect(!controls.showsSend)
    }

    @Test("没有投递选项时 working 只显示停止")
    func workingWithoutDeliveryChoiceShowsStopOnly() {
        let controls = ComposerTrailingControls.resolve(
            isSending: true, canSend: true, hasDeliveryChoice: false
        )

        #expect(controls.showsStop)
        #expect(!controls.showsDeliveryMenu)
        #expect(!controls.showsSend)
    }

    @Test("空闲且没有内容时不显示发送")
    func idleEmptyShowsNoSend() {
        let controls = ComposerTrailingControls.resolve(
            isSending: false, canSend: false, hasDeliveryChoice: true
        )

        #expect(!controls.showsSend)
        #expect(!controls.showsDeliveryMenu)
        #expect(!controls.showsStop)
    }
}
