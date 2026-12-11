import Foundation

/// TTS 会话事件：二进制 PCM 帧原样送出，最后一条是服务端的结束事件。
public enum DeepSeekTtsEvent: Sendable, Equatable {
    case audio(Data)
    case finished(code: String, message: String)
}

/// 一条 TTS WebSocket 会话：发文本、收音频、结束时收尾。
///
/// 由 `DeepSeekToolsClient.makeTtsSession` 创建；传输细节藏在 `TtsTransport` 后面，
/// 包内测试可以注入假传输。
public final class DeepSeekTtsSession {
    private let transport: TtsTransport

    init(transport: TtsTransport) {
        self.transport = transport
    }

    /// 发送一段待合成文本，服务端按到达顺序连续合成。
    public func sendText(_ text: String) async throws {
        try await transport.sendText(DeepSeekTtsMessage.text(text))
    }

    /// 告知服务端不会再有新文本，等它把剩余音频发完。
    public func finishText() async throws {
        try await transport.finishText()
    }

    /// 依次产出音频帧，直到 `finish` 事件；失败时以 `DeepSeekToolsError` 结束。
    public func events() -> AsyncThrowingStream<DeepSeekTtsEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task { [transport] in
                do {
                    while true {
                        switch try await transport.receive() {
                        case .audio(let data):
                            continuation.yield(.audio(data))
                        case .finish(let code, let message):
                            guard code == "success" else {
                                throw DeepSeekToolsError(
                                    feature: .tts,
                                    kind: .server,
                                    status: nil,
                                    code: code,
                                    message: message
                                )
                            }
                            continuation.yield(.finished(code: code, message: message))
                            continuation.finish()
                            return
                        }
                    }
                } catch {
                    continuation.finish(throwing: Self.normalized(error))
                }
            }
            continuation.onTermination = { [transport] termination in
                task.cancel()
                // 消费方提前 break / 取消时不会再有收尾事件，连接要一起关；
                // 正常 finish 或抛错收尾时服务端已结束会话，不再多发关闭帧。
                if case .cancelled = termination {
                    transport.cancel()
                }
            }
        }
    }

    /// 中断会话：关连接、丢剩余音频。
    public func cancel() {
        transport.cancel()
    }

    private static func normalized(_ error: Error) -> DeepSeekToolsError {
        if let error = error as? DeepSeekToolsError { return error }
        return DeepSeekToolsError(
            feature: .tts,
            kind: .transport,
            message: error.localizedDescription
        )
    }
}
