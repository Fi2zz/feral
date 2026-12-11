import Foundation
import Testing

@testable import DeepSeekTools

/// 预置服务端事件的假传输，同时记录会话发出的原始 JSON。
final class FakeTtsTransport: TtsTransport {
    var sent: [String] = []
    var didFinish = false
    var incoming: [TtsIncoming] = []
    var cancelled = false

    func sendText(_ text: String) async throws { sent.append(text) }
    func finishText() async throws { didFinish = true }
    func receive() async throws -> TtsIncoming { incoming.removeFirst() }
    func cancel() { cancelled = true }
}

/// 首帧之后挂起 `receive()`，用来观察消费方提前结束时的连接生命周期。
final class BlockingTtsTransport: TtsTransport {
    private let lock = NSLock()
    private var incoming: [TtsIncoming]
    private var cancelled = false
    private var waiter: CheckedContinuation<TtsIncoming, Error>?

    init(incoming: [TtsIncoming]) {
        self.incoming = incoming
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func sendText(_ text: String) async throws {}
    func finishText() async throws {}

    func receive() async throws -> TtsIncoming {
        lock.lock()
        if !incoming.isEmpty {
            let item = incoming.removeFirst()
            lock.unlock()
            return item
        }
        let alreadyCancelled = cancelled
        lock.unlock()
        if alreadyCancelled { throw CancellationError() }

        return try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if cancelled {
                lock.unlock()
                continuation.resume(throwing: CancellationError())
            } else {
                waiter = continuation
                lock.unlock()
            }
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let waiter = waiter
        self.waiter = nil
        lock.unlock()
        waiter?.resume(throwing: CancellationError())
    }
}

/// 轮询等待异步副作用，避免用例依赖调度时机。
private func eventually(
    timeout: Duration = .seconds(2),
    _ condition: () -> Bool
) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

@Suite("DeepSeek TTS", .serialized)
struct DeepSeekTtsTests {
    @Test("URL：wss、路径、voice/format/filter_markdown 查询参数")
    func requestURL() {
        let url = DeepSeekTtsRequest.url(
            baseURL: URL(string: "https://api.deepseek.com")!,
            voice: .stella, format: .pcm
        )
        #expect(url.absoluteString.hasPrefix("wss://api.deepseek.com/v1/tools/tts?"))
        #expect(url.query?.contains("voice_id=stella") == true)
        #expect(url.query?.contains("format=pcm") == true)
        #expect(url.query?.contains("filter_markdown=true") == true)

        let local = DeepSeekTtsRequest.url(
            baseURL: URL(string: "http://127.0.0.1:8099")!,
            voice: .tide, format: .wav
        )
        #expect(local.absoluteString.hasPrefix("ws://127.0.0.1:8099/v1/tools/tts?"))
        #expect(local.query?.contains("voice_id=tide") == true)
        #expect(local.query?.contains("format=wav") == true)
    }

    @Test("请求带 Bearer 鉴权头")
    func requestAuth() {
        let request = DeepSeekTtsRequest.urlRequest(
            apiKey: "sk-tts",
            baseURL: URL(string: "https://api.deepseek.com")!,
            voice: .stella, format: .pcm
        )
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-tts")
        #expect(request.url?.scheme == "wss")
    }

    @Test("结束消息固定为 finish_text JSON")
    func finishMessage() {
        #expect(DeepSeekTtsMessage.finishText == #"{"event":"finish_text"}"#)
    }

    @Test("发送 text / finish_text 的 JSON，PCM 原样透传")
    func streamsAudio() async throws {
        let fake = FakeTtsTransport()
        fake.incoming = [
            .audio(Data([0x01, 0x02, 0xFE, 0xFF])),
            .finish(code: "success", message: ""),
        ]
        let session = DeepSeekTtsSession(transport: fake)

        try await session.sendText("你好")
        try await session.finishText()
        var events: [DeepSeekTtsEvent] = []
        for try await event in session.events() { events.append(event) }

        #expect(fake.sent == [#"{"event":"text","text":"你好"}"#])
        #expect(fake.didFinish)
        #expect(!fake.cancelled, "正常结束不应再发关闭帧")
        #expect(events == [
            .audio(Data([0x01, 0x02, 0xFE, 0xFF])),
            .finished(code: "success", message: ""),
        ])
    }

    @Test("finish code 非 success 抛 DeepSeekToolsError(.tts, .server)")
    func serverError() async throws {
        let fake = FakeTtsTransport()
        fake.incoming = [
            .audio(Data([0x00, 0x01])),
            .finish(code: "content_filter", message: "内容未通过审核"),
        ]
        let session = DeepSeekTtsSession(transport: fake)

        var received: [DeepSeekTtsEvent] = []
        do {
            for try await event in session.events() { received.append(event) }
            Issue.record("应当抛错")
        } catch let error as DeepSeekToolsError {
            #expect(error.feature == .tts)
            #expect(error.kind == .server)
            #expect(error.status == nil)
            #expect(error.code == "content_filter")
            #expect(error.message == "内容未通过审核")
        }
        #expect(received == [.audio(Data([0x00, 0x01]))], "错误前的音频仍要送出")
    }

    @Test("cancel 转发到传输层")
    func cancelForwards() {
        let fake = FakeTtsTransport()
        DeepSeekTtsSession(transport: fake).cancel()
        #expect(fake.cancelled)
    }

    @Test("消费者提前 break 时关闭传输连接")
    func earlyTerminationCancelsTransport() async throws {
        let fake = BlockingTtsTransport(incoming: [.audio(Data([0x07, 0x08]))])
        let session = DeepSeekTtsSession(transport: fake)

        for try await event in session.events() {
            #expect(event == .audio(Data([0x07, 0x08])))
            break
        }

        #expect(await eventually { fake.isCancelled }, "提前结束应关闭 WebSocket")
    }

    @Test("文本里的引号、反斜杠和换行按 JSON 转义")
    func escapesText() async throws {
        let fake = FakeTtsTransport()
        let session = DeepSeekTtsSession(transport: fake)

        try await session.sendText("他说\"好\"\\\n下一行")

        #expect(fake.sent == [#"{"event":"text","text":"他说\"好\"\\\n下一行"}"#])
    }
}
