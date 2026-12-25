import AVFoundation
import DeepSeekTools
import Foundation
import StreamTTSCore

/// `DeepSeekTtsSession` 的最小接口，方便在测试里换成假会话。
protocol TtsSessioning: AnyObject {
    func sendText(_ text: String) async throws
    func finishText() async throws
    func events() -> AsyncThrowingStream<DeepSeekTtsEvent, Error>
    func cancel()
}

extension DeepSeekTtsSession: TtsSessioning {}

/// 把 DeepSeek 的 WebSocket TTS 会话接到 `StreamTTSCore` 的 `TTSProvider` 上。
///
/// 每个会话有计费字符上限（汉字 2、其他按 UTF-16 算 1），超过后结束旧会话、
/// 开新会话继续送文本，因此长回复不会被服务端截断。
///
/// 会话失败（401 / 网络 / `content_filter` / `service_error` 等）通过 `onError`
/// 通知调用方；取消不算失败，不会触发。`StreamingAudioPipeline` 以 fire-and-forget
/// 消费输出流，错误在那边只会 `cancel()`，不会冒泡到 App，所以这里额外开一个钩子。
final class DeepSeekTtsProvider: TTSProvider, @unchecked Sendable {
    let outputFormat: AVAudioFormat

    private let apiKey: String
    private let billingLimit: Int
    private let onError: (@Sendable (Error) -> Void)?
    private let makeSession: (String) -> any TtsSessioning

    init(
        apiKey: String,
        billingLimit: Int = 9_000,
        onError: (@Sendable (Error) -> Void)? = nil,
        makeSession: @escaping (String) -> any TtsSessioning = {
            DeepSeekToolsClient(apiKey: $0).makeTtsSession(voice: .stella)
        }
    ) {
        self.apiKey = apiKey
        self.billingLimit = billingLimit
        self.onError = onError
        self.makeSession = makeSession
        self.outputFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 24_000,
            channels: 1,
            interleaved: false
        )!
    }

    func stream(text: AsyncStream<String>) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            let sessions = SessionHolder()
            let task = Task { [self] in
                await withTaskCancellationHandler {
                    await run(text: text, into: continuation, sessions: sessions)
                } onCancel: {
                    sessions.cancel()
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    // MARK: - Pipeline

    private func run(
        text: AsyncStream<String>,
        into continuation: AsyncThrowingStream<Data, Error>.Continuation,
        sessions: SessionHolder
    ) async {
        var audioTask: Task<Void, Error>?
        do {
            var session = makeSession(apiKey)
            sessions.set(session)
            var billedCharacters = 0
            audioTask = pumpEvents(from: session, into: continuation)

            for await chunk in text {
                try Task.checkCancellation()

                let cost = Self.billingCharacters(chunk)
                if billedCharacters > 0, billedCharacters + cost > billingLimit {
                    try await session.finishText()
                    _ = try await audioTask?.value

                    session = makeSession(apiKey)
                    sessions.set(session)
                    billedCharacters = 0
                    audioTask = pumpEvents(from: session, into: continuation)
                }

                try await session.sendText(chunk)
                billedCharacters += cost
            }

            try Task.checkCancellation()
            try await session.finishText()
            try await audioTask?.value
            continuation.finish()
        } catch {
            audioTask?.cancel()
            sessions.cancel()
            // 取消不算失败：用户 stop / 换轮次时 `Task.checkCancellation` 或传输层
            // 会抛 `CancellationError`（或取消触发的传输错误），不通知调用方。
            if !Task.isCancelled, !(error is CancellationError) {
                onError?(error)
            }
            continuation.finish(throwing: error)
        }
    }

    /// 并发把会话事件搬进输出流；`.finished` 表示服务端已把所有音频发完。
    private func pumpEvents(
        from session: any TtsSessioning,
        into continuation: AsyncThrowingStream<Data, Error>.Continuation
    ) -> Task<Void, Error> {
        Task {
            for try await event in session.events() {
                switch event {
                case .audio(let data):
                    continuation.yield(data)
                case .finished:
                    return
                }
            }
        }
    }

    /// 计费字符：CJK 统一表意文字算 2，其他按 UTF-16 字符算 1。
    private static func billingCharacters(_ text: String) -> Int {
        text.unicodeScalars.reduce(0) { total, scalar in
            total + (isCJKIdeograph(scalar) ? 2 : scalar.utf16.count)
        }
    }

    private static func isCJKIdeograph(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF,
             0x20000...0x2A6DF, 0x2A700...0x2EBEF, 0x30000...0x323AF:
            return true
        default:
            return false
        }
    }
}

/// 当前正在使用的会话；任务被取消时能关掉最新那一条。
private final class SessionHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var session: (any TtsSessioning)?
    private var isCancelled = false

    func set(_ session: any TtsSessioning) {
        lock.lock()
        if isCancelled {
            lock.unlock()
            session.cancel()
            return
        }
        self.session = session
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        isCancelled = true
        let session = self.session
        self.session = nil
        lock.unlock()
        session?.cancel()
    }
}
