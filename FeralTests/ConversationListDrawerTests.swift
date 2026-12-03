import CoreGraphics
import Testing

@testable import Feral

@Suite("历史会话抽屉手势")
struct ConversationListDrawerTests {
    @Test("关闭时面板完全停在屏幕左侧")
    func closedPanelOffset() {
        #expect(ConversationDrawerGesture.panelOffset(
            presented: false,
            translation: 0,
            width: 320
        ) == -320)
    }

    @Test("打开手势跟随手指并限制在完全展开位置")
    func openingTracksAndClamps() {
        #expect(ConversationDrawerGesture.panelOffset(
            presented: false,
            translation: 80,
            width: 320
        ) == -240)
        #expect(ConversationDrawerGesture.panelOffset(
            presented: false,
            translation: 400,
            width: 320
        ) == 0)
    }

    @Test("关闭手势跟随手指并限制在完全收起位置")
    func closingTracksAndClamps() {
        #expect(ConversationDrawerGesture.panelOffset(
            presented: true,
            translation: -80,
            width: 320
        ) == -80)
        #expect(ConversationDrawerGesture.panelOffset(
            presented: true,
            translation: -400,
            width: 320
        ) == -320)
        #expect(ConversationDrawerGesture.panelOffset(
            presented: true,
            translation: 40,
            width: 320
        ) == 0)
    }

    @Test("聊天页与抽屉同步移动相同距离")
    func contentTracksPanel() {
        #expect(ConversationDrawerGesture.contentOffset(
            panelOffset: -320,
            width: 320
        ) == 0)
        #expect(ConversationDrawerGesture.contentOffset(
            panelOffset: -240,
            width: 320
        ) == 80)
        #expect(ConversationDrawerGesture.contentOffset(
            panelOffset: 0,
            width: 320
        ) == 320)
    }

    @Test("聊天页打开时同步缩小到百分之九十六")
    func contentScalesWithDrawerProgress() {
        #expect(ConversationDrawerGesture.contentScale(
            contentOffset: 0,
            width: 320
        ) == 1)
        #expect(ConversationDrawerGesture.contentScale(
            contentOffset: 160,
            width: 320
        ) == 0.98)
        #expect(ConversationDrawerGesture.contentScale(
            contentOffset: 320,
            width: 320
        ) == 0.96)
    }

    @Test("打开使用预测位置的百分之三十五阈值")
    func openingCompletionThreshold() {
        #expect(!ConversationDrawerGesture.presentedAfterDrag(
            presented: false,
            translation: CGSize(width: 111, height: 0),
            predictedTranslation: CGSize(width: 111, height: 0),
            width: 320
        ))
        #expect(ConversationDrawerGesture.presentedAfterDrag(
            presented: false,
            translation: CGSize(width: 113, height: 0),
            predictedTranslation: CGSize(width: 113, height: 0),
            width: 320
        ))
    }

    @Test("关闭使用预测位置的百分之三十五阈值")
    func closingCompletionThreshold() {
        #expect(ConversationDrawerGesture.presentedAfterDrag(
            presented: true,
            translation: CGSize(width: -111, height: 0),
            predictedTranslation: CGSize(width: -111, height: 0),
            width: 320
        ))
        #expect(!ConversationDrawerGesture.presentedAfterDrag(
            presented: true,
            translation: CGSize(width: -113, height: 0),
            predictedTranslation: CGSize(width: -113, height: 0),
            width: 320
        ))
    }

    @Test("纵向滚动不改变展示状态")
    func verticalDragKeepsPresentation() {
        #expect(!ConversationDrawerGesture.presentedAfterDrag(
            presented: false,
            translation: CGSize(width: 20, height: 80),
            predictedTranslation: CGSize(width: 200, height: 80),
            width: 320
        ))
        #expect(ConversationDrawerGesture.presentedAfterDrag(
            presented: true,
            translation: CGSize(width: -20, height: 80),
            predictedTranslation: CGSize(width: -200, height: 80),
            width: 320
        ))
    }
}
