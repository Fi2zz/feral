import Foundation

/// DeepSeek 语音识别：整段音频一次上传，返回整段文字。
///
/// 接口只收 16 位 PCM WAV 或 Ogg Opus，最长 120 秒 / 8 MiB；录音器已经按这个规格产出 WAV。
/// Key 是 ASR 专用的一把，与对话提供商无关。
struct DeepSeekAsrClient: Sendable {
    static let endpoint = URL(string: "https://api.deepseek.com/v1/tools/asr")!

    let apiKey: String
    var session: URLSession = .shared

    func transcribe(fileURL: URL) async throws -> String {
        let fileData: Data
        do {
            fileData = try Data(contentsOf: fileURL)
        } catch {
            throw AsrError.transport(error.localizedDescription)
        }
        guard VoiceRecordingRules.fits(fileData.count) else {
            throw AsrError.http(status: 413, message: "音频超过 8 MiB")
        }

        let boundary = "Boundary-\(UUID().uuidString)"
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue(
            "multipart/form-data; boundary=\(boundary)",
            forHTTPHeaderField: "Content-Type"
        )
        request.httpBody = Self.multipartBody(boundary: boundary, fileData: fileData)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw AsrError.transport(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw AsrError.invalidResponse("不是 HTTP 响应")
        }
        guard http.statusCode == 200 else {
            throw AsrError.http(status: http.statusCode, message: Self.serverMessage(from: data))
        }
        guard let payload = try? JSONDecoder().decode(Response.self, from: data) else {
            throw AsrError.invalidResponse(String(decoding: data.prefix(200), as: UTF8.self))
        }
        return payload.text
    }

    static func multipartBody(boundary: String, fileData: Data) -> Data {
        var body = Data()
        func append(_ string: String) { body.append(Data(string.utf8)) }

        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"file\"; filename=\"speech.wav\"\r\n")
        append("Content-Type: audio/wav\r\n\r\n")
        body.append(fileData)
        append("\r\n--\(boundary)--\r\n")
        return body
    }

    private struct Response: Decodable {
        let text: String

        enum CodingKeys: String, CodingKey { case text }
    }

    private struct ServerError: Decodable {
        struct Detail: Decodable { let message: String? }
        let error: Detail?
    }

    private static func serverMessage(from data: Data) -> String {
        guard let payload = try? JSONDecoder().decode(ServerError.self, from: data),
              let message = payload.error?.message else { return "" }
        return message
    }
}

/// ASR 的失败原因。状态码翻成人话，服务端原文附在括号里，方便排查但不淹没原因。
enum AsrError: LocalizedError, Equatable {
    case http(status: Int, message: String)
    case invalidResponse(String)
    case transport(String)

    var errorDescription: String? {
        switch self {
        case .http(let status, let message):
            let hint: String
            switch status {
            case 400: hint = "音频格式不对或缺少文件"
            case 401: hint = "DeepSeek ASR Key 无效或没有权限"
            case 408: hint = "上传超时"
            case 413: hint = "音频超过 8 MiB"
            case 429: hint = "请求过多，稍后再试"
            case 503: hint = "服务繁忙，稍后再试"
            case 504: hint = "识别超时，稍后再试"
            default: hint = "语音识别失败（\(status)）"
            }
            let detail = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty ? hint : "\(hint)（\(detail)）"
        case .invalidResponse(let detail):
            return "识别结果解析失败：\(detail)"
        case .transport(let detail):
            return "语音识别请求失败：\(detail)"
        }
    }
}
