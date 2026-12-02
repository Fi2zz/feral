import Foundation
import Testing

@testable import Feral

@Suite("流式中断判定")
struct ChatInterruptionTests {
    @Test("任务被取消算中断")
    func cancelledTaskIsInterruption() {
        #expect(ChatInterruption.shouldKeepPartial(
            error: URLError(.cancelled),
            taskCancelled: true,
            interruptedForBackground: false
        ))
    }

    @Test("退到后台算中断")
    func backgroundIsInterruption() {
        #expect(ChatInterruption.shouldKeepPartial(
            error: URLError(.networkConnectionLost),
            taskCancelled: false,
            interruptedForBackground: true
        ))
    }

    @Test("URLSession 的取消错误算中断")
    func urlCancelledIsInterruption() {
        #expect(ChatInterruption.shouldKeepPartial(
            error: URLError(.cancelled),
            taskCancelled: false,
            interruptedForBackground: false
        ))
    }

    @Test("前台真的没网还是要报错")
    func realNetworkFailureIsNotInterruption() {
        #expect(!ChatInterruption.shouldKeepPartial(
            error: URLError(.notConnectedToInternet),
            taskCancelled: false,
            interruptedForBackground: false
        ))
    }

    @Test("普通错误不算中断")
    func genericErrorIsNotInterruption() {
        struct Boom: Error {}
        #expect(!ChatInterruption.shouldKeepPartial(
            error: Boom(),
            taskCancelled: false,
            interruptedForBackground: false
        ))
    }

    @Test("回到前台且没有在跑请求时，自动重发被中断的那一轮")
    func resumesWhenBackAndIdle() {
        #expect(ChatInterruption.shouldResume(
            isActive: true,
            isSending: false,
            hasPendingTurn: true
        ))
    }

    @Test("还在后台、还在跑或没有待重发的一轮，都不重发")
    func doesNotResumeOtherwise() {
        #expect(!ChatInterruption.shouldResume(
            isActive: false,
            isSending: false,
            hasPendingTurn: true
        ))
        #expect(!ChatInterruption.shouldResume(
            isActive: true,
            isSending: true,
            hasPendingTurn: true
        ))
        #expect(!ChatInterruption.shouldResume(
            isActive: true,
            isSending: false,
            hasPendingTurn: false
        ))
    }
}
