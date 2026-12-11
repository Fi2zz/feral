import Foundation

/// ASR 的传输细节：multipart 构造、响应解码、服务端错误提取。
///
/// 接口只收 16 位 PCM WAV 或 Ogg Opus，最长 120 秒 / 8 MiB；
/// 录音器已经按这个规格产出 WAV。
enum DeepSeekAsr {
    /// 接口上限 8 MiB，与录音规则保持一致。
    static let maxBytes = 8 * 1024 * 1024

    static func endpoint(baseURL: URL) -> URL {
        baseURL.appendingPathComponent("v1/tools/asr")
    }

    static func transcribe(
        apiKey: String,
        fileURL: URL,
        session: URLSession,
        baseURL: URL
    ) async throws -> String {
        let fileData: Data
        do {
            fileData = try Data(contentsOf: fileURL)
        } catch {
            throw DeepSeekToolsError(
                feature: .asr,
                kind: .transport,
                message: error.localizedDescription
            )
        }
        guard fileData.count <= maxBytes else {
            throw DeepSeekToolsError(feature: .asr, kind: .http, status: 413)
        }

        let boundary = "Boundary-\(UUID().uuidString)"
        var request = URLRequest(url: endpoint(baseURL: baseURL))
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue(
            "multipart/form-data; boundary=\(boundary)",
            forHTTPHeaderField: "Content-Type"
        )
        request.httpBody = multipartBody(boundary: boundary, fileData: fileData)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw DeepSeekToolsError(
                feature: .asr,
                kind: .transport,
                message: error.localizedDescription
            )
        }

        guard let http = response as? HTTPURLResponse else {
            throw DeepSeekToolsError(
                feature: .asr,
                kind: .transport,
                message: "not an HTTP response"
            )
        }
        guard http.statusCode == 200 else {
            throw DeepSeekToolsError(
                feature: .asr,
                kind: .http,
                status: http.statusCode,
                message: serverMessage(from: data)
            )
        }
        guard let payload = try? JSONDecoder().decode(Response.self, from: data) else {
            throw DeepSeekToolsError(
                feature: .asr,
                kind: .decoding,
                message: String(decoding: data.prefix(200), as: UTF8.self)
            )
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
