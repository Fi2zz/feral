import Testing
import UIKit

@testable import Feral

@Suite("输入框行数检测")
struct ComposerTextMetricsTests {
    private let font = UIFont.systemFont(ofSize: 17)

    @Test("两行以内不显示放大")
    func twoLinesDoNotExceed() {
        #expect(!ComposerTextMetrics.exceedsTwoLines("", width: 300, font: font))
        #expect(!ComposerTextMetrics.exceedsTwoLines("short", width: 300, font: font))
        #expect(!ComposerTextMetrics.exceedsTwoLines("第一行\n第二行", width: 300, font: font))
    }

    @Test("内容进入第三行时显示放大")
    func thirdLineExceeds() {
        #expect(ComposerTextMetrics.exceedsTwoLines("第一行\n第二行\n第三行", width: 300, font: font))
        #expect(ComposerTextMetrics.exceedsTwoLines("第一行\n第二行\n", width: 300, font: font))
    }

    @Test("自动换行超过两行也算超出")
    func wrappedTextExceeds() {
        let twoLines = String(repeating: "字", count: 20)
        let threeLines = String(repeating: "字", count: 40)

        #expect(!ComposerTextMetrics.exceedsTwoLines(twoLines, width: 300, font: font))
        #expect(ComposerTextMetrics.exceedsTwoLines(threeLines, width: 300, font: font))
    }

    @Test("宽度尚未就绪时不显示放大")
    func zeroWidthDoesNotExceed() {
        #expect(!ComposerTextMetrics.exceedsTwoLines("第一行\n第二行\n第三行", width: 0, font: font))
    }
}
