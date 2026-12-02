import Foundation
import Testing

@testable import Feral

@Suite("思考用时")
struct ReasoningDurationTests {
    private let start = Date(timeIntervalSinceReferenceDate: 1_000)

    @Test("有正文时算到第一个正文增量")
    func untilFirstText() {
        let seconds = ReasoningDuration.seconds(
            start: start,
            firstText: start.addingTimeInterval(4.2),
            end: start.addingTimeInterval(12)
        )

        #expect(seconds == 4)
    }

    @Test("没有正文时算到结束")
    func fallsBackToEnd() {
        let seconds = ReasoningDuration.seconds(
            start: start,
            firstText: nil,
            end: start.addingTimeInterval(6.7)
        )

        #expect(seconds == 6)
    }

    @Test("不足一秒按一秒算")
    func atLeastOneSecond() {
        #expect(ReasoningDuration.seconds(
            start: start,
            firstText: start.addingTimeInterval(0.2),
            end: start.addingTimeInterval(1)
        ) == 1)
        #expect(ReasoningDuration.seconds(
            start: start,
            firstText: start,
            end: start
        ) == 1)
    }
}
