import Foundation
@testable import KimiKit

/// K4 REST 测试专用内存 HTTP transport：记录所有 `KimiHTTPRequest` 并按 handler 返回响应。
actor FakeKimiHTTPTransport: KimiHTTPTransport {
    typealias Handler = @Sendable (KimiHTTPRequest) async throws -> KimiHTTPResponse

    private var recorded: [KimiHTTPRequest] = []
    private var handler: Handler?

    init(handler: Handler? = nil) {
        self.handler = handler
    }

    func setHandler(_ handler: @escaping Handler) {
        self.handler = handler
    }

    func requests() -> [KimiHTTPRequest] { recorded }
    func lastRequest() -> KimiHTTPRequest? { recorded.last }
    func reset() { recorded = [] }

    func perform(_ request: KimiHTTPRequest) async throws -> KimiHTTPResponse {
        recorded.append(request)
        if let handler {
            return try await handler(request)
        }
        return FakeKimiHTTP.ok([String: Any]())
    }
}

enum FakeKimiHTTP {
    static let directEndpoint = KimiServerEndpoint(
        origin: "https://kimi.test",
        deviceID: nil,
        directToken: "direct-tok"
    )

    static func makeTransport(
        handler: @escaping FakeKimiHTTPTransport.Handler
    ) -> FakeKimiHTTPTransport {
        FakeKimiHTTPTransport(handler: handler)
    }

    static func json(
        _ object: Any,
        status: Int = 200,
        headers: [String: String] = [:]
    ) -> KimiHTTPResponse {
        var merged = headers
        if !merged.keys.contains(where: { $0.lowercased() == "content-type" }) {
            merged["Content-Type"] = "application/json"
        }
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        return KimiHTTPResponse(statusCode: status, headers: merged, body: data)
    }

    static func ok(_ data: Any, status: Int = 200) -> KimiHTTPResponse {
        json([
            "code": 0,
            "msg": "ok",
            "data": data,
            "request_id": "req-test",
        ], status: status)
    }

    static func errEnvelope(
        _ code: Int,
        _ msg: String = "error",
        httpStatus: Int? = nil,
        data: Any? = nil,
        details: Any? = nil
    ) -> KimiHTTPResponse {
        var obj: [String: Any] = [
            "code": code,
            "msg": msg,
            "request_id": "req-err",
        ]
        obj["data"] = data ?? NSNull()
        if let details { obj["details"] = details }
        return json(obj, status: httpStatus ?? max(400, code / 100))
    }

    /// Fastify 默认非信封 404（`KimiError.kind == .endpointUnavailable`）。
    static func routeNotFound(method: String = "POST", route: String = "/api/v1/x") -> KimiHTTPResponse {
        json([
            "message": "Route \(method):\(route) not found",
            "error": "Not Found",
            "statusCode": 404,
        ], status: 404)
    }

    static func meta(
        version: String? = "2.11.0",
        product: String? = "kimi-code-cli",
        kap: String? = "1.0.0",
        capabilities: KimiCapabilities? = nil,
        flags: [String: Bool]? = nil,
        homeDir: String? = "/Users/dev"
    ) -> KimiMeta {
        KimiMeta(
            product: product,
            serverVersion: version,
            kimiAgentProtocolVersion: kap,
            capabilities: capabilities,
            experimentalFlags: flags,
            homeDir: homeDir
        )
    }

    static func sessionJSON(
        id: String = "s1",
        workspaceId: String? = "wd_1",
        cwd: String = "/proj",
        title: String = "Title",
        lastPrompt: String? = nil,
        activity: String = "idle",
        extra: [String: Any] = [:]
    ) -> [String: Any] {
        var obj: [String: Any] = [
            "id": id,
            "cwd": cwd,
            "title": title,
            "created_at": "2026-12-24T00:00:00Z",
            "updated_at": "2026-12-24T01:00:00Z",
            "activity": activity,
        ]
        if let workspaceId { obj["workspace_id"] = workspaceId }
        if let lastPrompt { obj["last_prompt"] = lastPrompt }
        for (k, v) in extra { obj[k] = v }
        return obj
    }
}

func captureK4Error(_ operation: () async throws -> Any?) async -> (any Error)? {
    do {
        _ = try await operation()
        return nil
    } catch {
        return error
    }
}

extension KimiHTTPRequest {
    var bodyDict: [String: Any]? {
        guard let body else { return nil }
        return try? JSONSerialization.jsonObject(with: body) as? [String: Any]
    }

    var queryItems: [URLQueryItem] {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    }

    func queryValue(_ name: String) -> String? {
        queryItems.first { $0.name == name }?.value
    }

    func queryValues(_ name: String) -> [String] {
        queryItems.filter { $0.name == name }.compactMap(\.value)
    }

    var percentEncodedPathOnly: String {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
    }

    func headerValue(_ name: String) -> String? {
        for (key, value) in headers where key.lowercased() == name.lowercased() {
            return value
        }
        return nil
    }
}
