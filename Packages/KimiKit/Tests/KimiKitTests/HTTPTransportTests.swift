import Foundation
import Testing
@testable import KimiKit

#if os(macOS)
private final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [(Int64, Int64)] = []

    func add(_ sent: Int64, _ total: Int64) {
        lock.lock()
        items.append((sent, total))
        lock.unlock()
    }

    var snapshot: [(Int64, Int64)] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}

private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> (Int, [String: String], Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        let (status, headers, body) = handler(request)
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("KimiKit HTTP Transport", .serialized)
struct HTTPTransportTests {
    @Test("KimiHTTPRequest 默认值与 KimiHTTPResponse 小写 header / JSON helper")
    func requestResponseBasics() {
        let url = URL(string: "https://example.com/api/v1/meta")!
        let defaultReq = KimiHTTPRequest(url: url)
        #expect(defaultReq.url == url)
        #expect(defaultReq.method == "GET")
        #expect(defaultReq.headers.isEmpty)
        #expect(defaultReq.body == nil)
        #expect(defaultReq.fileURL == nil)
        #expect(defaultReq.timeout == 35)
        #expect(defaultReq.uploadProgress == nil)

        let body = Data(#"{"ok":true}"#.utf8)
        let req = KimiHTTPRequest(
            url: url,
            method: "POST",
            headers: ["Content-Type": "application/json"],
            body: body,
            fileURL: URL(fileURLWithPath: "/tmp/upload.bin"),
            timeout: 12,
            uploadProgress: { _, _ in }
        )
        #expect(req.method == "POST")
        #expect(req.body == body)
        #expect(req.timeout == 12)
        #expect(req.uploadProgress != nil)

        let resp = KimiHTTPResponse(
            statusCode: 206,
            headers: ["Content-Type": "application/json", "X-Trace-ID": "abc", "ETag": "\"v1\""],
            body: body
        )
        #expect(resp.statusCode == 206)
        #expect(resp.headers["content-type"] == "application/json")
        #expect(resp.headers["Content-Type"] == nil)
        #expect(resp.value(forHeader: "CONTENT-TYPE") == "application/json")
        #expect(resp.value(forHeader: "x-trace-id") == "abc")
        #expect(resp.value(forHeader: "missing") == nil)
        #expect(resp.jsonObject != nil)

        let bad = KimiHTTPResponse(statusCode: 200, headers: [:], body: Data("not json".utf8))
        #expect(bad.jsonObject == nil)
        let same = KimiHTTPResponse(statusCode: 206, headers: ["content-type": "application/json", "x-trace-id": "abc", "etag": "\"v1\""], body: body)
        #expect(resp == same)
    }

    @Test("默认 URLSession 配置禁用 Cookie 写入并忽略缓存")
    func defaultSessionConfiguration() {
        let transport = URLSessionKimiHTTPTransport()
        let config = transport.session.configuration
        #expect(config.httpShouldSetCookies == false)
        #expect(config.httpCookieStorage == nil)
        #expect(config.requestCachePolicy == .reloadIgnoringLocalCacheData)
    }

    @Test("非 2xx 原样返回 status/headers/body，多 Set-Cookie 不丢且不进共享 cookie 存储")
    func non2xxAndHeaders() async throws {
        let replyBody = Data("{\"error\":\"nope\"}".utf8)
        let server = try LoopbackTCPServer { _, connection in
            connection.sendHTTP(LoopbackTCPServer.HTTPReply(
                status: 422,
                reason: "Unprocessable Entity",
                headers: [
                    ("Content-Type", "application/json"),
                    ("X-Custom-Header", "CustomValue"),
                    ("Set-Cookie", "sid=abc; Path=/; HttpOnly; Expires=Wed, 21 Oct 2030 07:28:00 GMT"),
                    ("Set-Cookie", "theme=dark; Path=/"),
                ],
                body: replyBody
            ))
        }
        defer { server.stop() }

        let transport = URLSessionKimiHTTPTransport()
        let response = try await transport.perform(KimiHTTPRequest(
            url: URL(string: server.httpBase + "/fail")!,
            headers: ["X-Request-Id": "r1"]
        ))

        #expect(response.statusCode == 422)
        #expect(response.body == replyBody)
        #expect(response.value(forHeader: "x-custom-header") == "CustomValue")
        #expect(response.jsonObject as? [String: Any] != nil)
        #expect(response.setCookieHeaders.count == 2)
        let joined = response.setCookieHeaders.joined(separator: " | ")
        #expect(joined.contains("sid=abc"))
        #expect(joined.contains("theme=dark"))
        #expect(HTTPCookieStorage.shared.cookies(for: URL(string: server.httpBase)!)?.isEmpty != false)
    }

    @Test("body 上传与 fileURL 流式上传且 fileURL 优先于 body")
    func bodyAndFileUpload() async throws {
        let server = try LoopbackTCPServer { request, connection in
            let text = String(decoding: request.body, as: UTF8.self)
            connection.sendHTTP(LoopbackTCPServer.HTTPReply.json("{\"got\":\"\(text.prefix(32))\",\"bytes\":\(request.body.count)}"))
        }
        defer { server.stop() }

        let transport = URLSessionKimiHTTPTransport()
        let postResp = try await transport.perform(KimiHTTPRequest(
            url: URL(string: server.httpBase + "/upload")!,
            method: "POST",
            headers: ["Content-Type": "text/plain"],
            body: Data("hello body".utf8)
        ))
        #expect(postResp.statusCode == 200)
        #expect(String(decoding: postResp.body, as: UTF8.self).contains("hello body"))

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("kimikit-upload-\(UUID().uuidString).txt")
        let fileContents = Data("file-stream-payload".utf8)
        try fileContents.write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let fileResp = try await transport.perform(KimiHTTPRequest(
            url: URL(string: server.httpBase + "/upload-file")!,
            method: "POST",
            body: Data("should-not-be-sent".utf8),
            fileURL: tempURL
        ))
        #expect(fileResp.statusCode == 200)
        #expect(String(decoding: fileResp.body, as: UTF8.self).contains("file-stream-payload"))
    }

    @Test("Data 与文件上传均回调 uploadProgress")
    func uploadProgressCallbacks() async throws {
        let server = try LoopbackTCPServer { request, connection in
            connection.sendHTTP(LoopbackTCPServer.HTTPReply.json("{\"received\":\(request.body.count)}"))
        }
        defer { server.stop() }

        let transport = URLSessionKimiHTTPTransport()
        let payload = Data(repeating: 0x41, count: 256 * 1024)
        let dataProgress = ProgressBox()
        let resp1 = try await transport.perform(KimiHTTPRequest(
            url: URL(string: server.httpBase + "/progress-data")!,
            method: "POST",
            headers: ["Content-Type": "application/octet-stream"],
            body: payload,
            uploadProgress: { sent, total in dataProgress.add(sent, total) }
        ))
        #expect(resp1.statusCode == 200)
        #expect(String(decoding: resp1.body, as: UTF8.self) == "{\"received\":\(payload.count)}")
        let dataEvents = dataProgress.snapshot
        #expect(!dataEvents.isEmpty)
        #expect((dataEvents.map(\.0).max() ?? 0) == Int64(payload.count))

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("kimikit-progress-\(UUID().uuidString).bin")
        let filePayload = Data(repeating: 0x42, count: 192 * 1024)
        try filePayload.write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let fileProgress = ProgressBox()
        let resp2 = try await transport.perform(KimiHTTPRequest(
            url: URL(string: server.httpBase + "/progress-file")!,
            method: "POST",
            fileURL: tempURL,
            uploadProgress: { sent, total in fileProgress.add(sent, total) }
        ))
        #expect(resp2.statusCode == 200)
        let fileEvents = fileProgress.snapshot
        #expect(!fileEvents.isEmpty)
        #expect((fileEvents.map(\.0).max() ?? 0) == Int64(filePayload.count))
    }

    @Test("外部注入的 URLProtocol session 被直接使用且带 progress 参数也不丢拦截")
    func externalSessionIsHonored() async throws {
        let counter = ProgressBox()
        StubURLProtocol.handler = { request in
            counter.add(1, 1)
            return (201, ["X-From-Stub": "yes"], Data("{\"stub\":true}".utf8))
        }
        defer { StubURLProtocol.handler = nil }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let transport = URLSessionKimiHTTPTransport(session: session)
        let url = URL(string: "https://stub.invalid/api/v1/test")!

        let r1 = try await transport.perform(KimiHTTPRequest(url: url))
        #expect(r1.statusCode == 201)
        #expect(r1.value(forHeader: "x-from-stub") == "yes")

        let r2 = try await transport.perform(KimiHTTPRequest(
            url: url,
            method: "POST",
            body: Data("x".utf8),
            uploadProgress: { _, _ in }
        ))
        #expect(r2.statusCode == 201)
        #expect(counter.snapshot.count == 2)
    }
}
#endif
