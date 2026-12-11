import Foundation

/// 包内传输注入点：真实实现走 WebSocket，测试用假实现直接推事件。
protocol TtsTransport: AnyObject {
    func sendText(_ text: String) async throws
    func finishText() async throws
    func receive() async throws -> TtsIncoming
    func cancel()
}

/// 传输层收到的原始事件。
enum TtsIncoming {
    case audio(Data)
    case finish(code: String, message: String)
}

/// TTS 可选的音色。
public enum DeepSeekTtsVoice: String, Sendable {
    case stella
    case tide
}

/// TTS 可选的下行音频格式；App 用默认的 `pcm`。
public enum DeepSeekTtsFormat: String, Sendable {
    case pcm
    case wav
    case opus
}

/// TTS WebSocket 的地址与鉴权头。
enum DeepSeekTtsRequest {
    static func url(
        baseURL: URL,
        voice: DeepSeekTtsVoice,
        format: DeepSeekTtsFormat
    ) -> URL {
        var components = URLComponents(
            url: baseURL.appendingPathComponent("v1/tools/tts"),
            resolvingAgainstBaseURL: false
        )!
        components.scheme = baseURL.scheme == "http" ? "ws" : "wss"
        components.queryItems = [
            URLQueryItem(name: "voice_id", value: voice.rawValue),
            URLQueryItem(name: "format", value: format.rawValue),
            URLQueryItem(name: "filter_markdown", value: "true"),
        ]
        return components.url!
    }

    static func urlRequest(
        apiKey: String,
        baseURL: URL,
        voice: DeepSeekTtsVoice,
        format: DeepSeekTtsFormat
    ) -> URLRequest {
        var request = URLRequest(url: url(baseURL: baseURL, voice: voice, format: format))
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        return request
    }
}

/// 会话发给服务端的文本消息，直接拼 JSON 保证字节稳定。
enum DeepSeekTtsMessage {
    static let finishText = #"{"event":"finish_text"}"#

    static func text(_ text: String) -> String {
        #"{"event":"text","text":"\#(escaped(text))"}"#
    }

    private static func escaped(_ text: String) -> String {
        var output = ""
        output.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": output += #"\""#
            case "\\": output += #"\\"#
            case "\n": output += #"\n"#
            case "\r": output += #"\r"#
            case "\t": output += #"\t"#
            default:
                if scalar.value < 0x20 {
                    output += String(format: #"\u%04x"#, scalar.value)
                } else {
                    output.unicodeScalars.append(scalar)
                }
            }
        }
        return output
    }
}

/// 基于 `URLSessionWebSocketTask` 的真实传输。
final class URLSessionTtsTransport: TtsTransport {
    private let task: URLSessionWebSocketTask

    init(
        apiKey: String,
        session: URLSession,
        baseURL: URL,
        voice: DeepSeekTtsVoice,
        format: DeepSeekTtsFormat
    ) {
        let request = DeepSeekTtsRequest.urlRequest(
            apiKey: apiKey,
            baseURL: baseURL,
            voice: voice,
            format: format
        )
        task = session.webSocketTask(with: request)
        task.resume()
    }

    func sendText(_ text: String) async throws {
        try await send(.string(text))
    }

    func finishText() async throws {
        try await send(.string(DeepSeekTtsMessage.finishText))
    }

    func receive() async throws -> TtsIncoming {
        do {
            switch try await task.receive() {
            case .data(let data):
                return .audio(data)
            case .string(let text):
                return try decodeFinish(text)
            @unknown default:
                throw DeepSeekToolsError(
                    feature: .tts,
                    kind: .transport,
                    message: "unknown websocket message"
                )
            }
        } catch {
            throw mapped(error)
        }
    }

    func cancel() {
        task.cancel(with: .goingAway, reason: nil)
    }

    private func send(_ message: URLSessionWebSocketTask.Message) async throws {
        do {
            try await task.send(message)
        } catch {
            throw mapped(error)
        }
    }

    private func decodeFinish(_ text: String) throws -> TtsIncoming {
        guard let data = text.data(using: .utf8),
              let payload = try? JSONDecoder().decode(FinishEvent.self, from: data) else {
            throw DeepSeekToolsError(
                feature: .tts,
                kind: .decoding,
                message: String(text.prefix(200))
            )
        }
        return .finish(code: payload.code, message: payload.message ?? "")
    }

    /// 握手失败时 `task.response` 里通常带状态码；连接已升级（101）后的失败算传输错误。
    private func mapped(_ error: Error) -> DeepSeekToolsError {
        if let error = error as? DeepSeekToolsError { return error }
        if let http = task.response as? HTTPURLResponse, http.statusCode >= 300 {
            return DeepSeekToolsError(
                feature: .tts,
                kind: .http,
                status: http.statusCode,
                message: error.localizedDescription
            )
        }
        return DeepSeekToolsError(
            feature: .tts,
            kind: .transport,
            message: error.localizedDescription
        )
    }

    private struct FinishEvent: Decodable {
        let code: String
        let message: String?
    }
}
