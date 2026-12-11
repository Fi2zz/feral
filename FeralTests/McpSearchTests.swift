import Foundation
import Testing

@testable import Feral

final class MockMcpURLProtocol: URLProtocol {
    struct Captured {
        let request: URLRequest
        let body: Data?
    }

    private static let lock = NSLock()
    private static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    private static var captured: [Captured] = []

    static var requests: [Captured] {
        lock.lock()
        defer { lock.unlock() }
        return captured
    }

    static func setHandler(_ handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)) {
        lock.lock()
        defer { lock.unlock() }
        captured = []
        self.handler = handler
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let handler = Self.handler
        Self.lock.unlock()
        do {
            let (response, data) = try handler!(request)
            Self.lock.lock()
            Self.captured.append(Captured(request: request, body: Self.readBody(of: request)))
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

private func mockMCPSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [MockMcpURLProtocol.self]
    return URLSession(configuration: configuration)
}

private func httpOK() -> HTTPURLResponse {
    HTTPURLResponse(
        url: URL(string: "https://mock.local")!,
        statusCode: 200,
        httpVersion: nil,
        headerFields: nil
    )!
}

private func jsonData(_ object: Any) throws -> Data {
    try JSONSerialization.data(withJSONObject: object)
}

private let exaSearchText = """
Title: First
URL: https://a.example
Published: N/A
Highlights:
First snippet

---

Title: Second
URL: https://b.example
Highlights:
Second snippet
"""

@MainActor
@Suite("MCP 搜索", .serialized)
struct McpSearchTests {
    @Test("MCP SSE 响应只取 result.content 的第一段文本")
    func sseResult() throws {
        let payload = try jsonData([
            "jsonrpc": "2.0",
            "id": 1,
            "result": ["content": [["type": "text", "text": "hello"]]],
        ])
        let sse = Data("event: message\ndata: ".utf8) + payload + Data("\n\n".utf8)

        #expect(try McpParser.result(from: sse).text == "hello")
    }

    @Test("Exa provider 发 web_search_exa，并解析 SSE 里的结果")
    func exaProvider() async throws {
        MockMcpURLProtocol.setHandler { _ in
            let payload = try jsonData([
                "jsonrpc": "2.0",
                "id": 1,
                "result": ["content": [["type": "text", "text": exaSearchText]]],
            ])
            let body = Data("event: message\ndata: ".utf8) + payload + Data("\n\n".utf8)
            return (httpOK(), body)
        }
        let provider = ExaSearchProvider(apiKey: "exa-key", session: mockMCPSession())

        let hits = try await provider.search("swift", limit: 2)

        #expect(hits.count == 2)
        #expect(hits.first?.title == "First")
        #expect(hits.last?.url == "https://b.example")
        let captured = try #require(MockMcpURLProtocol.requests.first)
        #expect(captured.request.url?.query?.contains("exaApiKey=exa-key") == true)
        let body = try #require(captured.body)
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let params = try #require(object["params"] as? [String: Any])
        #expect(params["name"] as? String == "web_search_exa")
    }

    @Test("Parallel provider 发 web_search，并按 structuredContent 解析")
    func parallelProvider() async throws {
        MockMcpURLProtocol.setHandler { _ in
            let payload = try jsonData([
                "jsonrpc": "2.0",
                "id": 1,
                "result": [
                    "content": [["type": "text", "text": "ok"]],
                    "structuredContent": [
                        "results": [[
                            "url": "https://p.example",
                            "title": "P",
                            "excerpts": ["excerpt"],
                        ]],
                    ],
                ],
            ])
            return (httpOK(), payload)
        }
        let provider = ParallelSearchProvider(apiKey: "parallel-key", session: mockMCPSession())
        let sessionID = UUID()

        let hits = try await provider.search("swift", limit: 5, sessionID: sessionID)

        #expect(hits.first?.url == "https://p.example")
        let captured = try #require(MockMcpURLProtocol.requests.first)
        #expect(captured.request.value(forHTTPHeaderField: "Authorization") == "Bearer parallel-key")
        let body = try #require(captured.body)
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let params = try #require(object["params"] as? [String: Any])
        let arguments = try #require(params["arguments"] as? [String: Any])
        #expect(params["name"] as? String == "web_search")
        #expect(arguments["session_id"] as? String == sessionID.uuidString)
    }

    @Test("Exa 失败时网关回退 Parallel，并抓前两条正文")
    func gatewayFallsBack() async throws {
        MockMcpURLProtocol.setHandler { request in
            guard request.url?.host == "mcp.exa.ai" else {
                let payload = try jsonData([
                    "jsonrpc": "2.0",
                    "id": 1,
                    "result": [
                        "content": [["type": "text", "text": "ok"]],
                        "structuredContent": [
                            "results": [[
                                "url": "https://p.example",
                                "title": "P",
                                "excerpts": ["page body"],
                            ]],
                        ],
                    ],
                ])
                return (httpOK(), payload)
            }
            return (HTTPURLResponse(
                url: request.url!,
                statusCode: 500,
                httpVersion: nil,
                headerFields: nil
            )!, Data("exa down".utf8))
        }
        let gateway = SearchGateway(exaKey: nil, parallelKey: nil, session: mockMCPSession())

        let bundle = try await gateway.search("swift", sessionID: UUID())

        #expect(bundle.hits.first?.title == "P")
        #expect(bundle.pages.first?.text == "page body")
    }

    @Test("DeepSeek provider 映射 summary 与正文，正文按 maxCharacters 截断")
    func deepSeekProviderMapsBundle() async throws {
        MockMcpURLProtocol.setHandler { _ in
            let body = try jsonData(["results": [
                ["title": "A", "url": "https://a.example", "snippet": "SA",
                 "summary": "SUMA", "content": "正文A加长", "site_name": "站A", "authority": 3],
                ["title": "B", "url": "https://b.example", "snippet": "SB",
                 "summary": "SUMB", "content": "正文B"],
                ["title": "C", "url": "https://c.example", "snippet": "SC",
                 "summary": "SUMC", "content": ""],
            ]])
            return (httpOK(), body)
        }
        let provider = DeepSeekSearchProvider(apiKey: "sk-search", session: mockMCPSession())

        let bundle = try await provider.search("swift", limit: 5, fetchCount: 2, maxCharacters: 3)

        #expect(MockMcpURLProtocol.requests.first?.request.url?.host == "api.deepseek.com")
        #expect(bundle.hits.count == 3)
        #expect(bundle.hits[0].summary == "SUMA")
        #expect(bundle.hits[0].snippet == "SA")
        #expect(bundle.pages.map(\.url) == ["https://a.example", "https://b.example"])
        #expect(bundle.pages[0].text == "正文A")
    }

    @Test("有 DeepSeek Key 时优先 DeepSeek，失败回退 Exa")
    func gatewayPrefersDeepSeek() async throws {
        MockMcpURLProtocol.setHandler { request in
            guard request.url?.host == "api.deepseek.com" else {
                return (httpOK(), try jsonData(["result": [
                    "content": [["type": "text", "text": exaSearchText]],
                ]]))
            }
            return (
                HTTPURLResponse(
                    url: request.url!,
                    statusCode: 500,
                    httpVersion: nil,
                    headerFields: nil
                )!,
                Data("down".utf8)
            )
        }
        let gateway = SearchGateway(
            deepSeekKey: "sk-search",
            exaKey: nil,
            parallelKey: nil,
            session: mockMCPSession()
        )

        let bundle = try await gateway.search("swift", sessionID: UUID())

        #expect(bundle.hits.first?.title == "First")
        #expect(MockMcpURLProtocol.requests.first?.request.url?.host == "api.deepseek.com")
    }

    @Test("没有 DeepSeek Key 时第一次请求仍是 Exa")
    func gatewaySkipsDeepSeekWithoutKey() async throws {
        MockMcpURLProtocol.setHandler { _ in
            (httpOK(), try jsonData(["result": ["content": [["type": "text", "text": exaSearchText]]]]))
        }
        let gateway = SearchGateway(exaKey: nil, parallelKey: nil, session: mockMCPSession())

        _ = try await gateway.search("swift", sessionID: UUID())

        #expect(MockMcpURLProtocol.requests.first?.request.url?.host == "mcp.exa.ai")
    }

    @Test("DeepSeek 空结果回退 Exa")
    func gatewayFallsBackOnEmptyDeepSeek() async throws {
        MockMcpURLProtocol.setHandler { request in
            guard request.url?.host == "api.deepseek.com" else {
                return (httpOK(), try jsonData(["result": [
                    "content": [["type": "text", "text": exaSearchText]],
                ]]))
            }
            return (httpOK(), Data(#"{"results":[]}"#.utf8))
        }
        let gateway = SearchGateway(
            deepSeekKey: "sk-search",
            exaKey: nil,
            parallelKey: nil,
            session: mockMCPSession()
        )

        let bundle = try await gateway.search("swift", sessionID: UUID())

        #expect(bundle.hits.first?.title == "First")
    }
}
