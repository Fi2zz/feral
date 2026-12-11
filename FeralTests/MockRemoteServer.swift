import Foundation

/// 拦截远程 OpenCode 请求：按用例返回状态码/响应体，并记录收到的请求。
final class MockRemoteServer: URLProtocol {
    private static let lock = NSLock()
    private static var handler: ((URLRequest) throws -> (Int, Data))?
    private static var responseHeaders: [String: String] = [:]
    private static var captured: [URLRequest] = []

    static var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return captured
    }

    static var lastRequest: URLRequest? { requests.last }

    static func reset() {
        lock.lock()
        defer { lock.unlock() }
        handler = nil
        responseHeaders = [:]
        captured = []
    }

    static func respond(_ handler: @escaping (URLRequest) throws -> (Int, Data)) {
        respond(headers: [:], handler)
    }

    static func respond(
        headers: [String: String],
        _ handler: @escaping (URLRequest) throws -> (Int, Data)
    ) {
        lock.lock()
        defer { lock.unlock() }
        self.handler = handler
        self.responseHeaders = headers
        captured = []
    }

    static func json(_ body: String, status: Int = 200) {
        respond { _ in (status, Data(body.utf8)) }
    }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockRemoteServer.self]
        return URLSession(configuration: configuration)
    }

    /// URLSession 交给 URLProtocol 的 body 在 `httpBodyStream`，不在 `httpBody`。
    static func body(of request: URLRequest?) -> Data? {
        guard let request else { return nil }
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let count = stream.read(buffer, maxLength: 4096)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let handler = Self.handler
        let headers = Self.responseHeaders
        Self.lock.unlock()
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (status, data) = try handler(request)
            Self.lock.lock()
            Self.captured.append(request)
            Self.lock.unlock()
            let response = HTTPURLResponse(
                url: request.url ?? URL(string: "http://remote.test")!,
                statusCode: status,
                httpVersion: nil,
                headerFields: headers.merging(["Content-Type": "application/json"]) { current, _ in current }
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
