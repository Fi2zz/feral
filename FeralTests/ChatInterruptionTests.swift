import Foundation
import SwiftusLLM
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

@Suite("停止生成")
@MainActor
struct ChatStopTests {
    @Test("停止后保留半截回答并标已停止")
    func stopKeepsPartial() async throws {
        let defaults = try #require(UserDefaults(suiteName: "stop-\(UUID().uuidString)"))
        KimiConversationStore.startNew(in: defaults)
        let gate = StreamGate()
        let store = ChatStore(
            modelContext: try TestStore.freshContext(),
            runtime: RuntimeStore(),
            stream: { _, _, _, _, _ in gate.makeStream() },
            defaults: defaults
        )
        store.reload()

        let send = _Concurrency.Task { await store.send("写一段") }
        try await waitUntil { !store.streamingText.isEmpty }

        store.stop()
        await send.value
        gate.finish()

        let reply = try #require(store.messages.last)
        #expect(reply.role == .assistant)
        #expect(reply.content.contains("半截"))
        #expect(reply.wasStopped)
        #expect(!reply.content.hasSuffix("（已停止）"))
        #expect(!store.isSending)
        #expect(!store.isSearching)
    }

    private func waitUntil(
        timeout: TimeInterval = 2,
        _ condition: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try await _Concurrency.Task.sleep(for: .milliseconds(20))
        }
        #expect(condition(), "等待条件超时")
    }
}

/// 先吐一段正文，然后挂住；用来把「停止时流被取消」固定成可复现的时序。
@MainActor
private final class StreamGate {
    private var continuation: CheckedContinuation<Void, Error>?

    func makeStream() -> AsyncThrowingStream<LlmStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.textDelta("半截"))
            _Concurrency.Task {
                do {
                    try await self.wait()
                    continuation.yield(.done(LlmStreamDone()))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    private func wait() async throws {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
        }
    }

    func finish() {
        continuation?.resume(returning: ())
        continuation = nil
    }
}
