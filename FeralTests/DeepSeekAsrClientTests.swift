import Foundation
import Testing

@testable import Feral

/// 拦截 ASR 请求：记录最终 URLRequest，按用例返回预设状态码与响应体。
final class MockAsrURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    private static var captured: [URLRequest] = []

    static var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return captured
    }

    static var lastRequest: URLRequest? { requests.last }

    static func respond(status: Int, body: String) {
        lock.lock()
        defer { lock.unlock() }
        captured = []
        handler = { request in
            let response = HTTPURLResponse(
                url: request.url ?? URL(string: "https://api.deepseek.com/v1/tools/asr")!,
                statusCode: status,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, Data(body.utf8))
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let handler = Self.handler
        Self.lock.unlock()
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            Self.lock.lock()
            Self.captured.append(request)
            Self.lock.unlock()
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private func mockAsrSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [MockAsrURLProtocol.self]
    return URLSession(configuration: configuration)
}

private func client(apiKey: String = "sk-asr") -> DeepSeekAsrClient {
    DeepSeekAsrClient(apiKey: apiKey, session: mockAsrSession())
}

private enum TemporaryAudioFile {
    static func make(bytes: Int = 8) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("asr-\(UUID().uuidString).wav")
        try Data(repeating: 0x42, count: bytes).write(to: url)
        return url
    }
}

@Suite("DeepSeek ASR 客户端", .serialized)
struct DeepSeekAsrClientTests {
    @Test("成功：POST multipart，带 Bearer，解出 text")
    func transcribes() async throws {
        let url = try TemporaryAudioFile.make()
        defer { try? FileManager.default.removeItem(at: url) }
        MockAsrURLProtocol.respond(
            status: 200,
            body: #"{"request_id":"r","text":"你好","duration_ms":1200}"#
        )

        let text = try await client().transcribe(fileURL: url)

        #expect(text == "你好")
        let request = try #require(MockAsrURLProtocol.lastRequest)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://api.deepseek.com/v1/tools/asr")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-asr")
        #expect(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=") == true)

        let body = try #require(request.bodyData)
        let textBody = String(decoding: body, as: UTF8.self)
        #expect(textBody.contains("name=\"file\""))
        #expect(textBody.contains("filename=\"speech.wav\""))
        #expect(textBody.contains("Content-Type: audio/wav"))
        #expect(body.contains(Data(repeating: 0x42, count: 8)), "音频字节要原样进 multipart")
    }

    @Test("401 把 Key 问题和状态码带出来")
    func unauthorized() async throws {
        let url = try TemporaryAudioFile.make()
        defer { try? FileManager.default.removeItem(at: url) }
        MockAsrURLProtocol.respond(status: 401, body: #"{"error":{"message":"invalid key"}}"#)

        do {
            _ = try await client(apiKey: "bad").transcribe(fileURL: url)
            Issue.record("应当抛错")
        } catch let error as AsrError {
            #expect(error.errorDescription?.contains("Key 无效") == true)
            #expect(error.errorDescription?.contains("401") == false, "已知原因不必再重复状态码")
        }
    }

    @Test("413 提示 8 MiB 上限")
    func tooLarge() async throws {
        let url = try TemporaryAudioFile.make()
        defer { try? FileManager.default.removeItem(at: url) }
        MockAsrURLProtocol.respond(status: 413, body: "")

        do {
            _ = try await client().transcribe(fileURL: url)
            Issue.record("应当抛错")
        } catch let error as AsrError {
            #expect(error.errorDescription?.contains("8 MiB") == true)
        }
    }

    @Test("429 / 503 / 504 都有可读原因")
    func busyAndTimeout() async throws {
        let url = try TemporaryAudioFile.make()
        defer { try? FileManager.default.removeItem(at: url) }

        for (status, hint) in [(429, "请求过多"), (503, "服务繁忙"), (504, "识别超时")] {
            MockAsrURLProtocol.respond(status: status, body: "")
            do {
                _ = try await client().transcribe(fileURL: url)
                Issue.record("\(status) 应当抛错")
            } catch let error as AsrError {
                #expect(error.errorDescription?.contains(hint) == true)
            }
        }
    }

    @Test("坏 JSON 归到 invalidResponse")
    func invalidJSON() async throws {
        let url = try TemporaryAudioFile.make()
        defer { try? FileManager.default.removeItem(at: url) }
        MockAsrURLProtocol.respond(status: 200, body: "not-json")

        do {
            _ = try await client().transcribe(fileURL: url)
            Issue.record("应当抛错")
        } catch let error as AsrError {
            guard case .invalidResponse = error else {
                Issue.record("期望 invalidResponse，实际 \(error)")
                return
            }
        }
    }
}

private extension URLRequest {
    /// URLSession 会把 httpBody 转成 stream，测试两种形态都要能取到。
    var bodyData: Data? {
        if let httpBody { return httpBody }
        guard let httpBodyStream else { return nil }
        httpBodyStream.open()
        defer { httpBodyStream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while httpBodyStream.hasBytesAvailable {
            let read = httpBodyStream.read(&buffer, maxLength: buffer.count)
            guard read > 0 else { break }
            data.append(contentsOf: buffer[..<read])
        }
        return data
    }
}
