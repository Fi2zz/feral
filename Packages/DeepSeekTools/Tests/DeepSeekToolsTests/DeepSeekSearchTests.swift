import Foundation
import Testing

@testable import DeepSeekTools

/// 拦截搜索请求：记录最终 URLRequest（含 body），按用例返回预设状态码与响应体。
final class MockSearchURLProtocol: URLProtocol {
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
                url: request.url ?? URL(string: "https://api.deepseek.com/v1/tools/search")!,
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
            var recorded = request
            if recorded.httpBody == nil {
                recorded.httpBody = Self.readBody(of: request)
            }
            Self.lock.lock()
            Self.captured.append(recorded)
            Self.lock.unlock()
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}

    private static func readBody(of request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            guard read > 0 else { break }
            data.append(contentsOf: buffer[..<read])
        }
        return data
    }
}

@Suite("DeepSeekSearch", .serialized)
struct DeepSeekSearchTests {
    private func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockSearchURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    @Test("搜索请求带 query/count/ori_question/need_content")
    func searchRequestShape() async throws {
        MockSearchURLProtocol.respond(status: 200, body: #"{"results":[]}"#)
        let client = DeepSeekToolsClient(apiKey: "sk-test", session: session())

        _ = try await client.search("DeepSeek V4", count: 5, needContent: true)

        let request = try #require(MockSearchURLProtocol.lastRequest)
        #expect(request.url?.absoluteString == "https://api.deepseek.com/v1/tools/search")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        let body = try #require(request.httpBody)
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(object["query"] as? String == "DeepSeek V4")
        #expect(object["count"] as? Int == 5)
        #expect(object["ori_question"] as? String == "DeepSeek V4")
        #expect(object["need_content"] as? Bool == true)
    }

    @Test("结果解码含 summary/content，null 字段容忍")
    func searchDecoding() async throws {
        MockSearchURLProtocol.respond(status: 200, body: """
        {"results":[
          {"rerank_score":2.4,"title":"T","url":"https://a.example","snippet":"S",
           "summary":"长摘要","content":"正文","site_name":null,"date":null,"authority":3}
        ]}
        """)
        let client = DeepSeekToolsClient(apiKey: "sk-test", session: session())

        let results = try await client.search("q")

        #expect(results.count == 1)
        #expect(results[0].summary == "长摘要")
        #expect(results[0].content == "正文")
        #expect(results[0].siteName == nil)
        #expect(results[0].authority == 3)
    }

    @Test("超过 128 字符的 query 会截断到 128")
    func searchClampsLongQuery() async throws {
        MockSearchURLProtocol.respond(status: 200, body: #"{"results":[]}"#)
        let client = DeepSeekToolsClient(apiKey: "sk-test", session: session())
        let long = String(repeating: "搜", count: 200)

        _ = try await client.search(long)

        let body = try #require(MockSearchURLProtocol.lastRequest?.httpBody)
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect((object["query"] as? String)?.count == 128)
        #expect((object["ori_question"] as? String)?.count == 128)
    }

    @Test("402 映射成搜索功能的结构化错误")    func searchBillingError() async throws {
        MockSearchURLProtocol.respond(
            status: 402,
            body: #"{"error":{"message":"insufficient balance"}}"#
        )
        let client = DeepSeekToolsClient(apiKey: "sk-test", session: session())

        do {
            _ = try await client.search("q")
            Issue.record("应当抛错")
        } catch let error as DeepSeekToolsError {
            #expect(error.feature == .search)
            #expect(error.kind == .http)
            #expect(error.status == 402)
            #expect(error.message.contains("insufficient balance"))
        }
    }
}
