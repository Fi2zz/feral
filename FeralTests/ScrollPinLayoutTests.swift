@testable import FeralSharedUI
import CoreGraphics
import Testing

@testable import Feral

@Suite("置顶消息滚动范围")
struct ScrollPinLayoutTests {
    @Test("还没量到置顶行时不能钉到顶部")
    func waitsForMeasurement() {
        let layout = ScrollPinLayout(contentHeight: 900, containerHeight: 600)

        #expect(!layout.canScrollToTop())
    }

    @Test("置顶行下面不够一屏时不能钉到顶部")
    func needsOneScreenBelow() {
        // 长会话里刚发出的消息靠近底部：下面只有 200pt，直接滚到顶部会越界回弹。
        let layout = ScrollPinLayout(
            contentHeight: 1_200,
            containerHeight: 600,
            pinnedRowContentMinY: 1_000
        )

        #expect(layout.isScrollable)
        #expect(!layout.canScrollToTop())
    }

    @Test("置顶行下面正好一屏时可以钉到顶部")
    func exactScreenBelowIsEnough() {
        let layout = ScrollPinLayout(
            contentHeight: 1_800,
            containerHeight: 600,
            pinnedRowContentMinY: 1_200
        )

        #expect(layout.canScrollToTop())
    }

    @Test("新会话内容还没超过视口时不可滚动也不能钉到顶部")
    func shortContentStaysAtTop() {
        let layout = ScrollPinLayout(
            contentHeight: 160,
            containerHeight: 600,
            pinnedRowContentMinY: 14
        )

        #expect(!layout.isScrollable)
        #expect(!layout.canScrollToTop())
    }

    @Test("没有有效视口高度时不做判断")
    func ignoresEmptyViewport() {
        let layout = ScrollPinLayout(
            contentHeight: 1_800,
            containerHeight: 0,
            pinnedRowContentMinY: 100
        )

        #expect(!layout.isScrollable)
        #expect(!layout.canScrollToTop())
    }
}
