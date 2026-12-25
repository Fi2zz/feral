@testable import FeralSharedVoice
import Foundation
import Testing

@testable import Feral

@Suite("录音屏幕常亮", .serialized)
@MainActor
struct ScreenAwakeControllerTests {
    private final class FlagBox {
        var value = false
        var writes: [Bool] = []
    }

    @Test("多个 token 全部释放后才恢复，后台立即释放")
    func referenceCountAndForeground() {
        let box = FlagBox()
        let controller = ScreenAwakeController(
            idleTimerDisabled: { box.value },
            setIdleTimerDisabled: { box.value = $0; box.writes.append($0) }
        )
        let first = UUID()
        let second = UUID()
        controller.hold(first)
        controller.hold(second)
        #expect(box.value)
        controller.release(first)
        #expect(box.value)
        controller.setForegroundActive(false)
        #expect(!box.value)
        controller.release(second)
        controller.setForegroundActive(true)
        #expect(!box.value)
        #expect(box.writes == [true, false])
    }

    @Test("不覆盖外部已经开启的常亮 flag")
    func preservesExternalFlag() {
        let box = FlagBox()
        box.value = true
        let controller = ScreenAwakeController(
            idleTimerDisabled: { box.value },
            setIdleTimerDisabled: { box.value = $0 }
        )
        let token = UUID()
        controller.hold(token)
        controller.release(token)
        #expect(box.value)
        #expect(!controller.ownsTimerFlag)
    }
}
