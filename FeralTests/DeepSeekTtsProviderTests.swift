@testable import FeralSharedVoice
import AVFoundation
import DeepSeekTools
import Foundation
import StreamTTSCore
import Testing
@testable import Feral

@Suite("DeepSeek TTS Provider")
struct DeepSeekTtsProviderTests {
    @Test("输出格式：24 kHz / Int16 / 单声道")
    func outputFormat() {
        let provider = DeepSeekTtsProvider(apiKey: "sk-test", makeSession: { _ in FakeSession() })
        #expect(provider.outputFormat.sampleRate == 24_000)
        #expect(provider.outputFormat.commonFormat == .pcmFormatInt16)
        #expect(provider.outputFormat.channelCount == 1)
    }

    @Test("文字块逐句进会话，音频原样出流，结束发 finish_text")
    func bridgesTextAndAudio() async throws {
        let session = FakeSession(events: [
            .audio(Data([1, 2, 3])),
            .audio(Data([4, 5, 6])),
            .finished(code: "success", message: ""),
        ])
        let provider = DeepSeekTtsProvider(apiKey: "sk-test", makeSession: { _ in session })

        var audio: [Data] = []
        for try await chunk in provider.stream(text: textStream(["第一句。", "第二句。"])) {
            audio.append(chunk)
        }

        #expect(audio == [Data([1, 2, 3]), Data([4, 5, 6])])
        #expect(session.sentText == ["第一句。", "第二句。"])
        #expect(session.didFinishText)
    }

    @Test("计费字符超过 billingLimit 换新会话")
    func billingRollover() async throws {
        let factory = CountingSessionFactory()
        let provider = DeepSeekTtsProvider(
            apiKey: "sk-test",
            billingLimit: 8,
            makeSession: factory.make
        )

        for try await _ in provider.stream(text: textStream(["一二三四五六七", "八九十一二三四"])) {}

        #expect(factory.count == 2)
        #expect(factory.sessions[0].sentText == ["一二三四五六七"])
        #expect(factory.sessions[1].sentText == ["八九十一二三四"])
        #expect(factory.sessions[0].didFinishText)
    }

    @Test("会话错误交给输出流")
    func sessionError() async {
        let expected = DeepSeekToolsError(
            feature: .tts,
            kind: .server,
            code: "content_filter",
            message: "blocked"
        )
        let session = FakeSession(events: [], error: expected)
        let provider = DeepSeekTtsProvider(apiKey: "sk-test", makeSession: { _ in session })

        await #expect(throws: DeepSeekToolsError.self) {
            for try await _ in provider.stream(text: textStream(["会被审核拦下。"])) {}
        }
    }

    @Test("onError 在会话失败时回调一次")
    func onErrorDeliveredOnFailure() async {
        let expected = DeepSeekToolsError(
            feature: .tts,
            kind: .server,
            code: "service_error",
            message: "busy"
        )
        let session = FakeSession(events: [], error: expected)
        let errors = ErrorBox()
        let provider = DeepSeekTtsProvider(
            apiKey: "sk-test",
            onError: { errors.append($0) },
            makeSession: { _ in session }
        )

        do {
            for try await _ in provider.stream(text: textStream(["会失败。"])) {}
        } catch {}

        #expect(errors.count == 1)
        #expect(errors.first as? DeepSeekToolsError == expected)
    }

    @Test("取消会话不触发 onError")
    func onErrorNotDeliveredOnCancellation() async throws {
        let errors = ErrorBox()
        let provider = DeepSeekTtsProvider(
            apiKey: "sk-test",
            onError: { errors.append($0) },
            makeSession: { _ in FakeSession(events: [], error: nil) }
        )

        let stream = provider.stream(text: openTextStream("句子。"))
        let consumer = Task {
            for try await _ in stream {}
        }

        try await Task.sleep(for: .milliseconds(50))
        consumer.cancel()
        try? await consumer.value
        try await Task.sleep(for: .milliseconds(50))

        #expect(errors.isEmpty)
    }
}

// MARK: - Test doubles

private func textStream(_ chunks: [String]) -> AsyncStream<String> {
    AsyncStream { continuation in
        for chunk in chunks {
            continuation.yield(chunk)
        }
        continuation.finish()
    }
}

/// 只产出一块文本、永不结束的输入流，用于让 `run` 卡在文本循环里测试取消。
private func openTextStream(_ chunk: String) -> AsyncStream<String> {
    AsyncStream { continuation in
        continuation.yield(chunk)
    }
}

/// 线程安全地收集 `onError` 回调（回调在 provider 的后台任务里执行）。
private final class ErrorBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _errors: [Error] = []

    var errors: [Error] {
        lock.lock()
        defer { lock.unlock() }
        return _errors
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return _errors.count
    }

    var first: Error? {
        lock.lock()
        defer { lock.unlock() }
        return _errors.first
    }

    var isEmpty: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _errors.isEmpty
    }

    func append(_ error: Error) {
        lock.lock()
        defer { lock.unlock() }
        _errors.append(error)
    }
}

private final class FakeSession: TtsSessioning, @unchecked Sendable {
    private let lock = NSLock()
    private let eventsToEmit: [DeepSeekTtsEvent]
    private let error: Error?
    private var _sentText: [String] = []
    private var _didFinishText = false

    init(events: [DeepSeekTtsEvent] = [], error: Error? = nil) {
        self.eventsToEmit = events
        self.error = error
    }

    var sentText: [String] {
        lock.lock()
        defer { lock.unlock() }
        return _sentText
    }

    var didFinishText: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _didFinishText
    }

    func sendText(_ text: String) async throws {
        lock.lock()
        _sentText.append(text)
        lock.unlock()
    }

    func finishText() async throws {
        lock.lock()
        _didFinishText = true
        lock.unlock()
    }

    func events() -> AsyncThrowingStream<DeepSeekTtsEvent, Error> {
        AsyncThrowingStream { continuation in
            for event in eventsToEmit {
                continuation.yield(event)
            }
            if let error {
                continuation.finish(throwing: error)
            } else {
                continuation.finish()
            }
        }
    }

    func cancel() {}
}

private final class CountingSessionFactory: @unchecked Sendable {
    private let lock = NSLock()
    private var _sessions: [FakeSession] = []

    var sessions: [FakeSession] {
        lock.lock()
        defer { lock.unlock() }
        return _sessions
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return _sessions.count
    }

    func make(apiKey: String) -> any TtsSessioning {
        let session = FakeSession(events: [
            .audio(Data(apiKey.utf8)),
            .finished(code: "success", message: ""),
        ])
        lock.lock()
        _sessions.append(session)
        lock.unlock()
        return session
    }
}
